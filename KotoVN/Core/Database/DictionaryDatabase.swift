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

private final class BoundedCache<Value>: @unchecked Sendable {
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

    private let kanjiWordCache = BoundedCache<[KanjiEntry]>(countLimit: 512)
    private let kanjiByIDCache = BoundedCache<KanjiEntry>(countLimit: 512)
    private let dailyPackCache = BoundedCache<DailyStudyPack>(countLimit: 16)
    private let jlptCountsCache = BoundedCache<(vocab: Int, kanji: Int, grammar: Int)>(countLimit: 10)
    private let statsCache = BoundedCache<DictionaryStats>(countLimit: 2)

    public init(url: URL) throws {
        var config = Configuration()
        config.readonly = true
        config.qos = .userInitiated
        config.prepareDatabase { db in
            try? db.execute(sql: "PRAGMA query_only = ON;")
            try? db.execute(sql: "PRAGMA cache_size = -16000;")
            try? db.execute(sql: "PRAGMA temp_store = MEMORY;")
            try? db.execute(sql: "PRAGMA mmap_size = 67108864;")
        }

        var queues: [DatabaseQueue] = []
        queues.reserveCapacity(4)
        for _ in 0..<4 {
            queues.append(try DatabaseQueue(path: url.path, configuration: config))
        }
        self.readerQueues = queues
        self.roundRobin = AtomicRoundRobin(count: queues.count)
    }

