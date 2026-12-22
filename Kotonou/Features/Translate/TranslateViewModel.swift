import Foundation
import Observation
import SwiftData
#if canImport(Translation)
import Translation
#endif

/// Explicit-trigger sentence translation coordinator for `TranslateView`.
/// Immediately emits `< 15ms` `SentenceTokenizerService` furigana & word glosses while routing
/// translation through `TranslationRouter` across Apple Intelligence, Google, Apple Offline, Gemini, and Gemma.
@MainActor
@Observable
public final class TranslateViewModel {
    public var direction: TranslateDirection = .jaToVi
    public var selectedEngine: TranslationEnginePreference
    public var inputText: String = ""
    public var translatedText: String = ""
    public var translationNote: String?
    public var translationRegister: String?
    public var isTranslating = false
    public var errorMessage: String?
    public var canOfferFreeFallback = false
    public var activeEngineBadge: String?
    public var engineSource: TranslationEngineSource?
    public var resolvedModelID: String?
    public var discoveredModels: [DiscoveredGeminiModel] = []
    public var canRefreshModelsFromError = false
    public var isRefreshingModels = false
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
    private var inFlightTranslationKey: String?
    public private(set) var translationGeneration: UInt64 = 0

    public init(initialText: String = "", defaultEngine: TranslationEnginePreference? = nil) {
        self.inputText = initialText
        self.selectedEngine = defaultEngine ?? GeminiConfigStore().defaultEnginePreference
    }

    public func clearAllInputAndOutput() {
        cancelInFlightTranslation()
        analysisTask?.cancel()
        inputText = ""
        translatedText = ""
        translationNote = nil
        translationRegister = nil
        analyzedTokens = []
        errorMessage = nil
        canOfferFreeFallback = false
        canRefreshModelsFromError = false
        activeEngineBadge = nil
        engineSource = nil
        resolvedModelID = nil
    }

    public func cancelInFlightTranslation() {
        translationTask?.cancel()
        translationTask = nil
        inFlightTranslationKey = nil
        translationGeneration &+= 1
        isTranslating = false
    }

    public func selectEngine(
        _ newEngine: TranslationEnginePreference,
        dependencies: AppDependencies,
        historyItems: [TranslationHistoryItem],
        modelContext: ModelContext
    ) {
        guard newEngine != selectedEngine else { return }
        selectedEngine = newEngine
        canOfferFreeFallback = false
        canRefreshModelsFromError = false
        errorMessage = nil
        let hasInput = !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hadResult = !translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasInput && hadResult {
            performExplicitTranslate(
                dependencies: dependencies,
                historyItems: historyItems,
                modelContext: modelContext
            )
        }
    }

    public func selectDiscoveredModel(
        _ modelID: String,
        dependencies: AppDependencies,
        historyItems: [TranslationHistoryItem],
        modelContext: ModelContext
    ) {
        dependencies.geminiConfigStore.customModelID = modelID
        selectedEngine = .customModel
        canOfferFreeFallback = false
        canRefreshModelsFromError = false
        errorMessage = nil
        let hasInput = !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hadResult = !translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasInput && hadResult {
            performExplicitTranslate(
                dependencies: dependencies,
                historyItems: historyItems,
                modelContext: modelContext
            )
        }
    }

    public func loadCachedModels(from catalogService: GeminiModelCatalogService) async {
        if let snapshot = await catalogService.cachedSnapshot() {
            discoveredModels = snapshot.models
        }
    }

