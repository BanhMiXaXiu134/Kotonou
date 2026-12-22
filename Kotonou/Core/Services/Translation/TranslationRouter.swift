import Foundation
import OSLog

private actor InFlightTaskCoalescer<Value: Sendable> {
    private var tasks: [String: Task<Value, Never>] = [:]

    func run(key: String, operation: @escaping @Sendable () async -> Value) async -> Value {
        if let existing = tasks[key] {
            return await existing.value
        }
        let task = Task<Value, Never> {
            await operation()
        }
        tasks[key] = task
        let value = await task.value
        tasks.removeValue(forKey: key)
        return value
    }
}

/// Unified multi-engine translation router supporting `.auto` cascading and pinned engines
/// (`Apple Intelligence`, `Google Translate`, `Apple Offline`, dynamic `AI Nhanh`, `AI Chuyên sâu`, `Gemma`, `customModel`),
/// backed by `TranslationProviderRegistry`, per-engine disk/LRU cache isolation, and concurrent request coalescing.
public final class TranslationRouter: Sendable {
    private static let logger = Logger(subsystem: "com.kotonou.app", category: "Translation")
    private static let usageLogger = Logger(subsystem: "com.kotonou.app", category: "GeminiUsage")

    private let cache: TranslationCacheService
    private let gemini: any GeminiTranslating
    private let google: any GoogleTranslating
    private let appleFoundation: any AppleFoundationTranslating
    private let configStore: GeminiConfigStore
    private let reachability: any NetworkConnectivityProviding
    private let registry: TranslationProviderRegistry

    private let sentenceCoalescer = InFlightTaskCoalescer<TranslationRouteOutcome<SentenceTranslationResult>>()
    private let grammarCoalescer = InFlightTaskCoalescer<TranslationRouteOutcome<CachedGrammarTranslation>>()

    public init(
        cache: TranslationCacheService,
        gemini: any GeminiTranslating,
        google: any GoogleTranslating,
        appleFoundation: any AppleFoundationTranslating = AppleFoundationTranslationClient(),
        configStore: GeminiConfigStore = GeminiConfigStore(),
        reachability: any NetworkConnectivityProviding,
        registry: TranslationProviderRegistry? = nil
    ) {
        self.cache = cache
        self.gemini = gemini
        self.google = google
        self.appleFoundation = appleFoundation
        self.configStore = configStore
        self.reachability = reachability
        self.registry = registry ?? TranslationProviderRegistry(providers: [
            AppleIntelligenceTranslationProvider(client: appleFoundation),
            GoogleOnlineTranslationProvider(client: google, reachability: reachability),
            AppleOfflineTranslationProvider(),
            GoogleAITranslationProvider(client: gemini, configStore: configStore, reachability: reachability)
        ])
    }

