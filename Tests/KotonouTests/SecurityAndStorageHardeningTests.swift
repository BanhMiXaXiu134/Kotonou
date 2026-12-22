import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

private struct HardeningStubConnectivity: NetworkConnectivityProviding {
    let connected: Bool
    func currentIsConnected() async -> Bool { connected }
}

private final class HardeningSpyGeminiClient: GeminiTranslating, @unchecked Sendable {
    var isConfigured: Bool = false
    var callCount = 0

    func translateSentence(text: String, direction: TranslateDirection, modelID: String) async throws -> SentenceTranslationResult {
        callCount += 1
        throw GeminiClientError.notConfigured
    }

    func translateGrammarFull(entry: GrammarEntry, examples: [ExampleSentence], modelID: String) async throws -> CachedGrammarTranslation {
        callCount += 1
        throw GeminiClientError.notConfigured
    }

    func generateVocabExamples(entry: VocabEntry, count: Int, modelID: String) async throws -> [GeneratedVocabExample] {
        callCount += 1
        return []
    }

    func translateEnglishGloss(_ englishText: String, headword: String, modelID: String) async throws -> String {
        callCount += 1
        throw GeminiClientError.notConfigured
    }

    func testConnection(modelID: String) async -> (isSuccess: Bool, message: String) {
        (false, "disabled")
    }
}

private final class HardeningSpyGoogleClient: GoogleTranslating, @unchecked Sendable {
    var callCount = 0

    func translate(text: String, source: String, target: String) async throws -> String {
        callCount += 1
        return "Google: \(text)"
    }

    func translateBatch(texts: [String], source: String, target: String) async throws -> [String] {
        callCount += 1
        return texts
    }
}

private final class HardeningSpyAppleFoundationClient: AppleFoundationTranslating, @unchecked Sendable {
    var isAvailable: Bool = true
    var unavailabilityReason: String? = nil
    var vocabGlossCallCount = 0
    var exampleCallCount = 0
    var lastHeadword: String?
    var lastGloss: String?

    func translateSentence(text: String, direction: TranslateDirection) async throws -> SentenceTranslationResult {
        SentenceTranslationResult(translatedText: "sentence", source: .appleIntelligence)
    }

    func translateGrammarFull(entry: GrammarEntry, examples: [ExampleSentence]) async throws -> CachedGrammarTranslation {
        CachedGrammarTranslation(shortMeaningVi: "g", explanationVi: "e", notesVi: "", exampleViByID: [:], formationVi: entry.formation, engineSource: .appleIntelligence)
    }

    func translateExampleSentence(jpText: String, englishText: String) async throws -> String {
        exampleCallCount += 1
        return "EXAMPLE_PROSE"
    }

    func translateVocabGloss(headword: String, englishGloss: String) async throws -> String {
        vocabGlossCallCount += 1
        lastHeadword = headword
        lastGloss = englishGloss
        return "nhà trọ; lưu trú"
    }
}

@Suite("Security & Storage Hardening Tests")
struct SecurityAndStorageHardeningTests {
    @Test("StudyPinDeepLink validates scheme, host, segment count, and strict entry IDs")
    func studyPinDeepLinkValidation() throws {
        // Valid round-trips
        let vocab = StudyPinDeepLink(kind: .vocab, entryID: "1337190")
        #expect(vocab.url.absoluteString == "kotonou://study/vocab/1337190")
        #expect(StudyPinDeepLink.parse(vocab.url) == vocab)

        let kanjiID = StudyPinDeepLink(kind: .kanji, entryID: "42")
        #expect(StudyPinDeepLink.parse(kanjiID.url) == kanjiID)

        let kanjiLiteral = StudyPinDeepLink(kind: .kanji, entryID: "言")
        #expect(StudyPinDeepLink.parse(kanjiLiteral.url) == kanjiLiteral)

        let grammar = StudyPinDeepLink(kind: .grammar, entryID: "626")
        #expect(StudyPinDeepLink.parse(grammar.url) == grammar)

        // Rejected malformed / hostile URLs
        let rejected = [
            "https://study/vocab/1",
            "kotonou://evil/vocab/1",
            "kotonou://study/vocab",
            "kotonou://study/vocab/1/extra",
            "kotonou://study/vocab/-1",
            "kotonou://study/vocab/0",
            "kotonou://study/vocab/999999999999999999999999",
            "kotonou://study/vocab/1;DROP",
            "kotonou://study/vocab/'%20OR%201=1",
            "kotonou://study/grammar/abc",
            "kotonou://study/grammar/-42",
            "kotonou://study/kanji/notakanji",
            "kotonou://study/kanji/言能",
            "kotonou://study/vocab/" + String(repeating: "1", count: 80),
            "kotonou://study/unknown/10"
        ]
        for raw in rejected {
            let url = try #require(URL(string: raw))
            #expect(StudyPinDeepLink.parse(url) == nil, "Expected rejection for \(raw)")
        }
    }

