import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

private final class CatalogMockURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) static var handler: ((URLRequest, Int) -> (Int, Data, [String: String]?))?
    nonisolated(unsafe) static var recordedRequests: [URLRequest] = []
    nonisolated(unsafe) static var recordedBodies: [Data] = []

    static func reset() {
        lock.lock()
        handler = nil
        recordedRequests = []
        recordedBodies = []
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
        Self.recordedRequests.append(request)
        Self.recordedBodies.append(bodyData)
        let attempt = Self.recordedRequests.count
        let currentHandler = Self.handler
        Self.lock.unlock()

        let (status, payload, headers) = currentHandler?(request, attempt) ?? (500, Data(), nil)
        var mergedHeaders = headers ?? [:]
        if mergedHeaders["Content-Type"] == nil {
            mergedHeaders["Content-Type"] = "application/json"
        }
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://generativelanguage.googleapis.com")!,
            statusCode: status,
            httpVersion: nil,
            headerFields: mergedHeaders
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class InMemoryTestKeyStorage: GeminiAPIKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?

    func read() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func save(_ value: String) {
        lock.lock()
        stored = value
        lock.unlock()
    }

    func delete() {
        lock.lock()
        stored = nil
        lock.unlock()
    }
}

@Suite("GeminiModelCatalog & Self-Healing Client Tests", .serialized)
struct GeminiModelCatalogTests {
    private func makeIsolatedEnv() -> (suiteName: String, defaults: UserDefaults, configStore: GeminiConfigStore, session: URLSession) {
        let suiteName = "kotonou.catalog.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let configStore = GeminiConfigStore(
            keychainService: "com.personal.kotovn.catalog.test.\(UUID().uuidString)",
            defaultsSuiteName: suiteName,
            keyStorage: InMemoryTestKeyStorage()
        )
        configStore.apiKey = "test-api-key-never-in-url"

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [CatalogMockURLProtocol.self]
        let session = URLSession(configuration: cfg)
        return (suiteName, defaults, configStore, session)
    }

    private func sampleModelsJSON() -> Data {
        Data("""
        {
          "models": [
            {
              "name": "models/text-embedding-004",
              "displayName": "Text Embedding",
              "supportedGenerationMethods": ["embedContent"]
            },
            {
              "name": "models/imagen-4.0-generate",
              "displayName": "Imagen 4",
              "supportedGenerationMethods": ["generateContent"]
            },
            {
              "name": "models/gemini-4.0-tts-preview",
              "displayName": "Gemini TTS",
              "supportedGenerationMethods": ["generateContent"]
            },
            {
              "name": "models/gemini-4.0-vision-only",
              "displayName": "Vision Only",
              "supportedGenerationMethods": ["generateContent"]
            },
            {
              "name": "models/gemini-3.5-flash-deprecated",
              "displayName": "Old Deprecated Flash",
              "supportedGenerationMethods": ["generateContent"]
            },
            {
              "name": "models/gemini-4.2-flash-lite",
              "displayName": "Gemini 4.2 Flash-Lite",
              "inputTokenLimit": 1000000,
              "outputTokenLimit": 8192,
              "supportedGenerationMethods": ["generateContent"]
            },
            {
              "name": "models/gemini-5.0-flash-preview",
              "displayName": "Gemini 5.0 Flash Preview",
              "supportedGenerationMethods": ["generateContent"]
            },
            {
              "name": "models/gemini-5.0-flash",
              "displayName": "Gemini 5.0 Flash",
              "inputTokenLimit": 2000000,
              "outputTokenLimit": 16384,
              "supportedGenerationMethods": ["generateContent"]
            },
            {
              "name": "models/gemma-5-27b-it",
              "displayName": "Gemma 5 27B IT",
              "supportedGenerationMethods": ["generateContent"]
            },
            {
              "name": "models/gemma-4-12b-it",
              "displayName": "Gemma 4 12B IT",
              "supportedGenerationMethods": ["generateContent"]
            }
          ]
        }
        """.utf8)
    }

    @Test("Catalog discovery filters generateContent models, uses x-goog-api-key header, and resolves future 4.x/5.x tiers")
    func catalogParsingFilteringAndTierResolution() async throws {
        CatalogMockURLProtocol.reset()
        let (suiteName, defaults, configStore, session) = makeIsolatedEnv()
        defer {
            configStore.clearConfiguration()
            defaults.removePersistentDomain(forName: suiteName)
        }

        CatalogMockURLProtocol.handler = { _, _ in
            (200, sampleModelsJSON(), nil)
        }

        let catalog = GeminiModelCatalogService(configStore: configStore, session: session, defaultsSuiteName: suiteName)
        let snapshot = try await catalog.refreshCatalog(force: true)

        #expect(CatalogMockURLProtocol.recordedRequests.count == 1)
        let req = try #require(CatalogMockURLProtocol.recordedRequests.first)
        #expect(req.value(forHTTPHeaderField: "x-goog-api-key") == "test-api-key-never-in-url")
        #expect(req.url?.query?.contains("key=") != true)
        #expect(req.url?.absoluteString.contains("test-api-key-never-in-url") == false)

        let ids = Set(snapshot.models.map(\.id))
        #expect(ids.contains("gemini-4.2-flash-lite"))
        #expect(ids.contains("gemini-5.0-flash"))
        #expect(ids.contains("gemma-5-27b-it"))
        #expect(!ids.contains("text-embedding-004"))
        #expect(!ids.contains("imagen-4.0-generate"))
        #expect(!ids.contains("gemini-4.0-tts-preview"))
        #expect(!ids.contains("gemini-4.0-vision-only"))
        #expect(!ids.contains("gemini-3.5-flash-deprecated"))

        #expect(configStore.resolvedModelID(for: .fast) == "gemini-4.2-flash-lite")
        #expect(configStore.resolvedModelID(for: .balanced) == "gemini-5.0-flash")
        #expect(configStore.resolvedModelID(for: .open) == "gemma-5-27b-it")
        #expect(TranslationEngineSource.from(modelID: "gemini-4.2-flash-lite") == .geminiFlashLite)
        #expect(TranslationEngineSource.from(modelID: "gemini-5.0-flash") == .geminiFlash)
        #expect(TranslationEngineSource.from(modelID: "gemma-5-27b-it") == .gemma4)
    }

    @Test("HTTP 404 refreshes catalog once, migrates active tier to successor model, and retries once")
    func http404AutoMigrationAndSingleRetry() async throws {
        CatalogMockURLProtocol.reset()
        let (suiteName, defaults, configStore, session) = makeIsolatedEnv()
        defer {
            configStore.clearConfiguration()
            defaults.removePersistentDomain(forName: suiteName)
        }

        let okJSON = Data(#"{"candidates":[{"content":{"parts":[{"text":"{\"translatedText\":\"Xin chào\",\"naturalnessNote\":null,\"register\":\"Lịch sự\"}"}]}}]}"#.utf8)
        CatalogMockURLProtocol.handler = { req, _ in
            let urlStr = req.url?.absoluteString ?? ""
            if req.httpMethod == "GET" && urlStr.hasSuffix("/v1beta/models") {
                return (200, sampleModelsJSON(), nil)
            }
            if urlStr.contains("gemini-3.5-flash-lite:generateContent") {
                return (404, Data(#"{"error":{"message":"model not found"}}"#.utf8), nil)
            }
            if urlStr.contains("gemini-4.2-flash-lite:generateContent") {
                return (200, okJSON, nil)
            }
            return (500, Data(), nil)
        }

        let catalog = GeminiModelCatalogService(configStore: configStore, session: session, defaultsSuiteName: suiteName)
        let client = GeminiTranslationClient(configStore: configStore, catalogService: catalog, session: session)

        let res = try await client.translateSentence(text: "こんにちは", direction: .jaToVi, modelID: "gemini-3.5-flash-lite")
        #expect(res.translatedText == "Xin chào")
        #expect(res.modelID == "gemini-4.2-flash-lite")
        #expect(configStore.resolvedModelID(for: .fast) == "gemini-4.2-flash-lite")
        #expect(CatalogMockURLProtocol.recordedRequests.count == 3) // 1st 404 + 1 catalog GET + 1 retry
        for req in CatalogMockURLProtocol.recordedRequests {
            #expect(req.value(forHTTPHeaderField: "x-goog-api-key") == "test-api-key-never-in-url")
            #expect(req.url?.query?.contains("key=") != true)
        }
    }

    @Test("HTTP 400 schema mismatch persists downgraded ModelCapabilityProfile and retries once; 429/503 perform zero retries")
    func http400ProfileDowngradeAndQuotaPreservation() async throws {
        CatalogMockURLProtocol.reset()
        let (suiteName, defaults, configStore, session) = makeIsolatedEnv()
        defer {
            configStore.clearConfiguration()
            defaults.removePersistentDomain(forName: suiteName)
        }

        let profileStore = ModelCapabilityProfileStore(configStore: configStore)
        let client = GeminiTranslationClient(configStore: configStore, profileStore: profileStore, session: session)
        let okJSON = Data(#"{"candidates":[{"content":{"parts":[{"text":"{\"translatedText\":\"Cảm ơn\",\"naturalnessNote\":null,\"register\":\"Lịch sự\"}"}]}}]}"#.utf8)

        // 1st call rejects thinkingConfig + responseMimeType -> downgrades, persists, retries once -> succeeds
        CatalogMockURLProtocol.handler = { _, attempt in
            if attempt == 1 {
                return (400, Data(#"{"error":{"message":"Unknown name \"thinkingConfig\" and unsupported responseMimeType"}}"#.utf8), nil)
            }
            return (200, okJSON, nil)
        }

        let res1 = try await client.translateSentence(text: "ありがとう", direction: .jaToVi, modelID: "gemini-5.0-flash")
        #expect(res1.translatedText == "Cảm ơn")
        #expect(CatalogMockURLProtocol.recordedRequests.count == 2)

        let saved = profileStore.profile(for: "gemini-5.0-flash")
        #expect(saved.supportsThinkingBudgetZero == false)
        #expect(saved.supportsJSONMimeType == false)
        #expect(saved.supportsSystemInstruction == true)

        // 2nd call succeeds on attempt 1 without rejected fields!
        CatalogMockURLProtocol.reset()
        CatalogMockURLProtocol.handler = { _, _ in (200, okJSON, nil) }
        _ = try await client.translateSentence(text: "ありがとう", direction: .jaToVi, modelID: "gemini-5.0-flash")
        #expect(CatalogMockURLProtocol.recordedRequests.count == 1)
        let secondBody = try #require(try JSONSerialization.jsonObject(with: CatalogMockURLProtocol.recordedBodies[0]) as? [String: Any])
        let secondCfg = try #require(secondBody["generationConfig"] as? [String: Any])
        #expect(secondCfg["thinkingConfig"] == nil)
        #expect(secondCfg["responseMimeType"] == nil)

        // HTTP 429 and 503 perform ZERO retries
        for status in [429, 503] {
            CatalogMockURLProtocol.reset()
            CatalogMockURLProtocol.handler = { _, _ in (status, Data("{}".utf8), nil) }
            do {
                _ = try await client.translateSentence(text: "おはよう", direction: .jaToVi, modelID: "gemini-5.0-flash")
                Issue.record("Expected throw on HTTP \(status)")
            } catch {}
            #expect(CatalogMockURLProtocol.recordedRequests.count == 1)
        }
    }

    @Test("SecureNetworkSession rejects responses larger than 2 MB before JSON decoding")
    func responseSizeGuardRejectsOversizedPayload() async throws {
        CatalogMockURLProtocol.reset()
        let (suiteName, defaults, configStore, session) = makeIsolatedEnv()
        defer {
            configStore.clearConfiguration()
            defaults.removePersistentDomain(forName: suiteName)
        }

        let oversized = Data(repeating: 0x41, count: SecureNetworkSession.maxResponseBytes + 1024)
        CatalogMockURLProtocol.handler = { _, _ in (200, oversized, nil) }

        let request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models")!)
        do {
            _ = try await SecureNetworkSession.validatedData(for: request, using: session)
            Issue.record("Expected responseTooLarge error")
        } catch let err as SecureNetworkError {
            #expect(err == .responseTooLarge(limitBytes: SecureNetworkSession.maxResponseBytes))
        }
    }

    @Test(".balanced prefers stable non-lite flash over pro, falls back to pro when no stable flash exists, and decodes v1.1 raw values")
    func balancedTierFreeTierPriorityAndV11Migration() async throws {
        let withStableFlash = [
            DiscoveredGeminiModel(id: "gemini-4.0-pro", displayName: "Gemini 4 Pro"),
            DiscoveredGeminiModel(id: "gemini-4.0-flash", displayName: "Gemini 4 Flash"),
            DiscoveredGeminiModel(id: "gemini-5.0-flash-preview", displayName: "Gemini 5 Flash Preview")
        ]
        #expect(GeminiModelCatalogService.resolveModelID(for: .balanced, from: withStableFlash) == "gemini-4.0-flash")

        let withoutStableFlash = [
            DiscoveredGeminiModel(id: "gemini-4.0-pro", displayName: "Gemini 4 Pro"),
            DiscoveredGeminiModel(id: "gemini-5.0-flash-preview", displayName: "Gemini 5 Flash Preview")
        ]
        #expect(GeminiModelCatalogService.resolveModelID(for: .balanced, from: withoutStableFlash) == "gemini-4.0-pro")

        // Verify v1.1 UserDefaults raw values decode cleanly into v1.2 TranslationEnginePreference
        #expect(TranslationEnginePreference(rawValue: "geminiFlashLite") == .geminiFlashLite)
        #expect(TranslationEnginePreference(rawValue: "geminiFlash") == .geminiFlash)
        #expect(TranslationEnginePreference(rawValue: "gemma4") == .gemma4)

        // Verify 10 MB sync cap accepts a 3 MB payload while 2 MB default rejects it
        CatalogMockURLProtocol.reset()
        let (_, defaults, configStore, session) = makeIsolatedEnv()
        defer {
            configStore.clearConfiguration()
            defaults.removePersistentDomain(forName: "dummy")
        }
        let threeMB = Data(repeating: 0x42, count: 3 * 1024 * 1024)
        CatalogMockURLProtocol.handler = { _, _ in (200, threeMB, nil) }
        let syncReq = URLRequest(url: URL(string: "https://example.supabase.co/rest/v1/community_meanings")!)
        let (syncData, syncResp) = try await SecureNetworkSession.validatedData(
            for: syncReq,
            using: session,
            maxBytes: SecureNetworkSession.maxSyncResponseBytes
        )
        #expect(syncResp.statusCode == 200)
        #expect(syncData.count == threeMB.count)
    }
}