    public static func normalizeText(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Sentence Translation

    public func translateSentence(
        text: String,
        direction: TranslateDirection,
        preference: TranslationEnginePreference = .auto,
        forceRefresh: Bool = false,
        allowGemini: Bool = true
    ) async -> TranslationRouteOutcome<SentenceTranslationResult> {
        let trimmed = Self.normalizeText(text)
        guard !trimmed.isEmpty else {
            return .requiresOfflineBridge(reason: "Văn bản trống.")
        }

        let key = TranslationCacheKey.sentence(direction: direction.rawValue, text: trimmed, engineTag: preference.cacheTag)
        if !forceRefresh, let hit = await cache.get(SentenceTranslationResult.self, for: key) {
            Self.usageLogger.info("[sentence] model=\(preference.cacheTag, privacy: .public) status=200 prompt=0 output=0 thoughts=0 cached=true")
            return .resolved(hit.value, source: .cache)
        }

        let coalesceKey = "\(preference.cacheTag)|\(direction.rawValue)|\(trimmed)|g:\(allowGemini)|f:\(forceRefresh)"
        return await sentenceCoalescer.run(key: coalesceKey) {
            if !forceRefresh, let hit = await self.cache.get(SentenceTranslationResult.self, for: key) {
                Self.usageLogger.info("[sentence] model=\(preference.cacheTag, privacy: .public) status=200 prompt=0 output=0 thoughts=0 cached=true")
                return .resolved(hit.value, source: .cache)
            }

            if preference == .auto {
                return await self.routeSentenceAuto(trimmed: trimmed, direction: direction, allowGemini: allowGemini, cacheKey: key)
            }

            if preference == .appleOffline {
                return .requiresOfflineBridge(reason: "Đang sử dụng Apple Offline trên thiết bị.")
            }

            if preference.isCloudAI && !allowGemini {
                return await self.routeSentenceGoogleOrOffline(trimmed: trimmed, direction: direction, cacheKey: key)
            }

            guard let provider = self.registry.provider(for: preference) else {
                return .failed(reason: "Không tìm thấy bộ dịch phù hợp cho \(preference.title).", canFallbackToFree: true)
            }

            switch await provider.availability() {
            case .available:
                break
            case .unavailable(let reason):
                let detail = preference.isCloudAI
                    ? "\(reason) (\(preference.title))"
                    : reason
                return .failed(reason: detail, canFallbackToFree: true)
            case .requiresOfflineBridge(let reason):
                return .requiresOfflineBridge(reason: reason)
            }

            let targetModelID: String? = preference.isCloudAI ? self.configStore.resolvedModelID(for: preference) : nil
            do {
                let result = try await provider.translateSentence(text: trimmed, direction: direction, modelID: targetModelID)
                await self.cache.set(result, source: result.source, for: key)
                return .resolved(result, source: result.source)
            } catch {
                Self.logger.notice("Pinned provider (\(provider.id, privacy: .public)) failed: \(error.localizedDescription, privacy: .private)")
                return .failed(reason: "\(preference.title): \(error.localizedDescription)", canFallbackToFree: true)
            }
        }
    }

    private func routeSentenceAuto(
        trimmed: String,
        direction: TranslateDirection,
        allowGemini: Bool,
        cacheKey: TranslationCacheKey
    ) async -> TranslationRouteOutcome<SentenceTranslationResult> {
        let online = await reachability.currentIsConnected()

        if online && allowGemini, let aiProvider = registry.provider(id: "google-ai"),
           case .available = await aiProvider.availability() {
            let autoModelID = configStore.resolvedModelID(for: .auto)
            do {
                let result = try await aiProvider.translateSentence(text: trimmed, direction: direction, modelID: autoModelID)
                await cache.set(result, source: result.source, for: cacheKey)
                return .resolved(result, source: result.source)
            } catch {
                Self.logger.notice("Auto Google AI fallback: \(error.localizedDescription, privacy: .private)")
            }
        }

        if let appleProvider = registry.provider(id: "apple-intelligence"),
           case .available = await appleProvider.availability() {
            do {
                let result = try await appleProvider.translateSentence(text: trimmed, direction: direction, modelID: nil)
                await cache.set(result, source: .appleIntelligence, for: cacheKey)
                return .resolved(result, source: .appleIntelligence)
            } catch {
                Self.logger.notice("Auto Apple Intelligence fallback -> Google: \(error.localizedDescription, privacy: .private)")
            }
        }

        guard online else {
            return .requiresOfflineBridge(reason: "Đang ngoại tuyến — sử dụng Apple Translate trên thiết bị.")
        }

        return await routeSentenceGoogleOrOffline(trimmed: trimmed, direction: direction, cacheKey: cacheKey)
    }

    private func routeSentenceGoogleOrOffline(
        trimmed: String,
        direction: TranslateDirection,
        cacheKey: TranslationCacheKey
    ) async -> TranslationRouteOutcome<SentenceTranslationResult> {
        guard let googleProvider = registry.provider(id: "google-online") else {
            return .requiresOfflineBridge(reason: "Không có dịch vụ Google Translate.")
        }
        do {
            let result = try await googleProvider.translateSentence(text: trimmed, direction: direction, modelID: nil)
            await cache.set(result, source: .googleOnline, for: cacheKey)
            return .resolved(result, source: .googleOnline)
        } catch {
            Self.logger.error("Google sentence tier failed -> Offline bridge: \(error.localizedDescription, privacy: .private)")
            return .requiresOfflineBridge(reason: error.localizedDescription)
        }
    }

    @discardableResult
    public func recordOfflineSentence(
        text: String,
        direction: TranslateDirection,
        translatedText: String,
        preference: TranslationEnginePreference = .auto
    ) async -> SentenceTranslationResult {
        let cleanSource = Self.normalizeText(text)
        let cleanOut = Self.normalizeText(translatedText)
        let result = SentenceTranslationResult(
            translatedText: cleanOut,
            naturalnessNote: nil,
            register: nil,
            source: .appleOffline
        )
        if !cleanSource.isEmpty && !cleanOut.isEmpty {
            await cache.set(
                result,
                source: .appleOffline,
                for: .sentence(direction: direction.rawValue, text: cleanSource, engineTag: preference.cacheTag)
            )
        }
        return result
    }

    // MARK: - Full-Content Grammar Translation

    public func translateGrammarFull(
        entry: GrammarEntry,
        examples: [ExampleSentence],
        preference: TranslationEnginePreference = .auto,
        forceRefresh: Bool = false,
        allowGemini: Bool = true
    ) async -> TranslationRouteOutcome<CachedGrammarTranslation> {
        let effectiveTag = (preference == .auto && !allowGemini)
            ? TranslationEnginePreference.googleOnline.cacheTag
            : preference.cacheTag
        let key = TranslationCacheKey.grammarFull(grammarID: entry.id, engineTag: effectiveTag)
        if !forceRefresh, let hit = await cache.get(CachedGrammarTranslation.self, for: key) {
            Self.usageLogger.info("[grammar] model=\(effectiveTag, privacy: .public) status=200 prompt=0 output=0 thoughts=0 cached=true")
            return .resolved(hit.value, source: .cache)
        }

        let coalesceKey = "grammar:\(effectiveTag):\(entry.id):\(allowGemini):\(forceRefresh)"
        return await grammarCoalescer.run(key: coalesceKey) {
            if !forceRefresh, let hit = await self.cache.get(CachedGrammarTranslation.self, for: key) {
                Self.usageLogger.info("[grammar] model=\(effectiveTag, privacy: .public) status=200 prompt=0 output=0 thoughts=0 cached=true")
                return .resolved(hit.value, source: .cache)
            }

            if preference == .auto {
                return await self.routeGrammarAuto(entry: entry, examples: examples, allowGemini: allowGemini, cacheKey: key)
            }

            if preference == .appleOffline {
                return .requiresOfflineBridge(reason: "Đang sử dụng Apple Offline.")
            }

            if preference.isCloudAI && !allowGemini {
                return await self.routeGrammarGoogle(entry: entry, examples: examples, cacheKey: key, reportFailureInsteadOfOffline: false)
            }

            guard let provider = self.registry.provider(for: preference) else {
                return .failed(reason: "Không tìm thấy bộ dịch phù hợp cho \(preference.title).", canFallbackToFree: true)
            }

            switch await provider.availability() {
            case .available:
                break
            case .unavailable(let reason):
                return .failed(reason: reason, canFallbackToFree: true)
            case .requiresOfflineBridge(let reason):
                return .requiresOfflineBridge(reason: reason)
            }

            let targetModelID: String? = preference.isCloudAI ? self.configStore.resolvedModelID(for: preference) : nil
            do {
                let full = try await provider.translateGrammarFull(entry: entry, examples: examples, modelID: targetModelID)
                let resolvedSource = full.engineSource ?? preference.engineSource
                await self.cache.set(full, source: resolvedSource, for: key)
                return .resolved(full, source: resolvedSource)
            } catch {
                return .failed(reason: "\(preference.title): \(error.localizedDescription)", canFallbackToFree: true)
            }
        }
    }

    private func routeGrammarAuto(
        entry: GrammarEntry,
        examples: [ExampleSentence],
        allowGemini: Bool,
        cacheKey: TranslationCacheKey
    ) async -> TranslationRouteOutcome<CachedGrammarTranslation> {
        let online = await reachability.currentIsConnected()

        if online && allowGemini, let aiProvider = registry.provider(id: "google-ai"),
           case .available = await aiProvider.availability() {
            let autoModelID = configStore.resolvedModelID(for: .auto)
            do {
                let full = try await aiProvider.translateGrammarFull(entry: entry, examples: examples, modelID: autoModelID)
                let src = full.engineSource ?? TranslationEngineSource.from(modelID: autoModelID)
                await cache.set(full, source: src, for: cacheKey)
                return .resolved(full, source: src)
            } catch {
                Self.logger.notice("Auto Google AI grammar fallback: \(error.localizedDescription, privacy: .private)")
            }
        }

        if !online, let appleProvider = registry.provider(id: "apple-intelligence"),
           case .available = await appleProvider.availability() {
            do {
                let full = try await appleProvider.translateGrammarFull(entry: entry, examples: examples, modelID: nil)
                await cache.set(full, source: .appleIntelligence, for: cacheKey)
                return .resolved(full, source: .appleIntelligence)
            } catch {
                Self.logger.notice("Auto Apple Intelligence grammar fallback: \(error.localizedDescription, privacy: .private)")
            }
        }

        guard online else {
            return .requiresOfflineBridge(reason: "Đang ngoại tuyến.")
        }

        return await routeGrammarGoogle(entry: entry, examples: examples, cacheKey: cacheKey, reportFailureInsteadOfOffline: false)
    }

    private func routeGrammarGoogle(
        entry: GrammarEntry,
        examples: [ExampleSentence],
        cacheKey: TranslationCacheKey,
        reportFailureInsteadOfOffline: Bool
    ) async -> TranslationRouteOutcome<CachedGrammarTranslation> {
        guard let googleProvider = registry.provider(id: "google-online") else {
            return .requiresOfflineBridge(reason: "Không có dịch vụ Google Translate.")
        }
        do {
            let full = try await googleProvider.translateGrammarFull(entry: entry, examples: examples, modelID: nil)
            await cache.set(full, source: .googleOnline, for: cacheKey)
            return .resolved(full, source: .googleOnline)
        } catch {
            Self.logger.error("Google grammar tier failed: \(error.localizedDescription, privacy: .private)")
            if reportFailureInsteadOfOffline {
                return .failed(reason: error.localizedDescription, canFallbackToFree: true)
            }
            return .requiresOfflineBridge(reason: error.localizedDescription)
        }
    }

    public func recordOfflineGrammar(
        _ translation: CachedGrammarTranslation,
        grammarID: Int64,
        preference: TranslationEnginePreference = .auto
    ) async {
        await cache.set(
            translation,
            source: .appleOffline,
            for: .grammarFull(grammarID: grammarID, engineTag: preference.cacheTag)
        )
    }

    // MARK: - Vocab English Gloss Fallback & On-Demand Examples

    public func cachedVocabGloss(vocabID: Int64) async -> (text: String, source: TranslationEngineSource)? {
        guard let hit = await cache.get(String.self, for: .vocabFallback(vocabID: vocabID)) else {
            return nil
        }
        return (hit.value, hit.source)
    }

    public func translateVocabGloss(
        vocabID: Int64,
        headword: String,
        englishText: String,
        forceRefresh: Bool = false,
        allowGemini: Bool = true
    ) async -> TranslationRouteOutcome<String> {
        let key = TranslationCacheKey.vocabFallback(vocabID: vocabID)
        let autoModel = configStore.resolvedModelID(for: .auto)
        if !forceRefresh, let hit = await cache.get(String.self, for: key) {
            Self.usageLogger.info("[gloss] model=\(autoModel, privacy: .public) status=200 prompt=0 output=0 thoughts=0 cached=true")
            return .resolved(hit.value, source: .cache)
        }

        let clean = VocabEntry.stripEnglishMarker(englishText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            return .requiresOfflineBridge(reason: "Không có nội dung gốc.")
        }

        let online = await reachability.currentIsConnected()
        if !online {
            if appleFoundation.isAvailable {
                do {
                    let result = try await appleFoundation.translateVocabGloss(headword: headword, englishGloss: clean)
                    let vi = result.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !vi.isEmpty {
                        await cache.set(vi, source: .appleIntelligence, for: key)
                        return .resolved(vi, source: .appleIntelligence)
                    }
                } catch {
                    Self.logger.notice("Offline Apple Intelligence vocab gloss fallback: \(error.localizedDescription, privacy: .private)")
                }
            }
            return .requiresOfflineBridge(reason: "Đang ngoại tuyến.")
        }

        if allowGemini && gemini.isConfigured {
            do {
                let vi = try await gemini.translateEnglishGloss(clean, headword: headword, modelID: autoModel)
                let src = TranslationEngineSource.from(modelID: autoModel)
                await cache.set(vi, source: src, for: key)
                return .resolved(vi, source: src)
            } catch {
                Self.logger.notice("Gemini vocab gloss fallback -> Google: \(error.localizedDescription, privacy: .private)")
            }
        }

        do {
            let vi = try await google.translate(text: clean, source: "en", target: "vi")
            await cache.set(vi, source: .googleOnline, for: key)
            return .resolved(vi, source: .googleOnline)
        } catch {
            return .requiresOfflineBridge(reason: error.localizedDescription)
        }
    }

    public func recordOfflineVocabGloss(_ translated: String, vocabID: Int64) async {
        let clean = Self.normalizeText(translated)
        guard !clean.isEmpty else { return }
        await cache.set(clean, source: .appleOffline, for: .vocabFallback(vocabID: vocabID))
    }

    public func cachedVocabExamples(vocabID: Int64) async -> (examples: [GeneratedVocabExample], source: TranslationEngineSource)? {
        guard let hit = await cache.get([GeneratedVocabExample].self, for: .vocabExamples(vocabID: vocabID)) else {
            return nil
        }
        return (hit.value, hit.source)
    }

    // MARK: - Explicit English Example Translation & Permanent Cache

    public func cachedExampleTranslation(
        jpText: String,
        preference: TranslationEnginePreference = .auto
    ) async -> (text: String, source: TranslationEngineSource)? {
        let normalizedJP = Self.normalizeText(jpText)
        guard !normalizedJP.isEmpty else { return nil }
        guard let hit = await cache.get(
            String.self,
            for: .exampleTranslation(jpText: normalizedJP, engineTag: preference.cacheTag)
        ) else {
            return nil
        }
        return (hit.value, hit.source)
    }

    public func translateExampleSentence(
        jpText: String,
        englishText: String,
        preference: TranslationEnginePreference = .auto,
        forceRefresh: Bool = false
    ) async -> TranslationRouteOutcome<String> {
        let normalizedJP = Self.normalizeText(jpText)
        let cleanEN = VocabEntry.stripEnglishMarker(englishText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedJP.isEmpty, !cleanEN.isEmpty else {
            return .requiresOfflineBridge(reason: "Không có nội dung gốc.")
        }

        let key = TranslationCacheKey.exampleTranslation(jpText: normalizedJP, engineTag: preference.cacheTag)
        if !forceRefresh, let hit = await cache.get(String.self, for: key) {
            Self.usageLogger.info("[examples] model=\(preference.cacheTag, privacy: .public) status=200 prompt=0 output=0 thoughts=0 cached=true")
            return .resolved(hit.value, source: .cache)
        }

        if preference == .auto {
            let online = await reachability.currentIsConnected()
            if online, let aiProvider = registry.provider(id: "google-ai"),
               case .available = await aiProvider.availability() {
                let autoModelID = configStore.resolvedModelID(for: .auto)
                do {
                    let (vi, src) = try await aiProvider.translateExampleSentence(jpText: normalizedJP, englishText: cleanEN, modelID: autoModelID)
                    await cache.set(vi, source: src, for: key)
                    return .resolved(vi, source: src)
                } catch {
                    Self.logger.notice("Auto Google AI example fallback: \(error.localizedDescription, privacy: .private)")
                }
            }
            if let appleProvider = registry.provider(id: "apple-intelligence"),
               case .available = await appleProvider.availability() {
                do {
                    let (vi, src) = try await appleProvider.translateExampleSentence(jpText: normalizedJP, englishText: cleanEN, modelID: nil)
                    await cache.set(vi, source: src, for: key)
                    return .resolved(vi, source: src)
                } catch {
                    Self.logger.notice("Auto Apple Intelligence example fallback: \(error.localizedDescription, privacy: .private)")
                }
            }
            guard online else {
                return .requiresOfflineBridge(reason: "Đang ngoại tuyến.")
            }
            guard let googleProvider = registry.provider(id: "google-online") else {
                return .requiresOfflineBridge(reason: "Không có dịch vụ Google Translate.")
            }
            do {
                let (vi, src) = try await googleProvider.translateExampleSentence(jpText: normalizedJP, englishText: cleanEN, modelID: nil)
                await cache.set(vi, source: src, for: key)
                return .resolved(vi, source: src)
            } catch {
                return .requiresOfflineBridge(reason: error.localizedDescription)
            }
        }

        if preference == .appleOffline {
            return .requiresOfflineBridge(reason: "Đang sử dụng Apple Offline.")
        }

        guard let provider = registry.provider(for: preference) else {
            return .failed(reason: "Không tìm thấy bộ dịch phù hợp cho \(preference.title).", canFallbackToFree: true)
        }

        switch await provider.availability() {
        case .available:
            break
        case .unavailable(let reason):
            return .failed(reason: reason, canFallbackToFree: true)
        case .requiresOfflineBridge(let reason):
            return .requiresOfflineBridge(reason: reason)
        }

        let targetModelID: String? = preference.isCloudAI ? configStore.resolvedModelID(for: preference) : nil
        do {
            let (vi, src) = try await provider.translateExampleSentence(jpText: normalizedJP, englishText: cleanEN, modelID: targetModelID)
            await cache.set(vi, source: src, for: key)
            return .resolved(vi, source: src)
        } catch {
            return .failed(reason: "\(preference.title): \(error.localizedDescription)", canFallbackToFree: true)
        }
    }

    public func recordOfflineExampleTranslation(
        _ translatedText: String,
        jpText: String,
        preference: TranslationEnginePreference = .auto
    ) async {
        let cleanOut = Self.normalizeText(translatedText)
        let normalizedJP = Self.normalizeText(jpText)
        guard !cleanOut.isEmpty, !normalizedJP.isEmpty else { return }
        await cache.set(
            cleanOut,
            source: .appleOffline,
            for: .exampleTranslation(jpText: normalizedJP, engineTag: preference.cacheTag)
        )
    }

    public func generateVocabExamples(
        entry: VocabEntry,
        count: Int = 3,
        forceRefresh: Bool = false
    ) async throws -> (examples: [GeneratedVocabExample], source: TranslationEngineSource) {
        let key = TranslationCacheKey.vocabExamples(vocabID: entry.id)
        let modelID = configStore.resolvedModelID(for: configStore.defaultEnginePreference)
        if !forceRefresh, let hit = await cache.get([GeneratedVocabExample].self, for: key) {
            Self.usageLogger.info("[examples] model=\(modelID, privacy: .public) status=200 prompt=0 output=0 thoughts=0 cached=true")
            return (hit.value, .cache)
        }
        let online = await reachability.currentIsConnected()
        guard online else {
            throw GeminiClientError.httpError(0)
        }
        let generated = try await gemini.generateVocabExamples(entry: entry, count: count, modelID: modelID)
        let src = TranslationEngineSource.from(modelID: modelID)
        await cache.set(generated, source: src, for: key)
        return (generated, src)
    }

    // MARK: - Explicit User-Tap Grammar Nuance & Contrast Analysis (Cached Offline)

    public func cachedGrammarNuance(grammarID: Int64) async -> GrammarNuanceAnalysis? {
        await cache.get(GrammarNuanceAnalysis.self, for: .grammarNuance(grammarID: grammarID))?.value
    }

    public func analyzeGrammarNuance(
        entry: GrammarEntry,
        relatedPatterns: [String],
        preference: TranslationEnginePreference = .auto,
        forceRefresh: Bool = false
    ) async -> TranslationRouteOutcome<GrammarNuanceAnalysis> {
        let key = TranslationCacheKey.grammarNuance(grammarID: entry.id)
        if !forceRefresh, let hit = await cache.get(GrammarNuanceAnalysis.self, for: key) {
            return .resolved(hit.value, source: .cache)
        }

        let online = await reachability.currentIsConnected()
        guard online else {
            return .failed(reason: "Đang ngoại tuyến — cần kết nối mạng để phân tích sắc thái AI.", canFallbackToFree: false)
        }

        let relatedLabel = relatedPatterns.isEmpty ? "không có" : relatedPatterns.joined(separator: ", ")
        let prompt = """
        Phân tích ngắn gọn bằng tiếng Việt mẫu ngữ pháp tiếng Nhật: \(entry.pattern) (\(entry.patternKana)).
        Nghĩa hiện tại: \(VocabEntry.stripEnglishMarker(entry.shortMeaningVi)).
        Cấu trúc: \(entry.formation).
        Các mẫu gần nghĩa để so sánh: \(relatedLabel).
        Trả lời rõ ràng 2 phần ngắn gọn: (1) Sắc thái & mức độ lịch sự thực tế, (2) Phân biệt nhanh với các mẫu liên quan.
        """

        let outcome = await translateSentence(
            text: prompt,
            direction: .jaToVi,
            preference: preference == .appleOffline ? .auto : preference,
            forceRefresh: forceRefresh,
            allowGemini: true
        )
        switch outcome {
        case .resolved(let result, let src):
            let analysis = GrammarNuanceAnalysis(
                nuanceVi: result.translatedText,
                comparisonVi: result.naturalnessNote ?? "",
                source: src,
                modelID: result.modelID
            )
            await cache.set(analysis, source: src, for: key)
            return .resolved(analysis, source: src)
        case .requiresOfflineBridge(let reason):
            return .failed(reason: reason, canFallbackToFree: false)
        case .failed(let reason, let canFallback):
            return .failed(reason: reason, canFallbackToFree: canFallback)
        }
    }
}
