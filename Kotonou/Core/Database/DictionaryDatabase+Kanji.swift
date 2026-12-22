import Foundation
import GRDB

extension DictionaryDatabase {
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

    // MARK: - Kanji Relations, Paging & Quiz Pools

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
    public func fetchHanVietByHeadword(for headwords: [String]) async throws -> [String: String] {
        let uniqueWords = Array(Set(headwords)).filter { !$0.isEmpty }
        guard !uniqueWords.isEmpty else { return [:] }

        return try await nextQueue().read { db in
            var output: [String: String] = [:]
            let chunkSize = 180

            for start in stride(from: 0, to: uniqueWords.count, by: chunkSize) {
                let slice = Array(uniqueWords[start..<min(start + chunkSize, uniqueWords.count)])
                let wordPlaceholders = Array(repeating: "?", count: slice.count).joined(separator: ",")
                let vocabRows = try Row.fetchAll(
                    db,
                    sql: """
                    SELECT headword, han_viet
                    FROM vocab
                    WHERE headword IN (\(wordPlaceholders)) AND han_viet != ''
                    ORDER BY is_common DESC, COALESCE(frequency_rank, 999999) ASC
                    """,
                    arguments: StatementArguments(slice)
                )
                for row in vocabRows {
                    let hw: String = row["headword"]
                    let hv: String = row["han_viet"]
                    if output[hw] == nil && !hv.isEmpty {
                        output[hw] = hv
                    }
                }
            }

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
            var charMap: [String: String] = [:]
            for start in stride(from: 0, to: charList.count, by: chunkSize) {
                let slice = Array(charList[start..<min(start + chunkSize, charList.count)])
                let charPlaceholders = Array(repeating: "?", count: slice.count).joined(separator: ",")
                let kanjiRows = try Row.fetchAll(
                    db,
                    sql: "SELECT literal, han_viet FROM kanji WHERE literal IN (\(charPlaceholders)) AND han_viet != ''",
                    arguments: StatementArguments(slice)
                )
                for row in kanjiRows {
                    let lit: String = row["literal"]
                    let hv: String = row["han_viet"]
                    let primary = hv.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !primary.isEmpty {
                        charMap[lit] = primary
                    }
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

    /// Fetches a rich, clean pool of Joyo Kanji prioritized by `preferredLiterals`, target JLPT level,
    /// and high-frequency Joyo characters for the Daily Kanji Multiple-Choice Quiz.
    public func fetchKanjiForQuiz(
        targetJLPT: Int,
        preferredLiterals: [String] = [],
        limit rawLimit: Int = 90
    ) async throws -> [KanjiEntry] {
        let limit = min(max(12, rawLimit), 200)
        return try await nextQueue().read { db in
            var seen = Set<String>()
            var pool: [KanjiEntry] = []

            let cleanedPreferred = Array(Set(preferredLiterals.filter { $0.count == 1 })).prefix(30)
            if !cleanedPreferred.isEmpty {
                let placeholders = Array(repeating: "?", count: cleanedPreferred.count).joined(separator: ",")
                let prefRows = try KanjiEntry.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM kanji
                    WHERE literal IN (\(placeholders))
                      AND han_viet != ''
                      AND meaning_vi NOT LIKE '[EN]%'
                      AND meaning_vi != ''
                    """,
                    arguments: StatementArguments(Array(cleanedPreferred))
                )
                for row in prefRows where seen.insert(row.literal).inserted {
                    pool.append(row)
                }
            }

            let targetRows = try KanjiEntry.fetchAll(
                db,
                sql: """
                SELECT * FROM kanji
                WHERE jlpt_level = ?
                  AND han_viet != ''
                  AND meaning_vi NOT LIKE '[EN]%'
                  AND meaning_vi != ''
                ORDER BY COALESCE(frequency_rank, 999999) ASC, id ASC
                LIMIT ?
                """,
                arguments: [targetJLPT, limit]
            )
            for row in targetRows where seen.insert(row.literal).inserted {
                pool.append(row)
            }

            if pool.count < limit {
                let remaining = limit - pool.count
                let joyoRows = try KanjiEntry.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM kanji
                    WHERE grade IN (1,2,3,4,5,6,8)
                      AND han_viet != ''
                      AND meaning_vi NOT LIKE '[EN]%'
                      AND meaning_vi != ''
                    ORDER BY COALESCE(frequency_rank, 999999) ASC, id ASC
                    LIMIT ?
                    """,
                    arguments: [remaining * 2]
                )
                for row in joyoRows where seen.insert(row.literal).inserted {
                    pool.append(row)
                    if pool.count >= limit { break }
                }
            }

            return pool
        }
    }

    /// Returns distinct radicals ordered by frequency so Handwriting / Explorer pickers stay fast.
    public func fetchRadicalsSummary(limit rawLimit: Int = 60) async throws -> [(char: String, count: Int)] {
        let limit = min(max(10, rawLimit), 214)
        return try await nextQueue().read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT radical_char, COUNT(*) AS cnt
                FROM kanji
                WHERE radical_char IS NOT NULL AND radical_char != ''
                GROUP BY radical_char
                ORDER BY cnt DESC, radical_char ASC
                LIMIT ?
                """,
                arguments: [limit]
            )
            return rows.compactMap { row in
                guard let ch: String = row["radical_char"], !ch.isEmpty else { return nil }
                let count: Int = row["cnt"]
                return (char: ch, count: count)
            }
        }
    }

    /// Fetches Kanji belonging to a specific radical ordered by frequency/stroke count.
    public func fetchKanji(radicalChar: String, limit rawLimit: Int = 48) async throws -> [KanjiEntry] {
        let limit = min(max(8, rawLimit), 120)
        return try await nextQueue().read { db in
            try KanjiEntry.fetchAll(
                db,
                sql: """
                SELECT * FROM kanji
                WHERE radical_char = ?
                ORDER BY COALESCE(jlpt_level, 0) DESC, COALESCE(frequency_rank, 999999) ASC, stroke_count ASC
                LIMIT ?
                """,
                arguments: [radicalChar, limit]
            )
        }
    }
}
