import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

private struct MockConnectivity: NetworkConnectivityProviding {
    let connected: Bool
    func currentIsConnected() async -> Bool { connected }
}

private final class MockGeminiClient: GeminiTranslating, @unchecked Sendable {
    var isConfigured: Bool
    var sentenceHandler: (@Sendable (String, TranslateDirection, String) async throws -> SentenceTranslationResult)?
    var grammarHandler: (@Sendable (GrammarEntry, [ExampleSentence], String) throws -> CachedGrammarTranslation)?
    var callCount = 0
    var requestedModels: [String] = []

    init(isConfigured: Bool = true) {
        self.isConfigured = isConfigured
    }

    func translateSentence(text: String, direction: TranslateDirection, modelID: String) async throws -> SentenceTranslationResult {
        callCount += 1
        requestedModels.append(modelID)
        if let sentenceHandler {
            return try await sentenceHandler(text, direction, modelID)
        }
        let source = TranslationEngineSource.from(modelID: modelID)
        return SentenceTranslationResult(
            translatedText: "Tôi ăn cơm (\(modelID))",
            naturalnessNote: "Tự nhiên",
            register: "Lịch sự",
            source: source
        )
    }

    func translateGrammarFull(entry: GrammarEntry, examples: [ExampleSentence], modelID: String) async throws -> CachedGrammarTranslation {
        callCount += 1
        requestedModels.append(modelID)
        if let grammarHandler {
            return try grammarHandler(entry, examples, modelID)
        }
        return CachedGrammarTranslation(
            shortMeaningVi: "không ... lắm",
            explanationVi: "Luôn đi với phủ định.",
            notesVi: "Giảm nhẹ sắc thái.",
            exampleViByID: Dictionary(uniqueKeysWithValues: examples.map { ($0.id, "Ví dụ đã dịch") }),
            formationVi: "あまり + V-ない",
            engineSource: TranslationEngineSource.from(modelID: modelID)
        )
    }

    func generateVocabExamples(entry: VocabEntry, count: Int, modelID: String) async throws -> [GeneratedVocabExample] {
        callCount += 1
        requestedModels.append(modelID)
        return [GeneratedVocabExample(japanese: "毎日食べます。", reading: "まいにちたべます。", vietnamese: "Tôi ăn mỗi ngày.")]
    }

    func translateEnglishGloss(_ englishText: String, headword: String, modelID: String) async throws -> String {
        callCount += 1
        requestedModels.append(modelID)
        return "ăn"
    }

    func translateExampleSentence(jpText: String, englishText: String, modelID: String) async throws -> String {
        callCount += 1
        requestedModels.append(modelID)
        return "Ví dụ AI (\(modelID)): \(englishText)"
    }

    func testConnection(modelID: String) async -> (isSuccess: Bool, message: String) {
        (isConfigured, isConfigured ? "OK \(modelID)" : "Missing")
    }
}

private final class MockGoogleClient: GoogleTranslating, @unchecked Sendable {
    var translateHandler: (@Sendable (String, String, String) throws -> String)?
    var batchHandler: (@Sendable ([String], String, String) throws -> [String])?
    var callCount = 0

    func translate(text: String, source: String, target: String) async throws -> String {
        callCount += 1
        if let translateHandler {
            return try translateHandler(text, source, target)
        }
        return "Google: \(text)"
    }

    func translateBatch(texts: [String], source: String, target: String) async throws -> [String] {
        callCount += 1
        if let batchHandler {
            return try batchHandler(texts, source, target)
        }
        return texts.map { "VI: \($0)" }
    }
}

private final class MockAppleFoundationClient: AppleFoundationTranslating, @unchecked Sendable {
    var isAvailable: Bool
    var unavailabilityReason: String?
    var callCount = 0
    var sentenceHandler: (@Sendable (String, TranslateDirection) async throws -> SentenceTranslationResult)?

    init(isAvailable: Bool = false, unavailabilityReason: String? = "Mock unavailable") {
        self.isAvailable = isAvailable
        self.unavailabilityReason = unavailabilityReason
    }

