import CoreGraphics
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
}
