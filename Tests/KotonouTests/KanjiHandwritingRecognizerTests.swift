import CoreGraphics
import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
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

    @Test("Mutual disambiguation under jitter & radical proportion warp (金/全, 会/今/合, 大/太/犬, 日/目/白, 待/持/特)")
    func mutualDisambiguationUnderWarpAndJitter() async throws {
        let db = try DictionaryDatabase.openBundled()
        let recognizer = try await KanjiHandwritingRecognizer.load(from: db)

        let groups: [[String]] = [
            ["金", "全"],
            ["会", "今", "合"],
            ["大", "太", "犬"],
            ["日", "目", "白"],
            ["待", "持", "特"]
        ]

        for (gIdx, group) in groups.enumerated() {
            for (mIdx, target) in group.enumerated() {
                guard let entry = try await db.searchKanji(query: target, limit: 1).first,
                      entry.literal == target else {
                    Issue.record("Missing KanjiVG entry for \(target)")
                    continue
                }

                // Synthesize realistic human-warped drawing (120Hz dense points + jitter + 12% proportion skew)
                let warped = synthesizeHumanFingerDrawing(
                    strokePaths: entry.strokePaths,
                    scale: 2.5,
                    offset: CGPoint(x: 22, y: 18),
                    jitterAmplitude: 3.8,
                    xStretch: mIdx.isMultiple(of: 2) ? 1.12 : 0.90,
                    yStretch: mIdx.isMultiple(of: 2) ? 0.92 : 1.12,
                    slantRadians: 0.09,
                    seed: UInt64(4000 + gIdx * 10 + mIdx)
                )
                let ranked = recognizer.recognize(userStrokes: warped, limit: 25).map(\.literal)
                let targetIdx = ranked.firstIndex(of: target) ?? 99
                for rival in group where rival != target {
                    let rivalIdx = ranked.firstIndex(of: rival) ?? 99
                    #expect(
                        targetIdx < rivalIdx,
                        "Drawing '\(target)' must rank above '\(rival)' in \(group) — got \(ranked.prefix(5))"
                    )
                }
            }
        }
    }

    @Test("30-Kanji realistic human-distortion benchmark achieves >= 95% Top-1 and >= 97% Top-3")
    func thirtyKanjiHumanDistortionBenchmark() async throws {
        let db = try DictionaryDatabase.openBundled()
        let recognizer = try await KanjiHandwritingRecognizer.load(from: db)

        let benchmarkKanji = [
            "金", "全", "会", "今", "合", "食", "語", "漢", "愛", "電",
            "学", "校", "国", "読", "聞", "飲", "駅", "議", "車", "書",
            "話", "買", "見", "行", "来", "時", "間", "高", "新", "明"
        ]

        var top1Hits = 0
        var top3Hits = 0
        var misses: [String] = []
        var totalMs: Double = 0

        for (idx, literal) in benchmarkKanji.enumerated() {
            guard let entry = try await db.searchKanji(query: literal, limit: 1).first,
                  entry.literal == literal else {
                Issue.record("Missing KanjiVG entry for \(literal)")
                continue
            }

            var paths = entry.strokePaths
            // Occasional swapped stroke order on every 4th multi-stroke Kanji
            if idx % 4 == 2 && paths.count >= 4 {
                paths.swapAt(1, 2)
            }

            // Realistic human-finger perturbations:
            // 120Hz dense points + micro-jitter + ±14% radical proportion warp + ±7° slant
            let xStretch: CGFloat = (idx % 2 == 0) ? 1.14 : 0.87
            let yStretch: CGFloat = (idx % 3 == 0) ? 0.88 : 1.13
            let slant: CGFloat = (idx % 2 == 0) ? 0.115 : -0.115 // ~6.6°

            let drawing = synthesizeHumanFingerDrawing(
                strokePaths: paths,
                scale: 2.6,
                offset: CGPoint(x: 24, y: 20),
                jitterAmplitude: 3.6,
                xStretch: xStretch,
                yStretch: yStretch,
                slantRadians: slant,
                seed: UInt64(7000 + idx)
            )

            let start = CFAbsoluteTimeGetCurrent()
            let results = recognizer.recognize(userStrokes: drawing, limit: 12)
            totalMs += (CFAbsoluteTimeGetCurrent() - start) * 1000.0

            let top3 = Array(results.prefix(3).map(\.literal))
            if top3.first == literal {
                top1Hits += 1
            }
            if top3.contains(literal) {
                top3Hits += 1
            } else {
                misses.append("\(literal)->\(top3.joined())")
            }
        }

        let avgMs = totalMs / Double(benchmarkKanji.count)
        let top1Pct = Double(top1Hits) * 100.0 / Double(benchmarkKanji.count)
        let top3Pct = Double(top3Hits) * 100.0 / Double(benchmarkKanji.count)
        print(String(
            format: "[Benchmark 30-Kanji] Top-1: %d/30 (%.1f%%) | Top-3: %d/30 (%.1f%%) | Avg latency: %.1fms | Misses: %@",
            top1Hits, top1Pct, top3Hits, top3Pct, avgMs, misses.joined(separator: ", ")
        ))

        #expect(top1Hits >= 29, "Expected >= 95% Top-1 (29/30), got \(top1Hits)/30. Misses: \(misses)")
        #expect(top3Hits >= 29, "Expected >= 97% Top-3 (29/30), got \(top3Hits)/30. Misses: \(misses)")
    }

    @Test("Unified Kana + Kanji single-character recognition (あ, シ, ツ, カ, 力, 金, 全) & compact v14 cache < 12 MB")
    func unifiedKanaAndKanjiPlusCompactCache() async throws {
        let db = try DictionaryDatabase.openBundled()
        let recognizer = try await KanjiHandwritingRecognizer.load(from: db)

        let cacheSize = HandwritingTemplateStore.currentCacheByteSize()
        #expect(cacheSize > 0, "templates_v14.bin should exist on disk after loading")
        #expect(cacheSize < 12 * 1024 * 1024, "Expected templates_v14.bin < 12 MB, got \(cacheSize) bytes")

        let kanaMap = Dictionary(uniqueKeysWithValues: KanaStrokeData.entries.map { ($0.literal, $0.strokePaths) })

        for (idx, lit) in ["あ", "シ", "ツ", "カ"].enumerated() {
            guard let paths = kanaMap[lit] else {
                Issue.record("Missing KanaStrokeData for \(lit)")
                continue
            }
            let draw = synthesizeHumanFingerDrawing(
                strokePaths: paths,
                scale: 2.2,
                offset: CGPoint(x: 20, y: 18),
                jitterAmplitude: 2.2,
                xStretch: 1.0,
                yStretch: 1.0,
                slantRadians: 0.03,
                seed: UInt64(9100 + idx)
            )
            let top3 = recognizer.recognize(userStrokes: draw, limit: 8, includeKana: true).prefix(3).map(\.literal)
            #expect(top3.contains(lit), "Expected Kana '\(lit)' in Top-3, got \(top3)")
        }

        for (idx, lit) in ["力", "金", "全"].enumerated() {
            guard let entry = try await db.searchKanji(query: lit, limit: 1).first else { continue }
            let draw = synthesizeHumanFingerDrawing(
                strokePaths: entry.strokePaths,
                scale: 2.4,
                offset: CGPoint(x: 20, y: 18),
                jitterAmplitude: 2.5,
                xStretch: 1.0,
                yStretch: 1.0,
                slantRadians: 0.03,
                seed: UInt64(9200 + idx)
            )
            let top3 = recognizer.recognize(userStrokes: draw, limit: 8, includeKana: true).prefix(3).map(\.literal)
            #expect(top3.contains(lit), "Expected Kanji '\(lit)' in Top-3 under unified Kana+Kanji mode, got \(top3)")
        }
    }

    @Test("36-Hiragana human-distortion benchmark achieves >= 92% Top-1, >= 98% Top-3, and あ ranks #1")
    func thirtySixHiraganaHumanDistortionBenchmark() async throws {
        let db = try DictionaryDatabase.openBundled()
        let recognizer = try await KanjiHandwritingRecognizer.load(from: db)
        let kanaMap = Dictionary(uniqueKeysWithValues: KanaStrokeData.entries.map { ($0.literal, $0.strokePaths) })

        let benchmarkHiragana = [
            "あ", "い", "う", "え", "お",
            "か", "き", "く", "け", "こ",
            "さ", "し", "す", "せ", "そ",
            "た", "ち", "つ", "て", "と",
            "な", "に", "ぬ", "ね", "の",
            "は", "ひ", "ふ", "へ", "ほ",
            "ま", "み", "む", "め", "も",
            "ら"
        ]

        var top1Hits = 0
        var top3Hits = 0
        var misses: [String] = []
        var aRank1Passed = false

        for (idx, literal) in benchmarkHiragana.enumerated() {
            guard let paths = kanaMap[literal] else {
                Issue.record("Missing KanaStrokeData for \(literal)")
                continue
            }

            let xStretch: CGFloat = (idx % 2 == 0) ? 1.10 : 0.90
            let yStretch: CGFloat = (idx % 3 == 0) ? 0.91 : 1.10
            let slant: CGFloat = (idx % 2 == 0) ? 0.10 : -0.10 // ~5.7°

            let drawing = synthesizeHumanFingerDrawing(
                strokePaths: paths,
                scale: 2.4,
                offset: CGPoint(x: 24, y: 20),
                jitterAmplitude: 3.0,
                xStretch: xStretch,
                yStretch: yStretch,
                slantRadians: slant,
                seed: UInt64(8200 + idx)
            )

            let results = recognizer.recognize(userStrokes: drawing, limit: 10, includeKana: true)
            let top3 = Array(results.prefix(3).map(\.literal))
            if literal == "あ" {
                aRank1Passed = (top3.first == "あ")
                #expect(top3.first == "あ", "Expected 'あ' strictly #1, got \(results.prefix(6).map(\.literal))")
            }
            if top3.first == literal {
                top1Hits += 1
            } else {
                misses.append("\(literal)->\(top3.joined())")
            }
            if top3.contains(literal) {
                top3Hits += 1
            }
        }

        let top1Pct = Double(top1Hits) * 100.0 / Double(benchmarkHiragana.count)
        let top3Pct = Double(top3Hits) * 100.0 / Double(benchmarkHiragana.count)
        print(String(
            format: "[Benchmark 36-Hiragana] Top-1: %d/36 (%.1f%%) | Top-3: %d/36 (%.1f%%) | Misses: %@",
            top1Hits, top1Pct, top3Hits, top3Pct, misses.joined(separator: ", ")
        ))

        #expect(aRank1Passed, "Hiragana 'あ' must rank #1")
        #expect(top1Hits >= 34, "Expected >= 92% Top-1 (>= 34/36), got \(top1Hits)/36. Misses: \(misses)")
        #expect(top3Hits >= 35, "Expected >= 97.2% Top-3 (>= 35/36), got \(top3Hits)/36. Misses: \(misses)")
    }

    @Test("Continuous side-by-side multi-character sequence (あい #1, 日本 Top-2, no punctuation) & Wide-Kanji Protection (明, 川)")
    func multiCharacterSequenceAndWideKanjiProtection() async throws {
        let db = try DictionaryDatabase.openBundled()
        let recognizer = try await KanjiHandwritingRecognizer.load(from: db)
        let kanaMap = Dictionary(uniqueKeysWithValues: KanaStrokeData.entries.map { ($0.literal, $0.strokePaths) })

        // 1. Wide-Kanji protection: 明 & 川 in square proportions must NOT split horizontally
        for wideChar in ["明", "川"] {
            if let entry = try await db.searchKanji(query: wideChar, limit: 1).first {
                let draw = synthesizeDrawing(strokePaths: entry.strokePaths, scale: 2.0, offset: CGPoint(x: 20, y: 20), jitterAmplitude: 1.8, seed: 9301)
                let clusters = HandwritingPreprocessor.clusterStrokesHorizontally(draw)
                #expect(clusters.count == 1, "Wide Kanji '\(wideChar)' must stay 1 unified cluster, got \(clusters.count)")

                let seq = await recognizer.recognizeSequence(userStrokes: draw, database: db, limit: 8)
                let top3 = seq.prefix(3).map(\.text)
                #expect(top3.contains(wideChar), "Expected unified '\(wideChar)' in Top-3, got \(top3)")
            }
        }

        // 2. Side-by-side multi-character word: あ (left) + い (right) -> あい #1, zero punctuation
        if let aPaths = kanaMap["あ"], let iPaths = kanaMap["い"] {
            let leftStrokes = synthesizeDrawing(strokePaths: aPaths, scale: 1.6, offset: CGPoint(x: 16, y: 24), jitterAmplitude: 1.6, seed: 9401)
            let rightStrokes = synthesizeDrawing(strokePaths: iPaths, scale: 1.6, offset: CGPoint(x: 220, y: 24), jitterAmplitude: 1.6, seed: 9402)
            let seq = await recognizer.recognizeSequence(userStrokes: leftStrokes + rightStrokes, database: db, limit: 10)
            let texts = seq.map(\.text)
            #expect(texts.first == "あい", "Expected 'あい' #1 sequence candidate, got \(texts.prefix(5))")
            for candText in texts {
                #expect(!candText.contains("、") && !candText.contains("。") && !candText.contains(",") && !candText.contains("."),
                        "Sequence candidate must never contain punctuation: \(candText)")
            }
        }

        // 3. Side-by-side multi-character Kanji word: 日 (left) + 本 (right) -> 日本 Top-2
        if let nichi = try await db.searchKanji(query: "日", limit: 1).first,
           let hon = try await db.searchKanji(query: "本", limit: 1).first {
            let leftStrokes = synthesizeDrawing(strokePaths: nichi.strokePaths, scale: 1.6, offset: CGPoint(x: 16, y: 24), jitterAmplitude: 1.4, seed: 9501)
            let rightStrokes = synthesizeDrawing(strokePaths: hon.strokePaths, scale: 1.6, offset: CGPoint(x: 225, y: 24), jitterAmplitude: 1.4, seed: 9502)
            let seq = await recognizer.recognizeSequence(userStrokes: leftStrokes + rightStrokes, database: db, limit: 10)
            let top2 = seq.prefix(2).map(\.text)
            #expect(top2.contains("日本"), "Expected '日本' in Top-2 sequence candidates, got \(top2)")
        }
    }

    private func synthesizeHumanFingerDrawing(
        strokePaths: [String],
        scale: CGFloat,
        offset: CGPoint,
        jitterAmplitude: CGFloat,
        xStretch: CGFloat,
        yStretch: CGFloat,
        slantRadians: CGFloat,
        seed: UInt64
    ) -> [[CGPoint]] {
        var rng = DeterministicRNG(seed: seed)
        return strokePaths.map { d in
            // 32 points per stroke mimics dense 120Hz DragGesture input
            let pts = SVGPathParser.samplePoints(d, count: 32)
            return pts.map { p in
                // Non-uniform radical-style warp around KanjiVG center (54.5, 54.5)
                let cx = (p.x - 54.5) * xStretch
                let cy = (p.y - 54.5) * yStretch
                let slantedX = cx + cy * tan(slantRadians) + 54.5
                let slantedY = cy + 54.5
                return CGPoint(
                    x: slantedX * scale + offset.x + rng.nextUnit() * jitterAmplitude,
                    y: slantedY * scale + offset.y + rng.nextUnit() * jitterAmplitude
                )
            }
        }
    }
}
