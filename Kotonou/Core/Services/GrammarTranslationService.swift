import Foundation
import Observation

public struct GrammarNuanceAnalysis: Codable, Sendable, Equatable {
    public let nuanceVi: String
    public let comparisonVi: String
    public let source: TranslationEngineSource
    public let modelID: String?
    public let updatedAt: Date

    public init(
        nuanceVi: String,
        comparisonVi: String = "",
        source: TranslationEngineSource,
        modelID: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.nuanceVi = nuanceVi
        self.comparisonVi = comparisonVi
        self.source = source
        self.modelID = modelID
        self.updatedAt = updatedAt
    }
}

public struct CachedGrammarTranslation: Codable, Sendable, Equatable {
    public let shortMeaningVi: String
    public let explanationVi: String
    public let notesVi: String
    public let exampleViByID: [Int64: String]
    public let formationVi: String
    public let engineSource: TranslationEngineSource?
    public let modelID: String?
    public let updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case shortMeaningVi
        case explanationVi
        case notesVi
        case exampleViByID
        case formationVi
        case engineSource
        case modelID
        case updatedAt
    }

    public init(
        shortMeaningVi: String,
        explanationVi: String,
        notesVi: String,
        exampleViByID: [Int64: String],
        formationVi: String = "",
        engineSource: TranslationEngineSource? = nil,
        modelID: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.shortMeaningVi = shortMeaningVi
        self.explanationVi = explanationVi
        self.notesVi = notesVi
        self.exampleViByID = exampleViByID
        self.formationVi = formationVi
        self.engineSource = engineSource
        self.modelID = modelID
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.shortMeaningVi = try c.decode(String.self, forKey: .shortMeaningVi)
        self.explanationVi = try c.decode(String.self, forKey: .explanationVi)
        self.notesVi = try c.decode(String.self, forKey: .notesVi)
        self.exampleViByID = try c.decode([Int64: String].self, forKey: .exampleViByID)
        self.formationVi = try c.decodeIfPresent(String.self, forKey: .formationVi) ?? ""
        self.engineSource = try c.decodeIfPresent(TranslationEngineSource.self, forKey: .engineSource)
        self.modelID = try c.decodeIfPresent(String.self, forKey: .modelID)
        self.updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }
}

/// Detects predominantly English JLPT grammar text and maintains observable Vietnamese grammar
/// translation summaries with debounced persistence so `JLPTExplorerView` / rows load at `0ms` offline.
@MainActor
@Observable
public final class GrammarTranslationService {
    public static let shared = GrammarTranslationService()

    public private(set) var cacheRevision: Int = 0
    private var cache: [Int64: CachedGrammarTranslation]
    private let cacheFileURL: URL?
    private var pendingPersistTask: Task<Void, Never>?

    private nonisolated static let vietnameseDiacriticChars = CharacterSet(
        charactersIn: "ăâđêôơưàáảãạằắẳẵặầấẩẫậèéẻẽẹềếểễệìíỉĩịòóỏõọồốổỗộờớởỡợùúủũụừứửữựỳýỷỹỵ"
            + "ĂÂĐÊÔƠƯÀÁẢÃẠẰẮẲẴẶẦẤẨẪẬÈÉẺẼẸỀẾỂỄỆÌÍỈĨỊÒÓỎÕỌỒỐỔỖỘỜỚỞỠỢÙÚỦŨỤỪỨỬỮỰỲÝỶỸỴ"
    )

    private nonisolated static let formationEnglishTokens: [String] = [
        "verb", "noun", "adj", "adjective", "adverb", "plain", "stem", "dict",
        "form", "casual", "polite", "phrase", "clause", "sentence", "volitional",
        "potential", "passive", "causative", "conditional"
    ]

    public init(cacheFileURL: URL? = GrammarTranslationService.defaultCacheFileURL()) {
        self.cacheFileURL = cacheFileURL
        if let cacheFileURL,
           let data = try? Data(contentsOf: cacheFileURL),
           let decoded = try? JSONDecoder().decode([Int64: CachedGrammarTranslation].self, from: data) {
            self.cache = decoded
        } else {
            self.cache = [:]
        }
    }

