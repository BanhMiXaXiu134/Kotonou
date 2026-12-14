import Foundation
import Observation
import SwiftData
#if canImport(Translation)
import Translation
#endif

public enum TranslateDirection: String, CaseIterable, Identifiable, Sendable {
    case jaToVi = "ja-vi"
    case viToJa = "vi-ja"

    public var id: String { rawValue }

    public var sourceCode: String {
        self == .jaToVi ? "ja" : "vi"
    }

    public var targetCode: String {
        self == .jaToVi ? "vi" : "ja"
    }

    public var sourceLabel: String {
        self == .jaToVi ? "Tiếng Nhật" : "Tiếng Việt"
    }

    public var targetLabel: String {
        self == .jaToVi ? "Tiếng Việt" : "Tiếng Nhật"
    }

    public var toggled: TranslateDirection {
        self == .jaToVi ? .viToJa : .jaToVi
    }
}

private final class TranslationCacheBox: NSObject {
    let translatedText: String
    init(_ translatedText: String) {
        self.translatedText = translatedText
    }
}

private final class TranslationResultCache: @unchecked Sendable {
    static let shared = TranslationResultCache()
    private let cache: NSCache<NSString, TranslationCacheBox> = {
        let c = NSCache<NSString, TranslationCacheBox>()
        c.countLimit = 256
        return c
    }()

    func get(direction: TranslateDirection, source: String) -> String? {
        cache.object(forKey: "\(direction.rawValue)|\(source)" as NSString)?.translatedText
    }

    func set(_ translated: String, direction: TranslateDirection, source: String) {
        cache.setObject(TranslationCacheBox(translated), forKey: "\(direction.rawValue)|\(source)" as NSString)
    }
}

/// Explicit-trigger sentence translation coordinator for `TranslateView`.
/// Immediately emits `< 15ms` `SentenceTokenizerService` furigana & word glosses while resolving translation.
@MainActor
@Observable
public final class TranslateViewModel {
    public var direction: TranslateDirection = .jaToVi
    public var inputText: String = ""
    public var translatedText: String = ""
    public var isTranslating = false
    public var errorMessage: String?
    public var activeEngineBadge: String?
    public var didCopy = false

    public var analyzedTokens: [AnalyzedSentenceToken] = []
    public var selectedToken: AnalyzedSentenceToken?
    public var fallbackKanjiForSelectedToken: KanjiEntry?

    public var isNativePackInstalled = false
    #if canImport(Translation)
    public var nativeConfigVersion = 0
    public var pendingNativeSource: String = ""
    #endif

    private var translationTask: Task<Void, Never>?
    private var analysisTask: Task<Void, Never>?
    public private(set) var translationGeneration: UInt64 = 0

