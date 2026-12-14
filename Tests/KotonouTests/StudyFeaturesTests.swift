import CoreGraphics
import Foundation
import Testing
@testable import Kotonou

@Suite("Study Features Tests")
struct StudyFeaturesTests {

    @Test("DailyKanjiQuizGenerator builds 4-option unique quizzes and supports replay variation")
    func dailyKanjiQuizGeneration() async throws {
        let db = try DictionaryDatabase.openBundled()
        let pool = try await db.fetchKanjiForQuiz(targetJLPT: 5, preferredLiterals: ["日", "本", "学"], limit: 60)
        #expect(pool.count >= 20)

        let date = Date(timeIntervalSince1970: 1_765_700_000)
        let round0 = DailyKanjiQuizGenerator.generate(from: pool, questionCount: 4, date: date, roundOffset: 0)
        let round1 = DailyKanjiQuizGenerator.generate(from: pool, questionCount: 4, date: date, roundOffset: 1)

        #expect(round0.count == 4)
        #expect(round1.count == 4)

        for q in round0 {
            #expect(q.options.count == 4)
            #expect(Set(q.options).count == 4)
            #expect((0..<4).contains(q.correctIndex))
        }

        let seq0 = round0.map(\.entry.literal)
        let seq1 = round1.map(\.entry.literal)
        #expect(seq0 != seq1, "Replay roundOffset should produce a fresh question sequence")
    }

    @Test("ConjugationEngine conjugates Ichidan, Godan, irregulars, and adjectives accurately")
    func conjugationEngineForms() {
        func formMap(_ headword: String, _ reading: String, _ tags: [String]) -> [String: String] {
            let forms = ConjugationEngine.conjugate(headword: headword, reading: reading, posTags: tags)
            return Dictionary(uniqueKeysWithValues: forms.map { ($0.id, $0.surface) })
        }

        let taberu = formMap("食べる", "たべる", ["v1"])
        #expect(taberu["polite"] == "食べます")
        #expect(taberu["negative"] == "食べない")
        #expect(taberu["te"] == "食べて")
        #expect(taberu["past"] == "食べた")
        #expect(taberu["potential"] == "食べられる")
        #expect(taberu["volitional"] == "食べよう")

        let kaku = formMap("書く", "かく", ["v5k"])
        #expect(kaku["polite"] == "書きます")
        #expect(kaku["negative"] == "書かない")
        #expect(kaku["te"] == "書いて")
        #expect(kaku["past"] == "書いた")
        #expect(kaku["volitional"] == "書こう")

        let hanasu = formMap("話す", "はなす", ["v5s"])
        #expect(hanasu["polite"] == "話します")
        #expect(hanasu["te"] == "話して")
        #expect(hanasu["negative"] == "話さない")

        let nomu = formMap("飲む", "のむ", ["v5m"])
        #expect(nomu["te"] == "飲んで")
        #expect(nomu["past"] == "飲んだ")

        let iku = formMap("行く", "いく", ["v5k-s"])
        #expect(iku["te"] == "行って")
        #expect(iku["past"] == "行った")

        let aru = formMap("ある", "ある", ["v5r-i"])
        #expect(aru["negative"] == "ない")
        #expect(aru["pastNeg"] == "なかった")

        let suru = formMap("勉強する", "べんきょうする", ["vs-i"])
        #expect(suru["polite"] == "勉強します")
        #expect(suru["potential"] == "勉強できる")

        let kuru = formMap("来る", "くる", ["vk"])
        #expect(kuru["polite"] == "来ます")
        #expect(kuru["negative"] == "来ない")
        #expect(kuru["potential"] == "来られる")

        let takai = formMap("高い", "たかい", ["adj-i"])
        #expect(takai["neg"] == "高くない")
        #expect(takai["past"] == "高かった")

        let ii = formMap("いい", "いい", ["adj-ix"])
        #expect(ii["neg"] == "よくない")
        #expect(ii["past"] == "よかった")

        let shizuka = formMap("静か", "しずか", ["adj-na"])
        #expect(shizuka["dict"] == "静かな")
        #expect(shizuka["neg"] == "静かではない")
    }

    @Test("KanjiStrokeValidator accepts valid tracing strokes and rejects wrong-start / reversed strokes")
    func kanjiStrokeValidatorBehavior() {
        let horizontalPath = "M 18.0,54.0 L 90.0,54.0"
        let canvasSize: CGFloat = 300.0
        let scale = canvasSize / 109.0

        let validPoints = (0...16).map { idx -> CGPoint in
            let t = CGFloat(idx) / 16.0
            return CGPoint(x: (18.0 + 72.0 * t) * scale, y: 54.0 * scale)
        }
        #expect(KanjiStrokeValidator.validate(
            userStroke: validPoints,
            againstKanjiVGPath: horizontalPath,
            canvasSize: canvasSize
        ) == .accepted)

        let reversedPoints = Array(validPoints.reversed())
        if case .rejected(let hint) = KanjiStrokeValidator.validate(
            userStroke: reversedPoints,
            againstKanjiVGPath: horizontalPath,
            canvasSize: canvasSize
        ) {
            #expect(!hint.isEmpty)
        } else {
            Issue.record("Reversed stroke should be rejected")
        }

        let wrongStart = (0...12).map { idx -> CGPoint in
            let t = CGFloat(idx) / 12.0
            return CGPoint(x: (50.0 + 40.0 * t) * scale, y: 95.0 * scale)
        }
        if case .rejected(let hint) = KanjiStrokeValidator.validate(
            userStroke: wrongStart,
            againstKanjiVGPath: horizontalPath,
            canvasSize: canvasSize
        ) {
            #expect(!hint.isEmpty)
        } else {
            Issue.record("Off-target stroke should be rejected")
        }
    }
}
