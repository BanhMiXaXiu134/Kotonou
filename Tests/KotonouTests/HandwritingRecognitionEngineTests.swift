import CoreGraphics
import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

@Suite("HandwritingRecognitionEngine Actor Tests")
struct HandwritingRecognitionEngineTests {
    private func sampleEntries() -> [KanjiEntry] {
        [
            KanjiEntry(
                id: 1,
                literal: "一",
                hanViet: "NHẤT",
                meaningVi: "một",
                strokeCount: 1,
                jlptLevel: 5,
                frequencyRank: 1,
                strokePathsJSON: #"["M 18,54.5 L 91,54.5"]"#
            ),
            KanjiEntry(
                id: 2,
                literal: "二",
                hanViet: "NHỊ",
                meaningVi: "hai",
                strokeCount: 2,
                jlptLevel: 5,
                frequencyRank: 2,
                strokePathsJSON: #"["M 25,36 L 84,36", "M 16,74 L 92,74"]"#
            ),
            KanjiEntry(
                id: 3,
                literal: "十",
                hanViet: "THẬP",
                meaningVi: "mười",
                strokeCount: 2,
                jlptLevel: 5,
                frequencyRank: 3,
                strokePathsJSON: #"["M 16,52 L 92,52", "M 54,14 L 54,94"]"#
            ),
            KanjiEntry(
                id: 4,
                literal: "丨",
                hanViet: "CỔN",
                meaningVi: "nét sổ dọc",
                strokeCount: 1,
                jlptLevel: nil,
                frequencyRank: 8000,
                strokePathsJSON: #"["M 54.5,14 L 54.5,95"]"#
            )
        ]
    }

    @Test("Monotonic requestID discards stale responses and accepts newest stroke batch")
    func monotonicRequestIDAndRecognition() async {
        let recognizer = KanjiHandwritingRecognizer(kanjiEntries: sampleEntries())
        let engine = HandwritingRecognitionEngine()
        await engine.installForTesting(recognizer)

        // Advance latestRequestID to 5 with 20-point strokes for "十"
        let tenStrokes: [[CGPoint]] = [
            SVGPathParser.samplePoints("M 16,52 L 92,52", count: 20).map { CGPoint(x: $0.x * 2, y: $0.y * 2) },
            SVGPathParser.samplePoints("M 54,14 L 54,94", count: 20).map { CGPoint(x: $0.x * 2, y: $0.y * 2) }
        ]
        let latest = await engine.recognizeSequence(
            strokes: tenStrokes,
            database: nil,
            limit: 6,
            strictStrokeCount: false,
            requestID: 5
        )
        #expect(latest?.requestID == 5)
        #expect(latest?.candidates.contains(where: { $0.text == "十" }) == true)

        // Older requestID (3 < 5) must be discarded cleanly
        let stale = await engine.recognizeSequence(
            strokes: tenStrokes,
            database: nil,
            limit: 6,
            strictStrokeCount: false,
            requestID: 3
        )
        #expect(stale == nil)

        // Single-character Kanji-only path also honors monotonic IDs and ranks "二" #1
        let twoStrokes: [[CGPoint]] = [
            SVGPathParser.samplePoints("M 25,36 L 84,36", count: 20).map { CGPoint(x: $0.x * 2, y: $0.y * 2) },
            SVGPathParser.samplePoints("M 16,74 L 92,74", count: 20).map { CGPoint(x: $0.x * 2, y: $0.y * 2) }
        ]
        let singleRes = await engine.recognizeSingle(
            strokes: twoStrokes,
            limit: 6,
            strictStrokeCount: false,
            includeKana: false,
            requestID: 6
        )
        #expect(singleRes?.requestID == 6)
        #expect(singleRes?.candidates.first?.literal == "二")

        // Empty strokes return empty candidates cleanly for newer ID
        let cleared = await engine.recognizeSequence(
            strokes: [],
            database: nil,
            limit: 6,
            strictStrokeCount: false,
            requestID: 7
        )
        #expect(cleared?.requestID == 7)
        #expect(cleared?.candidates.isEmpty == true)
    }

