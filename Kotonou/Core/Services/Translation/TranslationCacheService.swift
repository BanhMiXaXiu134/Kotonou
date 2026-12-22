import Foundation
import OSLog

public enum TranslationCacheKey: Hashable, Sendable {
    case sentence(direction: String, text: String, engineTag: String = "auto")
    case exampleTranslation(jpText: String, engineTag: String = "auto")
    case grammarFull(grammarID: Int64, engineTag: String = "auto")
    case grammarNuance(grammarID: Int64)
    case vocabExamples(vocabID: Int64)
    case vocabFallback(vocabID: Int64)

    public var storageKey: String {
        switch self {
        case .sentence(let direction, let text, let engineTag):
            if engineTag == "auto" {
                return "sentence:\(direction):\(text)"
            }
            return "sentence:\(engineTag):\(direction):\(text)"
        case .exampleTranslation(let jpText, let engineTag):
            return "example:\(engineTag):\(jpText)"
        case .grammarFull(let grammarID, let engineTag):
            if engineTag == "auto" {
                return "grammarFull:\(grammarID)"
            }
            return "grammarFull:\(engineTag):\(grammarID)"
        case .grammarNuance(let grammarID):
            return "grammarNuance:\(grammarID)"
        case .vocabExamples(let vocabID):
            return "vocabExamples:\(vocabID)"
        case .vocabFallback(let vocabID):
            return "vocabFallback:\(vocabID)"
        }
    }
}

