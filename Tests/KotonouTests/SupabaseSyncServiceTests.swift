import Foundation
import SwiftData
import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

private final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _value
    }
    func setTrue() {
        lock.lock()
        defer { lock.unlock() }
        _value = true
    }
}

private final class MockSupabaseURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest, Data?) throws -> (Int, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        let bodyData = request.httpBody ?? Self.readBodyStream(request.httpBodyStream)

        do {
            let (status, data) = try handler(request, bodyData)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    private static func readBodyStream(_ stream: InputStream?) -> Data? {
        guard let stream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let readCount = stream.read(buffer, maxLength: bufSize)
            if readCount <= 0 { break }
            data.append(buffer, count: readCount)
        }
        return data
    }
}

@Suite("SupabaseSyncService Tests", .serialized)
struct SupabaseSyncServiceTests {
    private func makeMockSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockSupabaseURLProtocol.self]
        return URLSession(configuration: cfg)
    }

    private func makeTestConfig() -> SupabaseConfig {
        SupabaseConfig(
            projectURLString: "https://example.supabase.co",
            anonKey: "test-anon-key",
            deviceID: "11111111-2222-3333-4444-555555555555",
            displayName: "Minh"
        )
    }

    @MainActor
    @Test("GET entry meanings, offline publish queue flush, RPC upvote toggle, and RPC delete")
    func fullSupabaseSyncCycleWithMockURLProtocol() async throws {
        let container = try UserDataStore.makeContainer(inMemory: true)
        let context = container.mainContext
        let config = makeTestConfig()
        let suiteName = "kotonou.test.sync.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let service = SupabaseSyncService(
            session: makeMockSession(),
            defaults: defaults,
            configProvider: { config }
        )

        let existingRemoteID = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!

        // 1. Test GET /rest/v1/community_meanings
        MockSupabaseURLProtocol.handler = { req, _ in
            #expect(req.httpMethod == "GET")
            #expect(req.url?.path == "/rest/v1/community_meanings")
            #expect(req.value(forHTTPHeaderField: "apikey") == "test-anon-key")
            let payload = """
            [
              {
                "id": "\(existingRemoteID.uuidString.lowercased())",
                "entry_key": "vocab:1582710",
                "headword": "日本",
                "meaning_vi": "Đất nước Mặt Trời Mọc",
                "note": "Cách gọi văn chương",
                "example_jp": null,
                "example_vi": null,
                "author_name": "Hana",
                "author_device_id": "other-device-id-00000000000000000000",
                "upvotes": 4,
                "created_at": "2026-12-10T08:00:00Z",
                "updated_at": "2026-12-10T08:00:00Z"
              }
            ]
            """
            return (200, Data(payload.utf8))
        }

        await service.fetchEntryMeanings(entryKey: "vocab:1582710", context: context)
        let fetched = try context.fetch(FetchDescriptor<CommunityMeaningCache>())
        #expect(fetched.count == 1)
        let fetchedItem = try #require(fetched.first)
        #expect(fetchedItem.meaningVI == "Đất nước Mặt Trời Mọc")
        #expect(fetchedItem.upvotes == 4)
        #expect(!fetchedItem.isOwnContribution)

        // 2. Test RPC toggle_meaning_upvote
        MockSupabaseURLProtocol.handler = { req, body in
            #expect(req.httpMethod == "POST")
            #expect(req.url?.path == "/rest/v1/rpc/toggle_meaning_upvote")
            if let body {
                let text = String(data: body, encoding: .utf8) ?? ""
                #expect(text.contains(config.deviceID))
            }
            return (200, Data(#"{"new_upvotes": 5, "did_upvote": true}"#.utf8))
        }

        await service.toggleUpvote(item: fetchedItem, context: context)
        #expect(fetchedItem.didUpvoteLocally == true)
        #expect(fetchedItem.upvotes == 5)

        // 3. Test offline publish -> queued pendingUpload -> flushed cleanly when online
        MockSupabaseURLProtocol.handler = { _, _ in
            throw URLError(.notConnectedToInternet)
        }
        let queued = await service.publishMeaning(
            entryKey: "kanji:咲",
            headword: "咲",
            meaningVI: "nở hoa",
            context: context
        )
        #expect(queued.syncState == "pendingUpload")
        #expect(queued.isOwnContribution == true)

        let queuedIDString = queued.remoteID.uuidString.lowercased()
        MockSupabaseURLProtocol.handler = { req, body in
            if req.httpMethod == "POST" && req.url?.path == "/rest/v1/community_meanings" {
                if let body {
                    let text = String(data: body, encoding: .utf8) ?? ""
                    #expect(text.contains("\"author_device_id\""))
                    #expect(!text.contains("\"device_id\""))
                }
                let createdJSON = """
                [
                  {
                    "id": "\(queuedIDString)",
                    "entry_key": "kanji:咲",
                    "headword": "咲",
                    "meaning_vi": "nở hoa",
                    "note": null,
                    "example_jp": null,
                    "example_vi": null,
                    "author_name": "Minh",
                    "author_device_id": "\(config.deviceID)",
                    "upvotes": 0,
                    "created_at": "2026-12-14T02:00:00Z",
                    "updated_at": "2026-12-14T02:00:00Z"
                  }
                ]
                """
                return (201, Data(createdJSON.utf8))
            }
            return (200, Data("[]".utf8))
        }
        await service.flushPendingQueue(context: context)
        #expect(queued.syncState == "synced")

        // 4. Test RPC delete_community_meaning
        let deletedFlag = AtomicFlag()
        MockSupabaseURLProtocol.handler = { req, _ in
            if req.url?.path == "/rest/v1/rpc/delete_community_meaning" {
                deletedFlag.setTrue()
                return (204, Data())
            }
            return (200, Data("[]".utf8))
        }
        await service.deleteOwnMeaning(item: queued, context: context)
        #expect(deletedFlag.value == true)
    }

    @MainActor
    @Test("sb_publishable omits Bearer header, legacy JWT includes Bearer, fractional Postgres dates decode, and testConnection measures latency")
    func authHeadersDateDecodingAndConnectionDiagnostic() async throws {
        let container = try UserDataStore.makeContainer(inMemory: true)
        let context = container.mainContext
        let suiteName = "kotonou.test.auth.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!

        // 1. Modern sb_publishable_... key + baseURL already containing `/rest/v1/`
        let modernConfig = SupabaseConfig(
            projectURLString: "https://example.supabase.co/rest/v1/",
            anonKey: "sb_publishable_TestKey123",
            deviceID: "11111111-2222-3333-4444-555555555555"
        )
        #expect(modernConfig.isLegacyJWTKey == false)
        #expect(modernConfig.restBaseURL?.absoluteString == "https://example.supabase.co/rest/v1")

        let modernService = SupabaseSyncService(
            session: makeMockSession(),
            defaults: defaults,
            configProvider: { modernConfig }
        )

        let id1 = UUID()
        MockSupabaseURLProtocol.handler = { req, _ in
            #expect(req.url?.path == "/rest/v1/community_meanings")
            #expect(req.url?.absoluteString.contains("eq.vocab%3A12345") == true)
            #expect(req.value(forHTTPHeaderField: "apikey") == "sb_publishable_TestKey123")
            #expect(req.value(forHTTPHeaderField: "Authorization") == nil)

            let payload = """
            [
              {
                "id": "\(id1.uuidString.lowercased())",
                "entry_key": "vocab:12345",
                "headword": "食べる",
                "meaning_vi": "ăn",
                "note": null,
                "example_jp": null,
                "example_vi": null,
                "author_name": "An",
                "author_device_id": "dev-other-00000000000000000000",
                "upvotes": 2,
                "created_at": "2026-12-14T03:50:12.654321+00:00",
                "updated_at": "2026-12-14T03:55:00+00"
              }
            ]
            """
            return (200, Data(payload.utf8))
        }

        await modernService.fetchEntryMeanings(entryKey: "vocab:12345", context: context)
        let rows = try context.fetch(FetchDescriptor<CommunityMeaningCache>())
        #expect(rows.count == 1)
        #expect(rows.first?.meaningVI == "ăn")
        #expect(modernService.lastSyncError == nil)

        // 2. testConnection() diagnostic
        MockSupabaseURLProtocol.handler = { req, _ in
            #expect(req.url?.path == "/rest/v1/community_meanings")
            return (200, Data("[]".utf8))
        }
        let diag = await modernService.testConnection()
        #expect(diag.isSuccess == true)
        #expect(diag.statusCode == 200)
        #expect(diag.latencyMs >= 0)
        #expect(diag.message.contains("HTTP 200"))

        // 3. Legacy JWT key sends both apikey AND Authorization: Bearer
        let jwtKey = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJyb2xlIjoiYW5vbiJ9.sig"
        let legacyConfig = SupabaseConfig(
            projectURLString: "https://example.supabase.co",
            anonKey: jwtKey,
            deviceID: "11111111-2222-3333-4444-555555555555"
        )
        #expect(legacyConfig.isLegacyJWTKey == true)
        let legacyService = SupabaseSyncService(
            session: makeMockSession(),
            defaults: defaults,
            configProvider: { legacyConfig }
        )

        MockSupabaseURLProtocol.handler = { req, _ in
            #expect(req.value(forHTTPHeaderField: "apikey") == jwtKey)
            #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer \(jwtKey)")
            return (200, Data("[]".utf8))
        }
        let legacyDiag = await legacyService.testConnection()
        #expect(legacyDiag.isSuccess == true)
    }

    @MainActor
    @Test("syncDelta initial, incremental, and corrupted lastSyncISO produce valid PostgREST queries with zero bare true values")
    func syncDeltaPostgRESTQueryValidation() async throws {
        let container = try UserDataStore.makeContainer(inMemory: true)
        let context = container.mainContext
        let config = makeTestConfig()
        let suiteName = "kotonou.test.syncdelta.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let service = SupabaseSyncService(
            session: makeMockSession(),
            defaults: defaults,
            configProvider: { config }
        )

        #expect(SupabaseSyncService.isValidPostgRESTQueryPair(key: "order", value: "updated_at.asc") == true)
        #expect(SupabaseSyncService.isValidPostgRESTQueryPair(key: "updated_at", value: "gt.2026-12-14T00:00:00Z") == true)
        #expect(SupabaseSyncService.isValidPostgRESTQueryPair(key: "select", value: "true") == true)
        #expect(SupabaseSyncService.isValidPostgRESTQueryPair(key: "is_deleted", value: "true") == false)
        #expect(SupabaseSyncService.isValidPostgRESTQueryPair(key: "updated_at", value: "true") == false)

        // 1. Initial sync (lastSyncISO == nil)
        MockSupabaseURLProtocol.handler = { req, _ in
            #expect(req.httpMethod == "GET")
            #expect(req.url?.path == "/rest/v1/community_meanings")
            let components = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)
            let items = components?.queryItems ?? []
            #expect(items.contains(URLQueryItem(name: "order", value: "updated_at.asc")))
            #expect(items.contains(URLQueryItem(name: "limit", value: "200")))
            #expect(!items.contains(where: { $0.name == "updated_at" }))
            for item in items {
                #expect(item.value != "true")
                #expect(SupabaseSyncService.isValidPostgRESTQueryPair(key: item.name, value: item.value ?? ""))
            }
            return (200, Data("[]".utf8))
        }

        await service.syncDelta(context: context)
        #expect(service.lastSyncError == nil)
        let savedISO = defaults.string(forKey: SupabaseConfig.lastSyncISOKey)
        #expect(savedISO != nil)
        #expect(SupabaseSyncService.parseISO8601(savedISO) != nil)

        // 2. Incremental sync (lastSyncISO != nil)
        let incrementalISO = "2026-12-14T04:00:00.123Z"
        defaults.set(incrementalISO, forKey: SupabaseConfig.lastSyncISOKey)
        MockSupabaseURLProtocol.handler = { req, _ in
            let components = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)
            let items = components?.queryItems ?? []
            #expect(items.contains(URLQueryItem(name: "updated_at", value: "gt.\(incrementalISO)")))
            #expect(items.contains(URLQueryItem(name: "order", value: "updated_at.asc")))
            #expect(items.contains(URLQueryItem(name: "limit", value: "200")))
            for item in items {
                #expect(item.value != "true")
                #expect(SupabaseSyncService.isValidPostgRESTQueryPair(key: item.name, value: item.value ?? ""))
            }
            return (200, Data("[]".utf8))
        }

        await service.syncDelta(context: context)
        #expect(service.lastSyncError == nil)

        // 3. Corrupted lastSyncISOKey (e.g. "true") is discarded safely
        defaults.set("true", forKey: SupabaseConfig.lastSyncISOKey)
        MockSupabaseURLProtocol.handler = { req, _ in
            let components = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)
            let items = components?.queryItems ?? []
            #expect(!items.contains(where: { $0.name == "updated_at" }))
            for item in items {
                #expect(item.value != "true")
                #expect(SupabaseSyncService.isValidPostgRESTQueryPair(key: item.name, value: item.value ?? ""))
            }
            return (200, Data("[]".utf8))
        }

        await service.syncDelta(context: context)
        #expect(service.lastSyncError == nil)
    }
}