    @Test("Aspect-preserving normalization separates 一 from 丨 and supports wrong-stroke-order bipartite fallback")
    func aspectRatioAndOrderTolerantMatching() async {
        let recognizer = KanjiHandwritingRecognizer(kanjiEntries: sampleEntries())
        let engine = HandwritingRecognitionEngine()
        await engine.installForTesting(recognizer)

        let horiz = [SVGPathParser.samplePoints("M 18,54.5 L 91,54.5", count: 20).map { CGPoint(x: $0.x * 2.2, y: $0.y * 2.2) }]
        let vert = [SVGPathParser.samplePoints("M 54.5,14 L 54.5,95", count: 20).map { CGPoint(x: $0.x * 2.2, y: $0.y * 2.2) }]

        // Aspect-preserving check: horizontal stays wide (low y-span), vertical stays tall (low x-span)
        let normH = HandwritingPreprocessor.normalizePolylines(horiz).first ?? []
        let normV = HandwritingPreprocessor.normalizePolylines(vert).first ?? []
        let hWidth = (normH.map(\.x).max() ?? 0) - (normH.map(\.x).min() ?? 0)
        let hHeight = (normH.map(\.y).max() ?? 0) - (normH.map(\.y).min() ?? 0)
        let vWidth = (normV.map(\.x).max() ?? 0) - (normV.map(\.x).min() ?? 0)
        let vHeight = (normV.map(\.y).max() ?? 0) - (normV.map(\.y).min() ?? 0)
        #expect(hWidth > 0.9 && hHeight < 0.1)
        #expect(vHeight > 0.9 && vWidth < 0.1)

        let hRes = await engine.recognizeSingle(strokes: horiz, limit: 4, includeKana: false, requestID: 1)
        let vRes = await engine.recognizeSingle(strokes: vert, limit: 4, includeKana: false, requestID: 2)
        #expect(hRes?.candidates.first?.literal == "一")
        #expect(vRes?.candidates.first?.literal == "丨")

        // Wrong stroke order for "十" (vertical first, horizontal second)
        let reversedTen = [
            SVGPathParser.samplePoints("M 54,14 L 54,94", count: 20).map { CGPoint(x: $0.x * 2, y: $0.y * 2) },
            SVGPathParser.samplePoints("M 16,52 L 92,52", count: 20).map { CGPoint(x: $0.x * 2, y: $0.y * 2) }
        ]
        let orderTolerant = await engine.recognizeSingle(strokes: reversedTen, limit: 4, includeKana: false, requestID: 3)
        #expect(orderTolerant?.candidates.contains(where: { $0.literal == "十" }) == true)
    }

    @Test("Real-dataset two-stage recognition finishes < 100ms (targeting < 50ms) and honors task cancellation")
    func realDatasetLatencyAndCooperativeCancellation() async throws {
        let db = try DictionaryDatabase.openBundled()
        let engine = HandwritingRecognitionEngine()
        let warmed = await engine.warmUp(database: db)
        #expect(warmed == true)

        // Verify multi-stroke Kanji accuracy & latency against full read-only bundled dataset
        for (idx, literal) in ["一", "十", "愛", "語", "漢"].enumerated() {
            guard let entry = try await db.searchKanji(query: literal, limit: 1).first else {
                Issue.record("Missing KanjiVG entry for \(literal)")
                continue
            }
            let drawn = entry.strokePaths.map { d in
                SVGPathParser.samplePoints(d, count: 24).map { CGPoint(x: $0.x * 2.6 + 20, y: $0.y * 2.6 + 20) }
            }
            let start = CFAbsoluteTimeGetCurrent()
            let res = await engine.recognizeSingle(strokes: drawn, limit: 8, includeKana: false, requestID: UInt64(10 + idx))
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            print(String(format: "[Engine Latency] '%@' (%d strokes): %.2fms", literal, entry.strokeCount, elapsedMs))
            #expect(res?.candidates.prefix(3).contains(where: { $0.literal == literal }) == true)
            #expect(elapsedMs < 100.0, "Expected '\(literal)' recognition < 100ms, got \(elapsedMs)ms")
        }

        // Verify cooperative cancellation cleanly aborts superseded tasks
        if let entry = try await db.searchKanji(query: "漢", limit: 1).first {
            let drawn = entry.strokePaths.map { d in
                SVGPathParser.samplePoints(d, count: 24).map { CGPoint(x: $0.x * 2.6 + 20, y: $0.y * 2.6 + 20) }
            }
            let cancelledTask = Task {
                try? await Task.sleep(for: .milliseconds(1))
                return await engine.recognizeSequence(strokes: drawn, database: db, limit: 8, requestID: 100)
            }
            cancelledTask.cancel()
            let res = await cancelledTask.value
            #expect(res == nil)
        }
    }