    public func refreshModelsCatalog(dependencies: AppDependencies) async {
        guard !isRefreshingModels else { return }
        isRefreshingModels = true
        defer { isRefreshingModels = false }
        do {
            let snapshot = try await dependencies.geminiCatalogService.refreshCatalog(force: true)
            discoveredModels = snapshot.models
            canRefreshModelsFromError = false
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
    public func fallbackToFreeEngine(
        dependencies: AppDependencies,
        historyItems: [TranslationHistoryItem],
        modelContext: ModelContext
    ) {
        let freeEngine: TranslationEnginePreference = dependencies.appleFoundationClient.isAvailable
            ? .appleIntelligence
            : .googleOnline
        selectedEngine = freeEngine
        canOfferFreeFallback = false
        errorMessage = nil
        performExplicitTranslate(
            dependencies: dependencies,
            historyItems: historyItems,
            modelContext: modelContext
        )
    }

    public func performExplicitTranslate(
        sourceOverride: String? = nil,
        forceRefresh: Bool = false,
        dependencies: AppDependencies,
        historyItems: [TranslationHistoryItem],
        modelContext: ModelContext
    ) {
        if let sourceOverride {
            inputText = sourceOverride
        }
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if direction == .jaToVi {
            scheduleSentenceAnalysis(trimmed, tokenizer: dependencies.sentenceTokenizerService)
        } else {
            analyzedTokens = []
        }

        triggerTranslation(
            forceRefresh: forceRefresh,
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
        translationNote = nil
        translationRegister = nil
        canOfferFreeFallback = false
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
        translationNote = nil
        translationRegister = nil
        activeEngineBadge = "Lịch sử"
        engineSource = .cache
        errorMessage = nil
        canOfferFreeFallback = false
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
        analysisTask = Task { [weak self] in
            let tokens = await tokenizer.tokenize(trimmed)
            guard let self, !Task.isCancelled else { return }
            self.analyzedTokens = tokens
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
            let activeDirection = direction
            let activeEngine = selectedEngine
            let activeGen = translationGeneration
            Task { @MainActor [weak self] in
                let saved = await dependencies.translationRouter.recordOfflineSentence(
                    text: completedSource,
                    direction: activeDirection,
                    translatedText: text,
                    preference: activeEngine
                )
                guard let self, activeGen == self.translationGeneration else { return }
                self.finalizeTranslationSuccess(
                    saved,
                    source: completedSource,
                    engineLabel: TranslationEngineSource.appleOffline.badgeLabel,
                    resolvedSource: .appleOffline,
                    persistHistory: true,
                    dependencies: dependencies,
                    historyItems: historyItems,
                    modelContext: modelContext
                )
            }
        case .failure:
            finishTranslationFailure()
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
                Task { [weak self] in
                    let availability = LanguageAvailability()
                    let status = await availability.status(
                        from: Locale.Language(identifier: src),
                        to: Locale.Language(identifier: dst)
                    )
                    guard let self else { return }
                    if self.direction.sourceCode == src && self.direction.targetCode == dst {
                        self.isNativePackInstalled = (status == .installed)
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
            Task { [weak self] in
                let found = try? await db.searchKanji(query: token.surface, limit: 1).first
                guard let self, self.selectedToken?.id == token.id else { return }
                self.fallbackKanjiForSelectedToken = found
            }
        }
    }

    private func triggerTranslation(
        forceRefresh: Bool,
        dependencies: AppDependencies,
        historyItems: [TranslationHistoryItem],
        modelContext: ModelContext
    ) {
        let trimmed = TranslationRouter.normalizeText(inputText)
        guard !trimmed.isEmpty else { return }

        let activeDirection = direction
        let activeEngine = selectedEngine
        let requestKey = "\(activeEngine.cacheTag)|\(activeDirection.rawValue)|\(trimmed)"
        if !forceRefresh, isTranslating, inFlightTranslationKey == requestKey {
            return
        }

        translationTask?.cancel()
        translationGeneration &+= 1
        let activeGen = translationGeneration
        inFlightTranslationKey = requestKey

        errorMessage = nil
        canOfferFreeFallback = false
        canRefreshModelsFromError = false
        isTranslating = true

        translationTask = Task { [weak self] in
            let outcome = await dependencies.translationRouter.translateSentence(
                text: trimmed,
                direction: activeDirection,
                preference: activeEngine,
                forceRefresh: forceRefresh
            )
            guard let self else { return }
            guard !Task.isCancelled, activeGen == self.translationGeneration else {
                if activeGen == self.translationGeneration {
                    self.inFlightTranslationKey = nil
                    self.isTranslating = false
                }
                return
            }

            switch outcome {
            case .resolved(let result, let routeSource):
                let displaySource = (routeSource == .cache && result.source != .cache) ? result.source : routeSource
                let baseLabel = displaySource.badgeLabel(modelID: result.modelID)
                let badge = routeSource == .cache && result.source != .cache
                    ? "\(baseLabel) • Cache"
                    : baseLabel
                self.finalizeTranslationSuccess(
                    result,
                    source: trimmed,
                    engineLabel: badge,
                    resolvedSource: displaySource,
                    persistHistory: true,
                    dependencies: dependencies,
                    historyItems: historyItems,
                    modelContext: modelContext
                )

            case .requiresOfflineBridge:
                #if canImport(Translation)
                if #available(iOS 18.0, macOS 15.0, *), self.isNativePackInstalled {
                    self.pendingNativeSource = trimmed
                    self.nativeConfigVersion &+= 1
                    return
                }
                #endif

                if !forceRefresh,
                   activeEngine == .auto,
                   let hist = historyItems.first(where: { $0.directionRaw == activeDirection.rawValue && $0.sourceText == trimmed }) {
                    let fallback = SentenceTranslationResult(
                        translatedText: hist.translatedText,
                        source: .cache
                    )
                    self.finalizeTranslationSuccess(
                        fallback,
                        source: trimmed,
                        engineLabel: "Lịch sử",
                        resolvedSource: .cache,
                        persistHistory: false,
                        dependencies: dependencies,
                        historyItems: historyItems,
                        modelContext: modelContext
                    )
                } else {
                    self.finishTranslationFailure()
                }

            case .failed(let reason, let canFallback):
                self.finishTranslationFailure(reason: reason, canFallbackToFree: canFallback)
            }
        }
    }

    private func finalizeTranslationSuccess(
        _ result: SentenceTranslationResult,
        source: String,
        engineLabel: String,
        resolvedSource: TranslationEngineSource,
        persistHistory: Bool,
        dependencies: AppDependencies,
        historyItems: [TranslationHistoryItem],
        modelContext: ModelContext
    ) {
        let clean = result.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        translatedText = clean
        translationNote = result.naturalnessNote
        translationRegister = result.register
        activeEngineBadge = engineLabel
        engineSource = resolvedSource
        resolvedModelID = result.modelID
        inFlightTranslationKey = nil
        isTranslating = false
        errorMessage = nil
        canOfferFreeFallback = false
        canRefreshModelsFromError = false

        guard !source.isEmpty, !clean.isEmpty else { return }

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

    private func finishTranslationFailure(
        reason: String = "Không thể dịch ngoại tuyến khi chưa tải gói ngôn ngữ Apple Translate hoặc chưa có kết nối mạng.",
        canFallbackToFree: Bool = false
    ) {
        inFlightTranslationKey = nil
        isTranslating = false
        activeEngineBadge = nil
        engineSource = nil
        resolvedModelID = nil
        errorMessage = reason
        canOfferFreeFallback = canFallbackToFree
        canRefreshModelsFromError = reason.contains("404") || reason.lowercased().contains("model")
    }
}