    private func nextQueue() -> DatabaseQueue {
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
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0xF900...0xFAFF).contains(v) {
                hasKanji = true
            } else if (0x3040...0x309F).contains(v) || (0x30A0...0x30FF).contains(v) {
                hasKana = true
            }
        }

        if hasKanji { return .kanji }
        if hasKana { return .kana }
        if VietnameseNormalizer.containsVietnameseDiacritics(trimmed) { return .vietnamese }
        return .asciiAmbiguous
    }

    // MARK: - Vocabulary Search

    public func searchVocab(query rawQuery: String, limit rawLimit: Int = 50) async throws -> [VocabEntry] {
        let limit = min(max(1, rawLimit), 100)
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return try await nextQueue().read { db in
                try Task.checkCancellation()
                return try VocabEntry.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM vocab
                    ORDER BY is_common DESC, COALESCE(frequency_rank, 999999) ASC, id ASC
                    LIMIT ?
                    """,
                    arguments: [limit]
                )
            }
        }

        let script = Self.detectScript(trimmed)
        let asciiQuery = VietnameseNormalizer.normalize(trimmed)
        let convertedHira = (script == .asciiAmbiguous) ? RomajiConverter.toHiragana(trimmed) : ""
        let convertedKata = (script == .asciiAmbiguous) ? RomajiConverter.toKatakana(convertedHira) : ""

        return try await nextQueue().read { db in
            try Task.checkCancellation()
            var scored: [Int64: (rank: Int, entry: VocabEntry)] = [:]

            func record(_ entries: [VocabEntry], rank: Int) {
                for entry in entries {
                    if let existing = scored[entry.id] {
                        if rank < existing.rank {
                            scored[entry.id] = (rank, entry)
                        }
                    } else {
                        scored[entry.id] = (rank, entry)
                    }
                }
            }

            // Tier 0: Exact headword / reading / romaji matches
            var exactForms: [String] = [trimmed]
            if !convertedHira.isEmpty {
                exactForms.append(convertedHira)
                exactForms.append(convertedKata)
            }
            if !asciiQuery.isEmpty {
                exactForms.append(asciiQuery)
            }

            for form in Set(exactForms) {
                let exactRows = try VocabEntry.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM vocab
                    WHERE headword = ? OR reading = ? OR romaji = ?
                    LIMIT ?
                    """,
                    arguments: [form, form, form, limit]
                )
                record(exactRows, rank: 0)
            }

            // Tier 0b: Exact Vietnamese gloss or Hán-Việt compound match
            // Accented Hán-Việt (`han_viet = UPPER(query)`) and exact Vietnamese meaning take Rank 0;
            // ASCII-collapsed Hán-Việt (`han_viet_ascii = asciiQuery`) takes Rank 1 so `nhật bản` / `nhat ban`
            // ranks 日本 (meaning Nhật Bản) ahead of NHẤT BAN homographs like 一般, while `uy vien hoi`
            // still returns 委員会 at the top.
            if !asciiQuery.isEmpty && (script == .vietnamese || script == .asciiAmbiguous) {
                let upperVi = trimmed.uppercased(with: Locale(identifier: "vi_VN"))
                let exactAccentedHVRows = try VocabEntry.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM vocab
                    WHERE han_viet = ?
                    ORDER BY is_common DESC, COALESCE(frequency_rank, 999999) ASC
                    LIMIT ?
                    """,
                    arguments: [upperVi, limit]
                )
                record(exactAccentedHVRows, rank: 0)

                let exactViRows = try VocabEntry.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM vocab
                    WHERE meanings_vi_ascii = ?
                       OR meanings_vi_ascii LIKE ? ESCAPE '\\'
                    ORDER BY is_common DESC, COALESCE(frequency_rank, 999999) ASC
                    LIMIT ?
                    """,
                    arguments: [asciiQuery, Self.escapeLike(asciiQuery) + ";%", limit]
                )
                record(exactViRows, rank: 0)

                let exactASCIIHVRows = try VocabEntry.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM vocab
                    WHERE han_viet_ascii = ?
                    ORDER BY is_common DESC, COALESCE(frequency_rank, 999999) ASC
                    LIMIT ?
                    """,
                    arguments: [asciiQuery, limit]
                )
                record(exactASCIIHVRows, rank: 1)

                let hvPrefixPattern = Self.escapeLike(asciiQuery) + " %"
                let prefixHVRows = try VocabEntry.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM vocab
                    WHERE han_viet_ascii LIKE ? ESCAPE '\\'
                    ORDER BY is_common DESC, COALESCE(frequency_rank, 999999) ASC
                    LIMIT ?
                    """,
                    arguments: [hvPrefixPattern, limit]
                )
                record(prefixHVRows, rank: 2)
            }

            // Tier 1: Prefix B-tree matches on headword, reading, romaji
            var prefixTargets: [String] = [trimmed]
            if !convertedHira.isEmpty && RomajiConverter.hasKana(convertedHira) {
                prefixTargets.append(convertedHira)
                prefixTargets.append(convertedKata)
            }
            for target in Set(prefixTargets) {
                let escaped = Self.escapeLike(target) + "%"
                let prefixRows = try VocabEntry.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM vocab
                    WHERE headword LIKE ? ESCAPE '\\' OR reading LIKE ? ESCAPE '\\'
                    ORDER BY is_common DESC, COALESCE(frequency_rank, 999999) ASC
                    LIMIT ?
                    """,
                    arguments: [escaped, escaped, limit]
                )
                record(prefixRows, rank: 1)
            }

            if script == .asciiAmbiguous && !asciiQuery.isEmpty {
                let romajiPrefix = Self.escapeLike(asciiQuery.replacingOccurrences(of: " ", with: "")) + "%"
                let romajiRows = try VocabEntry.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM vocab
                    WHERE romaji LIKE ? ESCAPE '\\'
                    ORDER BY is_common DESC, COALESCE(frequency_rank, 999999) ASC
                    LIMIT ?
                    """,
                    arguments: [romajiPrefix, limit]
                )
                record(romajiRows, rank: 1)
            }

            // Tier 2: Single/short Kanji lookups via kanji_vocab_links + LIKE fallback
            if script == .kanji {
                let kanjiChars = Self.extractKanjiLiterals(trimmed)
                if let firstKanji = kanjiChars.first, trimmed.count <= 2 {
                    let linkedRows = try VocabEntry.fetchAll(
                        db,
                        sql: """
                        SELECT v.*
                        FROM kanji_vocab_links l
                        JOIN vocab v ON v.id = l.vocab_id
                        WHERE l.kanji_literal = ?
                        ORDER BY l.priority DESC, v.is_common DESC, COALESCE(v.frequency_rank, 999999) ASC
                        LIMIT ?
                        """,
                        arguments: [firstKanji, limit]
                    )
                    // Filter to rows containing all queried characters when 2 chars were typed
                    let filtered = trimmed.count == 2
                        ? linkedRows.filter { $0.headword.contains(trimmed) || $0.reading.contains(trimmed) }
                        : linkedRows
                    record(filtered, rank: 2)
                }

                if trimmed.count <= 2 {
                    let subPattern = "%" + Self.escapeLike(trimmed) + "%"
                    let subRows = try VocabEntry.fetchAll(
                        db,
                        sql: """
                        SELECT * FROM vocab
                        WHERE headword LIKE ? ESCAPE '\\' OR alt_forms LIKE ? ESCAPE '\\'
                        ORDER BY is_common DESC, COALESCE(frequency_rank, 999999) ASC
                        LIMIT ?
                        """,
                        arguments: [subPattern, subPattern, limit]
                    )
                    record(subRows, rank: 2)
                }
            } else if script == .kana && trimmed.count <= 2 {
                let subPattern = "%" + Self.escapeLike(trimmed) + "%"
                let kanaSubRows = try VocabEntry.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM vocab
                    WHERE reading LIKE ? ESCAPE '\\' OR headword LIKE ? ESCAPE '\\'
                    ORDER BY is_common DESC, COALESCE(frequency_rank, 999999) ASC
                    LIMIT ?
                    """,
                    arguments: [subPattern, subPattern, limit]
                )
                record(kanaSubRows, rank: 2)
            }

            // Tier 3: Trigram FTS5 for 3+ character Japanese substrings
            try Task.checkCancellation()
            if (script == .kanji || script == .kana) && trimmed.count >= 3 {
                let trigramQuery = Self.buildTrigramQuery(trimmed)
                if !trigramQuery.isEmpty {
                    let trigramRows = try VocabEntry.fetchAll(
                        db,
                        sql: """
                        SELECT v.*
                        FROM vocab_trigram_fts f
                        JOIN vocab v ON v.id = f.rowid
                        WHERE vocab_trigram_fts MATCH ?
                        ORDER BY v.is_common DESC, COALESCE(v.frequency_rank, 999999) ASC
                        LIMIT ?
                        """,
                        arguments: [trigramQuery, limit]
                    )
                    record(trigramRows, rank: 3)
                }
            }

            // Tier 4: unicode61 FTS5 for Vietnamese (with/without diacritics) and Romaji tokens
            try Task.checkCancellation()
            if let ftsQuery = Self.buildPrefixFTSQuery(asciiQuery) {
                let ftsRows = try VocabEntry.fetchAll(
                    db,
                    sql: """
                    SELECT v.*
                    FROM vocab_fts f
                    JOIN vocab v ON v.id = f.rowid
                    WHERE vocab_fts MATCH ?
                    ORDER BY bm25(vocab_fts), v.is_common DESC, COALESCE(v.frequency_rank, 999999) ASC
                    LIMIT ?
                    """,
                    arguments: [ftsQuery, limit]
                )
                record(ftsRows, rank: 4)
            }

            return scored.values
                .sorted { lhs, rhs in
                    if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
                    if lhs.rank >= 2 && lhs.entry.isEnglishFallback != rhs.entry.isEnglishFallback {
                        return !lhs.entry.isEnglishFallback && rhs.entry.isEnglishFallback
                    }
                    if lhs.entry.isCommon != rhs.entry.isCommon { return lhs.entry.isCommon && !rhs.entry.isCommon }
                    let lFreq = lhs.entry.frequencyRank ?? Int.max
                    let rFreq = rhs.entry.frequencyRank ?? Int.max
                    if lFreq != rFreq { return lFreq < rFreq }
                    return lhs.entry.headword.count < rhs.entry.headword.count
                }
                .prefix(limit)
                .map(\.entry)
        }
    }

    // MARK: - Kanji Search

    public func searchKanji(query rawQuery: String, limit rawLimit: Int = 50) async throws -> [KanjiEntry] {
        let limit = min(max(1, rawLimit), 100)
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return try await nextQueue().read { db in
                try Task.checkCancellation()
                return try KanjiEntry.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM kanji
                    ORDER BY COALESCE(jlpt_level, 0) DESC, COALESCE(frequency_rank, 999999) ASC, stroke_count ASC
                    LIMIT ?
                    """,
                    arguments: [limit]
                )
            }
        }

        let script = Self.detectScript(trimmed)
        let asciiQuery = VietnameseNormalizer.normalize(trimmed)
        let convertedHira = (script == .asciiAmbiguous) ? RomajiConverter.toHiragana(trimmed) : ""
        let convertedKata = (script == .asciiAmbiguous) ? RomajiConverter.toKatakana(convertedHira) : ""

        return try await nextQueue().read { db in
            try Task.checkCancellation()
            var scored: [Int64: (rank: Int, order: Int, entry: KanjiEntry)] = [:]

            func record(_ entries: [KanjiEntry], rank: Int, orderStart: Int = 0) {
                for (idx, entry) in entries.enumerated() {
                    let order = orderStart + idx
                    if let existing = scored[entry.id] {
                        if rank < existing.rank {
                            scored[entry.id] = (rank, order, entry)
                        }
                    } else {
                        scored[entry.id] = (rank, order, entry)
                    }
                }
            }

            // If query contains Kanji literals, preserve character order from query
            let literals = Array(Self.extractKanjiLiterals(trimmed).prefix(limit))
            if !literals.isEmpty {
                let placeholders = Array(repeating: "?", count: literals.count).joined(separator: ",")
                let rows = try KanjiEntry.fetchAll(
                    db,
                    sql: "SELECT * FROM kanji WHERE literal IN (\(placeholders)) LIMIT ?",
                    arguments: StatementArguments(literals) + [limit]
                )
                let byLiteral = Dictionary(uniqueKeysWithValues: rows.map { ($0.literal, $0) })
                let ordered = literals.compactMap { byLiteral[$0] }
                record(ordered, rank: 0)
            }

            // Primary Hán Việt exact match (e.g., "hội" / "hoi" -> 会, "trưởng" -> 長)
            if !asciiQuery.isEmpty {
                let exactHV = try KanjiEntry.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM kanji
                    WHERE han_viet_ascii = ?
                    ORDER BY COALESCE(jlpt_level, 0) DESC, COALESCE(frequency_rank, 999999) ASC
                    LIMIT ?
                    """,
                    arguments: [asciiQuery, limit]
                )
                record(exactHV, rank: 0)

                let altLikeStart = Self.escapeLike(asciiQuery) + ",%"
                let altLikeMid = "%, " + Self.escapeLike(asciiQuery) + "%"
                let altHV = try KanjiEntry.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM kanji
                    WHERE han_viet_alt_ascii = ?
                       OR han_viet_alt_ascii LIKE ? ESCAPE '\\'
                       OR han_viet_alt_ascii LIKE ? ESCAPE '\\'
                    ORDER BY COALESCE(jlpt_level, 0) DESC, COALESCE(frequency_rank, 999999) ASC
                    LIMIT ?
                    """,
                    arguments: [asciiQuery, altLikeStart, altLikeMid, limit]
                )
                record(altHV, rank: 1)
            }

            // Kana Onyomi / Kunyomi match (direct Kana or converted from Romaji)
            if script == .kana || (script == .asciiAmbiguous && !convertedHira.isEmpty && RomajiConverter.hasKana(convertedHira)) {
                let hiraTarget = script == .kana ? RomajiConverter.katakanaToHiragana(trimmed) : convertedHira
                let kataTarget = script == .kana ? RomajiConverter.toKatakana(trimmed) : convertedKata
                let hiraLike = "%" + Self.escapeLike(hiraTarget) + "%"
                let kataLike = "%" + Self.escapeLike(kataTarget) + "%"
                let readingRows = try KanjiEntry.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM kanji
                    WHERE onyomi LIKE ? ESCAPE '\\' OR kunyomi LIKE ? ESCAPE '\\'
                    ORDER BY COALESCE(frequency_rank, 999999) ASC
                    LIMIT ?
                    """,
                    arguments: [kataLike, hiraLike, limit]
                )
                record(readingRows, rank: 1)
            }

            // FTS5 unicode61 across Hán Việt, Vietnamese meaning, Onyomi/Kunyomi Romaji
            if let ftsQuery = Self.buildPrefixFTSQuery(asciiQuery) {
                let ftsRows = try KanjiEntry.fetchAll(
                    db,
                    sql: """
                    SELECT k.*
                    FROM kanji_fts f
                    JOIN kanji k ON k.id = f.rowid
                    WHERE kanji_fts MATCH ?
                    ORDER BY bm25(kanji_fts), COALESCE(k.frequency_rank, 999999) ASC
                    LIMIT ?
                    """,
                    arguments: [ftsQuery, limit]
                )
                record(ftsRows, rank: 2)
            }

            return scored.values
                .sorted { lhs, rhs in
                    if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
                    if lhs.rank == 0 && lhs.order != rhs.order { return lhs.order < rhs.order }
                    let lFreq = lhs.entry.frequencyRank ?? Int.max
                    let rFreq = rhs.entry.frequencyRank ?? Int.max
                    if lFreq != rFreq { return lFreq < rFreq }
                    return lhs.entry.strokeCount < rhs.entry.strokeCount
                }
                .prefix(limit)
                .map(\.entry)
        }
    }

    // MARK: - Grammar Search

    public func searchGrammar(query rawQuery: String, limit rawLimit: Int = 50) async throws -> [GrammarEntry] {
        let limit = min(max(1, rawLimit), 100)
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return try await nextQueue().read { db in
                try Task.checkCancellation()
                return try GrammarEntry.fetchAll(
                    db,
                    sql: "SELECT * FROM grammar ORDER BY COALESCE(jlpt_level, 0) DESC, id ASC LIMIT ?",
                    arguments: [limit]
                )
            }
        }

        let cleaned = trimmed
            .replacingOccurrences(of: "〜", with: "")
            .replacingOccurrences(of: "~", with: "")
        let script = Self.detectScript(cleaned)
        let asciiQuery = VietnameseNormalizer.normalize(cleaned)
        let convertedHira = (script == .asciiAmbiguous) ? RomajiConverter.toHiragana(cleaned) : ""

        return try await nextQueue().read { db in
            try Task.checkCancellation()
            var scored: [Int64: (rank: Int, entry: GrammarEntry)] = [:]

            func record(_ entries: [GrammarEntry], rank: Int) {
                for entry in entries {
                    if let existing = scored[entry.id] {
                        if rank < existing.rank { scored[entry.id] = (rank, entry) }
                    } else {
                        scored[entry.id] = (rank, entry)
                    }
                }
            }

            let likePattern = "%" + Self.escapeLike(cleaned) + "%"
            let directRows = try GrammarEntry.fetchAll(
                db,
                sql: """
                SELECT * FROM grammar
                WHERE pattern_kana LIKE ? ESCAPE '\\'
                   OR pattern LIKE ? ESCAPE '\\'
                   OR pattern_romaji LIKE ? ESCAPE '\\'
                ORDER BY COALESCE(jlpt_level, 0) DESC, id ASC
                LIMIT ?
                """,
                arguments: [likePattern, likePattern, likePattern, limit]
            )
            record(directRows, rank: 0)

            if !convertedHira.isEmpty && RomajiConverter.hasKana(convertedHira) {
                let kanaLike = "%" + Self.escapeLike(convertedHira) + "%"
                let kanaRows = try GrammarEntry.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM grammar
                    WHERE pattern_kana LIKE ? ESCAPE '\\'
                    ORDER BY COALESCE(jlpt_level, 0) DESC, id ASC
                    LIMIT ?
                    """,
                    arguments: [kanaLike, limit]
                )
                record(kanaRows, rank: 1)
            }

            if (script == .kanji || script == .kana) && cleaned.count >= 3 {
                let trigramQuery = Self.buildTrigramQuery(cleaned)
                if !trigramQuery.isEmpty {
                    let trigramRows = try GrammarEntry.fetchAll(
                        db,
                        sql: """
                        SELECT g.*
                        FROM grammar_trigram_fts f
                        JOIN grammar g ON g.id = f.rowid
                        WHERE grammar_trigram_fts MATCH ?
                        LIMIT ?
                        """,
                        arguments: [trigramQuery, limit]
                    )
                    record(trigramRows, rank: 2)
                }
            }

            if let ftsQuery = Self.buildPrefixFTSQuery(asciiQuery) {
                let ftsRows = try GrammarEntry.fetchAll(
                    db,
                    sql: """
                    SELECT g.*
                    FROM grammar_fts f
                    JOIN grammar g ON g.id = f.rowid
                    WHERE grammar_fts MATCH ?
                    ORDER BY bm25(grammar_fts), COALESCE(g.jlpt_level, 0) DESC
                    LIMIT ?
                    """,
                    arguments: [ftsQuery, limit]
                )
                record(ftsRows, rank: 3)
            }

            return scored.values
                .sorted { lhs, rhs in
                    if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
                    let lJlpt = lhs.entry.jlptLevel ?? 0
                    let rJlpt = rhs.entry.jlptLevel ?? 0
                    if lJlpt != rJlpt { return lJlpt > rJlpt }
                    return lhs.entry.id < rhs.entry.id
                }
                .prefix(limit)
                .map(\.entry)
        }
    }

    // MARK: - Examples Search

    public func searchExamples(query rawQuery: String, limit rawLimit: Int = 50) async throws -> [ExampleSentence] {
        let limit = min(max(1, rawLimit), 100)
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return try await nextQueue().read { db in
                try Task.checkCancellation()
                return try ExampleSentence.fetchAll(
                    db,
                    sql: "SELECT * FROM examples ORDER BY id ASC LIMIT ?",
                    arguments: [limit]
                )
            }
        }

        let script = Self.detectScript(trimmed)
        let asciiQuery = VietnameseNormalizer.normalize(trimmed)
        let convertedHira = (script == .asciiAmbiguous) ? RomajiConverter.toHiragana(trimmed) : ""

        return try await nextQueue().read { db in
            try Task.checkCancellation()
            var seen: [Int64: ExampleSentence] = [:]
            var ordered: [ExampleSentence] = []

            func appendUnique(_ rows: [ExampleSentence]) {
                for row in rows where seen[row.id] == nil {
                    seen[row.id] = row
                    ordered.append(row)
                }
            }

            if script == .kanji || script == .kana {
                if trimmed.count >= 3 {
                    let trigramQuery = Self.buildTrigramQuery(trimmed)
                    if !trigramQuery.isEmpty {
                        let trigramRows = try ExampleSentence.fetchAll(
                            db,
                            sql: """
                            SELECT e.*
                            FROM examples_trigram_fts f
                            JOIN examples e ON e.id = f.rowid
                            WHERE examples_trigram_fts MATCH ?
                            LIMIT ?
                            """,
                            arguments: [trigramQuery, limit]
                        )
                        appendUnique(trigramRows)
                    }
                } else {
                    let like = "%" + Self.escapeLike(trimmed) + "%"
                    let subRows = try ExampleSentence.fetchAll(
                        db,
                        sql: """
                        SELECT * FROM examples
                        WHERE jp_text LIKE ? ESCAPE '\\' OR jp_reading LIKE ? ESCAPE '\\'
                        LIMIT ?
                        """,
                        arguments: [like, like, limit]
                    )
                    appendUnique(subRows)
                }
            }

            if !convertedHira.isEmpty && RomajiConverter.hasKana(convertedHira) {
                let kanaLike = "%" + Self.escapeLike(convertedHira) + "%"
                let kanaRows = try ExampleSentence.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM examples
                    WHERE jp_reading LIKE ? ESCAPE '\\' OR jp_text LIKE ? ESCAPE '\\'
                    LIMIT ?
                    """,
                    arguments: [kanaLike, kanaLike, limit]
                )
                appendUnique(kanaRows)
            }

            if let ftsQuery = Self.buildPrefixFTSQuery(asciiQuery) {
                let ftsRows = try ExampleSentence.fetchAll(
                    db,
                    sql: """
                    SELECT e.*
                    FROM examples_fts f
                    JOIN examples e ON e.id = f.rowid
                    WHERE examples_fts MATCH ?
                    ORDER BY bm25(examples_fts)
                    LIMIT ?
                    """,
                    arguments: [ftsQuery, limit]
                )
                appendUnique(ftsRows)
            }

            return Array(ordered.prefix(limit))
        }
    }

    // MARK: - Detail Relations

    public func fetchExamples(forVocabID vocabID: Int64, limit: Int = 20) async throws -> [ExampleSentence] {
        let cappedLimit = min(max(1, limit), 100)
        return try await nextQueue().read { db in
            try ExampleSentence.fetchAll(
                db,
                sql: """
                SELECT e.*
                FROM vocab_example_links l
                JOIN examples e ON e.id = l.example_id
                WHERE l.vocab_id = ?
                ORDER BY e.id ASC
                LIMIT ?
                """,
                arguments: [vocabID, cappedLimit]
            )
        }
    }

    public func fetchExamples(forGrammarID grammarID: Int64, limit: Int = 20) async throws -> [ExampleSentence] {
        let cappedLimit = min(max(1, limit), 100)
        return try await nextQueue().read { db in
            try ExampleSentence.fetchAll(
                db,
                sql: """
                SELECT e.*
                FROM grammar_example_links l
                JOIN examples e ON e.id = l.example_id
                WHERE l.grammar_id = ?
                ORDER BY e.id ASC
                LIMIT ?
                """,
                arguments: [grammarID, cappedLimit]
            )
        }
    }

    public func fetchCompoundWords(forKanji literal: String, limit rawLimit: Int = 20) async throws -> [VocabEntry] {
        let limit = min(max(1, rawLimit), 100)
        return try await nextQueue().read { db in
            try VocabEntry.fetchAll(
                db,
                sql: """
                SELECT v.*
                FROM kanji_vocab_links l
                JOIN vocab v ON v.id = l.vocab_id
                WHERE l.kanji_literal = ?
                ORDER BY l.priority DESC, v.is_common DESC, COALESCE(v.frequency_rank, 999999) ASC
                LIMIT ?
                """,
                arguments: [literal, limit]
            )
        }
    }

    public func fetchVocab(id: Int64) async throws -> VocabEntry? {
        try await nextQueue().read { db in
            try VocabEntry.fetchOne(db, sql: "SELECT * FROM vocab WHERE id = ?", arguments: [id])
        }
    }

    public func fetchKanji(id: Int64) async throws -> KanjiEntry? {
        let key = String(id)
        if let cached = kanjiByIDCache.get(key) {
            return cached
        }
        let fetched = try await nextQueue().read { db in
            try KanjiEntry.fetchOne(db, sql: "SELECT * FROM kanji WHERE id = ?", arguments: [id])
        }
        if let fetched {
            kanjiByIDCache.set(fetched, forKey: key)
        }
        return fetched
    }

    public func fetchGrammar(id: Int64) async throws -> GrammarEntry? {
        try await nextQueue().read { db in
            try GrammarEntry.fetchOne(db, sql: "SELECT * FROM grammar WHERE id = ?", arguments: [id])
        }
    }

    public func fetchKanji(inWord word: String) async throws -> [KanjiEntry] {
        if let cached = kanjiWordCache.get(word) {
            return cached
        }
        let literals = Self.extractKanjiLiterals(word)
        guard !literals.isEmpty else { return [] }
        let entries = try await nextQueue().read { db in
            let placeholders = Array(repeating: "?", count: literals.count).joined(separator: ",")
            let rows = try KanjiEntry.fetchAll(
                db,
                sql: "SELECT * FROM kanji WHERE literal IN (\(placeholders))",
                arguments: StatementArguments(literals)
            )
            let map = Dictionary(uniqueKeysWithValues: rows.map { ($0.literal, $0) })
            return literals.compactMap { map[$0] }
        }
        kanjiWordCache.set(entries, forKey: word)
        return entries
    }

    /// Batch-resolves clean uppercase Hán-Việt tags (e.g. "NHẬT BẢN", "NHÂN NHÂN") for vocabulary headwords.
    /// Prefers precomputed/context-curated `vocab.han_viet`, falling back to ordered Kanji lookup with `々` resolution.
    public func fetchHanVietByHeadword(for headwords: [String]) async throws -> [String: String] {
        let uniqueWords = Array(Set(headwords)).filter { !$0.isEmpty }
        guard !uniqueWords.isEmpty else { return [:] }

        return try await nextQueue().read { db in
            var output: [String: String] = [:]

            // 1. Prefer precomputed vocab.han_viet (includes context-curated readings like ÂM NHẠC, NGÂN HÀNG, NHÂN NHÂN)
            let wordPlaceholders = Array(repeating: "?", count: uniqueWords.count).joined(separator: ",")
            let vocabRows = try Row.fetchAll(
                db,
                sql: """
                SELECT headword, han_viet
                FROM vocab
                WHERE headword IN (\(wordPlaceholders)) AND han_viet != ''
                ORDER BY is_common DESC, COALESCE(frequency_rank, 999999) ASC
                """,
                arguments: StatementArguments(uniqueWords)
            )
            for row in vocabRows {
                let hw: String = row["headword"]
                let hv: String = row["han_viet"]
                if output[hw] == nil && !hv.isEmpty {
                    output[hw] = hv
                }
            }

            // 2. Fallback per-Kanji resolution for any remaining headwords (resolving `々`, fail-closed if any Kanji missing)
            let unresolved = uniqueWords.filter { output[$0] == nil }
            guard !unresolved.isEmpty else { return output }

            var uniqueChars = Set<String>()
            for word in unresolved {
                for ch in Self.extractOrderedKanjiSequence(word) {
                    uniqueChars.insert(ch)
                }
            }
            guard !uniqueChars.isEmpty else { return output }

            let charList = Array(uniqueChars)
            let charPlaceholders = Array(repeating: "?", count: charList.count).joined(separator: ",")
            let kanjiRows = try Row.fetchAll(
                db,
                sql: "SELECT literal, han_viet FROM kanji WHERE literal IN (\(charPlaceholders)) AND han_viet != ''",
                arguments: StatementArguments(charList)
            )
            var charMap: [String: String] = [:]
            for row in kanjiRows {
                let lit: String = row["literal"]
                let hv: String = row["han_viet"]
                let primary = hv.trimmingCharacters(in: .whitespacesAndNewlines)
                if !primary.isEmpty {
                    charMap[lit] = primary
                }
            }

            for word in unresolved {
                let seq = Self.extractOrderedKanjiSequence(word)
                guard !seq.isEmpty else { continue }
                var parts: [String] = []
                parts.reserveCapacity(seq.count)
                var complete = true
                for ch in seq {
                    if let hv = charMap[ch], !hv.isEmpty {
                        parts.append(hv)
                    } else {
                        complete = false
                        break
                    }
                }
                if complete && !parts.isEmpty {
                    output[word] = parts.joined(separator: " ")
                }
            }
            return output
        }
    }

    /// Fetches related compound words sharing the first Kanji of a vocabulary headword.
    public func fetchRelatedVocab(for entry: VocabEntry, limit rawLimit: Int = 8) async throws -> [VocabEntry] {
        let limit = min(max(1, rawLimit), 20)
        guard let firstKanji = Self.extractKanjiLiterals(entry.headword).first else { return [] }
        return try await nextQueue().read { db in
            try VocabEntry.fetchAll(
                db,
                sql: """
                SELECT v.*
                FROM kanji_vocab_links l
                JOIN vocab v ON v.id = l.vocab_id
                WHERE l.kanji_literal = ? AND v.id != ?
                ORDER BY l.priority DESC, v.is_common DESC, COALESCE(v.frequency_rank, 999999) ASC
                LIMIT ?
                """,
                arguments: [firstKanji, entry.id, limit]
            )
        }
    }

    public func fetchAllKanjiWithStrokes() async throws -> [KanjiEntry] {
        try await nextQueue().read { db in
            try KanjiEntry.fetchAll(
                db,
                sql: """
                SELECT * FROM kanji
                WHERE stroke_paths_json != '[]' AND stroke_paths_json != ''
                ORDER BY COALESCE(frequency_rank, 999999) ASC, stroke_count ASC
                """
            )
        }
    }

    public func fetchVocab(jlptLevel: Int, limit rawLimit: Int = 50, offset: Int = 0) async throws -> [VocabEntry] {
        let limit = min(max(1, rawLimit), 200)
        let safeOffset = max(0, offset)
        return try await nextQueue().read { db in
            try VocabEntry.fetchAll(
                db,
                sql: """
                SELECT * FROM vocab
                WHERE jlpt_level = ?
                ORDER BY
                    CASE WHEN primary_gloss_vi NOT LIKE '[EN]%' AND primary_gloss_vi != '' THEN 0 ELSE 1 END ASC,
                    is_common DESC,
                    COALESCE(frequency_rank, 999999) ASC,
                    id ASC
                LIMIT ? OFFSET ?
                """,
                arguments: [jlptLevel, limit, safeOffset]
            )
        }
    }

    public func fetchKanji(jlptLevel: Int, limit rawLimit: Int = 60, offset: Int = 0) async throws -> [KanjiEntry] {
        let limit = min(max(1, rawLimit), 200)
        let safeOffset = max(0, offset)
        return try await nextQueue().read { db in
            try KanjiEntry.fetchAll(
                db,
                sql: """
                SELECT * FROM kanji
                WHERE jlpt_level = ?
                ORDER BY
                    CASE WHEN meaning_vi NOT LIKE '[EN]%' AND meaning_vi != '' THEN 0 ELSE 1 END ASC,
                    CASE WHEN han_viet != '' THEN 0 ELSE 1 END ASC,
                    COALESCE(frequency_rank, 999999) ASC,
                    stroke_count ASC
                LIMIT ? OFFSET ?
                """,
                arguments: [jlptLevel, limit, safeOffset]
            )
        }
    }

    public func fetchGrammar(jlptLevel: Int, limit rawLimit: Int = 60, offset: Int = 0) async throws -> [GrammarEntry] {
        let limit = min(max(1, rawLimit), 200)
        let safeOffset = max(0, offset)
        return try await nextQueue().read { db in
            try GrammarEntry.fetchAll(
                db,
                sql: """
                SELECT * FROM grammar
                WHERE jlpt_level = ?
                ORDER BY
                    CASE WHEN short_meaning_vi NOT LIKE '[EN]%' AND short_meaning_vi != '' THEN 0 ELSE 1 END ASC,
                    id ASC
                LIMIT ? OFFSET ?
                """,
                arguments: [jlptLevel, limit, safeOffset]
            )
        }
    }

    public func fetchJLPTCounts(jlptLevel: Int) async throws -> (vocab: Int, kanji: Int, grammar: Int) {
        let key = String(jlptLevel)
        if let cached = jlptCountsCache.get(key) {
            return cached
        }
        let counts = try await nextQueue().read { db in
            let v = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM vocab WHERE jlpt_level = ?", arguments: [jlptLevel]) ?? 0
            let k = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM kanji WHERE jlpt_level = ?", arguments: [jlptLevel]) ?? 0
            let g = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM grammar WHERE jlpt_level = ?", arguments: [jlptLevel]) ?? 0
            return (v, k, g)
        }
        jlptCountsCache.set(counts, forKey: key)
        return counts
    }

    /// Batch-fetches best matching `VocabEntry` by exact `headword` or `reading` for hybrid sentence tokenization.
    public func fetchVocabByExactForms(_ forms: [String]) async throws -> [String: VocabEntry] {
        let unique = Array(Set(forms)).filter { !$0.isEmpty }
        guard !unique.isEmpty else { return [:] }

        return try await nextQueue().read { db in
            var result: [String: VocabEntry] = [:]
            let chunkSize = 180
            for start in stride(from: 0, to: unique.count, by: chunkSize) {
                let slice = Array(unique[start..<min(start + chunkSize, unique.count)])
                let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ",")
                let rows = try VocabEntry.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM vocab
                    WHERE headword IN (\(placeholders)) OR reading IN (\(placeholders))
                    ORDER BY
                        CASE WHEN primary_gloss_vi NOT LIKE '[EN]%' AND primary_gloss_vi != '' THEN 0 ELSE 1 END ASC,
                        is_common DESC,
                        COALESCE(frequency_rank, 999999) ASC
                    """,
                    arguments: StatementArguments(slice + slice)
                )
                let sliceSet = Set(slice)
                for row in rows {
                    if sliceSet.contains(row.headword) && result[row.headword] == nil {
                        result[row.headword] = row
                    }
                    if sliceSet.contains(row.reading) && result[row.reading] == nil {
                        result[row.reading] = row
                    }
                }
            }
            return result
        }
    }

    public func fetchDailyStudyPack(jlptLevel: Int, date: Date = Date()) async throws -> DailyStudyPack {
        let cal = Calendar(identifier: .gregorian)
        let dayIndex = cal.ordinality(of: .day, in: .year, for: date) ?? 1
        let year = cal.component(.year, from: date)
        let cacheKey = "\(jlptLevel)-\(year)-\(dayIndex)"
        if let cached = dailyPackCache.get(cacheKey) {
            return cached
        }
        let seed = year * 400 + dayIndex + jlptLevel * 17

        let pack = try await nextQueue().read { db in
            let kanjiCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM kanji WHERE jlpt_level = ? AND han_viet != '' AND meaning_vi NOT LIKE '[EN]%'",
                arguments: [jlptLevel]
            ) ?? 0
            let kanjiPoolLimit = max(1, min(kanjiCount, 120))
            let kanjiOffset = kanjiCount > 0 ? (seed % kanjiPoolLimit) : 0
            let kanjiOfDay = try KanjiEntry.fetchOne(
                db,
                sql: """
                SELECT * FROM kanji
                WHERE jlpt_level = ? AND han_viet != '' AND meaning_vi NOT LIKE '[EN]%'
                ORDER BY COALESCE(frequency_rank, 999999) ASC, id ASC
                LIMIT 1 OFFSET ?
                """,
                arguments: [jlptLevel, kanjiOffset]
            )

            let vocabPool = try VocabEntry.fetchAll(
                db,
                sql: """
                SELECT * FROM vocab
                WHERE jlpt_level = ?
                  AND is_common = 1
                  AND primary_gloss_vi NOT LIKE '[EN]%'
                  AND primary_gloss_vi != ''
                ORDER BY COALESCE(frequency_rank, 999999) ASC, id ASC
                LIMIT 60
                """,
                arguments: [jlptLevel]
            )
            var picked: [VocabEntry] = []
            if !vocabPool.isEmpty {
                let start = seed % vocabPool.count
                for i in 0..<min(5, vocabPool.count) {
                    picked.append(vocabPool[(start + i * 7) % vocabPool.count])
                }
            }
            return DailyStudyPack(jlptLevel: jlptLevel, kanjiOfDay: kanjiOfDay, vocabItems: picked)
        }
        dailyPackCache.set(pack, forKey: cacheKey)
        return pack
    }

    public func fetchStats() async throws -> DictionaryStats {
        if let cached = statsCache.get("stats") {
            return cached
        }
        let stats = try await nextQueue().read { db in
            let vocab = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM vocab") ?? 0
            let kanji = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM kanji") ?? 0
            let grammar = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM grammar") ?? 0
            let examples = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM examples") ?? 0
            return DictionaryStats(
                vocabCount: vocab,
                kanjiCount: kanji,
                grammarCount: grammar,
                examplesCount: examples
            )
        }
        statsCache.set(stats, forKey: "stats")
        return stats
    }

    // MARK: - Private SQL / FTS5 Helpers

    private static func escapeLike(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    private static func buildTrigramQuery(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return "" }
        let escaped = trimmed.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }

    private static func buildPrefixFTSQuery(_ normalizedASCII: String) -> String? {
        let tokens = normalizedASCII
            .split { !($0.isLetter || $0.isNumber) }
            .map { String($0) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }
        return tokens
            .map { token in
                let escaped = token.replacingOccurrences(of: "\"", with: "\"\"")
                return "\"\(escaped)\"*"
            }
            .joined(separator: " AND ")
    }

    private static func extractKanjiLiterals(_ text: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for ch in extractOrderedKanjiSequence(text) {
            if seen.insert(ch).inserted {
                result.append(ch)
            }
        }
        return result
    }

    /// Extracts Kanji characters in order, expanding iteration mark `々` to the preceding Kanji.
    private static func extractOrderedKanjiSequence(_ text: String) -> [String] {
        var result: [String] = []
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0xF900...0xFAFF).contains(v) {
                result.append(String(scalar))
            } else if v == 0x3005, let prev = result.last {
                result.append(prev)
            }
        }
        return result
    }
}
