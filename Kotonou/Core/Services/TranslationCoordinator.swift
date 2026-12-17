import Foundation
import Observation
#if canImport(Translation)
import Translation
#endif

/// Shared translation coordinator that pre-warms `LanguageAvailability`, routes background
/// grammar translations through `TranslationRouter`, and prefetches JLPT grammar levels (`maxConcurrent = 3`).
@MainActor
@Observable
public final class TranslationCoordinator {
    public static let shared = TranslationCoordinator()

    public private(set) var isJaViAvailable: Bool = false
    public private(set) var isViJaAvailable: Bool = false
    public private(set) var isEnViAvailable: Bool = false

    public var translationRouter: TranslationRouter?

    private var didWarmAvailability = false
    private var prefetchTask: Task<Void, Never>?

    private init() {}

    /// Warms `LanguageAvailability` once in the background at `.utility` priority.
    public func warmUpAvailability() {
        guard !didWarmAvailability else { return }
        didWarmAvailability = true
        #if canImport(Translation)
        if #available(iOS 18.0, macOS 15.0, *) {
            Task.detached(priority: .utility) {
                let availability = LanguageAvailability()
                let rJaVi = await availability.status(
                    from: Locale.Language(identifier: "ja"),
                    to: Locale.Language(identifier: "vi")
                )
                let rViJa = await availability.status(
                    from: Locale.Language(identifier: "vi"),
                    to: Locale.Language(identifier: "ja")
                )
                let rEnVi = await availability.status(
                    from: Locale.Language(identifier: "en"),
                    to: Locale.Language(identifier: "vi")
                )
                await MainActor.run {
                    self.isJaViAvailable = (rJaVi == .installed)
                    self.isViJaAvailable = (rViJa == .installed)
                    self.isEnViAvailable = (rEnVi == .installed)
                }
            }
        }
        #endif
    }

    public func isDirectionPackInstalled(source: String, target: String) -> Bool {
        if source == "ja" && target == "vi" { return isJaViAvailable }
        if source == "vi" && target == "ja" { return isViJaAvailable }
        if source == "en" && target == "vi" { return isEnViAvailable }
        return false
    }

    /// Translates all English fields of a grammar entry + its examples via `TranslationRouter`
    /// or direct batched Google fallback, persisting into `GrammarTranslationService.shared`.
    /// Background prefetch passes `allowGemini: false` so Gemini tokens are strictly reserved for explicit user actions.
    public func translateGrammarBatchedHTTP(
        entry: GrammarEntry,
        examples: [ExampleSentence],
        allowGemini: Bool = false
    ) async throws -> CachedGrammarTranslation {
        let store = GrammarTranslationService.shared

        if let router = translationRouter {
            switch await router.translateGrammarFull(entry: entry, examples: examples, allowGemini: allowGemini) {
            case .resolved(let full, _):
                store.storeTranslation(full, for: entry.id, debounced: true)
                return full
            case .requiresOfflineBridge, .failed:
                throw URLError(.notConnectedToInternet)
            }
        }

        var fieldKeys: [String] = []
        var textsToTranslate: [String] = []

        func enqueueIfEnglish(_ key: String, _ raw: String, forceInclude: Bool = false) {
            let clean = VocabEntry.stripEnglishMarker(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            if forceInclude || GrammarTranslationService.isPredominantlyEnglish(raw) {
                fieldKeys.append(key)
                textsToTranslate.append(clean)
            }
        }

        enqueueIfEnglish("short", entry.shortMeaningVi)
        enqueueIfEnglish("formation", entry.formation, forceInclude: GrammarTranslationService.formationHasEnglishTokens(entry.formation))
        enqueueIfEnglish("exp", entry.explanationVi)
        enqueueIfEnglish("notes", entry.notesVi)

        for ex in examples {
            enqueueIfEnglish("ex:\(ex.id)", ex.viText)
        }

        var shortVi = VocabEntry.stripEnglishMarker(entry.shortMeaningVi).trimmingCharacters(in: .whitespacesAndNewlines)
        var formVi = entry.formation.trimmingCharacters(in: .whitespacesAndNewlines)
        var expVi = VocabEntry.stripEnglishMarker(entry.explanationVi).trimmingCharacters(in: .whitespacesAndNewlines)
        var notesVi = VocabEntry.stripEnglishMarker(entry.notesVi).trimmingCharacters(in: .whitespacesAndNewlines)
        var exMap: [Int64: String] = [:]

        if !textsToTranslate.isEmpty {
            let translated = try await GoogleTranslateClient.shared.translateBatch(texts: textsToTranslate, source: "en", target: "vi")
            for (idx, key) in fieldKeys.enumerated() where idx < translated.count {
                let value = translated[idx]
                if key == "short" {
                    shortVi = value
                } else if key == "formation" {
                    formVi = value
                } else if key == "exp" {
                    expVi = value
                } else if key == "notes" {
                    notesVi = value
                } else if key.hasPrefix("ex:"), let exID = Int64(key.dropFirst(3)) {
                    exMap[exID] = value
                }
            }
        }

        let result = CachedGrammarTranslation(
            shortMeaningVi: shortVi,
            explanationVi: expVi,
            notesVi: notesVi,
            exampleViByID: exMap,
            formationVi: formVi,
            engineSource: .googleOnline
        )
        store.storeTranslation(result, for: entry.id, debounced: true)
        return result
    }

    #if canImport(Translation)
    @available(iOS 18.0, macOS 15.0, *)
    public nonisolated static func translateGrammarBatchedOnDevice(
        entry: GrammarEntry,
        examples: [ExampleSentence],
        using session: TranslationSession
    ) async throws -> CachedGrammarTranslation {
        var requestItems: [TranslationSession.Request] = []

        func enqueueIfEnglish(_ key: String, _ raw: String, forceInclude: Bool = false) {
            let clean = VocabEntry.stripEnglishMarker(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            if forceInclude || GrammarTranslationService.isPredominantlyEnglish(raw) {
                requestItems.append(TranslationSession.Request(sourceText: clean, clientIdentifier: key))
            }
        }

        enqueueIfEnglish("short", entry.shortMeaningVi)
        enqueueIfEnglish("formation", entry.formation, forceInclude: GrammarTranslationService.formationHasEnglishTokens(entry.formation))
        enqueueIfEnglish("exp", entry.explanationVi)
        enqueueIfEnglish("notes", entry.notesVi)
        for ex in examples {
            enqueueIfEnglish("ex:\(ex.id)", ex.viText)
        }

        var shortVi = VocabEntry.stripEnglishMarker(entry.shortMeaningVi).trimmingCharacters(in: .whitespacesAndNewlines)
        var formVi = entry.formation.trimmingCharacters(in: .whitespacesAndNewlines)
        var expVi = VocabEntry.stripEnglishMarker(entry.explanationVi).trimmingCharacters(in: .whitespacesAndNewlines)
        var notesVi = VocabEntry.stripEnglishMarker(entry.notesVi).trimmingCharacters(in: .whitespacesAndNewlines)
        var exMap: [Int64: String] = [:]

        if !requestItems.isEmpty {
            let responses = try await session.translations(from: requestItems)
            for resp in responses {
                guard let key = resp.clientIdentifier else { continue }
                let text = resp.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
                if key == "short" {
                    shortVi = text
                } else if key == "formation" {
                    formVi = text
                } else if key == "exp" {
                    expVi = text
                } else if key == "notes" {
                    notesVi = text
                } else if key.hasPrefix("ex:"), let exID = Int64(key.dropFirst(3)) {
                    exMap[exID] = text
                }
            }
        }

        return CachedGrammarTranslation(
            shortMeaningVi: shortVi,
            explanationVi: expVi,
            notesVi: notesVi,
            exampleViByID: exMap,
            formationVi: formVi,
            engineSource: .appleOffline
        )
    }
    #endif

    /// Proactively translates visible English JLPT grammar entries in the background (`maxConcurrent = 3`)
    /// so tapping any entry in `JLPTExplorerView` shows Vietnamese at `0ms`.
    public func prefetchGrammarLevel(_ entries: [GrammarEntry], database: DictionaryDatabase?) {
        prefetchTask?.cancel()
        let store = GrammarTranslationService.shared
        let candidates = entries.filter { entry in
            !store.hasCachedTranslation(for: entry.id)
                && GrammarTranslationService.entryHasEnglishContent(entry)
        }.prefix(24)

        let targets = Array(candidates)
        guard !targets.isEmpty else { return }

        prefetchTask = Task(priority: .utility) {
            var idx = 0
            while idx < targets.count {
                guard !Task.isCancelled else { return }
                let chunkEnd = min(idx + 3, targets.count)
                let slice = Array(targets[idx..<chunkEnd])
                await withTaskGroup(of: Void.self) { group in
                    for item in slice {
                        group.addTask(priority: .utility) {
                            guard !Task.isCancelled else { return }
                            let examples = (try? await database?.fetchExamples(forGrammarID: item.id, limit: 8)) ?? []
                            guard !Task.isCancelled else { return }
                            _ = try? await self.translateGrammarBatchedHTTP(entry: item, examples: examples, allowGemini: false)
                        }
                    }
                }
                idx = chunkEnd
            }
        }
    }

    public func cancelPrefetch() {
        prefetchTask?.cancel()
        prefetchTask = nil
    }
}
