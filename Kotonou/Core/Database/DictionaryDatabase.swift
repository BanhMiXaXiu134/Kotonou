import Foundation
import GRDB

public struct DictionaryStats: Sendable, Equatable {
    public let vocabCount: Int
    public let kanjiCount: Int
    public let grammarCount: Int
    public let examplesCount: Int
}

public struct DailyStudyPack: Sendable, Equatable {
    public let jlptLevel: Int
    public let kanjiOfDay: KanjiEntry?
    public let vocabItems: [VocabEntry]
}

public struct RichSearchHistoryPreview: Sendable, Equatable {
    public let query: String
    public let headword: String
    public let reading: String
    public let hanViet: String
    public let glossVi: String
    public let jlptLevel: Int?
    public let selection: DictionarySelection?

    public init(
        query: String,
        headword: String,
        reading: String,
        hanViet: String,
        glossVi: String,
        jlptLevel: Int?,
        selection: DictionarySelection?
    ) {
        self.query = query
        self.headword = headword
        self.reading = reading
        self.hanViet = hanViet
        self.glossVi = glossVi
        self.jlptLevel = jlptLevel
        self.selection = selection
    }
}

public enum DictionaryDatabaseError: LocalizedError, Sendable {
    case databaseNotFound

    public var errorDescription: String? {
        switch self {
        case .databaseNotFound:
            return "Không tìm thấy tệp dữ liệu từ điển (dictionary.sqlite) trong ứng dụng."
        }
    }
}

private final class CacheBox<Value>: NSObject {
    let value: Value
    init(_ value: Value) {
        self.value = value
    }
}

final class BoundedCache<Value>: @unchecked Sendable {
    private let cache = NSCache<NSString, CacheBox<Value>>()

    init(countLimit: Int) {
        cache.countLimit = countLimit
    }

    func get(_ key: String) -> Value? {
        cache.object(forKey: key as NSString)?.value
    }

    func set(_ value: Value, forKey key: String) {
        cache.setObject(CacheBox(value), forKey: key as NSString)
    }
}

private final class AtomicRoundRobin: @unchecked Sendable {
    private let lock = NSLock()
    private var index = 0
    private let count: Int

    init(count: Int) {
        self.count = max(1, count)
    }

    func nextIndex() -> Int {
        lock.lock()
        let current = index
        index = (index + 1) % count
        lock.unlock()
        return current
    }
}

/// Read-only GRDB wrapper around the bundled `dictionary.sqlite` database.
/// Uses a pool of 4 read-only `DatabaseQueue` connections (never `DatabasePool`)
/// because the bundled DB uses `journal_mode = DELETE`.
public final class DictionaryDatabase: Sendable {
    private let readerQueues: [DatabaseQueue]
    private let roundRobin: AtomicRoundRobin

    let kanjiWordCache = BoundedCache<[KanjiEntry]>(countLimit: 512)
    let kanjiByIDCache = BoundedCache<KanjiEntry>(countLimit: 512)
    let dailyPackCache = BoundedCache<DailyStudyPack>(countLimit: 16)
    let jlptCountsCache = BoundedCache<(vocab: Int, kanji: Int, grammar: Int)>(countLimit: 10)
    let statsCache = BoundedCache<DictionaryStats>(countLimit: 2)

    public init(url: URL) throws {
        var config = Configuration()
        config.readonly = true
        config.qos = .userInitiated
        config.prepareDatabase { db in
            try? db.execute(sql: "PRAGMA query_only = ON;")
            try? db.execute(sql: "PRAGMA cache_size = -4000;")
            try? db.execute(sql: "PRAGMA temp_store = MEMORY;")
            try? db.execute(sql: "PRAGMA mmap_size = 33554432;")
        }

        var queues: [DatabaseQueue] = []
        queues.reserveCapacity(4)
        for _ in 0..<4 {
            queues.append(try DatabaseQueue(path: url.path, configuration: config))
        }
        self.readerQueues = queues
        self.roundRobin = AtomicRoundRobin(count: queues.count)
    }

