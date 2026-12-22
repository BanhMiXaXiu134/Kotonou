import Foundation
import Observation

@MainActor
@Observable
public final class VocabDetailViewModel {
    public let entry: VocabEntry

    public private(set) var examples: [ExampleSentence] = []
    public private(set) var aiExamples: [GeneratedVocabExample] = []
    public private(set) var aiExamplesSource: TranslationEngineSource?
    public private(set) var constituentKanji: [KanjiEntry] = []
    public private(set) var relatedWords: [VocabEntry] = []
    public private(set) var isLoading: Bool = false

    public private(set) var isGeneratingAIExamples: Bool = false
    public private(set) var aiExamplesError: String?

    public private(set) var translatedFallbackGloss: String?
    public private(set) var translatedFallbackSource: TranslationEngineSource?
    public private(set) var isTranslatingGloss: Bool = false
    public private(set) var glossTranslationError: String?

    public private(set) var translatedExamples: [Int64: (text: String, source: TranslationEngineSource)] = [:]
    public private(set) var translatingExampleIDs: Set<Int64> = []
    public private(set) var toggledOriginalExampleIDs: Set<Int64> = []
    public private(set) var isTranslatingAllExamples: Bool = false
    public private(set) var exampleTranslationError: String?

    public let conjugations: [ConjugationForm]

    public init(entry: VocabEntry) {
        self.entry = entry
        self.conjugations = ConjugationEngine.conjugate(entry: entry)
    }

