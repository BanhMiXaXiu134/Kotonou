import CoreGraphics
import Foundation

public struct HandwritingSequenceCandidate: Identifiable, Hashable, Sendable {
    public let id: String
    public let text: String
    public let hanViet: String
    public let isMultiChar: Bool
    public let isDictionaryWord: Bool
    public let entry: KanjiEntry?
    public let score: Double

    public init(
        text: String,
        hanViet: String = "",
        isMultiChar: Bool,
        isDictionaryWord: Bool = false,
        entry: KanjiEntry? = nil,
        score: Double = 0.0
    ) {
        self.id = text
        self.text = text
        self.hanViet = hanViet
        self.isMultiChar = isMultiChar
        self.isDictionaryWord = isDictionaryWord
        self.entry = entry
        self.score = score
    }
}

/// Coordinates unified offline Kana + Kanji single-character and continuous side-by-side sequence recognition.
public final class KanjiHandwritingRecognizer: Sendable {
    public static let defaultSampleCount = 16

    /// Kanji-only templates (preserved for Kanji-only callers and unit-test invariants).
    public let allTemplates: [PreparedKanjiTemplate]
    public let kanaTemplates: [PreparedKanjiTemplate]
    public let unifiedTemplates: [PreparedKanjiTemplate]
    public let templatesByStrokeCount: [Int: [PreparedKanjiTemplate]]
    public let unifiedTemplatesByStrokeCount: [Int: [PreparedKanjiTemplate]]

    private let kanjiIndicesByStrokeCount: [Int: [Int]]
    private let unifiedIndicesByStrokeCount: [Int: [Int]]
    private let templatesByLiteral: [String: PreparedKanjiTemplate]

    public init(kanjiEntries: [KanjiEntry], samplesPerStroke _: Int = KanjiHandwritingRecognizer.defaultSampleCount) {
        let builtAll = HandwritingTemplateStore.buildOrLoadTemplates(
            kanjiEntries: kanjiEntries,
            kanaEntries: KanaStrokeData.asKanjiEntries()
        )
        let kanjis = builtAll.filter { !$0.isKana }
        let kanas = builtAll.filter { $0.isKana }

        self.allTemplates = kanjis
        self.kanaTemplates = kanas
        self.unifiedTemplates = builtAll

        var buckets: [Int: [PreparedKanjiTemplate]] = [:]
        var kIdxBuckets: [Int: [Int]] = [:]
        for (idx, tmpl) in kanjis.enumerated() {
            buckets[tmpl.strokeCount, default: []].append(tmpl)
            kIdxBuckets[tmpl.strokeCount, default: []].append(idx)
        }
        self.templatesByStrokeCount = buckets
        self.kanjiIndicesByStrokeCount = kIdxBuckets

        var uBuckets: [Int: [PreparedKanjiTemplate]] = [:]
        var uIdxBuckets: [Int: [Int]] = [:]
        var litMap: [String: PreparedKanjiTemplate] = [:]
        for (idx, tmpl) in builtAll.enumerated() {
            uBuckets[tmpl.strokeCount, default: []].append(tmpl)
            uIdxBuckets[tmpl.strokeCount, default: []].append(idx)
            litMap[tmpl.entry.literal] = tmpl
        }
        self.unifiedTemplatesByStrokeCount = uBuckets
        self.unifiedIndicesByStrokeCount = uIdxBuckets
        self.templatesByLiteral = litMap
    }

    public static func isValidKanjiLiteral(_ literal: String) -> Bool {
        HandwritingTemplateStore.isValidKanjiLiteral(literal)
    }

    public static func load(from database: DictionaryDatabase) async throws -> KanjiHandwritingRecognizer {
        let entries = try await database.fetchAllKanjiWithStrokes()
        return KanjiHandwritingRecognizer(kanjiEntries: entries)
    }

    /// Single-character normalization helper.
    public static func normalizeStrokes(
        _ strokes: [[CGPoint]],
        samplesPerStroke: Int = KanjiHandwritingRecognizer.defaultSampleCount
    ) -> [NormalizedStroke] {
        let normPolys = HandwritingPreprocessor.normalizePolylines(strokes)
        return normPolys.map {
            NormalizedStroke(points: SVGPathParser.resamplePolyline($0, count: samplesPerStroke))
        }
    }

    /// Single-character recognition (`includeKana = false` defaults to pure Kanji to preserve legacy behavior).
    public func recognize(
        userStrokes: [[CGPoint]],
        limit: Int = 12,
        strictStrokeCount: Bool = false,
        includeKana: Bool = false
    ) -> [KanjiEntry] {
        let smoothed = HandwritingPreprocessor.preprocessFingerStrokes(userStrokes)
        guard !smoothed.isEmpty else { return [] }
        let normalizedPolylines = HandwritingPreprocessor.normalizePolylines(smoothed)
        guard !normalizedPolylines.isEmpty else { return [] }

        let pool = includeKana ? unifiedTemplates : allTemplates
        let buckets = includeKana ? unifiedIndicesByStrokeCount : kanjiIndicesByStrokeCount
        return HandwritingScorer.scoreSingleCharacter(
            normalizedPolylines: normalizedPolylines,
            templates: pool,
            indicesByStrokeCount: buckets,
            templatesByLiteral: templatesByLiteral,
            includeKana: includeKana,
            limit: limit,
            strictStrokeCount: strictStrokeCount
        )
    }