    public nonisolated static func defaultCacheFileURL() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Kotonou_GrammarVI", isDirectory: true)
            .appendingPathComponent("translations_v1.json")
    }

    /// Returns `true` when the text is prefixed with `[EN]` or contains `>= 3` ASCII Latin letters
    /// without any Vietnamese diacritic characters.
    public nonisolated static func isPredominantlyEnglish(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasPrefix("[EN]") {
            return true
        }
        if trimmed.rangeOfCharacter(from: vietnameseDiacriticChars) != nil {
            return false
        }
        var asciiLatinCount = 0
        for scalar in trimmed.unicodeScalars {
            if (65...90).contains(scalar.value) || (97...122).contains(scalar.value) {
                asciiLatinCount += 1
                if asciiLatinCount >= 3 {
                    return true
                }
            }
        }
        return false
    }

    public nonisolated static func formationHasEnglishTokens(_ formation: String) -> Bool {
        let lower = formation.lowercased()
        guard !lower.isEmpty else { return false }
        return formationEnglishTokens.contains { lower.contains($0) }
    }

    public nonisolated static func entryHasEnglishContent(_ entry: GrammarEntry, examples: [ExampleSentence] = []) -> Bool {
        if isPredominantlyEnglish(entry.shortMeaningVi)
            || formationHasEnglishTokens(entry.formation)
            || isPredominantlyEnglish(entry.explanationVi)
            || isPredominantlyEnglish(entry.notesVi) {
            return true
        }
        return examples.contains { isPredominantlyEnglish($0.viText) }
    }

    public func cachedTranslation(for grammarID: Int64) -> CachedGrammarTranslation? {
        cache[grammarID]
    }

    public func storeTranslation(
        _ translation: CachedGrammarTranslation,
        for grammarID: Int64,
        debounced: Bool = false
    ) {
        cache[grammarID] = translation
        cacheRevision &+= 1
        if debounced {
            schedulePersistDebounced()
        } else {
            persistNowSync()
        }
    }

    public func preferredShortMeaning(for entry: GrammarEntry) -> String {
        _ = cacheRevision
        if let cached = cache[entry.id], !cached.shortMeaningVi.isEmpty {
            return cached.shortMeaningVi
        }
        return VocabEntry.stripEnglishMarker(entry.shortMeaningVi)
    }

    public func hasCachedTranslation(for grammarID: Int64) -> Bool {
        _ = cacheRevision
        return cache[grammarID] != nil
    }

    /// Pure opt-in auto-localization gate:
    /// - Always returns `cachedLocal` immediately with 0 router calls.
    /// - Returns `nil` with 0 network calls when `autoTranslateEnabled == false`, `!isOnline`, or no English content exists.
    /// - When opted in and online, strictly uses free engines (`allowGemini: false`).
    public static func autoLocalizeIfOptedIn(
        entry: GrammarEntry,
        examples: [ExampleSentence],
        autoTranslateEnabled: Bool,
        isOnline: Bool,
        router: TranslationRouter,
        cachedLocal: CachedGrammarTranslation?
    ) async -> CachedGrammarTranslation? {
        if let cachedLocal {
            return cachedLocal
        }
        guard autoTranslateEnabled,
              isOnline,
              entryHasEnglishContent(entry, examples: examples) else {
            return nil
        }
        let outcome = await router.translateGrammarFull(
            entry: entry,
            examples: examples,
            preference: .auto,
            forceRefresh: false,
            allowGemini: false
        )
        if case .resolved(let translated, _) = outcome {
            return translated
        }
        return nil
    }

    public func cacheByteSize() -> Int64 {
        guard let url = cacheFileURL,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64 else {
            return 0
        }
        return size
    }

    public func clearCache() {
        pendingPersistTask?.cancel()
        cache.removeAll()
        cacheRevision &+= 1
        if let url = cacheFileURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Delegates EN -> VI batch translation to the unified `GoogleTranslateClient`.
    public func translateBatchEnglishToVietnameseHTTP(_ texts: [String]) async throws -> [String] {
        try await GoogleTranslateClient.shared.translateBatch(texts: texts, source: "en", target: "vi")
    }

    /// Delegates single-string EN -> VI HTTP translation to `GoogleTranslateClient`.
    public func translateEnglishToVietnameseHTTP(_ text: String) async throws -> String {
        try await GoogleTranslateClient.shared.translate(text: text, source: "en", target: "vi")
    }

    private func schedulePersistDebounced() {
        guard let cacheFileURL else { return }
        pendingPersistTask?.cancel()
        let snapshot = cache
        pendingPersistTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            Self.writeCacheSnapshot(snapshot, to: cacheFileURL)
        }
    }

    private func persistNowSync() {
        guard let cacheFileURL else { return }
        pendingPersistTask?.cancel()
        Self.writeCacheSnapshot(cache, to: cacheFileURL)
    }

    private nonisolated static func writeCacheSnapshot(_ snapshot: [Int64: CachedGrammarTranslation], to url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let encoded = try? JSONEncoder().encode(snapshot) {
            try? encoded.write(to: url, options: .atomic)
        }
    }
}
