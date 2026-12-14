import Foundation
import Observation
#if canImport(Translation)
import Translation
#endif

/// Shared translation coordinator that pre-warms `LanguageAvailability`, runs single-batch EN->VI grammar translations,
/// and proactively prefetches JLPT grammar levels at `.utility` priority (`maxConcurrent = 3`).
@MainActor
@Observable
public final class TranslationCoordinator {
    public static let shared = TranslationCoordinator()

    public private(set) var isJaViAvailable: Bool = false
    public private(set) var isViJaAvailable: Bool = false
    public private(set) var isEnViAvailable: Bool = false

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

    /// Translates all English fields of a grammar entry + its examples via a single batched HTTP call
    /// and saves into `GrammarTranslationService.shared`.
    public func translateGrammarBatchedHTTP(entry: GrammarEntry, examples: [ExampleSentence]) async throws -> CachedGrammarTranslation {
        let store = GrammarTranslationService.shared

        var fieldKeys: [String] = []
        var textsToTranslate: [String] = []
        var exampleIDsInBatch: [Int64] = []

        func enqueueIfEnglish(_ key: String, _ raw: String) {
            let clean = VocabEntry.stripEnglishMarker(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, GrammarTranslationService.isPredominantlyEnglish(raw) else { return }
            fieldKeys.append(key)
            textsToTranslate.append(clean)
        }

        enqueueIfEnglish("short", entry.shortMeaningVi)
        enqueueIfEnglish("exp", entry.explanationVi)
        enqueueIfEnglish("notes", entry.notesVi)

        for ex in examples {
            let clean = VocabEntry.stripEnglishMarker(ex.viText).trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty && GrammarTranslationService.isPredominantlyEnglish(ex.viText) {
                fieldKeys.append("ex:\(ex.id)")
                exampleIDsInBatch.append(ex.id)
                textsToTranslate.append(clean)
            }
        }

        var shortVi = VocabEntry.stripEnglishMarker(entry.shortMeaningVi).trimmingCharacters(in: .whitespacesAndNewlines)
        var expVi = VocabEntry.stripEnglishMarker(entry.explanationVi).trimmingCharacters(in: .whitespacesAndNewlines)
        var notesVi = VocabEntry.stripEnglishMarker(entry.notesVi).trimmingCharacters(in: .whitespacesAndNewlines)
        var exMap: [Int64: String] = [:]

        if !textsToTranslate.isEmpty {
            let translated = try await store.translateBatchEnglishToVietnameseHTTP(textsToTranslate)
            for (idx, key) in fieldKeys.enumerated() where idx < translated.count {
                let value = translated[idx]
                if key == "short" {
                    shortVi = value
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
            exampleViByID: exMap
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
        var mapping: [String: String] = [:] // clientIdentifier -> key

        func enqueueIfEnglish(_ key: String, _ raw: String) {
            let clean = VocabEntry.stripEnglishMarker(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, GrammarTranslationService.isPredominantlyEnglish(raw) else { return }
            requestItems.append(TranslationSession.Request(sourceText: clean, clientIdentifier: key))
            mapping[key] = clean
        }

        enqueueIfEnglish("short", entry.shortMeaningVi)
        enqueueIfEnglish("exp", entry.explanationVi)
        enqueueIfEnglish("notes", entry.notesVi)
        for ex in examples {
            enqueueIfEnglish("ex:\(ex.id)", ex.viText)
        }

        var shortVi = VocabEntry.stripEnglishMarker(entry.shortMeaningVi).trimmingCharacters(in: .whitespacesAndNewlines)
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
            exampleViByID: exMap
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
                            _ = try? await self.translateGrammarBatchedHTTP(entry: item, examples: examples)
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
