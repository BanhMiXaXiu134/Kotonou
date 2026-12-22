import CoreGraphics
import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

private struct M4StubConnectivity: NetworkConnectivityProviding {
    let connected: Bool
    func currentIsConnected() async -> Bool { connected }
}

private final class M4CountingGeminiClient: GeminiTranslating, @unchecked Sendable {
    var isConfigured: Bool = true
    var callCount = 0

    func translateSentence(text: String, direction: TranslateDirection, modelID: String) async throws -> SentenceTranslationResult {
        callCount += 1
        return SentenceTranslationResult(translatedText: "Gemini", naturalnessNote: nil, register: nil, source: .geminiFlash)
    }

    func translateGrammarFull(entry: GrammarEntry, examples: [ExampleSentence], modelID: String) async throws -> CachedGrammarTranslation {
        callCount += 1
        return CachedGrammarTranslation(shortMeaningVi: "Gemini", explanationVi: "Gemini", notesVi: "", exampleViByID: [:], formationVi: entry.formation, engineSource: .geminiFlash)
    }

    func generateVocabExamples(entry: VocabEntry, count: Int, modelID: String) async throws -> [GeneratedVocabExample] {
        callCount += 1
        return []
    }

    func translateEnglishGloss(_ englishText: String, headword: String, modelID: String) async throws -> String {
        callCount += 1
        return "Gemini"
    }

    func translateExampleSentence(jpText: String, englishText: String, modelID: String) async throws -> String {
        callCount += 1
        return "Gemini"
    }

    func testConnection(modelID: String) async -> (isSuccess: Bool, message: String) {
        (true, "OK")
    }
}

private final class M4CountingGoogleClient: GoogleTranslating, @unchecked Sendable {
    var callCount = 0

    func translate(text: String, source: String, target: String) async throws -> String {
        callCount += 1
        return "Google: \(text)"
    }

    func translateBatch(texts: [String], source: String, target: String) async throws -> [String] {
        callCount += 1
        return texts.map { "VI: \($0)" }
    }
}

private final class M4StubAppleFoundationClient: AppleFoundationTranslating, @unchecked Sendable {
    var isAvailable: Bool = false
    var unavailabilityReason: String? = "Unavailable in test"

    func translateSentence(text: String, direction: TranslateDirection) async throws -> SentenceTranslationResult {
        SentenceTranslationResult(translatedText: "Apple", naturalnessNote: nil, register: nil, source: .appleIntelligence)
    }

    func translateGrammarFull(entry: GrammarEntry, examples: [ExampleSentence]) async throws -> CachedGrammarTranslation {
        CachedGrammarTranslation(shortMeaningVi: "Apple", explanationVi: "Apple", notesVi: "", exampleViByID: [:], formationVi: entry.formation, engineSource: .appleIntelligence)
    }

    func translateExampleSentence(jpText: String, englishText: String) async throws -> String {
        "Apple: \(englishText)"
    }
}

private actor M4StubSecondaryHandwritingBackend: HandwritingRecognitionBackend {
    nonisolated let id = "stub-pencilkit"
    nonisolated let displayName = "Stub PencilKit"
    let result: [HandwritingCandidate]

    init(result: [HandwritingCandidate]) {
        self.result = result
    }

    func isAvailable() async -> Bool { true }
    func warmUp(database: DictionaryDatabase?) async -> Bool { true }
    func recognize(
        strokes: [[CGPoint]],
        database: DictionaryDatabase?,
        includeKana: Bool,
        strictStrokeCount: Bool,
        limit: Int
    ) async throws -> [HandwritingCandidate] {
        result
    }
}