    /// Unified Kana + Kanji + continuous side-by-side multi-character sequence recognition with dictionary boosting.
    public func recognizeSequence(
        userStrokes: [[CGPoint]],
        database: DictionaryDatabase? = nil,
        limit: Int = 12,
        strictStrokeCount: Bool = false
    ) async -> [HandwritingSequenceCandidate] {
        let smoothed = HandwritingPreprocessor.preprocessFingerStrokes(userStrokes)
        guard !smoothed.isEmpty else { return [] }

        let clusters = HandwritingPreprocessor.clusterStrokesHorizontally(smoothed)
        if clusters.count <= 1 {
            let entries = recognize(
                userStrokes: smoothed,
                limit: limit,
                strictStrokeCount: strictStrokeCount,
                includeKana: true
            )
            return entries.map { entry in
                HandwritingSequenceCandidate(
                    text: entry.literal,
                    hanViet: entry.hanViet,
                    isMultiChar: false,
                    isDictionaryWord: false,
                    entry: entry
                )
            }
        }

        // Per-cluster top-4 candidates (prioritizing full-size characters) + beam combination
        var perClusterTop: [[KanjiEntry]] = []
        perClusterTop.reserveCapacity(clusters.count)
        for clusterStrokes in clusters {
            if Task.isCancelled { return [] }
            let raw = recognize(
                userStrokes: clusterStrokes,
                limit: 6,
                strictStrokeCount: strictStrokeCount,
                includeKana: true
            )
            let fullSize = raw.filter { !HandwritingTemplateStore.smallKanaSet.contains($0.literal) }
            let smallOnly = raw.filter { HandwritingTemplateStore.smallKanaSet.contains($0.literal) }
            perClusterTop.append(Array((fullSize + smallOnly).prefix(4)))
        }

        if Task.isCancelled { return [] }

        var beams: [(text: String, scoreSum: Double)] = [("", 0.0)]
        for clusterCandidates in perClusterTop {
            guard !clusterCandidates.isEmpty else { continue }
            var nextBeams: [(text: String, scoreSum: Double)] = []
            for (rank, cand) in clusterCandidates.enumerated() {
                let rankContribution = 1.0 / (1.0 + 0.50 * Double(rank))
                for beam in beams {
                    nextBeams.append((beam.text + cand.literal, beam.scoreSum + rankContribution))
                }
            }
            nextBeams.sort { $0.scoreSum > $1.scoreSum }
            beams = Array(nextBeams.prefix(48))
        }

        let clusterDivisor = Double(max(1, clusters.count))
        var multiScored: [String: Double] = [:]
        for b in beams where b.text.count >= 2 {
            let beamScore = 1.85 * (b.scoreSum / clusterDivisor)
            multiScored[b.text] = max(multiScored[b.text] ?? 0, beamScore)
        }

        if Task.isCancelled { return [] }

        // Dictionary lookup boost for real words / common prefixes
        let candidateStrings = Array(multiScored.keys)
        var exactWords = Set<String>()
        var prefixWords = Set<String>()
        if let database, !candidateStrings.isEmpty {
            if let matches = try? await database.existingVocabHeadwordsAndPrefixes(for: candidateStrings) {
                exactWords = matches.exact
                prefixWords = matches.prefix
            }
        }

        var results: [HandwritingSequenceCandidate] = multiScored.map { text, baseScore in
            let isExact = exactWords.contains(text)
            let isPrefix = prefixWords.contains(text)
            let boost = (isExact ? 1.45 : (isPrefix ? 0.60 : 0.0))
            return (
                score: baseScore + boost,
                cand: HandwritingSequenceCandidate(
                    text: text,
                    hanViet: "",
                    isMultiChar: true,
                    isDictionaryWord: isExact || isPrefix,
                    entry: nil
                )
            )
        }
        .sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.cand.text < rhs.cand.text
        }
        .map(\.cand)

        // Append single-char unified fallback if aspect is moderately compact (protects wide Kanji like 明/語)
        let aspect = HandwritingPreprocessor.aspectRatio(of: smoothed)
        if clusters.count == 2 && aspect < 1.55 {
            let singleFallback = recognize(
                userStrokes: smoothed,
                limit: 4,
                strictStrokeCount: strictStrokeCount,
                includeKana: true
            )
            var seen = Set(results.map(\.text))
            for entry in singleFallback where seen.insert(entry.literal).inserted {
                results.append(
                    HandwritingSequenceCandidate(
                        text: entry.literal,
                        hanViet: entry.hanViet,
                        isMultiChar: false,
                        isDictionaryWord: false,
                        entry: entry
                    )
                )
            }
        }

        return Array(results.prefix(limit))
    }
}
