import Foundation
import GRDB

extension DictionaryDatabase {
    // MARK: - Examples Search & Relations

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
}