@Suite("Milestone 4 Polish Tests")
struct Milestone4PolishTests {
    @Test("autoTranslateEnglishEntries defaults to false, performs 0 calls when OFF, and uses free engines when ON")
    @MainActor
    func autoTranslateDefaultAndOptInContract() async throws {
        let suiteName = "kotonou_m4_autotranslate_\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(KotoSettingsKeys.autoTranslateEnglishEntriesEnabled(defaults: defaults) == false)

        let tempCacheURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kotonou_m4_cache_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempCacheURL) }

        let cache = TranslationCacheService(cacheFileURL: tempCacheURL)
        let gemini = M4CountingGeminiClient()
        let google = M4CountingGoogleClient()
        let apple = M4StubAppleFoundationClient()
        let router = TranslationRouter(
            cache: cache,
            gemini: gemini,
            google: google,
            appleFoundation: apple,
            reachability: M4StubConnectivity(connected: true)
        )

        let enEntry = GrammarEntry(
            id: 999_001,
            pattern: "〜テスト",
            patternKana: "〜てすと",
            patternRomaji: "tesuto",
            jlptLevel: 3,
            shortMeaningVi: "[EN] test meaning",
            explanationVi: "[EN] English explanation for testing.",
            formation: "V + テスト",
            notesVi: ""
        )

        // OFF: 0 network calls
        let offResult = await GrammarTranslationService.autoLocalizeIfOptedIn(
            entry: enEntry,
            examples: [],
            autoTranslateEnabled: false,
            isOnline: true,
            router: router,
            cachedLocal: nil
        )
        #expect(offResult == nil)
        #expect(google.callCount == 0)
        #expect(gemini.callCount == 0)

        // OFF with cached local translation: returns cached immediately, 0 calls
        let cached = CachedGrammarTranslation(
            shortMeaningVi: "nghĩa đã lưu",
            explanationVi: "đã cache",
            notesVi: "",
            exampleViByID: [:],
            formationVi: enEntry.formation,
            engineSource: .cache
        )
        let cachedHit = await GrammarTranslationService.autoLocalizeIfOptedIn(
            entry: enEntry,
            examples: [],
            autoTranslateEnabled: false,
            isOnline: false,
            router: router,
            cachedLocal: cached
        )
        #expect(cachedHit?.shortMeaningVi == "nghĩa đã lưu")
        #expect(google.callCount == 0)
        #expect(gemini.callCount == 0)

        // ON + online: free Google localization, 0 Gemini calls
        let onResult = await GrammarTranslationService.autoLocalizeIfOptedIn(
            entry: enEntry,
            examples: [],
            autoTranslateEnabled: true,
            isOnline: true,
            router: router,
            cachedLocal: nil
        )
        #expect(onResult != nil)
        #expect(google.callCount >= 1)
        #expect(gemini.callCount == 0)
    }

    @Test("PencilKit top result blends at slot #1 with deduplicated geometric alternates, and preserves multi-char text")
    func pencilKitCandidateBlending() async throws {
        let entries: [KanjiEntry] = [
            KanjiEntry(id: 1, literal: "待", hanViet: "ĐÃI", meaningVi: "chờ", strokeCount: 2, frequencyRank: 1, strokePathsJSON: #"["M 20 50 L 80 50","M 50 20 L 50 80"]"#),
            KanjiEntry(id: 2, literal: "持", hanViet: "TRÌ", meaningVi: "cầm", strokeCount: 2, frequencyRank: 2, strokePathsJSON: #"["M 15 50 L 85 50","M 50 15 L 50 85"]"#),
            KanjiEntry(id: 3, literal: "士", hanViet: "SĨ", meaningVi: "sĩ", strokeCount: 2, frequencyRank: 3, strokePathsJSON: #"["M 25 50 L 75 50","M 50 25 L 50 75"]"#)
        ]
        let recognizer = KanjiHandwritingRecognizer(kanjiEntries: entries)
        let strokes: [[CGPoint]] = [
            [CGPoint(x: 20, y: 50), CGPoint(x: 80, y: 50)],
            [CGPoint(x: 50, y: 20), CGPoint(x: 50, y: 80)]
        ]

        // Single-char blend: "待" at #1 with score 1.0, no duplicate "待" later
        let singleEngine = HandwritingRecognitionEngine(
            secondaryBackend: M4StubSecondaryHandwritingBackend(result: [
                HandwritingCandidate(text: "待", hanViet: "ĐÃI", isMultiChar: false, isDictionaryWord: true, score: 1.0)
            ])
        )
        await singleEngine.installForTesting(recognizer)
        let singleOut = try #require(await singleEngine.recognizeSequence(
            strokes: strokes,
            database: nil,
            limit: 6,
            strictStrokeCount: false,
            backendPreference: .pencilKit,
            requestID: 1
        ))
        #expect(singleOut.candidates.first?.text == "待")
        #expect(singleOut.candidates.first?.score == 1.0)
        #expect(singleOut.candidates.count >= 2)
        let uniqueTexts = Set(singleOut.candidates.map(\.text))
        #expect(uniqueTexts.count == singleOut.candidates.count)

        // Multi-char blend: "言葉" stays intact at #1 alongside geometric alternates
        let multiEngine = HandwritingRecognitionEngine(
            secondaryBackend: M4StubSecondaryHandwritingBackend(result: [
                HandwritingCandidate(text: "言葉", hanViet: "", isMultiChar: true, isDictionaryWord: true, score: 1.0)
            ])
        )
        await multiEngine.installForTesting(recognizer)
        let multiOut = try #require(await multiEngine.recognizeSequence(
            strokes: strokes,
            database: nil,
            limit: 6,
            strictStrokeCount: false,
            backendPreference: .auto,
            requestID: 2
        ))
        #expect(multiOut.candidates.first?.text == "言葉")
        #expect(multiOut.candidates.first?.isMultiChar == true)
        #expect(multiOut.candidates.first?.score == 1.0)
        #expect(multiOut.candidates.count >= 2)
    }

    @Test("MotionTokens calibrates 60Hz/LPM springs softer and slower than 120Hz and disables bounce under Reduce Motion")
    func motionTokens60HzCalibration() {
        let q120 = Motion.springParameters(for: .quick, isSixtyHz: false)
        let q60 = Motion.springParameters(for: .quick, isSixtyHz: true)
        #expect(q60.response > q120.response)
        #expect(q60.dampingFraction > q120.dampingFraction)
        #expect(q60.dampingFraction >= 0.88 && q60.dampingFraction <= 0.92)

        let s120 = Motion.springParameters(for: .smooth, isSixtyHz: false)
        let s60 = Motion.springParameters(for: .smooth, isSixtyHz: true)
        #expect(s60.response > s120.response)
        #expect(s60.dampingFraction > s120.dampingFraction)

        let g120 = Motion.springParameters(for: .gentle, isSixtyHz: false)
        let g60 = Motion.springParameters(for: .gentle, isSixtyHz: true)
        #expect(g60.response > g120.response)
        #expect(g60.dampingFraction > g120.dampingFraction)

        let reduced = Motion.adaptiveAnimation(.quick, isSixtyHz: false, reduceMotion: true)
        #expect(reduced == .easeOut(duration: 0.16))
    }

    @Test("DynamicIslandLayout, StudyPinContentState Codable, and kotonou://study deep-link parsing")
    func dynamicIslandAndStudyPinContracts() throws {
        #expect(DynamicIslandLayout.hasDynamicIsland(topSafeAreaInset: 59, isLandscape: false, isPad: false) == true)
        #expect(DynamicIslandLayout.hasDynamicIsland(topSafeAreaInset: 54, isLandscape: false, isPad: false) == true)
        #expect(DynamicIslandLayout.hasDynamicIsland(topSafeAreaInset: 47, isLandscape: false, isPad: false) == false)
        #expect(DynamicIslandLayout.hasDynamicIsland(topSafeAreaInset: 20, isLandscape: false, isPad: false) == false)
        #expect(DynamicIslandLayout.hasDynamicIsland(topSafeAreaInset: 59, isLandscape: true, isPad: false) == false)
        #expect(DynamicIslandLayout.hasDynamicIsland(topSafeAreaInset: 59, isLandscape: false, isPad: true) == false)

        let vocabLink = StudyPinDeepLink.parse(try #require(URL(string: "kotonou://study/vocab/1337190")))
        #expect(vocabLink == StudyPinDeepLink(kind: .vocab, entryID: "1337190"))
        let kanjiLink = StudyPinDeepLink.parse(try #require(URL(string: "kotonou://study/kanji/42")))
        #expect(kanjiLink == StudyPinDeepLink(kind: .kanji, entryID: "42"))
        let grammarLink = StudyPinDeepLink.parse(try #require(URL(string: "kotonou://study/grammar/626")))
        #expect(grammarLink == StudyPinDeepLink(kind: .grammar, entryID: "626"))
        #expect(StudyPinDeepLink.parse(try #require(URL(string: "kotonou://study/unknown/1"))) == nil)
        #expect(StudyPinDeepLink.parse(try #require(URL(string: "kotonou://other/vocab/1"))) == nil)

        let state = KotonouStudyPinContentState(
            term: "言葉",
            reading: "ことば",
            meaningVi: "ngôn ngữ, lời nói",
            categoryLabel: "Từ vựng",
            entryKind: .vocab,
            entryID: "123",
            deepLinkURL: StudyPinDeepLink(kind: .vocab, entryID: "123").url
        )
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(KotonouStudyPinContentState.self, from: data)
        #expect(decoded == state)
    }

    @Test("ConjugationEngine preserves stem+ending and readingStem+readingEnding invariants across all 13 forms of key verbs")
    func anchoredStemConjugationInvariants() {
        let cases: [(hw: String, rd: String, tags: [String], expectedShifts: [String: String?])] = [
            ("食べる", "たべる", ["v1"], ["dict": nil, "polite": nil, "negative": nil, "te": nil]),
            ("書く", "かく", ["v5k"], ["dict": nil, "polite": "く → き", "negative": "く → か", "te": "く → い"]),
            ("話す", "はなす", ["v5s"], ["dict": nil, "polite": "す → し", "te": "す → し"]),
            ("読む", "よむ", ["v5m"], ["dict": nil, "polite": "む → み", "te": "む → ん"]),
            ("行く", "いく", ["v5k-s"], ["dict": nil, "te": "く → っ", "past": "く → っ"]),
            ("ある", "ある", ["v5r-i"], ["dict": nil, "negative": nil, "pastNeg": nil]),
            ("来る", "くる", ["vk"], ["dict": nil, "negative": "く → こ", "past": "く → き"]),
            ("勉強する", "べんきょうする", ["vs-i"], ["dict": nil, "polite": nil, "potential": nil])
        ]

        for c in cases {
            let forms = ConjugationEngine.conjugate(headword: c.hw, reading: c.rd, posTags: c.tags)
            #expect(forms.count == 13, "Expected 13 forms for \(c.hw)")
            for f in forms {
                #expect(f.stem + f.ending == f.fullForm, "Surface invariant broken for \(c.hw)[\(f.id)]")
                #expect(f.readingStem + f.readingEnding == f.reading, "Reading invariant broken for \(c.hw)[\(f.id)]")
                #expect(!f.shortPillLabel.isEmpty)
            }
            for (formID, expectedShift) in c.expectedShifts {
                let target = forms.first(where: { $0.id == formID })
                #expect(target?.godanShiftLabel == expectedShift, "Shift mismatch for \(c.hw)[\(formID)]: got \(String(describing: target?.godanShiftLabel))")
            }
        }

        // Verify tricky stems explicitly
        let aruNeg = ConjugationEngine.conjugate(headword: "ある", reading: "ある", posTags: ["v5r-i"]).first(where: { $0.id == "negative" })
        #expect(aruNeg?.stem == "" && aruNeg?.ending == "ない" && aruNeg?.readingStem == "" && aruNeg?.readingEnding == "ない")

        let ikuTe = ConjugationEngine.conjugate(headword: "行く", reading: "いく", posTags: ["v5k-s"]).first(where: { $0.id == "te" })
        #expect(ikuTe?.stem == "行" && ikuTe?.ending == "って" && ikuTe?.godanShiftLabel == "く → っ")

        let kuruNeg = ConjugationEngine.conjugate(headword: "来る", reading: "くる", posTags: ["vk"]).first(where: { $0.id == "negative" })
        #expect(kuruNeg?.stem == "来" && kuruNeg?.ending == "ない" && kuruNeg?.readingStem == "" && kuruNeg?.readingEnding == "こない")

        let benkyoPot = ConjugationEngine.conjugate(headword: "勉強する", reading: "べんきょうする", posTags: ["vs-i"]).first(where: { $0.id == "potential" })
        #expect(benkyoPot?.stem == "勉強" && benkyoPot?.ending == "できる" && benkyoPot?.readingStem == "べんきょう" && benkyoPot?.readingEnding == "できる")
    }
}