    func translateSentence(text: String, direction: TranslateDirection) async throws -> SentenceTranslationResult {
        callCount += 1
        if let sentenceHandler {
            return try await sentenceHandler(text, direction)
        }
        return SentenceTranslationResult(
            translatedText: "AppleAI: \(text)",
            naturalnessNote: nil,
            register: "Lịch sự",
            source: .appleIntelligence
        )
    }

    func translateGrammarFull(entry: GrammarEntry, examples: [ExampleSentence]) async throws -> CachedGrammarTranslation {
        callCount += 1
        return CachedGrammarTranslation(
            shortMeaningVi: "AppleAI grammar",
            explanationVi: "Giải thích từ Apple Intelligence",
            notesVi: "",
            exampleViByID: Dictionary(uniqueKeysWithValues: examples.map { ($0.id, "AppleAI ex") }),
            formationVi: entry.formation,
            engineSource: .appleIntelligence
        )
    }

    func translateExampleSentence(jpText: String, englishText: String) async throws -> String {
        callCount += 1
        return "AppleAI ví dụ: \(englishText)"
    }
}

private final class MockGeminiURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest, Int) -> (Int, Data))?
    private static let lock = NSLock()
    nonisolated(unsafe) static var callCount = 0
    nonisolated(unsafe) static var recordedBodies: [Data] = []

    static func reset() {
        lock.lock()
        callCount = 0
        recordedBodies = []
        handler = nil
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let bodyData: Data = {
            if let httpBody = request.httpBody { return httpBody }
            guard let stream = request.httpBodyStream else { return Data() }
            stream.open()
            defer { stream.close() }
            var out = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buf, maxLength: buf.count)
                if read <= 0 { break }
                out.append(buf, count: read)
            }
            return out
        }()

        Self.lock.lock()
        Self.callCount += 1
        let attempt = Self.callCount
        Self.recordedBodies.append(bodyData)
        let currentHandler = Self.handler
        Self.lock.unlock()

        let (status, payload) = currentHandler?(request, attempt) ?? (500, Data())
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://generativelanguage.googleapis.com")!,
            statusCode: status,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("TranslationRouter & Multi-Engine Cache Tests")
struct TranslationRouterTests {
    private func makeTempURL(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KotonouTranslationTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(name)
    }

    @Test("Online sentence in .auto mode uses Gemini Flash-Lite and short-circuits repeat lookups via cache")
    func tier1AndCacheShortCircuit() async throws {
        let cacheURL = try makeTempURL("cache_v2.json")
        defer { try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent()) }

        let cache = TranslationCacheService(cacheFileURL: cacheURL)
        let gemini = MockGeminiClient(isConfigured: true)
        let google = MockGoogleClient()
        let apple = MockAppleFoundationClient(isAvailable: false)
        let router = TranslationRouter(cache: cache, gemini: gemini, google: google, appleFoundation: apple, reachability: MockConnectivity(connected: true))

        let first = await router.translateSentence(text: "ご飯を食べます。", direction: .jaToVi)
        guard case .resolved(let res1, let src1) = first else {
            Issue.record("Expected Gemini resolution")
            return
        }
        #expect(src1 == .geminiFlashLite)
        #expect(res1.translatedText == "Tôi ăn cơm (gemini-3.5-flash-lite)")
        #expect(gemini.callCount == 1)
        #expect(google.callCount == 0)

