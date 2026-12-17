import CoreGraphics
import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

@Suite("StrokeNumberLayout & KanjiStrokeEvaluator Tests")
struct KanjiStrokeEvaluatorTests {
    @Test("StrokeNumberLayout places non-overlapping clamped badges for dense multi-stroke paths")
    func strokeNumberLayoutNoOverlapAndClamped() {
        // Synthetic KanjiVG-like intersecting strokes in 109x109 box sharing nearby starts
        let paths = [
            "M 20,25 L 88,25",
            "M 24,25 L 24,85",
            "M 22,50 L 82,50",
            "M 54,14 L 54,90",
            "M 24,85 L 84,85"
        ]
        let centers = StrokeNumberLayout.normalizedBadgeCenters(for: paths)
        #expect(centers.count == paths.count)

        for center in centers {
            #expect(center.x >= 6.5 && center.x <= 102.5)
            #expect(center.y >= 6.5 && center.y <= 102.5)
        }

        // Minimum separation between any pair of badges after repulsion pass
        for i in 0..<(centers.count - 1) {
            for j in (i + 1)..<centers.count {
                let d = hypot(centers[i].x - centers[j].x, centers[i].y - centers[j].y)
                #expect(d >= 9.0)
            }
        }
    }

    @Test("KanjiStrokeEvaluator accepts accurate strokes, rejects reversed or off-start strokes, and grades free practice")
    func evaluatorScoringAndHints() {
        let horizontalPath = "M 20,54.5 L 89,54.5"
        let canvas: CGFloat = 200

        // 1. Accurate left-to-right horizontal stroke
        let accurate = [
            CGPoint(x: 38, y: 100),
            CGPoint(x: 100, y: 101),
            CGPoint(x: 162, y: 100)
        ]
        let okRes = KanjiStrokeEvaluator.evaluate(userStroke: accurate, againstKanjiVGPath: horizontalPath, canvasSize: canvas)
        #expect(okRes.isAccepted == true)
        #expect(okRes.directionMatched == true)
        #expect(okRes.score > 0.7)
        #expect(okRes.hintVi == nil)

        // 2. Reversed right-to-left stroke
        let reversed = [
            CGPoint(x: 162, y: 100),
            CGPoint(x: 100, y: 100),
            CGPoint(x: 38, y: 100)
        ]
        let revRes = KanjiStrokeEvaluator.evaluate(userStroke: reversed, againstKanjiVGPath: horizontalPath, canvasSize: canvas)
        #expect(revRes.isAccepted == false)
        #expect(revRes.directionMatched == false)
        #expect(revRes.hintVi != nil)

        // 3. Off-start stroke
        let offStart = [
            CGPoint(x: 140, y: 30),
            CGPoint(x: 170, y: 170)
        ]
        let offRes = KanjiStrokeEvaluator.evaluate(userStroke: offStart, againstKanjiVGPath: horizontalPath, canvasSize: canvas)
        #expect(offRes.isAccepted == false)

        // 4. Too short stroke
        let tooShort = [CGPoint(x: 38, y: 100), CGPoint(x: 39, y: 100)]
        let shortRes = KanjiStrokeEvaluator.evaluate(userStroke: tooShort, againstKanjiVGPath: horizontalPath, canvasSize: canvas)
        #expect(shortRes.isAccepted == false)
        #expect(shortRes.score == 0)

        // 5. Free practice evaluation on 2-stroke "二"
        let twoPaths = ["M 25,36 L 84,36", "M 18,74 L 90,74"]
        let userTwo = [
            [CGPoint(x: 46, y: 66), CGPoint(x: 154, y: 66)],
            [CGPoint(x: 34, y: 136), CGPoint(x: 165, y: 136)]
        ]
        let freeEval = KanjiStrokeEvaluator.evaluateFreePractice(userStrokes: userTwo, againstKanjiVGPaths: twoPaths, canvasSize: canvas)
        #expect(freeEval.strokeResults.count == 2)
        #expect(freeEval.overallScore > 0.7)
    }

    @Test("Real KanjiVG 8-stroke 和 yields 8 collision-free clamped stroke badge centers")
    func realDenseKanjiStrokeNumberLayout() async throws {
        let db = try DictionaryDatabase.openBundled()
        let entry = try await db.searchKanji(query: "和", limit: 1).first
        let target = try #require(entry)
        #expect(target.literal == "和")
        #expect(target.strokePaths.count == 8)

        let centers = StrokeNumberLayout.badgeCenters(for: target.strokePaths, in: 156)
        #expect(centers.count == 8)

        for center in centers {
            #expect(center.x >= 6 && center.x <= 150)
            #expect(center.y >= 6 && center.y <= 150)
        }

        for i in 0..<(centers.count - 1) {
            for j in (i + 1)..<centers.count {
                let d = hypot(centers[i].x - centers[j].x, centers[i].y - centers[j].y)
                #expect(d >= 11.0, "Expected non-overlapping badges for 和, got distance \(d)")
            }
        }
    }
}
