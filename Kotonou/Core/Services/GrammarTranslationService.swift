import Foundation
import Observation

public struct CachedGrammarTranslation: Codable, Sendable, Equatable {
    public let shortMeaningVi: String
    public let explanationVi: String
    public let notesVi: String
    public let exampleViByID: [Int64: String]
    public let updatedAt: Date

    public init(
        shortMeaningVi: String,
        explanationVi: String,
        notesVi: String,
        exampleViByID: [Int64: String],
        updatedAt: Date = Date()
    ) {
        self.shortMeaningVi = shortMeaningVi
        self.explanationVi = explanationVi
        self.notesVi = notesVi
        self.exampleViByID = exampleViByID
        self.updatedAt = updatedAt
    }
}

/// Detects predominantly English JLPT grammar text and caches Vietnamese translations persistently on disk
/// with debounced background writes so translated grammar patterns load instantaneously (`0ms`) offline.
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

    private static let httpSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 1.8
        cfg.timeoutIntervalForResource = 3.0
        cfg.waitsForConnectivity = false
        cfg.httpMaximumConnectionsPerHost = 3
        return URLSession(configuration: cfg)
    }()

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

    public static func defaultCacheFileURL() -> URL? {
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

    public nonisolated static func entryHasEnglishContent(_ entry: GrammarEntry, examples: [ExampleSentence] = []) -> Bool {
        if isPredominantlyEnglish(entry.shortMeaningVi)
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

    /// Batched 1.8s HTTP EN -> VI translation across multiple strings using a clean separator.
    public func translateBatchEnglishToVietnameseHTTP(_ texts: [String]) async throws -> [String] {
        guard !texts.isEmpty else { return [] }
        if texts.count == 1 {
            return [try await translateEnglishToVietnameseHTTP(texts[0])]
        }

        let sentinel = " ⟦KVN_SEP⟧ "
        let joinedInput = texts
            .map { VocabEntry.stripEnglishMarker($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: sentinel)

        let translated = try await translateEnglishToVietnameseHTTP(joinedInput)
        let splitParts = translated
            .replacingOccurrences(of: "⟦ KVN_SEP ⟧", with: "⟦KVN_SEP⟧")
            .components(separatedBy: "⟦KVN_SEP⟧")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        if splitParts.count == texts.count {
            return splitParts
        }

        // Safe fallback if a delimiter mutated in transit
        var results: [String] = []
        results.reserveCapacity(texts.count)
        for text in texts {
            results.append(try await translateEnglishToVietnameseHTTP(text))
        }
        return results
    }

    /// Fast 1.8s HTTP EN -> VI translation fallback.
    public func translateEnglishToVietnameseHTTP(_ text: String) async throws -> String {
        let cleaned = VocabEntry.stripEnglishMarker(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "" }

        guard var components = URLComponents(string: "https://translate.googleapis.com/translate_a/single") else {
            throw URLError(.badURL)
        }
        components.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: "en"),
            URLQueryItem(name: "tl", value: "vi"),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: cleaned)
        ]
        guard let url = components.url else {
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 1.8

        let (data, response) = try await Self.httpSession.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [Any],
              let sentences = json.first as? [Any] else {
            throw URLError(.badServerResponse)
        }

        let joined = sentences.compactMap { seg -> String? in
            guard let pair = seg as? [Any] else { return nil }
            return pair.first as? String
        }.joined()

        return joined.trimmingCharacters(in: .whitespacesAndNewlines)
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