        let second = await router.translateSentence(text: "ご飯を食べます。", direction: .jaToVi)
        guard case .resolved(let res2, let src2) = second else {
            Issue.record("Expected Cache resolution")
            return
        }
        #expect(src2 == .cache)
        #expect(res2.translatedText == "Tôi ăn cơm (gemini-3.5-flash-lite)")
        #expect(gemini.callCount == 1)
    }

    @Test("Auto cascades Gemini -> Apple Intelligence -> Google Online -> Apple Offline bridge")
    func autoCascadeAndOfflineRouting() async throws {
        let cacheURL = try makeTempURL("cache_v2.json")
        defer { try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent()) }

        let cache = TranslationCacheService(cacheFileURL: cacheURL)
        let gemini429 = MockGeminiClient(isConfigured: true)
        gemini429.sentenceHandler = { _, _, _ in throw GeminiClientError.rateLimited }
        let google = MockGoogleClient()
        let appleUnavailable = MockAppleFoundationClient(isAvailable: false)

        let onlineRouter = TranslationRouter(cache: cache, gemini: gemini429, google: google, appleFoundation: appleUnavailable, reachability: MockConnectivity(connected: true))
        let outcome = await onlineRouter.translateSentence(text: "こんにちは", direction: .jaToVi)
        guard case .resolved(let result, let source) = outcome else {
            Issue.record("Expected Google fallback resolution")
            return
        }
        #expect(source == .googleOnline)
        #expect(result.translatedText == "Google: こんにちは")
        #expect(google.callCount == 1)

        // When Apple Intelligence IS available, .auto prefers Apple Intelligence before Google even offline
        let appleAvailable = MockAppleFoundationClient(isAvailable: true)
        let appleRouter = TranslationRouter(cache: cache, gemini: gemini429, google: google, appleFoundation: appleAvailable, reachability: MockConnectivity(connected: false))
        let appleOutcome = await appleRouter.translateSentence(text: "おやすみなさい", direction: .jaToVi)
        guard case .resolved(let appleRes, let appleSrc) = appleOutcome else {
            Issue.record("Expected Apple Intelligence fallback in .auto")
            return
        }
        #expect(appleSrc == .appleIntelligence)
        #expect(appleRes.translatedText == "AppleAI: おやすみなさい")

        // Completely offline without Apple Intelligence delegates to Apple Offline bridge
        let offlineRouter = TranslationRouter(cache: cache, gemini: gemini429, google: google, appleFoundation: appleUnavailable, reachability: MockConnectivity(connected: false))
        let offlineOutcome = await offlineRouter.translateSentence(text: "さようなら", direction: .jaToVi)
        guard case .requiresOfflineBridge = offlineOutcome else {
            Issue.record("Expected offline bridge delegation")
            return
        }

        let recorded = await offlineRouter.recordOfflineSentence(text: "さようなら", direction: .jaToVi, translatedText: "Tạm biệt")
        #expect(recorded.source == .appleOffline)
        let cachedHit = await offlineRouter.translateSentence(text: "さようなら", direction: .jaToVi)
        guard case .resolved(let hitValue, let hitSource) = cachedHit else {
            Issue.record("Expected cached offline sentence")
            return
        }
        #expect(hitSource == .cache)
        #expect(hitValue.translatedText == "Tạm biệt")
    }

    @Test("Pinned engines isolate cache keys and route to exact model IDs (Apple AI, Google, Flash, Gemma 4)")
    func pinnedEnginesAndPerEngineCacheIsolation() async throws {
        let cacheURL = try makeTempURL("cache_v2.json")
        defer { try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent()) }

        let cache = TranslationCacheService(cacheFileURL: cacheURL)
        let gemini = MockGeminiClient(isConfigured: true)
        let google = MockGoogleClient()
        let apple = MockAppleFoundationClient(isAvailable: true)
        let router = TranslationRouter(cache: cache, gemini: gemini, google: google, appleFoundation: apple, reachability: MockConnectivity(connected: true))

        let text = "桜が咲いています。"

        // 1. Pinned Google Online
        let gOutcome = await router.translateSentence(text: text, direction: .jaToVi, preference: .googleOnline)
        guard case .resolved(let gRes, let gSrc) = gOutcome else {
            Issue.record("Expected Google resolution")
            return
        }
        #expect(gSrc == .googleOnline)
        #expect(gRes.translatedText == "Google: \(text)")
        #expect(google.callCount == 1)
        #expect(gemini.callCount == 0)

        // 2. Switching same text to Gemini 3.8 Flash MUST NOT return Google's cache; calls gemini-3.8-flash
        let fOutcome = await router.translateSentence(text: text, direction: .jaToVi, preference: .geminiFlash)
        guard case .resolved(let fRes, let fSrc) = fOutcome else {
            Issue.record("Expected Gemini 3.8 Flash resolution")
            return
        }
        #expect(fSrc == .geminiFlash)
        #expect(fRes.translatedText == "Tôi ăn cơm (gemini-3.8-flash)")
        #expect(gemini.requestedModels.last == "gemini-3.8-flash")

        // 3. Repeating Gemini 3.8 Flash hits cache cleanly
        let fCached = await router.translateSentence(text: text, direction: .jaToVi, preference: .geminiFlash)
        guard case .resolved(_, let fCachedSrc) = fCached else {
            Issue.record("Expected Gemini 3.8 Flash cache hit")
            return
        }
        #expect(fCachedSrc == .cache)
        #expect(gemini.callCount == 1)

        // 4. Switching to Gemma 4 calls gemma-4-31b-it
        let gemmaOutcome = await router.translateSentence(text: text, direction: .jaToVi, preference: .gemma4)
        guard case .resolved(let gemmaRes, let gemmaSrc) = gemmaOutcome else {
            Issue.record("Expected Gemma 4 resolution")
            return
        }
        #expect(gemmaSrc == .gemma4)
        #expect(gemmaRes.translatedText == "Tôi ăn cơm (gemma-4-31b-it)")
        #expect(gemini.requestedModels.last == "gemma-4-31b-it")

        // 5. Pinned Apple Intelligence works even if offline
        let offlineAppleRouter = TranslationRouter(cache: cache, gemini: gemini, google: google, appleFoundation: apple, reachability: MockConnectivity(connected: false))
        let appleOutcome = await offlineAppleRouter.translateSentence(text: text, direction: .jaToVi, preference: .appleIntelligence)
        guard case .resolved(let aRes, let aSrc) = appleOutcome else {
            Issue.record("Expected Apple Intelligence offline resolution")
            return
        }
        #expect(aSrc == .appleIntelligence)
        #expect(aRes.translatedText == "AppleAI: \(text)")

        // 6. Pinned Apple Offline requests offline bridge
        let appleOfflineOutcome = await router.translateSentence(text: text, direction: .jaToVi, preference: .appleOffline)
        guard case .requiresOfflineBridge = appleOfflineOutcome else {
            Issue.record("Expected Apple Offline bridge")
            return
        }
    }

    @Test("Pinned cloud AI failure reports clear error with free fallback flag instead of silent override")
    func pinnedCloudErrorOffersFallback() async throws {
        let cacheURL = try makeTempURL("cache_v2.json")
        defer { try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent()) }

        let cache = TranslationCacheService(cacheFileURL: cacheURL)
        let geminiFail = MockGeminiClient(isConfigured: true)
        geminiFail.sentenceHandler = { _, _, _ in throw GeminiClientError.httpError(503) }
        let google = MockGoogleClient()
        let apple = MockAppleFoundationClient(isAvailable: true)
        let router = TranslationRouter(cache: cache, gemini: geminiFail, google: google, appleFoundation: apple, reachability: MockConnectivity(connected: true))

        let outcome = await router.translateSentence(text: "元気ですか。", direction: .jaToVi, preference: .gemma4)
        guard case .failed(let reason, let canFallback) = outcome else {
            Issue.record("Expected pinned failure outcome")
            return
        }
        #expect(canFallback == true)
        #expect(reason.contains("503"))
        #expect(google.callCount == 0)
        #expect(apple.callCount == 0)
    }

    @Test("Full-content grammar JSON payload decodes cleanly and migrates legacy UserDefaults keys")
    func fullGrammarJSONAndLegacyMigration() async throws {
        let json = """
        ```json
        {
          "meaningVi": "sau khi làm gì",
          "formationVi": "V-た + 後で / Danh từ + の + 後で",
          "explanationVi": "Diễn tả hành động xảy ra sau một sự kiện khác.",
          "usageNotesVi": "Động từ đứng trước luôn chia thể quá khứ た.",
          "examplesVi": ["Ăn cơm xong tôi đi học.", "Sau giờ làm tôi về nhà."]
        }
        ```
        """
        let stripped = GeminiTranslationClient.stripMarkdownFences(json)
        let payload = try JSONDecoder().decode(GeminiGrammarPayload.self, from: Data(stripped.utf8))
        #expect(payload.meaningVi == "sau khi làm gì")
        #expect(payload.formationVi == "V-た + 後で / Danh từ + の + 後で")
        #expect(payload.examplesVi.count == 2)

        let cacheURL = try makeTempURL("cache_v2.json")
        defer { try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent()) }

        let suiteName = "kotonou.test.migration.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("ăn uống", forKey: "kotonou.vi_translation.101")

        let writerCache = TranslationCacheService(cacheFileURL: cacheURL)
        await writerCache.migrateLegacyCachesIfNeeded(suiteName: suiteName, legacyGrammarCacheURL: nil, force: true)
        await writerCache.flush()

        #expect(defaults.string(forKey: "kotonou.vi_translation.101") == nil)

        let readerCache = TranslationCacheService(cacheFileURL: cacheURL)
        let hit = await readerCache.get(String.self, for: .vocabFallback(vocabID: 101))
        #expect(hit?.value == "ăn uống")
        #expect(hit?.source == .appleOffline)
    }

    @Test("Concurrent requests for the same normalized sentence coalesce into a single Gemini call")
    func concurrentNormalizedSentenceCoalesces() async throws {
        let cacheURL = try makeTempURL("cache_v2.json")
        defer { try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent()) }

        let cache = TranslationCacheService(cacheFileURL: cacheURL)
        let gemini = MockGeminiClient(isConfigured: true)
        gemini.sentenceHandler = { _, _, _ in
            try await Task.sleep(for: .milliseconds(60))
            return SentenceTranslationResult(translatedText: "Hôm nay trời đẹp.", source: .geminiFlashLite)
        }
        let google = MockGoogleClient()
        let router = TranslationRouter(cache: cache, gemini: gemini, google: google, reachability: MockConnectivity(connected: true))

        async let first = router.translateSentence(text: "今日はいい天気ですね。\r\n", direction: .jaToVi)
        async let second = router.translateSentence(text: "  今日はいい天気ですね。  ", direction: .jaToVi)

        let (r1, r2) = await (first, second)
        #expect(gemini.callCount == 1)
        if case .resolved(let val1, _) = r1, case .resolved(let val2, _) = r2 {
            #expect(val1.translatedText == "Hôm nay trời đẹp.")
            #expect(val2.translatedText == "Hôm nay trời đẹp.")
        } else {
            Issue.record("Expected both coalesced calls to resolve")
        }
    }

    @Test("Background grammar translation with allowGemini: false never calls Gemini, and HTTP 503 fails over immediately in .auto")
    func allowGeminiFalseAnd503ImmediateFallback() async throws {
        let cacheURL = try makeTempURL("cache_v2.json")
        defer { try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent()) }

        let cache = TranslationCacheService(cacheFileURL: cacheURL)
        let gemini = MockGeminiClient(isConfigured: true)
        let google = MockGoogleClient()
        let apple = MockAppleFoundationClient(isAvailable: false)
        let router = TranslationRouter(cache: cache, gemini: gemini, google: google, appleFoundation: apple, reachability: MockConnectivity(connected: true))

        let entry = GrammarEntry(
            id: 555,
            pattern: "〜てみる",
            patternKana: "てみる",
            patternRomaji: "temiru",
            jlptLevel: 4,
            shortMeaningVi: "[EN] try doing",
            explanationVi: "[EN] Indicates trying something.",
            explanationViASCII: "indicates trying something",
            formation: "Verb-te + みる",
            notesVi: ""
        )

        let outcome = await router.translateGrammarFull(entry: entry, examples: [], allowGemini: false)
        guard case .resolved(let translated, let source) = outcome else {
            Issue.record("Expected Google translation when allowGemini is false")
            return
        }
        #expect(source == .googleOnline)
        #expect(gemini.callCount == 0)
        #expect(google.callCount == 1)
        #expect(!translated.shortMeaningVi.isEmpty)

        gemini.sentenceHandler = { _, _, _ in throw GeminiClientError.httpError(503) }
        let sOutcome = await router.translateSentence(text: "元気ですか。", direction: .jaToVi)
        guard case .resolved(let sVal, let sSource) = sOutcome else {
            Issue.record("Expected immediate fallback to Google on HTTP 503")
            return
        }
        #expect(sSource == .googleOnline)
        #expect(sVal.translatedText == "Google: 元気ですか。")
        #expect(gemini.callCount == 1)
    }

    @Test("ExampleLanguageDetector distinguishes English vs Vietnamese vs Japanese")
    func exampleLanguageDetection() {
        #expect(ExampleLanguageDetector.needsVietnameseTranslation("[EN] She speaks kindly.") == true)
        #expect(ExampleLanguageDetector.needsVietnameseTranslation("I like Japanese tea.") == true)
        #expect(ExampleLanguageDetector.needsVietnameseTranslation("Cô ấy nói chuyện rất nhẹ nhàng.") == false)
        #expect(ExampleLanguageDetector.needsVietnameseTranslation("彼女はいつも優しいです。") == false)
        #expect(ExampleLanguageDetector.needsVietnameseTranslation("") == false)
    }

    @Test("Per-example translation caches permanently across lookups and Grammar forceRefresh supersedes Google prefetch")
    func perExampleTranslationAndGrammarForceRefreshOverride() async throws {
        let cacheURL = try makeTempURL("cache_v2.json")
        defer { try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent()) }

        let cache = TranslationCacheService(cacheFileURL: cacheURL)
        let gemini = MockGeminiClient(isConfigured: true)
        let google = MockGoogleClient()
        let apple = MockAppleFoundationClient(isAvailable: false)
        let router = TranslationRouter(cache: cache, gemini: gemini, google: google, appleFoundation: apple, reachability: MockConnectivity(connected: true))

        // Per-example translation + cache hit
        let firstEx = await router.translateExampleSentence(jpText: "猫が好きです。", englishText: "[EN] I like cats.")
        guard case .resolved(let vi1, let src1) = firstEx else {
            Issue.record("Expected example translation resolution")
            return
        }
        #expect(src1 == .geminiFlashLite)
        #expect(vi1.contains("I like cats."))
        #expect(gemini.callCount == 1)

        let secondEx = await router.translateExampleSentence(jpText: "猫が好きです。", englishText: "[EN] I like cats.")
        guard case .resolved(let vi2, let src2) = secondEx else {
            Issue.record("Expected cached example translation")
            return
        }
        #expect(src2 == .cache)
        #expect(vi2 == vi1)
        #expect(gemini.callCount == 1)

        // Background grammar prefetch with allowGemini: false caches Google result
        let grammarEntry = GrammarEntry(
            id: 777,
            pattern: "〜ばかり",
            patternKana: "ばかり",
            patternRomaji: "bakari",
            jlptLevel: 3,
            shortMeaningVi: "[EN] nothing but",
            explanationVi: "[EN] Used to express doing only one thing.",
            explanationViASCII: "used to express doing only one thing",
            formation: "Verb-te + ばかりいる",
            notesVi: ""
        )
        let prefetched = await router.translateGrammarFull(entry: grammarEntry, examples: [], preference: .auto, forceRefresh: false, allowGemini: false)
        guard case .resolved(_, let preSrc) = prefetched else {
            Issue.record("Expected Google background prefetch")
            return
        }
        #expect(preSrc == .googleOnline)

        // Explicit user "Dịch lại" (forceRefresh: true, allowGemini: true) with .auto fetches Gemini instead of stale Google prefetch
        let upgraded = await router.translateGrammarFull(entry: grammarEntry, examples: [], preference: .auto, forceRefresh: true, allowGemini: true)
        guard case .resolved(let upVal, let upSrc) = upgraded else {
            Issue.record("Expected Gemini upgrade on forceRefresh")
            return
        }
        #expect(upSrc == .geminiFlashLite)
        #expect(upVal.engineSource == .geminiFlashLite)

        let cachedAfterUpgrade = await router.translateGrammarFull(entry: grammarEntry, examples: [], preference: .auto, forceRefresh: false, allowGemini: true)
        guard case .resolved(let cachedVal, let cachedSrc) = cachedAfterUpgrade else {
            Issue.record("Expected cached Gemini translation after upgrade")
            return
        }
        #expect(cachedSrc == .cache)
        #expect(cachedVal.engineSource == .geminiFlashLite)

        // Switching to explicit Gemini 3.8 Flash with forceRefresh supersedes any prior cached engine
        let flashUpgrade = await router.translateGrammarFull(entry: grammarEntry, examples: [], preference: .geminiFlash, forceRefresh: true, allowGemini: true)
        guard case .resolved(let flashVal, let flashSrc) = flashUpgrade else {
            Issue.record("Expected Gemini 3.8 Flash overwrite on forceRefresh")
            return
        }
        #expect(flashSrc == .geminiFlash)
        #expect(flashVal.engineSource == .geminiFlash)
    }

    @Test("Gemini client folds instructions, scopes HTTP 400 retry strictly to gemma-*, and never retries 429/503 or Gemini 400")
    func gemmaCompatibilityAnd400MimeFallback() async throws {
        MockGeminiURLProtocol.reset()
        let suiteName = "kotonou.gemini.client.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let configStore = GeminiConfigStore(
            keychainService: "com.personal.kotovn.gemini.test.\(UUID().uuidString)",
            defaultsSuiteName: suiteName
        )
        configStore.proxyURLString = "https://mock.kotonou.test/gemini"

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [MockGeminiURLProtocol.self]
        let session = URLSession(configuration: sessionConfig)
        let client = GeminiTranslationClient(configStore: configStore, session: session)

        let okJSON = Data(#"{"candidates":[{"content":{"parts":[{"text":"{\"translatedText\":\"Xin chào\",\"naturalnessNote\":null,\"register\":\"Lịch sự\"}"}]}}]}"#.utf8)

        // 1. gemma-4 folds system instructions into user role and omits responseMimeType
        MockGeminiURLProtocol.handler = { _, _ in (200, okJSON) }
        let gemmaRes = try await client.translateSentence(text: "こんにちは", direction: .jaToVi, modelID: "gemma-4-27b-it")
        #expect(gemmaRes.translatedText == "Xin chào")
        #expect(MockGeminiURLProtocol.callCount == 1)
        let obj1 = try #require(try JSONSerialization.jsonObject(with: MockGeminiURLProtocol.recordedBodies[0]) as? [String: Any])
        #expect(obj1["systemInstruction"] == nil)
        let genCfg1 = try #require(obj1["generationConfig"] as? [String: Any])
        #expect(genCfg1["responseMimeType"] == nil)

        // 2. gemma-4 HTTP 400 triggers at most 1 retry without generationConfig
        MockGeminiURLProtocol.reset()
        MockGeminiURLProtocol.handler = { _, attempt in
            attempt == 1 ? (400, Data("{\"error\":{\"message\":\"generationConfig unsupported\"}}".utf8)) : (200, okJSON)
        }
        let gemmaFallback = try await client.translateSentence(text: "ありがとう", direction: .jaToVi, modelID: "gemma-4-31b-it")
        #expect(gemmaFallback.translatedText == "Xin chào")
        #expect(MockGeminiURLProtocol.callCount == 2)
        let retryBodyObj = try #require(try JSONSerialization.jsonObject(with: MockGeminiURLProtocol.recordedBodies[1]) as? [String: Any])
        #expect(retryBodyObj["generationConfig"] == nil)

        // 3. gemma-4 MUST NOT retry on HTTP 503 or 429
        for code in [503, 429] {
            MockGeminiURLProtocol.reset()
            MockGeminiURLProtocol.handler = { _, _ in (code, Data("{}".utf8)) }
            do {
                _ = try await client.translateSentence(text: "おはよう", direction: .jaToVi, modelID: "gemma-4-31b-it")
                Issue.record("Expected throw on HTTP \(code)")
            } catch {}
            #expect(MockGeminiURLProtocol.callCount == 1)
        }

        // 4. Non-Gemma Gemini model sends application/json responseMimeType and does NOT retry on HTTP 400 or 503
        MockGeminiURLProtocol.reset()
        MockGeminiURLProtocol.handler = { _, _ in (400, Data("{\"error\":{\"message\":\"bad request\"}}".utf8)) }
        do {
            _ = try await client.translateSentence(text: "こんばんは", direction: .jaToVi, modelID: "gemini-3.5-flash-lite")
            Issue.record("Expected immediate HTTP 400 error for non-Gemma model")
        } catch let err as GeminiClientError {
            #expect(err == .httpError(400))
        }
        #expect(MockGeminiURLProtocol.callCount == 1)
        let geminiObj = try #require(try JSONSerialization.jsonObject(with: MockGeminiURLProtocol.recordedBodies[0]) as? [String: Any])
        let geminiCfg = try #require(geminiObj["generationConfig"] as? [String: Any])
        #expect((geminiCfg["responseMimeType"] as? String) == "application/json")
        #expect(AppleFoundationTranslationClient.maxPromptCharacters == 2_800)
    }
}