    private static let httpTranslateSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 1.8
        cfg.timeoutIntervalForResource = 3.0
        cfg.waitsForConnectivity = false
        cfg.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: cfg)
    }()

    public init(initialText: String = "") {
        self.inputText = initialText
    }

    public func clearAllInputAndOutput() {
        cancelInFlightTranslation()
        analysisTask?.cancel()
        inputText = ""
        translatedText = ""
        analyzedTokens = []
        errorMessage = nil
        activeEngineBadge = nil
    }

    public func cancelInFlightTranslation() {
        translationTask?.cancel()
        translationTask = nil
        translationGeneration &+= 1
        isTranslating = false
    }

    public func performExplicitTranslate(
        sourceOverride: String? = nil,
        dependencies: AppDependencies,
        historyItems: [TranslationHistoryItem],
        modelContext: ModelContext
    ) {
        if let sourceOverride {
            inputText = sourceOverride
        }
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Render local tokenization & glosses immediately (< 15ms) while translation runs concurrently
        if direction == .jaToVi {
            scheduleSentenceAnalysis(trimmed, tokenizer: dependencies.sentenceTokenizerService)
        } else {
            analyzedTokens = []
        }

        triggerTranslation(
            dependencies: dependencies,
            historyItems: historyItems,
            modelContext: modelContext
        )
    }

    public func swapLanguages(
        dependencies: AppDependencies,
        historyItems: [TranslationHistoryItem],
        modelContext: ModelContext
    ) {
        cancelInFlightTranslation()
        let hadOutput = !translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        direction = direction.toggled
        if hadOutput {
            let prev = inputText
            inputText = translatedText
            translatedText = prev
            let jaText = direction == .jaToVi ? inputText : translatedText
            scheduleSentenceAnalysis(jaText, tokenizer: dependencies.sentenceTokenizerService)
        } else if !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            performExplicitTranslate(
                dependencies: dependencies,
                historyItems: historyItems,
                modelContext: modelContext
            )
        }
    }

    public func loadHistoryItem(_ item: TranslationHistoryItem, tokenizer: SentenceTokenizerService) {
        cancelInFlightTranslation()
        direction = TranslateDirection(rawValue: item.directionRaw) ?? .jaToVi
        inputText = item.sourceText
        translatedText = item.translatedText
        activeEngineBadge = "Lịch sử"
        errorMessage = nil
        let jaText = direction == .jaToVi ? item.sourceText : item.translatedText
        scheduleSentenceAnalysis(jaText, tokenizer: tokenizer)
    }

    public func scheduleSentenceAnalysis(_ text: String, tokenizer: SentenceTokenizerService) {
        analysisTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            analyzedTokens = []
            return
        }
        analysisTask = Task {
            let tokens = await tokenizer.tokenize(trimmed)
            guard !Task.isCancelled else { return }
            analyzedTokens = tokens
        }
    }

    public func handleNativeTranslationCompletion(
        completedSource: String,
        result: Result<String, Error>,
        dependencies: AppDependencies,
        historyItems: [TranslationHistoryItem],
        modelContext: ModelContext
    ) {
        #if canImport(Translation)
        guard completedSource == pendingNativeSource else { return }
        switch result {
        case .success(let text):
            finalizeTranslationSuccess(
                text,
                source: completedSource,
                engineLabel: "Apple ngoại tuyến",
                persistHistory: true,
                dependencies: dependencies,
                historyItems: historyItems,
                modelContext: modelContext
            )
        case .failure:
            let gen = translationGeneration
            translationTask?.cancel()
            translationTask = Task {
                await runHTTPFallbackTranslation(
                    source: completedSource,
                    generation: gen,
                    dependencies: dependencies,
                    historyItems: historyItems,
                    modelContext: modelContext
                )
            }
        }
        #endif
    }

    public func refreshNativeAvailability() {
        TranslationCoordinator.shared.warmUpAvailability()
        isNativePackInstalled = TranslationCoordinator.shared.isDirectionPackInstalled(
            source: direction.sourceCode,
            target: direction.targetCode
        )
        #if canImport(Translation)
        if !isNativePackInstalled {
            if #available(iOS 18.0, macOS 15.0, *) {
                let src = direction.sourceCode
                let dst = direction.targetCode
                Task {
                    let availability = LanguageAvailability()
                    let status = await availability.status(
                        from: Locale.Language(identifier: src),
                        to: Locale.Language(identifier: dst)
                    )
                    if direction.sourceCode == src && direction.targetCode == dst {
                        isNativePackInstalled = (status == .installed)
                    }
                }
            }
        }
        #endif
    }

    public func openTokenInspector(_ token: AnalyzedSentenceToken, database: DictionaryDatabase?) {
        HapticService.selection()
        fallbackKanjiForSelectedToken = nil
        selectedToken = token
        if token.vocabEntry == nil, token.surface.count == 1, let db = database {
            Task {
                fallbackKanjiForSelectedToken = try? await db.searchKanji(query: token.surface, limit: 1).first
            }
        }
    }

    private func cachedTranslation(for source: String, dir: TranslateDirection, historyItems: [TranslationHistoryItem]) -> String? {
        if let mem = TranslationResultCache.shared.get(direction: dir, source: source) {
            return mem
        }
        if let hist = historyItems.first(where: { $0.directionRaw == dir.rawValue && $0.sourceText == source }) {
            TranslationResultCache.shared.set(hist.translatedText, direction: dir, source: source)
            return hist.translatedText
        }
        return nil
    }

    private func triggerTranslation(
        dependencies: AppDependencies,
        historyItems: [TranslationHistoryItem],
        modelContext: ModelContext
    ) {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        translationTask?.cancel()
        translationGeneration &+= 1
        let activeGen = translationGeneration

        if let cached = cachedTranslation(for: trimmed, dir: direction, historyItems: historyItems) {
            finalizeTranslationSuccess(
                cached,
                source: trimmed,
                engineLabel: "Bộ nhớ đệm",
                persistHistory: true,
                dependencies: dependencies,
                historyItems: historyItems,
                modelContext: modelContext
            )
            return
        }

        errorMessage = nil
        isTranslating = true

        #if canImport(Translation)
        if #available(iOS 18.0, macOS 15.0, *), isNativePackInstalled {
            pendingNativeSource = trimmed
            nativeConfigVersion &+= 1
            return
        }
        #endif

        translationTask = Task {
            await runHTTPFallbackTranslation(
                source: trimmed,
                generation: activeGen,
                dependencies: dependencies,
                historyItems: historyItems,
                modelContext: modelContext
            )
        }
    }

    private func runHTTPFallbackTranslation(
        source: String,
        generation: UInt64,
        dependencies: AppDependencies,
        historyItems: [TranslationHistoryItem],
        modelContext: ModelContext
    ) async {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, generation == translationGeneration else {
            if generation == translationGeneration { isTranslating = false }
            return
        }
        guard var components = URLComponents(string: "https://translate.googleapis.com/translate_a/single") else {
            if generation == translationGeneration { finishTranslationFailure() }
            return
        }
        components.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: direction.sourceCode),
            URLQueryItem(name: "tl", value: direction.targetCode),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: trimmed)
        ]
        guard let url = components.url else {
            if generation == translationGeneration { finishTranslationFailure() }
            return
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 1.8

        do {
            let (data, response) = try await Self.httpTranslateSession.data(for: request)
            guard !Task.isCancelled, generation == translationGeneration else { return }
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [Any],
                  let sentences = json.first as? [Any] else {
                finishTranslationFailure()
                return
            }

            let joined = sentences.compactMap { seg -> String? in
                guard let pair = seg as? [Any] else { return nil }
                return pair.first as? String
            }.joined()

            let clean = joined.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty {
                finishTranslationFailure()
            } else {
                finalizeTranslationSuccess(
                    clean,
                    source: trimmed,
                    engineLabel: "Trực tuyến",
                    persistHistory: true,
                    dependencies: dependencies,
                    historyItems: historyItems,
                    modelContext: modelContext
                )
            }
        } catch is CancellationError {
            return
        } catch {
            if generation == translationGeneration {
                finishTranslationFailure()
            }
        }
    }

    private func finalizeTranslationSuccess(
        _ output: String,
        source: String,
        engineLabel: String,
        persistHistory: Bool,
        dependencies: AppDependencies,
        historyItems: [TranslationHistoryItem],
        modelContext: ModelContext
    ) {
        let clean = output.trimmingCharacters(in: .whitespacesAndNewlines)
        translatedText = clean
        activeEngineBadge = engineLabel
        isTranslating = false
        errorMessage = nil

        guard !source.isEmpty, !clean.isEmpty else { return }
        TranslationResultCache.shared.set(clean, direction: direction, source: source)

        if direction == .viToJa {
            scheduleSentenceAnalysis(clean, tokenizer: dependencies.sentenceTokenizerService)
        }

        if persistHistory {
            StudyStampStore.shared.recordStudyToday()
            if historyItems.first?.sourceText != source || historyItems.first?.translatedText != clean {
                modelContext.insert(
                    TranslationHistoryItem(
                        sourceText: source,
                        translatedText: clean,
                        directionRaw: direction.rawValue
                    )
                )
                try? modelContext.save()
            }
        }
    }

    private func finishTranslationFailure() {
        isTranslating = false
        activeEngineBadge = nil
        errorMessage = "Không thể dịch ngoại tuyến khi chưa tải gói ngôn ngữ Apple Translate hoặc chưa có kết nối mạng."
    }
}
