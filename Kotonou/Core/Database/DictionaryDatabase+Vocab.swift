import Foundation
import GRDB

extension DictionaryDatabase {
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

            // Tier 4: unicode61 FTS5 for Vietnamese and Romaji tokens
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

    // MARK: - Detail Relations, Paging & Handwriting / History Helpers

    public func fetchVocab(id: Int64) async throws -> VocabEntry? {
        try await nextQueue().read { db in
            try VocabEntry.fetchOne(db, sql: "SELECT * FROM vocab WHERE id = ?", arguments: [id])
        }
    }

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

    /// Fast lookup checking which candidate strings match an exact vocab entry or a common headword/reading prefix
    /// for boosting valid Japanese words in multi-character handwriting recognition.
    public func existingVocabHeadwordsAndPrefixes(for candidates: [String]) async throws -> (exact: Set<String>, prefix: Set<String>) {
        let unique = Array(Set(candidates.filter { $0.count >= 2 }))
        guard !unique.isEmpty else { return ([], []) }

        return try await nextQueue().read { db in
            var exactSet = Set<String>()
            var prefixSet = Set<String>()

            let chunkSize = 80
            for start in stride(from: 0, to: unique.count, by: chunkSize) {
                let slice = Array(unique[start..<min(start + chunkSize, unique.count)])
                let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ",")
                let exactRows = try Row.fetchAll(
                    db,
                    sql: """
                    SELECT headword, reading FROM vocab
                    WHERE headword IN (\(placeholders)) OR reading IN (\(placeholders))
                    """,
                    arguments: StatementArguments(slice + slice)
                )
                let sliceSet = Set(slice)
                for row in exactRows {
                    let hw: String = row["headword"]
                    let rd: String = row["reading"]
                    if sliceSet.contains(hw) { exactSet.insert(hw) }
                    if sliceSet.contains(rd) { exactSet.insert(rd) }
                }

                for cand in slice where !exactSet.contains(cand) {
                    let pattern = Self.escapeLike(cand) + "%"
                    if let _ = try Int.fetchOne(
                        db,
                        sql: """
                        SELECT 1 FROM vocab
                        WHERE (headword LIKE ? ESCAPE '\\' OR reading LIKE ? ESCAPE '\\')
                        LIMIT 1
                        """,
                        arguments: [pattern, pattern]
                    ) {
                        prefixSet.insert(cand)
                    }
                }
            }

            return (exactSet, prefixSet)
        }
    }

    /// Enriches recent search query strings with headword, Kana reading, vermilion Hán-Việt tag, gloss, and JLPT badge.
    public func fetchRichHistoryPreviews(for queries: [String]) async throws -> [String: RichSearchHistoryPreview] {
        let unique = Array(Set(queries.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }))
        guard !unique.isEmpty else { return [:] }

        return try await nextQueue().read { db in
            var result: [String: RichSearchHistoryPreview] = [:]

            for query in unique {
                if let vocab = try VocabEntry.fetchOne(
                    db,
                    sql: """
                    SELECT * FROM vocab
                    WHERE headword = ? OR reading = ? OR romaji = ?
                    ORDER BY is_common DESC, COALESCE(frequency_rank, 999999) ASC
                    LIMIT 1
                    """,
                    arguments: [query, query, query.lowercased()]
                ) {
                    result[query] = RichSearchHistoryPreview(
                        query: query,
                        headword: vocab.headword,
                        reading: vocab.reading,
                        hanViet: vocab.hanViet,
                        glossVi: vocab.cleanPrimaryGlossVi,
                        jlptLevel: vocab.jlptLevel,
                        selection: .vocab(vocab)
                    )
                    continue
                }

                if query.count == 1,
                   let kanji = try KanjiEntry.fetchOne(
                    db,
                    sql: "SELECT * FROM kanji WHERE literal = ? LIMIT 1",
                    arguments: [query]
                   ) {
                    let reading = (kanji.onyomi + kanji.kunyomi).prefix(2).joined(separator: " · ")
                    result[query] = RichSearchHistoryPreview(
                        query: query,
                        headword: kanji.literal,
                        reading: reading,
                        hanViet: kanji.hanViet,
                        glossVi: kanji.cleanMeaningVi,
                        jlptLevel: kanji.jlptLevel,
                        selection: .kanji(kanji)
                    )
                    continue
                }

                let likePattern = Self.escapeLike(query) + "%"
                if let prefixVocab = try VocabEntry.fetchOne(
                    db,
                    sql: """
                    SELECT * FROM vocab
                    WHERE headword LIKE ? ESCAPE '\\' OR reading LIKE ? ESCAPE '\\'
                    ORDER BY is_common DESC, COALESCE(frequency_rank, 999999) ASC
                    LIMIT 1
                    """,
                    arguments: [likePattern, likePattern]
                ) {
                    result[query] = RichSearchHistoryPreview(
                        query: query,
                        headword: prefixVocab.headword,
                        reading: prefixVocab.reading,
                        hanViet: prefixVocab.hanViet,
                        glossVi: prefixVocab.cleanPrimaryGlossVi,
                        jlptLevel: prefixVocab.jlptLevel,
                        selection: .vocab(prefixVocab)
                    )
                }
            }

            return result
        }
    }
}
