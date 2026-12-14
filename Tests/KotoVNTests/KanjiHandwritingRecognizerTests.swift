import CoreGraphics
import Testing
#if SWIFT_PACKAGE
@testable import KotoVNKit
#else
@testable import KotoVN
#endif

@Suite("KanjiHandwritingRecognizer Tests")
struct KanjiHandwritingRecognizerTests {
    private static let testKanjiLiterals = [
        "女", "日", "木", "人", "水", "火", "山", "川", "学", "見", "合", "愛"
    ]

    /// Deterministic PRNG so jittered drawing tests are 100% reproducible.
    private struct DeterministicRNG {
        private var state: UInt64

        init(seed: UInt64) {
            self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
        }

        mutating func nextUnit() -> CGFloat {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            let norm = Double(state & 0xFFFF_FFFF) / Double(0xFFFF_FFFF)
            return CGFloat(norm * 2.0 - 1.0)
        }
    }

    private func synthesizeDrawing(
        strokePaths: [String],
        scale: CGFloat,
        offset: CGPoint,
        jitterAmplitude: CGFloat,
        seed: UInt64
    ) -> [[CGPoint]] {
        var rng = DeterministicRNG(seed: seed)
        return strokePaths.map { d in
            let pts = SVGPathParser.samplePoints(d, count: 20)
            return pts.map { p in
                CGPoint(
                    x: p.x * scale + offset.x + rng.nextUnit() * jitterAmplitude,
                    y: p.y * scale + offset.y + rng.nextUnit() * jitterAmplitude
                )
            }
        }
    }

