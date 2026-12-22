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

    /// Retrieves up to `limit` (default 6) ranked, deduplicated example sentences for a `VocabEntry`
    /// by combining `vocab_example_links` with conjugated/stem trigram + LIKE matching, prioritizing
    /// Vietnamese-translated sentences of learner-friendly length (`8...45` characters).
    public func fetchExamples(forVocab entry: VocabEntry, limit rawLimit: Int = 6) async throws -> [ExampleSentence] {
        let limit = min(max(1, rawLimit), 20)
        let poolTarget = max(limit * 3, 18)

        let headword = entry.headword.trimmingCharacters(in: .whitespacesAndNewlines)
        let reading = entry.reading.trimmingCharacters(in: .whitespacesAndNewlines)

        let conjugatedForms = ConjugationEngine.conjugate(entry: entry)
        var exactAndConjugatedForms: [String] = []
        var stemFallbackTerms: [String] = []

        if !headword.isEmpty {
            exactAndConjugatedForms.append(headword)
        }
        for form in conjugatedForms {
            let s = form.surface.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.count >= 2 && !exactAndConjugatedForms.contains(s) {
                exactAndConjugatedForms.append(s)
            }
        }
        // Extract Kanji-anchored stem for verbs/i-adjectives (e.g. "食べ" for "食べる", "新し" for "新しい")
        if !conjugatedForms.isEmpty, headword.count >= 2 {
            let stem = String(headword.dropLast())
            if stem.count >= 2, JapaneseCharacterClassifier.containsKanji(stem) {
                stemFallbackTerms.append(stem)
            }
        }
        if !reading.isEmpty && (!JapaneseCharacterClassifier.containsKanji(headword) || reading.count >= 3) {
            if !exactAndConjugatedForms.contains(reading) {
                stemFallbackTerms.append(reading)
            }
        }

        let exactForms = exactAndConjugatedForms
        let stemTerms = stemFallbackTerms

        return try await nextQueue().read { db in
            try Task.checkCancellation()

            var linkedIDs = Set<Int64>()
            var candidatesByID: [Int64: ExampleSentence] = [:]

            let linkedRows = try ExampleSentence.fetchAll(
                db,
                sql: """
                SELECT e.*
                FROM vocab_example_links l
                JOIN examples e ON e.id = l.example_id
                WHERE l.vocab_id = ?
                ORDER BY e.id ASC
                LIMIT ?
                """,
                arguments: [entry.id, poolTarget]
            )
            for row in linkedRows {
                linkedIDs.insert(row.id)
                candidatesByID[row.id] = row
            }

            if candidatesByID.count < limit * 2 {
                let searchTerms = (exactForms + stemTerms).prefix(10)
                for term in searchTerms {
                    try Task.checkCancellation()
                    if term.count >= 3 {
                        let trigram = Self.buildTrigramQuery(term)
                        guard !trigram.isEmpty else { continue }
                        let rows = try ExampleSentence.fetchAll(
                            db,
                            sql: """
                            SELECT e.*
                            FROM examples_trigram_fts f
                            JOIN examples e ON e.id = f.rowid
                            WHERE examples_trigram_fts MATCH ?
                            LIMIT 16
                            """,
                            arguments: [trigram]
                        )
                        for row in rows where candidatesByID[row.id] == nil {
                            candidatesByID[row.id] = row
                        }
                    } else if term.count == 2 && JapaneseCharacterClassifier.containsKanji(term) {
                        let pattern = "%" + Self.escapeLike(term) + "%"
                        let rows = try ExampleSentence.fetchAll(
                            db,
                            sql: """
                            SELECT * FROM examples
                            WHERE jp_text LIKE ? ESCAPE '\\'
                            LIMIT 16
                            """,
                            arguments: [pattern]
                        )
                        for row in rows where candidatesByID[row.id] == nil {
                            candidatesByID[row.id] = row
                        }
                    }
                    if candidatesByID.count >= poolTarget {
                        break
                    }
                }
            }

            // Deduplicate identical Japanese sentences and score for learner usefulness.
            var dedupedBySurface: [String: (score: Int, sentence: ExampleSentence)] = [:]
            for ex in candidatesByID.values {
                let jp = ex.jpText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !jp.isEmpty else { continue }

                let viClean = ex.viText.trimmingCharacters(in: .whitespacesAndNewlines)
                let hasVietnamese = !viClean.isEmpty && !viClean.hasPrefix("[EN]")
                let isLinked = linkedIDs.contains(ex.id)
                let matchesExactOrConj = exactForms.contains { jp.contains($0) }
                let len = jp.count

                var score = 0
                if hasVietnamese { score += 1000 }
                if isLinked { score += 400 }
                if matchesExactOrConj { score += 250 } else { score += 60 }
                if (8...45).contains(len) {
                    score += 120
                } else if (4...60).contains(len) {
                    score += 50
                } else if len > 65 {
                    score -= 40
                }

                if let existing = dedupedBySurface[jp] {
                    if score > existing.score {
                        dedupedBySurface[jp] = (score, ex)
                    }
                } else {
                    dedupedBySurface[jp] = (score, ex)
                }
            }

            let sortedPool = dedupedBySurface.values.sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.sentence.id < rhs.sentence.id
            }

            // Pick top diverse examples (softly penalizing identical opening prefixes).
            var picked: [ExampleSentence] = []
            var overflow: [ExampleSentence] = []
            var seenPrefixes = Set<String>()

            for item in sortedPool {
                let prefix = String(item.sentence.jpText.prefix(3))
                if seenPrefixes.insert(prefix).inserted || picked.count >= limit {
                    picked.append(item.sentence)
                    if picked.count == limit { break }
                } else {
                    overflow.append(item.sentence)
                }
            }
            if picked.count < limit {
                for extra in overflow {
                    picked.append(extra)
                    if picked.count == limit { break }
                }
            }

            return picked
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

    /// Read-only pool of common Vietnamese-glossed vocabulary entries (preferring those with Vietnamese examples)
    /// for calm daily discovery notifications.
    public func fetchNotificationVocabPool(limit rawLimit: Int = 60) async throws -> [(vocab: VocabEntry, example: ExampleSentence?)] {
        let limit = min(max(1, rawLimit), 120)
        return try await nextQueue().read { db in
            let rows = try VocabEntry.fetchAll(
                db,
                sql: """
                SELECT v.* FROM vocab v
                WHERE v.is_common = 1
                  AND v.primary_gloss_vi != ''
                  AND v.primary_gloss_vi NOT LIKE '[EN]%'
                ORDER BY
                    CASE WHEN EXISTS (
                        SELECT 1 FROM vocab_example_links l
                        JOIN examples e ON e.id = l.example_id
                        WHERE l.vocab_id = v.id
                          AND e.vi_text != ''
                          AND e.vi_text NOT LIKE '[EN]%'
                    ) THEN 0 ELSE 1 END ASC,
                    RANDOM()
                LIMIT ?
                """,
                arguments: [limit]
            )
            var results: [(vocab: VocabEntry, example: ExampleSentence?)] = []
            results.reserveCapacity(rows.count)
            for vocab in rows {
                let example = try ExampleSentence.fetchOne(
                    db,
                    sql: """
                    SELECT e.* FROM vocab_example_links l
                    JOIN examples e ON e.id = l.example_id
                    WHERE l.vocab_id = ?
                      AND e.vi_text != ''
                      AND e.vi_text NOT LIKE '[EN]%'
                    ORDER BY LENGTH(e.jp_text) ASC
                    LIMIT 1
                    """,
                    arguments: [vocab.id]
                )
                results.append((vocab, example))
            }
            return results
        }
    }
}