    func nextQueue() -> DatabaseQueue {
        readerQueues[roundRobin.nextIndex()]
    }

    public convenience init(path: String) throws {
        try self.init(url: URL(fileURLWithPath: path))
    }

    /// Opens `dictionary.sqlite` from `Bundle.main` (app target) or `Bundle.module` (SwiftPM).
    public static func openBundled() throws -> DictionaryDatabase {
        guard let url = bundledDatabaseURL() else {
            throw DictionaryDatabaseError.databaseNotFound
        }
        return try DictionaryDatabase(url: url)
    }

    public static func bundledDatabaseURL() -> URL? {
        if let url = Bundle.main.url(forResource: "dictionary", withExtension: "sqlite") {
            return url
        }
        #if SWIFT_PACKAGE
        if let url = Bundle.module.url(forResource: "dictionary", withExtension: "sqlite") {
            return url
        }
        #endif
        return nil
    }

    // MARK: - Script Detection & Sanitization

    public static func detectScript(_ rawQuery: String) -> QueryScript {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }

        var hasKanji = false
        var hasKana = false

        for scalar in trimmed.unicodeScalars {
            if JapaneseCharacterClassifier.isKanjiScalar(scalar) {
                hasKanji = true
            } else if JapaneseCharacterClassifier.isKanaScalar(scalar) {
                hasKana = true
            }
        }

        if hasKanji { return .kanji }
        if hasKana { return .kana }
        if VietnameseNormalizer.containsVietnameseDiacritics(trimmed) { return .vietnamese }
        return .asciiAmbiguous
    }

    // MARK: - Shared SQL / FTS5 Helpers

    static func escapeLike(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    private static func sanitizeForFTS(_ raw: String, maxLength: Int = 128) -> String {
        let scalars = raw.unicodeScalars.filter { scalar in
            scalar.value != 0 && !CharacterSet.controlCharacters.contains(scalar)
        }
        let cleaned = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count > maxLength {
            return String(cleaned.prefix(maxLength))
        }
        return cleaned
    }

    static func buildTrigramQuery(_ raw: String) -> String {
        let trimmed = sanitizeForFTS(raw, maxLength: 128)
        guard trimmed.count >= 3 else { return "" }
        let escaped = trimmed.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }

    static func buildPrefixFTSQuery(_ normalizedASCII: String) -> String? {
        let sanitized = sanitizeForFTS(normalizedASCII, maxLength: 160)
        let tokens = sanitized
            .split { !($0.isLetter || $0.isNumber) }
            .map { String($0) }
            .filter { !$0.isEmpty }
            .prefix(16)
        guard !tokens.isEmpty else { return nil }
        return tokens
            .map { token in
                let escaped = token.replacingOccurrences(of: "\"", with: "\"\"")
                return "\"\(escaped)\"*"
            }
            .joined(separator: " AND ")
    }

    static func extractKanjiLiterals(_ text: String) -> [String] {
        JapaneseCharacterClassifier.extractUniqueKanjiLiterals(text)
    }

    /// Extracts Kanji characters in order, expanding iteration mark `々` to the preceding Kanji.
    static func extractOrderedKanjiSequence(_ text: String) -> [String] {
        JapaneseCharacterClassifier.extractOrderedKanjiSequence(text)
    }

    // MARK: - Schema & Integrity Helpers

    public func fetchSchemaVersion() async throws -> Int {
        try await nextQueue().read { db in
            let raw = try String.fetchOne(db, sql: "SELECT value FROM metadata WHERE key = 'schema_version'") ?? "0"
            return Int(raw) ?? 0
        }
    }

    public func runIntegrityCheck() async throws -> String {
        try await nextQueue().read { db in
            try String.fetchOne(db, sql: "PRAGMA integrity_check;") ?? "error"
        }
    }
}