    @Test("Clean and lightly jittered scaled/offset drawings for 12 core Kanji rank #1")
    func coreTwelveKanjiRankFirst() async throws {
        let db = try DictionaryDatabase.openBundled()
        let recognizer = try await KanjiHandwritingRecognizer.load(from: db)

        for (idx, literal) in Self.testKanjiLiterals.enumerated() {
            let entry = try await db.searchKanji(query: literal, limit: 1).first
            #expect(entry?.literal == literal, "Expected KanjiVG entry for \(literal)")
            guard let entry else { continue }

            let cleanScaled = synthesizeDrawing(
                strokePaths: entry.strokePaths,
                scale: 2.4,
                offset: CGPoint(x: 24, y: 18),
                jitterAmplitude: 3.0,
                seed: UInt64(100 + idx)
            )
            let results = recognizer.recognize(userStrokes: cleanScaled, limit: 10)
            #expect(
                results.first?.literal == literal,
                "Expected #1 for '\(literal)', got \(results.prefix(5).map(\.literal))"
            )
        }
    }

    @Test("Noisier drawings for all 12 Kanji appear within Top-3")
    func noisyTwelveKanjiInTopThree() async throws {
        let db = try DictionaryDatabase.openBundled()
        let recognizer = try await KanjiHandwritingRecognizer.load(from: db)

        for (idx, literal) in Self.testKanjiLiterals.enumerated() {
            guard let entry = try await db.searchKanji(query: literal, limit: 1).first else {
                Issue.record("Missing \(literal)")
                continue
            }

            let noisyStrokes = synthesizeDrawing(
                strokePaths: entry.strokePaths,
                scale: 2.1,
                offset: CGPoint(x: 42, y: 36),
                jitterAmplitude: 9.5,
                seed: UInt64(500 + idx)
            )
            let results = recognizer.recognize(userStrokes: noisyStrokes, limit: 10)
            let top3 = results.prefix(3).map(\.literal)
            #expect(
                top3.contains(literal),
                "Expected '\(literal)' in Top-3 for noisy input, got \(top3)"
            )
        }
    }

    @Test("3-stroke 女 ranks #1 and excludes 1-stroke or non-Kanji noise in Top-5")
    func threeStrokeOnnaRejectsOneStrokeAndNoise() async throws {
        let db = try DictionaryDatabase.openBundled()
        let recognizer = try await KanjiHandwritingRecognizer.load(from: db)

        let onnaStrokes: [[CGPoint]] = [
            [
                CGPoint(x: 135, y: 45),
                CGPoint(x: 112, y: 110),
                CGPoint(x: 92, y: 165),
                CGPoint(x: 148, y: 192),
                CGPoint(x: 205, y: 225)
            ],
            [
                CGPoint(x: 192, y: 102),
                CGPoint(x: 175, y: 158),
                CGPoint(x: 138, y: 208),
                CGPoint(x: 82, y: 245)
            ],
            [
                CGPoint(x: 46, y: 122),
                CGPoint(x: 148, y: 112),
                CGPoint(x: 256, y: 104)
            ]
        ]

        let candidates = recognizer.recognize(userStrokes: onnaStrokes, limit: 12)
        let top5 = Array(candidates.prefix(5).map(\.literal))
        #expect(top5.first == "女", "Expected '女' #1, got \(top5)")

        let forbidden = Set(["之", "乙", "々", "フ", "し", "刁", "丁", "乃"])
        for bad in top5 {
            #expect(!forbidden.contains(bad), "Forbidden char '\(bad)' leaked into Top-5 for 3-stroke 女: \(top5)")
        }
    }

    @Test("Beginner-proof wrong-stroke-count drawings (口 in 1 stroke, 日 in 2 strokes, 木 in 3 strokes)")
    func beginnerWrongStrokeCountsRecognizedInTopThree() async throws {
        let db = try DictionaryDatabase.openBundled()
        let recognizer = try await KanjiHandwritingRecognizer.load(from: db)

        // 1. 口 (3 strokes) drawn as 1 continuous closed rectangle
        let kuchiOneStroke: [[CGPoint]] = [[
            CGPoint(x: 70, y: 75),
            CGPoint(x: 230, y: 75),
            CGPoint(x: 225, y: 225),
            CGPoint(x: 75, y: 225),
            CGPoint(x: 70, y: 75)
        ]]
        let kuchiTop3 = recognizer.recognize(userStrokes: kuchiOneStroke, limit: 10).prefix(3).map(\.literal)
        #expect(kuchiTop3.contains("口"), "1-stroke 口 should appear in Top-3, got \(kuchiTop3)")

        // 2. 日 (4 strokes) drawn as 2 strokes (continuous outer rectangle + inner middle horizontal bar)
        let hiTwoStrokes: [[CGPoint]] = [
            [
                CGPoint(x: 85, y: 45),
                CGPoint(x: 215, y: 45),
                CGPoint(x: 215, y: 255),
                CGPoint(x: 85, y: 255),
                CGPoint(x: 85, y: 45)
            ],
            [
                CGPoint(x: 90, y: 150),
                CGPoint(x: 210, y: 150)
            ]
        ]
        let hiTop3 = recognizer.recognize(userStrokes: hiTwoStrokes, limit: 10).prefix(3).map(\.literal)
        #expect(hiTop3.contains("日"), "2-stroke 日 should appear in Top-3, got \(hiTop3)")

        // 3. 木 (4 strokes) drawn in 3 merged strokes (horizontal, vertical, merged left+right legs)
        let kiThreeStrokes: [[CGPoint]] = [
            [CGPoint(x: 50, y: 105), CGPoint(x: 250, y: 105)],
            [CGPoint(x: 150, y: 36), CGPoint(x: 150, y: 268)],
            [CGPoint(x: 55, y: 225), CGPoint(x: 150, y: 112), CGPoint(x: 245, y: 225)]
        ]
        let kiTop3 = recognizer.recognize(userStrokes: kiThreeStrokes, limit: 10).prefix(3).map(\.literal)
        #expect(kiTop3.contains("木"), "3-stroke 木 should appear in Top-3, got \(kiTop3)")
    }

    @Test("Non-Kanji characters like 々 and kana are never included in templates")
    func nonKanjiExcludedFromTemplates() async throws {
        let db = try DictionaryDatabase.openBundled()
        let recognizer = try await KanjiHandwritingRecognizer.load(from: db)

        for tmpl in recognizer.allTemplates {
            #expect(KanjiHandwritingRecognizer.isValidKanjiLiteral(tmpl.entry.literal))
            #expect(tmpl.entry.literal != "々")
        }
    }

    @Test("Complex & similar-structure Kanji (金, 全, 会, 今, 合, 食, 語, 漢) recognize accurately with human imperfections")
    func complexSimilarStructureKanjiRecognition() async throws {
        let db = try DictionaryDatabase.openBundled()
        let recognizer = try await KanjiHandwritingRecognizer.load(from: db)

        let complexLiterals = ["金", "全", "会", "今", "合", "食", "語", "漢"]
        var entriesByLiteral: [String: KanjiEntry] = [:]

        for (idx, literal) in complexLiterals.enumerated() {
            guard let entry = try await db.searchKanji(query: literal, limit: 1).first,
                  entry.literal == literal else {
                Issue.record("Missing KanjiVG entry for \(literal)")
                continue
            }
            entriesByLiteral[literal] = entry

            // Clean scaled drawing -> #1
            let clean = synthesizeDrawing(
                strokePaths: entry.strokePaths,
                scale: 2.6,
                offset: CGPoint(x: 18, y: 16),
                jitterAmplitude: 2.8,
                seed: UInt64(900 + idx)
            )
            let cleanResults = recognizer.recognize(userStrokes: clean, limit: 10).map(\.literal)
            #expect(cleanResults.first == literal, "Expected #1 for clean '\(literal)', got \(cleanResults.prefix(5))")

            // Noisier drawing -> Top-2
            let noisy = synthesizeDrawing(
                strokePaths: entry.strokePaths,
                scale: 2.3,
                offset: CGPoint(x: 34, y: 28),
                jitterAmplitude: 7.5,
                seed: UInt64(1200 + idx)
            )
            let noisyTop2 = Array(recognizer.recognize(userStrokes: noisy, limit: 10).prefix(2).map(\.literal))
            #expect(noisyTop2.contains(literal), "Expected '\(literal)' in Top-2 for noisy input, got \(noisyTop2)")
        }

        // Swapped stroke order + jitter for 金 (vertical central bar drawn before horizontal bars)
        if let kin = entriesByLiteral["金"], kin.strokePaths.count == 8 {
            var swappedPaths = kin.strokePaths
            // Swap stroke 4 (vertical center bar) ahead of stroke 2 & 3 (two middle horizontal bars)
            swappedPaths.swapAt(2, 4)
            swappedPaths.swapAt(3, 4)
            let swappedKin = synthesizeDrawing(
                strokePaths: swappedPaths,
                scale: 2.4,
                offset: CGPoint(x: 26, y: 22),
                jitterAmplitude: 4.5,
                seed: 2026
            )
            let kinTop2 = Array(recognizer.recognize(userStrokes: swappedKin, limit: 10).prefix(2).map(\.literal))
            #expect(kinTop2.contains("金"), "Swapped-order 金 should appear in Top-2, got \(kinTop2)")
        }

        // Merged roof strokes for 全 (5 strokes instead of 6: left + right roof drawn in 1 continuous stroke)
        if let zen = entriesByLiteral["全"], zen.strokePaths.count == 6 {
            let roofLeft = SVGPathParser.samplePoints(zen.strokePaths[0], count: 16)
            let roofRight = SVGPathParser.samplePoints(zen.strokePaths[1], count: 16)
            let mergedRoof = Array(roofLeft.reversed()) + roofRight
            let rest = zen.strokePaths.dropFirst(2).map { SVGPathParser.samplePoints($0, count: 18) }
            let mergedZenRaw = ([mergedRoof] + rest).map { stroke in
                stroke.map { CGPoint(x: $0.x * 2.5 + 22, y: $0.y * 2.5 + 20) }
            }
            let zenTop2 = Array(recognizer.recognize(userStrokes: mergedZenRaw, limit: 10).prefix(2).map(\.literal))
            #expect(zenTop2.contains("全"), "Merged-roof 5-stroke 全 should appear in Top-2, got \(zenTop2)")
        }

        // Mutual disambiguation: 金 vs 全
        if let kin = entriesByLiteral["金"], let zen = entriesByLiteral["全"] {
            let kinDraw = synthesizeDrawing(strokePaths: kin.strokePaths, scale: 2.5, offset: CGPoint(x: 20, y: 20), jitterAmplitude: 3.5, seed: 3001)
            let kinRanked = recognizer.recognize(userStrokes: kinDraw, limit: 20).map(\.literal)
            let kinPos = kinRanked.firstIndex(of: "金") ?? 99
            let zenPosInKin = kinRanked.firstIndex(of: "全") ?? 99
            #expect(kinPos < zenPosInKin, "Drawing 金 must rank 金 (\(kinPos)) strictly above 全 (\(zenPosInKin))")

            let zenDraw = synthesizeDrawing(strokePaths: zen.strokePaths, scale: 2.5, offset: CGPoint(x: 20, y: 20), jitterAmplitude: 3.5, seed: 3002)
            let zenRanked = recognizer.recognize(userStrokes: zenDraw, limit: 20).map(\.literal)
            let zenPos = zenRanked.firstIndex(of: "全") ?? 99
            let kinPosInZen = zenRanked.firstIndex(of: "金") ?? 99
            #expect(zenPos < kinPosInZen, "Drawing 全 must rank 全 (\(zenPos)) strictly above 金 (\(kinPosInZen))")
        }
    }
}