    @Test("StudyNotificationDeepLink rejects booleans, negatives, floats, and SQL-like strings")
    func studyNotificationDeepLinkValidation() {
        #expect(StudyNotificationDeepLink.parse(userInfo: ["entryType": "vocab", "entryID": "12345"]) == .vocab(12345))
        #expect(StudyNotificationDeepLink.parse(userInfo: ["entryType": "grammar", "entryID": Int64(99)]) == .grammar(99))

        let badPayloads: [[AnyHashable: Any]] = [
            ["entryType": "vocab", "entryID": "0"],
            ["entryType": "vocab", "entryID": "-5"],
            ["entryType": "vocab", "entryID": "1; DROP TABLE vocab;"],
            ["entryType": "vocab", "entryID": "12.5"],
            ["entryType": "grammar", "entryID": NSNumber(value: true)],
            ["entryType": "grammar", "entryID": NSNumber(value: 12.75)],
            ["entryType": "kanji", "entryID": "42"],
            ["entryType": "vocab", "entryID": ""]
        ]
        for payload in badPayloads {
            #expect(StudyNotificationDeepLink.parse(userInfo: payload) == nil, "Expected nil for \(payload)")
        }
    }

    @Test("DictionaryDatabase safely handles hostile SQL/FTS5 inputs without throwing or corrupting state")
    func sqlAndFTS5HostileInputSafety() async throws {
        let db = try DictionaryDatabase.openBundled()
        let beforeStats = try await db.fetchStats()
        #expect(beforeStats.vocabCount > 0)

        let hostileInputs = [
            "'; DROP TABLE vocab; --",
            "\"unclosed",
            "宿*",
            "a:b",
            "%%%",
            "宿泊\0テスト",
            Array(repeating: "word", count: 40).joined(separator: " ")
        ]

        for input in hostileInputs {
            _ = try await db.searchVocab(query: input, limit: 10)
            _ = try await db.searchKanji(query: input, limit: 10)
            _ = try await db.searchGrammar(query: input, limit: 10)
            _ = try await db.searchExamples(query: input, limit: 10)
        }

        let afterStats = try await db.fetchStats()
        #expect(afterStats.vocabCount == beforeStats.vocabCount)
    }

    @Test("TranslationCacheService enforces entry-count LRU pruning and payload byte caps across disk reload")
    func translationCacheBoundsAndLRU() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KotonouCacheHardening_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Entry-count LRU cap
        let lruURL = dir.appendingPathComponent("lru.json")
        let cache = TranslationCacheService(cacheFileURL: lruURL, maxEntries: 5, maxPayloadBytes: 1024 * 1024)
        for i in 1...8 {
            await cache.set("val-\(i)", source: .googleOnline, for: .vocabFallback(vocabID: Int64(i)))
            try await Task.sleep(for: .milliseconds(5))
        }
        // Entry 1..3 evicted, 4..8 retained; now add 9 after touching 4 so 4 stays warm and 5 is evicted
        let touched = await cache.get(String.self, for: .vocabFallback(vocabID: 4))
        #expect(touched?.value == "val-4")
        try await Task.sleep(for: .milliseconds(5))
        await cache.set("val-9", source: .googleOnline, for: .vocabFallback(vocabID: 9), immediate: true)