    @Test("Backend routing honors preference and gracefully falls back to geometric backend")
    func backendRoutingAndGracefulFallback() async {
        struct StubBackend: HandwritingRecognitionBackend {
            let id: String
            let displayName: String
            let available: Bool
            let shouldThrow: Bool
            let result: [HandwritingCandidate]

            func isAvailable() async -> Bool { available }
            func warmUp(database _: DictionaryDatabase?) async -> Bool { available }
            func recognize(
                strokes _: [[CGPoint]],
                database _: DictionaryDatabase?,
                includeKana _: Bool,
                strictStrokeCount _: Bool,
                limit _: Int
            ) async throws -> [HandwritingCandidate] {
                if shouldThrow {
                    throw NSError(domain: "Stub", code: 1)
                }
                return result
            }
        }

        let recognizer = KanjiHandwritingRecognizer(kanjiEntries: sampleEntries())
        let tenStrokes: [[CGPoint]] = [
            SVGPathParser.samplePoints("M 16,52 L 92,52", count: 20).map { CGPoint(x: $0.x * 2, y: $0.y * 2) },
            SVGPathParser.samplePoints("M 54,14 L 54,94", count: 20).map { CGPoint(x: $0.x * 2, y: $0.y * 2) }
        ]

        // Unavailable secondary falls back cleanly to geometric
        let unavailableEngine = HandwritingRecognitionEngine(
            secondaryBackend: StubBackend(id: "stub", displayName: "Stub", available: false, shouldThrow: false, result: []),
            useDefaultSecondary: false
        )
        await unavailableEngine.installForTesting(recognizer)
        #expect(await unavailableEngine.resolvedBackendDisplayName(for: .auto) == "Hình học (Kotonou)")
        let r1 = await unavailableEngine.recognizeSequence(strokes: tenStrokes, database: nil, backendPreference: .auto, requestID: 1)
        #expect(r1?.candidates.contains(where: { $0.text == "十" }) == true)

        // Throwing secondary falls back silently to geometric
        let throwingEngine = HandwritingRecognitionEngine(
            secondaryBackend: StubBackend(id: "stub", displayName: "Stub", available: true, shouldThrow: true, result: []),
            useDefaultSecondary: false
        )
        await throwingEngine.installForTesting(recognizer)
        let r2 = await throwingEngine.recognizeSequence(strokes: tenStrokes, database: nil, backendPreference: .pencilKit, requestID: 2)
        #expect(r2?.candidates.contains(where: { $0.text == "十" }) == true)

        // Working secondary prepends its candidate while honoring .geometric override
        let workingEngine = HandwritingRecognitionEngine(
            secondaryBackend: StubBackend(
                id: "stub",
                displayName: "StubPK",
                available: true,
                shouldThrow: false,
                result: [HandwritingCandidate(text: "漢字", isMultiChar: true)]
            ),
            useDefaultSecondary: false
        )
        await workingEngine.installForTesting(recognizer)
        let rAuto = await workingEngine.recognizeSequence(strokes: tenStrokes, database: nil, backendPreference: .auto, requestID: 3)
        #expect(rAuto?.candidates.first?.text == "漢字")
        let rGeo = await workingEngine.recognizeSequence(strokes: tenStrokes, database: nil, backendPreference: .geometric, requestID: 4)
        #expect(rGeo?.candidates.contains(where: { $0.text == "漢字" }) == false)
    }
}
