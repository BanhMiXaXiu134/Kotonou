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
/// (`Apple Intelligence`, `Google Translate`, `Apple Offline`, `Gemini 3.5 Flash-Lite`, `Gemini 3.8 Flash`, `Gemma 4`),
/// with per-engine disk/LRU cache isolation and concurrent request coalescing.
public final class TranslationRouter: Sendable {
    private static let logger = Logger(subsystem: "com.kotonou.app", category: "Translation")
    private static let usageLogger = Logger(subsystem: "com.kotonou.app", category: "GeminiUsage")

    private let cache: TranslationCacheService
    private let gemini: any GeminiTranslating
    private let google: any GoogleTranslating
    private let appleFoundation: any AppleFoundationTranslating
    private let configStore: GeminiConfigStore
    private let reachability: any NetworkConnectivityProviding

    private let sentenceCoalescer = InFlightTaskCoalescer<TranslationRouteOutcome<SentenceTranslationResult>>()
    private let grammarCoalescer = InFlightTaskCoalescer<TranslationRouteOutcome<CachedGrammarTranslation>>()

    public init(
        cache: TranslationCacheService,
        gemini: any GeminiTranslating,
        google: any GoogleTranslating,
        appleFoundation: any AppleFoundationTranslating = AppleFoundationTranslationClient(),
        configStore: GeminiConfigStore = GeminiConfigStore(),
        reachability: any NetworkConnectivityProviding
    ) {
        self.cache = cache
        self.gemini = gemini
        self.google = google
        self.appleFoundation = appleFoundation
        self.configStore = configStore
        self.reachability = reachability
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

            switch preference {
            case .auto:
                return await self.routeSentenceAuto(trimmed: trimmed, direction: direction, allowGemini: allowGemini, cacheKey: key)

            case .appleIntelligence:
                guard self.appleFoundation.isAvailable else {
                    return .failed(
                        reason: self.appleFoundation.unavailabilityReason ?? "Apple Intelligence chưa sẵn sàng trên thiết bị.",
                        canFallbackToFree: true
                    )
                }
                do {
                    let result = try await self.appleFoundation.translateSentence(text: trimmed, direction: direction)
                    await self.cache.set(result, source: .appleIntelligence, for: key)
                    return .resolved(result, source: .appleIntelligence)
                } catch {
                    return .failed(reason: error.localizedDescription, canFallbackToFree: true)
                }

            case .googleOnline:
                let online = await self.reachability.currentIsConnected()
                guard online else {
                    return .failed(reason: "Không có kết nối mạng để dùng Google Translate.", canFallbackToFree: true)
                }
                do {
                    let out = try await self.google.translate(
                        text: trimmed,
                        source: direction.sourceCode,
                        target: direction.targetCode
                    )
                    let result = SentenceTranslationResult(translatedText: out, source: .googleOnline)
                    await self.cache.set(result, source: .googleOnline, for: key)
                    return .resolved(result, source: .googleOnline)
                } catch {
                    return .failed(reason: "Google Translate lỗi: \(error.localizedDescription)", canFallbackToFree: true)
                }

            case .appleOffline:
                return .requiresOfflineBridge(reason: "Đang sử dụng Apple Offline trên thiết bị.")

            case .geminiFlashLite, .geminiFlash, .gemma4:
                guard allowGemini else {
                    return await self.routeSentenceGoogleOrOffline(trimmed: trimmed, direction: direction, cacheKey: key)
                }
                guard self.gemini.isConfigured else {
                    return .failed(
                        reason: "Chưa nhập khoá API Google AI Studio trong Cài đặt để dùng \(preference.title).",
                        canFallbackToFree: true
                    )
                }
                let online = await self.reachability.currentIsConnected()
                guard online else {
                    return .failed(
                        reason: "Không có kết nối mạng để gọi \(preference.title).",
                        canFallbackToFree: true
                    )
                }
                let modelID = self.configStore.resolvedModelID(for: preference)
                do {
                    let result = try await self.gemini.translateSentence(text: trimmed, direction: direction, modelID: modelID)
                    await self.cache.set(result, source: result.source, for: key)
                    return .resolved(result, source: result.source)
                } catch {
                    Self.logger.notice("Pinned cloud AI (\(modelID, privacy: .public)) failed: \(error.localizedDescription, privacy: .public)")
                    return .failed(reason: "\(preference.title): \(error.localizedDescription)", canFallbackToFree: true)
                }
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

        if online && allowGemini && gemini.isConfigured {
            do {
                let result = try await gemini.translateSentence(
                    text: trimmed,
                    direction: direction,
                    modelID: GeminiConfigStore.defaultModel
                )
                await cache.set(result, source: result.source, for: cacheKey)
                return .resolved(result, source: result.source)
            } catch {
                Self.logger.notice("Auto Gemini fallback: \(error.localizedDescription, privacy: .public)")
            }
        }

        if appleFoundation.isAvailable {
            do {
                let result = try await appleFoundation.translateSentence(text: trimmed, direction: direction)
                await cache.set(result, source: .appleIntelligence, for: cacheKey)
                return .resolved(result, source: .appleIntelligence)
            } catch {
                Self.logger.notice("Auto Apple Intelligence fallback -> Google: \(error.localizedDescription, privacy: .public)")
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
        do {
            let textOut = try await google.translate(
                text: trimmed,
                source: direction.sourceCode,
                target: direction.targetCode
            )
            let result = SentenceTranslationResult(
                translatedText: textOut,
                naturalnessNote: nil,
                register: nil,
                source: .googleOnline
            )
            await cache.set(result, source: .googleOnline, for: cacheKey)
            return .resolved(result, source: .googleOnline)
        } catch {
            Self.logger.error("Google sentence tier failed -> Offline bridge: \(error.localizedDescription, privacy: .public)")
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

            switch preference {
            case .auto:
                return await self.routeGrammarAuto(entry: entry, examples: examples, allowGemini: allowGemini, cacheKey: key)

            case .appleIntelligence:
                guard self.appleFoundation.isAvailable else {
                    return .failed(
                        reason: self.appleFoundation.unavailabilityReason ?? "Apple Intelligence chưa sẵn sàng.",
                        canFallbackToFree: true
                    )
                }
                do {
                    let full = try await self.appleFoundation.translateGrammarFull(entry: entry, examples: examples)
                    await self.cache.set(full, source: .appleIntelligence, for: key)
                    return .resolved(full, source: .appleIntelligence)
                } catch {
                    return .failed(reason: error.localizedDescription, canFallbackToFree: true)
                }

            case .googleOnline:
                let online = await self.reachability.currentIsConnected()
                guard online else {
                    return .failed(reason: "Không có kết nối mạng để dùng Google Translate.", canFallbackToFree: true)
                }
                return await self.routeGrammarGoogle(entry: entry, examples: examples, cacheKey: key, reportFailureInsteadOfOffline: true)

            case .appleOffline:
                return .requiresOfflineBridge(reason: "Đang sử dụng Apple Offline.")

            case .geminiFlashLite, .geminiFlash, .gemma4:
                guard allowGemini else {
                    return await self.routeGrammarGoogle(entry: entry, examples: examples, cacheKey: key, reportFailureInsteadOfOffline: false)
                }
                guard self.gemini.isConfigured else {
                    return .failed(
                        reason: "Chưa nhập khoá API Google AI Studio trong Cài đặt để dùng \(preference.title).",
                        canFallbackToFree: true
                    )
                }
                let online = await self.reachability.currentIsConnected()
                guard online else {
                    return .failed(reason: "Không có kết nối mạng để gọi \(preference.title).", canFallbackToFree: true)
                }
                let modelID = self.configStore.resolvedModelID(for: preference)
                do {
                    let full = try await self.gemini.translateGrammarFull(entry: entry, examples: examples, modelID: modelID)
                    let resolvedSource = full.engineSource ?? preference.engineSource
                    await self.cache.set(full, source: resolvedSource, for: key)
                    return .resolved(full, source: resolvedSource)
                } catch {
                    return .failed(reason: "\(preference.title): \(error.localizedDescription)", canFallbackToFree: true)
                }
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

        if online && allowGemini && gemini.isConfigured {
            do {
                let full = try await gemini.translateGrammarFull(
                    entry: entry,
                    examples: examples,
                    modelID: GeminiConfigStore.defaultModel
                )
                let src = full.engineSource ?? .geminiFlashLite
                await cache.set(full, source: src, for: cacheKey)
                return .resolved(full, source: src)
            } catch {
                Self.logger.notice("Auto Gemini grammar fallback: \(error.localizedDescription, privacy: .public)")
            }
        }

        if appleFoundation.isAvailable && !online {
            do {
                let full = try await appleFoundation.translateGrammarFull(entry: entry, examples: examples)
                await cache.set(full, source: .appleIntelligence, for: cacheKey)
                return .resolved(full, source: .appleIntelligence)
            } catch {
                Self.logger.notice("Auto Apple Intelligence grammar fallback: \(error.localizedDescription, privacy: .public)")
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
        do {
            var fieldKeys: [String] = []
            var textsToTranslate: [String] = []

            func enqueue(_ k: String, _ raw: String, forceInclude: Bool = false) {
                let clean = VocabEntry.stripEnglishMarker(raw).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty else { return }
                if forceInclude || GrammarTranslationService.formationHasEnglishTokens(raw) && k == "formation"
                    || GrammarTranslationService.isPredominantlyEnglish(raw) {
                    fieldKeys.append(k)
                    textsToTranslate.append(clean)
                }
            }

            enqueue("short", entry.shortMeaningVi)
            enqueue("formation", entry.formation, forceInclude: GrammarTranslationService.formationHasEnglishTokens(entry.formation))
            enqueue("exp", entry.explanationVi)
            enqueue("notes", entry.notesVi)
            for ex in examples {
                enqueue("ex:\(ex.id)", ex.viText)
            }

            var shortVi = VocabEntry.stripEnglishMarker(entry.shortMeaningVi).trimmingCharacters(in: .whitespacesAndNewlines)
            var formVi = entry.formation.trimmingCharacters(in: .whitespacesAndNewlines)
            var expVi = VocabEntry.stripEnglishMarker(entry.explanationVi).trimmingCharacters(in: .whitespacesAndNewlines)
            var notesVi = VocabEntry.stripEnglishMarker(entry.notesVi).trimmingCharacters(in: .whitespacesAndNewlines)
            var exMap: [Int64: String] = [:]

            if !textsToTranslate.isEmpty {
                let translated = try await google.translateBatch(texts: textsToTranslate, source: "en", target: "vi")
                for (idx, k) in fieldKeys.enumerated() where idx < translated.count {
                    let val = translated[idx]
                    if k == "short" {
                        shortVi = val
                    } else if k == "formation" {
                        formVi = val
                    } else if k == "exp" {
                        expVi = val
                    } else if k == "notes" {
                        notesVi = val
                    } else if k.hasPrefix("ex:"), let exID = Int64(k.dropFirst(3)) {
                        exMap[exID] = val
                    }
                }
            }

            let full = CachedGrammarTranslation(
                shortMeaningVi: shortVi,
                explanationVi: expVi,
                notesVi: notesVi,
                exampleViByID: exMap,
                formationVi: formVi,
                engineSource: .googleOnline
            )
            await cache.set(full, source: .googleOnline, for: cacheKey)
            return .resolved(full, source: .googleOnline)
        } catch {
            Self.logger.error("Google grammar tier failed: \(error.localizedDescription, privacy: .public)")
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
        forceRefresh: Bool = false
    ) async -> TranslationRouteOutcome<String> {
        let key = TranslationCacheKey.vocabFallback(vocabID: vocabID)
        if !forceRefresh, let hit = await cache.get(String.self, for: key) {
            Self.usageLogger.info("[gloss] model=\(GeminiConfigStore.defaultModel, privacy: .public) status=200 prompt=0 output=0 thoughts=0 cached=true")
            return .resolved(hit.value, source: .cache)
        }

        let clean = VocabEntry.stripEnglishMarker(englishText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            return .requiresOfflineBridge(reason: "Không có nội dung gốc.")
        }

        let online = await reachability.currentIsConnected()
        guard online else {
            return .requiresOfflineBridge(reason: "Đang ngoại tuyến.")
        }

        if gemini.isConfigured {
            do {
                let vi = try await gemini.translateEnglishGloss(clean, headword: headword, modelID: GeminiConfigStore.defaultModel)
                await cache.set(vi, source: .geminiFlashLite, for: key)
                return .resolved(vi, source: .geminiFlashLite)
            } catch {
                Self.logger.notice("Gemini vocab gloss fallback -> Google: \(error.localizedDescription, privacy: .public)")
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

        switch preference {
        case .auto:
            let online = await reachability.currentIsConnected()
            if online && gemini.isConfigured {
                do {
                    let vi = try await gemini.translateExampleSentence(
                        jpText: normalizedJP,
                        englishText: cleanEN,
                        modelID: GeminiConfigStore.defaultModel
                    )
                    await cache.set(vi, source: .geminiFlashLite, for: key)
                    return .resolved(vi, source: .geminiFlashLite)
                } catch {
                    Self.logger.notice("Auto Gemini example fallback: \(error.localizedDescription, privacy: .public)")
                }
            }
            if appleFoundation.isAvailable {
                do {
                    let vi = try await appleFoundation.translateExampleSentence(jpText: normalizedJP, englishText: cleanEN)
                    await cache.set(vi, source: .appleIntelligence, for: key)
                    return .resolved(vi, source: .appleIntelligence)
                } catch {
                    Self.logger.notice("Auto Apple Intelligence example fallback: \(error.localizedDescription, privacy: .public)")
                }
            }
            guard online else {
                return .requiresOfflineBridge(reason: "Đang ngoại tuyến.")
            }
            do {
                let vi = try await google.translate(text: cleanEN, source: "en", target: "vi")
                await cache.set(vi, source: .googleOnline, for: key)
                return .resolved(vi, source: .googleOnline)
            } catch {
                return .requiresOfflineBridge(reason: error.localizedDescription)
            }

        case .appleIntelligence:
            guard appleFoundation.isAvailable else {
                return .failed(
                    reason: appleFoundation.unavailabilityReason ?? "Apple Intelligence chưa sẵn sàng.",
                    canFallbackToFree: true
                )
            }
            do {
                let vi = try await appleFoundation.translateExampleSentence(jpText: normalizedJP, englishText: cleanEN)
                await cache.set(vi, source: .appleIntelligence, for: key)
                return .resolved(vi, source: .appleIntelligence)
            } catch {
                return .failed(reason: error.localizedDescription, canFallbackToFree: true)
            }

        case .googleOnline:
            guard await reachability.currentIsConnected() else {
                return .failed(reason: "Không có kết nối mạng để dùng Google Translate.", canFallbackToFree: true)
            }
            do {
                let vi = try await google.translate(text: cleanEN, source: "en", target: "vi")
                await cache.set(vi, source: .googleOnline, for: key)
                return .resolved(vi, source: .googleOnline)
            } catch {
                return .failed(reason: error.localizedDescription, canFallbackToFree: true)
            }

        case .appleOffline:
            return .requiresOfflineBridge(reason: "Đang sử dụng Apple Offline.")

        case .geminiFlashLite, .geminiFlash, .gemma4:
            guard gemini.isConfigured else {
                return .failed(
                    reason: "Chưa nhập khoá API Google AI Studio trong Cài đặt để dùng \(preference.title).",
                    canFallbackToFree: true
                )
            }
            guard await reachability.currentIsConnected() else {
                return .failed(reason: "Không có kết nối mạng để gọi \(preference.title).", canFallbackToFree: true)
            }
            let modelID = configStore.resolvedModelID(for: preference)
            do {
                let vi = try await gemini.translateExampleSentence(jpText: normalizedJP, englishText: cleanEN, modelID: modelID)
                let src = TranslationEngineSource.from(modelID: modelID)
                await cache.set(vi, source: src, for: key)
                return .resolved(vi, source: src)
            } catch {
                return .failed(reason: "\(preference.title): \(error.localizedDescription)", canFallbackToFree: true)
            }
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
        if !forceRefresh, let hit = await cache.get([GeneratedVocabExample].self, for: key) {
            Self.usageLogger.info("[examples] model=\(GeminiConfigStore.defaultModel, privacy: .public) status=200 prompt=0 output=0 thoughts=0 cached=true")
            return (hit.value, .cache)
        }
        let online = await reachability.currentIsConnected()
        guard online else {
            throw GeminiClientError.httpError(0)
        }
        let modelID = configStore.resolvedModelID(for: configStore.defaultEnginePreference)
        let generated = try await gemini.generateVocabExamples(entry: entry, count: count, modelID: modelID)
        let src = TranslationEngineSource.from(modelID: modelID)
        await cache.set(generated, source: src, for: key)
        return (generated, src)
    }
}