public actor TranslationCacheService {
    public static let maxEntries: Int = 1500
    public static let defaultMaxPayloadBytes: Int = 8 * 1024 * 1024
    private static let logger = Logger(subsystem: "com.kotonou.app", category: "Translation")
    private static let legacyVocabTranslationPrefix = "kotonou.vi_translation."
    private static let legacyMigrationDoneKey = "kotonou.translation_cache_v2_migrated"

    private struct CachedRecord: Codable, Sendable {
        let payload: Data
        let source: TranslationEngineSource
        var lastAccessed: Date
    }

    private struct DiskEnvelope: Codable, Sendable {
        var version: Int = 2
        var records: [String: CachedRecord]
    }

    private let cacheFileURL: URL?
    private let maxEntriesLimit: Int
    private let maxPayloadBytesLimit: Int
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var records: [String: CachedRecord] = [:]
    private var isLoaded = false
    private var pendingPersistTask: Task<Void, Never>?

    public init(
        cacheFileURL: URL? = TranslationCacheService.defaultCacheFileURL(),
        maxEntries: Int = TranslationCacheService.maxEntries,
        maxPayloadBytes: Int = TranslationCacheService.defaultMaxPayloadBytes
    ) {
        self.cacheFileURL = cacheFileURL
        self.maxEntriesLimit = max(1, maxEntries)
        self.maxPayloadBytesLimit = max(1, maxPayloadBytes)
    }

    public static func defaultCacheFileURL() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Kotonou_Translations", isDirectory: true)
            .appendingPathComponent("cache_v2.json")
    }

    public func get<T: Codable & Sendable>(_ type: T.Type, for key: TranslationCacheKey) -> (value: T, source: TranslationEngineSource)? {
        ensureLoaded()
        let rawKey = key.storageKey
        guard var record = records[rawKey] else { return nil }
        do {
            let value = try decoder.decode(T.self, from: record.payload)
            record.lastAccessed = Date()
            records[rawKey] = record
            return (value, record.source)
        } catch {
            Self.logger.error("Failed to decode cached entry for key \(rawKey, privacy: .private): \(error.localizedDescription, privacy: .private)")
            records.removeValue(forKey: rawKey)
            return nil
        }
    }

    public func set<T: Codable & Sendable>(
        _ value: T,
        source: TranslationEngineSource,
        for key: TranslationCacheKey,
        immediate: Bool = false
    ) {
        ensureLoaded()
        do {
            let data = try encoder.encode(value)
            records[key.storageKey] = CachedRecord(
                payload: data,
                source: source,
                lastAccessed: Date()
            )
            evictIfNeeded()
            if immediate {
                persistNow()
            } else {
                scheduleDebouncedPersist()
            }
        } catch {
            Self.logger.error("Failed to encode cached entry for key \(key.storageKey, privacy: .private): \(error.localizedDescription, privacy: .private)")
        }
    }

    public func flush() {
        ensureLoaded()
        persistNow()
    }

    public func clearAll() {
        pendingPersistTask?.cancel()
        pendingPersistTask = nil
        records.removeAll()
        isLoaded = true
        if let url = cacheFileURL, FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                Self.logger.error("Failed to clear translation cache: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    public func entryCount() -> Int {
        ensureLoaded()
        return records.count
    }

    public func totalPayloadBytes() -> Int {
        ensureLoaded()
        return records.values.reduce(0) { $0 + $1.payload.count }
    }

    public func cacheByteSize() -> Int64 {
        guard let url = cacheFileURL,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64 else {
            return 0
        }
        return size
    }

    public func migrateLegacyCachesIfNeeded(
        suiteName: String? = nil,
        legacyGrammarCacheURL: URL? = GrammarTranslationService.defaultCacheFileURL(),
        force: Bool = false
    ) {
        ensureLoaded()
        let defaults = suiteName.flatMap { UserDefaults(suiteName: $0) } ?? UserDefaults.standard
        if !force && defaults.bool(forKey: Self.legacyMigrationDoneKey) {
            return
        }

        var didMutate = false

        // 1. Migrate legacy UserDefaults `kotonou.vi_translation.<vocabID>` entries and remove them.
        let snapshot = defaults.dictionaryRepresentation()
        for (rawKey, rawVal) in snapshot where rawKey.hasPrefix(Self.legacyVocabTranslationPrefix) {
            let idStr = String(rawKey.dropFirst(Self.legacyVocabTranslationPrefix.count))
            if let vocabID = Int64(idStr),
               let text = rawVal as? String {
                let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                let cacheKey = TranslationCacheKey.vocabFallback(vocabID: vocabID).storageKey
                if !clean.isEmpty, records[cacheKey] == nil, let encoded = try? encoder.encode(clean) {
                    records[cacheKey] = CachedRecord(
                        payload: encoded,
                        source: .appleOffline,
                        lastAccessed: Date()
                    )
                    didMutate = true
                }
            }
            defaults.removeObject(forKey: rawKey)
        }

        // 2. Migrate legacy GrammarTranslationService JSON file into unified cache.
        if let legacyGrammarCacheURL,
           FileManager.default.fileExists(atPath: legacyGrammarCacheURL.path) {
            do {
                let data = try Data(contentsOf: legacyGrammarCacheURL)
                let legacyMap = try decoder.decode([Int64: CachedGrammarTranslation].self, from: data)
                for (grammarID, entry) in legacyMap {
                    let cacheKey = TranslationCacheKey.grammarFull(grammarID: grammarID).storageKey
                    if records[cacheKey] == nil, let encoded = try? encoder.encode(entry) {
                        records[cacheKey] = CachedRecord(
                            payload: encoded,
                            source: entry.engineSource ?? .googleOnline,
                            lastAccessed: entry.updatedAt
                        )
                        didMutate = true
                    }
                }
            } catch {
                Self.logger.error("Failed legacy grammar cache migration: \(error.localizedDescription, privacy: .public)")
            }
        }

        if didMutate {
            evictIfNeeded()
            persistNow()
        }
        defaults.set(true, forKey: Self.legacyMigrationDoneKey)
    }

    // MARK: - Disk & LRU Internals

    private func ensureLoaded() {
        guard !isLoaded else { return }
        isLoaded = true
        guard let url = cacheFileURL, FileManager.default.fileExists(atPath: url.path) else {
            return
        }
        do {
            let data = try Data(contentsOf: url)
            let envelope = try decoder.decode(DiskEnvelope.self, from: data)
            records = envelope.records
            evictIfNeeded()
        } catch {
            Self.logger.error("Failed loading translation cache at \(url.path, privacy: .private): \(error.localizedDescription, privacy: .private)")
            records = [:]
        }
    }

    private func evictIfNeeded() {
        var totalBytes = records.values.reduce(0) { $0 + $1.payload.count }
        guard records.count > maxEntriesLimit || totalBytes > maxPayloadBytesLimit else { return }
        let sortedByOldest = records.sorted { $0.value.lastAccessed < $1.value.lastAccessed }
        for (key, record) in sortedByOldest {
            let overCount = records.count > maxEntriesLimit
            let overBytes = totalBytes > maxPayloadBytesLimit && records.count > 1
            if !overCount && !overBytes {
                break
            }
            records.removeValue(forKey: key)
            totalBytes -= record.payload.count
        }
    }

    private func scheduleDebouncedPersist() {
        pendingPersistTask?.cancel()
        pendingPersistTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await self?.persistNow()
        }
    }

    private func persistNow() {
        pendingPersistTask?.cancel()
        pendingPersistTask = nil
        guard let url = cacheFileURL else { return }
        let dir = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try encoder.encode(DiskEnvelope(records: records))
            try data.write(to: url, options: .atomic)
        } catch {
            Self.logger.error("Failed persisting translation cache at \(url.path, privacy: .private): \(error.localizedDescription, privacy: .private)")
        }
    }
}
