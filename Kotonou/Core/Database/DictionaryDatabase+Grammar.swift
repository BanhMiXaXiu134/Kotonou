import Foundation
import GRDB

extension DictionaryDatabase {
    // MARK: - Grammar Search & Helpers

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

    public func fetchGrammar(id: Int64) async throws -> GrammarEntry? {
        try await nextQueue().read { db in
            try GrammarEntry.fetchOne(db, sql: "SELECT * FROM grammar WHERE id = ?", arguments: [id])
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
}