    public var combinedHanViet: String {
        if !entry.hanViet.isEmpty {
            return entry.hanViet
        }
        return constituentKanji
            .map { $0.hanViet.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    public func load(dependencies: AppDependencies) async {
        dependencies.searchHistoryStore.recordSelection(.vocab(entry))
        isLoading = true
        defer { isLoading = false }

        if let db = dependencies.database {
            do {
                async let fetchedExamples = db.fetchExamples(forVocab: entry, limit: 8)
                async let fetchedKanji = db.fetchKanji(inWord: entry.headword)
                async let fetchedRelated = db.fetchRelatedVocab(for: entry, limit: 8)
                examples = try await fetchedExamples
                constituentKanji = try await fetchedKanji
                relatedWords = try await fetchedRelated
            } catch {
                examples = []
                constituentKanji = []
                relatedWords = []
            }
        }

        if entry.isEnglishFallback {
            if let cachedGloss = await dependencies.translationRouter.cachedVocabGloss(vocabID: entry.id) {
                translatedFallbackGloss = cachedGloss.text
                translatedFallbackSource = cachedGloss.source
            } else if KotoSettingsKeys.autoTranslateEnglishEntriesEnabled(),
                      dependencies.networkMonitor.isConnected {
                let outcome = await dependencies.translationRouter.translateVocabGloss(
                    vocabID: entry.id,
                    headword: entry.headword,
                    englishText: entry.cleanMeaningsVi,
                    allowGemini: false
                )
                if case .resolved(let text, let source) = outcome {
                    translatedFallbackGloss = text
                    translatedFallbackSource = source
                }
            }
        }

        if let cachedAI = await dependencies.translationRouter.cachedVocabExamples(vocabID: entry.id) {
            aiExamples = cachedAI.examples
            aiExamplesSource = cachedAI.source
        }

        let pref = dependencies.geminiConfigStore.defaultEnginePreference
        for ex in examples {
            if let hit = await dependencies.translationRouter.cachedExampleTranslation(jpText: ex.jpText, preference: pref) {
                translatedExamples[ex.id] = hit
            } else if pref != .auto,
                      let autoHit = await dependencies.translationRouter.cachedExampleTranslation(jpText: ex.jpText, preference: .auto) {
                translatedExamples[ex.id] = autoHit
            }
        }
    }

    public func toggleOriginalExample(id: Int64) {
        if toggledOriginalExampleIDs.contains(id) {
            toggledOriginalExampleIDs.remove(id)
        } else {
            toggledOriginalExampleIDs.insert(id)
        }
    }

    public var untranslatedEnglishExamples: [ExampleSentence] {
        examples.prefix(6).filter {
            ExampleLanguageDetector.needsVietnameseTranslation($0.viText) && translatedExamples[$0.id] == nil
        }
    }

    /// Translates an English example sentence into Vietnamese via `TranslationRouter`.
    /// Returns `true` if resolved or failed; returns `false` when the offline Apple `TranslationSession` bridge should run.
    public func translateExample(_ ex: ExampleSentence, dependencies: AppDependencies) async -> Bool {
        exampleTranslationError = nil
        translatingExampleIDs.insert(ex.id)
        let pref = dependencies.geminiConfigStore.defaultEnginePreference
        let outcome = await dependencies.translationRouter.translateExampleSentence(
            jpText: ex.jpText,
            englishText: ex.viText,
            preference: pref
        )
        switch outcome {
        case .resolved(let text, let source):
            translatedExamples[ex.id] = (text, source)
            toggledOriginalExampleIDs.remove(ex.id)
            translatingExampleIDs.remove(ex.id)
            return true
        case .requiresOfflineBridge:
            return false
        case .failed(let reason, _):
            translatingExampleIDs.remove(ex.id)
            exampleTranslationError = reason
            return true
        }
    }

    public func recordOfflineExampleTranslation(_ rawOutput: String, for ex: ExampleSentence, dependencies: AppDependencies) async {
        let output = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !output.isEmpty {
            let pref = dependencies.geminiConfigStore.defaultEnginePreference
            await dependencies.translationRouter.recordOfflineExampleTranslation(output, jpText: ex.jpText, preference: pref)
            translatedExamples[ex.id] = (output, .appleOffline)
            toggledOriginalExampleIDs.remove(ex.id)
        }
        translatingExampleIDs.remove(ex.id)
    }

    public func markOfflineExampleTranslationFailed(for ex: ExampleSentence, toastManager: KotoIslandToastManager? = nil) {
        translatingExampleIDs.remove(ex.id)
        if let toastManager {
            exampleTranslationError = nil
            toastManager.show("Cần kết nối mạng để dịch mục này", icon: "wifi.slash", accent: .warning)
        } else {
            exampleTranslationError = "Cần tải gói dịch Tiếng Anh – Tiếng Việt hoặc kết nối mạng."
        }
    }

    public func translateAllEnglishExamples(dependencies: AppDependencies) async {
        let targets = untranslatedEnglishExamples
        guard !targets.isEmpty else { return }
        isTranslatingAllExamples = true
        exampleTranslationError = nil
        defer { isTranslatingAllExamples = false }

        for ex in targets {
            _ = await translateExample(ex, dependencies: dependencies)
        }
    }

    /// Attempts online routed EN -> VI gloss translation; returns `true` if resolved immediately,
    /// or `false` if offline Apple `TranslationSession` bridge should be triggered.
    public func translateEnglishFallbackGloss(dependencies: AppDependencies) async -> Bool {
        glossTranslationError = nil
        isTranslatingGloss = true

        let outcome = await dependencies.translationRouter.translateVocabGloss(
            vocabID: entry.id,
            headword: entry.headword,
            englishText: entry.cleanMeaningsVi
        )
        switch outcome {
        case .resolved(let text, let source):
            translatedFallbackGloss = text
            translatedFallbackSource = source
            isTranslatingGloss = false
            return true
        case .requiresOfflineBridge:
            return false
        case .failed(let reason, _):
            isTranslatingGloss = false
            glossTranslationError = reason
            return true
        }
    }

    public func recordOfflineFallbackGloss(_ rawOutput: String, dependencies: AppDependencies) async {
        let output = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !output.isEmpty {
            await dependencies.translationRouter.recordOfflineVocabGloss(output, vocabID: entry.id)
            translatedFallbackGloss = output
            translatedFallbackSource = .appleOffline
        }
        isTranslatingGloss = false
    }

    public func markOfflineFallbackGlossFailed(toastManager: KotoIslandToastManager? = nil) {
        isTranslatingGloss = false
        if let toastManager {
            glossTranslationError = nil
            toastManager.show("Cần kết nối mạng để dịch mục này", icon: "wifi.slash", accent: .warning)
        } else {
            glossTranslationError = "Cần tải gói dịch Tiếng Anh – Tiếng Việt trong Cài đặt Apple Translate hoặc kết nối mạng."
        }
    }

    public func generateAIExamples(dependencies: AppDependencies, forceRefresh: Bool = false) async {
        aiExamplesError = nil
        isGeneratingAIExamples = true
        defer { isGeneratingAIExamples = false }

        do {
            let result = try await dependencies.translationRouter.generateVocabExamples(
                entry: entry,
                count: 3,
                forceRefresh: forceRefresh
            )
            aiExamples = result.examples
            aiExamplesSource = result.source
        } catch {
            aiExamplesError = error.localizedDescription
        }
    }
}