        let reloaded = TranslationCacheService(cacheFileURL: lruURL, maxEntries: 5, maxPayloadBytes: 1024 * 1024)
        #expect(await reloaded.entryCount() == 5)
        #expect(await reloaded.get(String.self, for: .vocabFallback(vocabID: 4))?.value == "val-4")
        #expect(await reloaded.get(String.self, for: .vocabFallback(vocabID: 5)) == nil)
        #expect(await reloaded.get(String.self, for: .vocabFallback(vocabID: 9))?.value == "val-9")

        // 2. Payload byte cap
        let byteURL = dir.appendingPathComponent("bytes.json")
        let byteCache = TranslationCacheService(cacheFileURL: byteURL, maxEntries: 100, maxPayloadBytes: 512)
        let chunk = String(repeating: "あ", count: 60) // ~180 UTF-8 bytes encoded JSON
        for i in 1...6 {
            await byteCache.set("\(i)-\(chunk)", source: .googleOnline, for: .vocabFallback(vocabID: Int64(i)))
            try await Task.sleep(for: .milliseconds(5))
        }
        await byteCache.flush()
        #expect(await byteCache.totalPayloadBytes() <= 512)
        #expect(await byteCache.get(String.self, for: .vocabFallback(vocabID: 6)) != nil)
        #expect(await byteCache.get(String.self, for: .vocabFallback(vocabID: 1)) == nil)
    }

    @Test("Part 0 confirmations: concise offline vocab gloss prompt/routing, SecureNetworkSession, and VerbConjugationStudio engine")
    func part0AndTransportHardeningConfirmations() async throws {
        // Concise offline vocab gloss prompt
        let prompt = AppleFoundationTranslationClient.vocabGlossPrompt(headword: "宿泊", englishGloss: "[EN] lodging; accommodation")
        #expect(!prompt.contains("[EN]"))
        #expect(prompt.contains("宿泊"))
        #expect(prompt.contains(";"))

        // Offline TranslationRouter routes to translateVocabGloss (NOT translateExampleSentence)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KotonouRouterGloss_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = TranslationCacheService(cacheFileURL: dir.appendingPathComponent("cache.json"))
        let appleSpy = HardeningSpyAppleFoundationClient()
        let router = TranslationRouter(
            cache: cache,
            gemini: HardeningSpyGeminiClient(),
            google: HardeningSpyGoogleClient(),
            appleFoundation: appleSpy,
            reachability: HardeningStubConnectivity(connected: false)
        )

        let outcome = await router.translateVocabGloss(
            vocabID: 777_001,
            headword: "宿泊",
            englishText: "[EN] lodging; accommodation"
        )
        guard case .resolved(let gloss, let source) = outcome else {
            Issue.record("Expected offline Apple Intelligence vocab gloss resolution")
            return
        }
        #expect(source == .appleIntelligence)
        #expect(gloss == "nhà trọ; lưu trú")
        #expect(appleSpy.vocabGlossCallCount == 1)
        #expect(appleSpy.exampleCallCount == 0)
        #expect(appleSpy.lastHeadword == "宿泊")
        #expect(appleSpy.lastGloss == "lodging; accommodation")

        // SecureNetworkSession configuration invariants
        let session = SecureNetworkSession.makeTranslationSession()
        #expect(session.configuration.urlCache == nil)
        #expect(session.configuration.httpShouldSetCookies == false)
        #expect(session.configuration.httpCookieAcceptPolicy == .never)
        #expect(session.configuration.tlsMinimumSupportedProtocolVersion == .TLSv12)
        #expect(session.configuration.httpCookieStorage == nil)

        // ConjugationEngine anchored-stem invariant intact for VerbConjugationStudioView
        let forms = ConjugationEngine.conjugate(headword: "食べる", reading: "たべる", posTags: ["v1"])
        #expect(!forms.isEmpty)
        #expect(forms.allSatisfy { $0.stem + $0.ending == $0.fullForm })
    }
}
