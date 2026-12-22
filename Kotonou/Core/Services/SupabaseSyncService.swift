import Foundation
import Observation
import SwiftData

public struct SupabaseConnectionResult: Sendable, Equatable {
    public let isSuccess: Bool
    public let statusCode: Int?
    public let latencyMs: Int
    public let message: String

    public init(isSuccess: Bool, statusCode: Int?, latencyMs: Int, message: String) {
        self.isSuccess = isSuccess
        self.statusCode = statusCode
        self.latencyMs = latencyMs
        self.message = message
    }
}

/// Pure `URLSession` + `Codable` PostgREST client for syncing shared community meanings,
/// upvotes, edits, deletes, and offline-first pending upload/delete queues.
@MainActor
@Observable
public final class SupabaseSyncService {
    public private(set) var isSyncing: Bool = false
    public private(set) var lastSyncDate: Date?
    public private(set) var lastSyncError: String?

    /// Compatibility alias for callers reading `lastErrorMessage`.
    public var lastErrorMessage: String? { lastSyncError }

    private let session: URLSession
    private let defaults: UserDefaults
    private let configProvider: (@Sendable () -> SupabaseConfig)?

    public static func makeFastSession() -> URLSession {
        SecureNetworkSession.makeTranslationSession(
            requestTimeout: 8,
            resourceTimeout: 12,
            maxConnectionsPerHost: 4
        )
    }

    public init(
        session: URLSession = SupabaseSyncService.makeFastSession(),
        defaults: UserDefaults = .standard,
        configProvider: (@Sendable () -> SupabaseConfig)? = nil
    ) {
        self.session = session
        self.defaults = defaults
        self.configProvider = configProvider
        if let saved = defaults.string(forKey: SupabaseConfig.lastSyncISOKey),
           let parsed = Self.parseISO8601(saved) {
            self.lastSyncDate = parsed
        }
    }

    public var currentConfig: SupabaseConfig {
        configProvider?() ?? SupabaseConfig.current(defaults: defaults)
    }

    // MARK: - DTOs

    private struct RemoteCommunityMeaning: Codable {
        let id: UUID
        let entryKey: String
        let headword: String
        let meaningVi: String
        let note: String?
        let exampleJp: String?
        let exampleVi: String?
        let authorName: String?
        let deviceId: String?
        let upvotes: Int?
        let createdAt: Date?
        let updatedAt: Date?

        enum CodingKeys: String, CodingKey {
            case id
            case entryKey = "entry_key"
            case headword
            case meaningVi = "meaning_vi"
            case note
            case exampleJp = "example_jp"
            case exampleVi = "example_vi"
            case authorName = "author_name"
            case deviceId = "author_device_id"
            case upvotes
            case createdAt = "created_at"
            case updatedAt = "updated_at"
        }
    }

    private struct PublishMeaningPayload: Encodable {
        let id: UUID
        let entryKey: String
        let headword: String
        let meaningVi: String
        let note: String?
        let exampleJp: String?
        let exampleVi: String?
        let authorName: String
        let deviceId: String

        enum CodingKeys: String, CodingKey {
            case id
            case entryKey = "entry_key"
            case headword
            case meaningVi = "meaning_vi"
            case note
            case exampleJp = "example_jp"
            case exampleVi = "example_vi"
            case authorName = "author_name"
            case deviceId = "author_device_id"
        }
    }

    private struct ToggleUpvotePayload: Encodable {
        let pMeaningId: UUID
        let pDeviceId: String

        enum CodingKeys: String, CodingKey {
            case pMeaningId = "p_meaning_id"
            case pDeviceId = "p_device_id"
        }
    }

    private struct ToggleUpvoteResponse: Decodable {
        let newUpvotes: Int
        let didUpvote: Bool

        enum CodingKeys: String, CodingKey {
            case newUpvotes = "new_upvotes"
            case didUpvote = "did_upvote"
        }
    }

    private struct UpdateMeaningPayload: Encodable {
        let pMeaningId: UUID
        let pDeviceId: String
        let pMeaningVi: String
        let pNote: String?
        let pExampleJp: String?
        let pExampleVi: String?

        enum CodingKeys: String, CodingKey {
            case pMeaningId = "p_meaning_id"
            case pDeviceId = "p_device_id"
            case pMeaningVi = "p_meaning_vi"
            case pNote = "p_note"
            case pExampleJp = "p_example_jp"
            case pExampleVi = "p_example_vi"
        }
    }

    private struct DeleteMeaningPayload: Encodable {
        let pMeaningId: UUID
        let pDeviceId: String

        enum CodingKeys: String, CodingKey {
            case pMeaningId = "p_meaning_id"
            case pDeviceId = "p_device_id"
        }
    }

    // MARK: - Live Diagnostic Test

    public func testConnection() async -> SupabaseConnectionResult {
        let cfg = currentConfig
        guard cfg.isConfigured else {
            return SupabaseConnectionResult(
                isSuccess: false,
                statusCode: nil,
                latencyMs: 0,
                message: "Chưa cấu hình URL/Key Supabase hợp lệ."
            )
        }
        guard let url = makeRESTURL(
            config: cfg,
            path: "community_meanings",
            queryPairs: [("select", "id"), ("limit", "1")]
        ) else {
            return SupabaseConnectionResult(
                isSuccess: false,
                statusCode: nil,
                latencyMs: 0,
                message: "URL Supabase không hợp lệ."
            )
        }

        var req = authorizedRequest(url: url, method: "GET", config: cfg)
        req.timeoutInterval = 8.0

        let clock = ContinuousClock()
        let start = clock.now

        do {
            let (data, http) = try await SecureNetworkSession.validatedData(
                for: req,
                using: session,
                maxBytes: SecureNetworkSession.maxSyncResponseBytes
            )
            let elapsed = start.duration(to: clock.now)
            let ms = max(0, Int(elapsed.components.seconds * 1000) + Int(elapsed.components.attoseconds / 1_000_000_000_000_000))
            if (200...299).contains(http.statusCode) {
                lastSyncError = nil
                return SupabaseConnectionResult(
                    isSuccess: true,
                    statusCode: http.statusCode,
                    latencyMs: ms,
                    message: "Kết nối tốt · HTTP \(http.statusCode) · \(ms)ms"
                )
            } else {
                let err = Self.formatHTTPError(status: http.statusCode, data: data)
                lastSyncError = err
                return SupabaseConnectionResult(
                    isSuccess: false,
                    statusCode: http.statusCode,
                    latencyMs: ms,
                    message: "\(err) (\(ms)ms)"
                )
            }
        } catch {
            let elapsed = start.duration(to: clock.now)
            let ms = max(0, Int(elapsed.components.seconds * 1000) + Int(elapsed.components.attoseconds / 1_000_000_000_000_000))
            lastSyncError = error.localizedDescription
            return SupabaseConnectionResult(
                isSuccess: false,
                statusCode: nil,
                latencyMs: ms,
                message: "Lỗi mạng (\(ms)ms): \(error.localizedDescription)"
            )
        }
    }

    // MARK: - Fetch & Delta Sync

    public func fetchEntryMeanings(entryKey: String, context: ModelContext) async {
        let cfg = currentConfig
        guard cfg.isConfigured,
              let url = makeRESTURL(
                config: cfg,
                path: "community_meanings",
                queryPairs: [
                    ("entry_key", "eq.\(entryKey)"),
                    ("order", "upvotes.desc,created_at.desc"),
                    ("limit", "50")
                ]
              ) else { return }

        var req = authorizedRequest(url: url, method: "GET", config: cfg)
        req.timeoutInterval = 8.0

        isSyncing = true
        defer { isSyncing = false }

        do {
            let (data, http) = try await SecureNetworkSession.validatedData(
                for: req,
                using: session,
                maxBytes: SecureNetworkSession.maxSyncResponseBytes
            )
            guard (200...299).contains(http.statusCode) else {
                lastSyncError = Self.formatHTTPError(status: http.statusCode, data: data)
                return
            }
            let remotes = try Self.makeJSONDecoder().decode([RemoteCommunityMeaning].self, from: data)
            upsert(remotes: remotes, config: cfg, context: context)
            lastSyncError = nil
        } catch {
            lastSyncError = error.localizedDescription
        }
    }

    public func syncDelta(context: ModelContext) async {
        let cfg = currentConfig
        guard cfg.isConfigured else { return }

        isSyncing = true
        defer { isSyncing = false }

        lastSyncError = nil
        await flushPendingQueue(context: context)
        let queueError = lastSyncError

        var queryPairs: [(String, String)] = [
            ("order", "updated_at.asc"),
            ("limit", "200")
        ]
        if let savedLastSync = defaults.string(forKey: SupabaseConfig.lastSyncISOKey) {
            let trimmed = savedLastSync.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, Self.parseISO8601(trimmed) != nil {
                queryPairs.insert(("updated_at", "gt.\(trimmed)"), at: 0)
            } else {
                defaults.removeObject(forKey: SupabaseConfig.lastSyncISOKey)
            }
        }
        guard let url = makeRESTURL(config: cfg, path: "community_meanings", queryPairs: queryPairs) else { return }

        var req = authorizedRequest(url: url, method: "GET", config: cfg)
        req.timeoutInterval = 8.0

        do {
            let (data, http) = try await SecureNetworkSession.validatedData(
                for: req,
                using: session,
                maxBytes: SecureNetworkSession.maxSyncResponseBytes
            )
            guard (200...299).contains(http.statusCode) else {
                lastSyncError = queueError ?? Self.formatHTTPError(status: http.statusCode, data: data)
                return
            }
            let remotes = try Self.makeJSONDecoder().decode([RemoteCommunityMeaning].self, from: data)
            upsert(remotes: remotes, config: cfg, context: context)
            let now = Date()
            lastSyncDate = now
            defaults.set(Self.formatISO8601(now), forKey: SupabaseConfig.lastSyncISOKey)
            lastSyncError = queueError
        } catch {
            lastSyncError = queueError ?? error.localizedDescription
        }
    }

    // MARK: - Publish & Offline Queue Flush

    @discardableResult
    public func publishMeaning(
        entryKey: String,
        headword: String,
        meaningVI: String,
        note: String? = nil,
        exampleJP: String? = nil,
        exampleVI: String? = nil,
        context: ModelContext
    ) async -> CommunityMeaningCache {
        let cfg = currentConfig
        let localItem = CommunityMeaningCache(
            remoteID: UUID(),
            entryKey: entryKey,
            headword: headword,
            meaningVI: meaningVI.trimmingCharacters(in: .whitespacesAndNewlines),
            note: note?.trimmingCharacters(in: .whitespacesAndNewlines),
            exampleJP: exampleJP?.trimmingCharacters(in: .whitespacesAndNewlines),
            exampleVI: exampleVI?.trimmingCharacters(in: .whitespacesAndNewlines),
            authorName: cfg.displayName,
            isOwnContribution: true,
            upvotes: 0,
            didUpvoteLocally: false,
            isHiddenLocally: false,
            syncState: "pendingUpload",
            createdAt: Date(),
            updatedAt: Date()
        )
        context.insert(localItem)
        try? context.save()

        await uploadSinglePending(localItem, config: cfg, context: context)
        return localItem
    }

    public func flushPendingQueue(context: ModelContext) async {
        let cfg = currentConfig
        guard cfg.isConfigured else { return }

        let uploadDesc = FetchDescriptor<CommunityMeaningCache>(
            predicate: #Predicate { $0.syncState == "pendingUpload" }
        )
        if let pendingUploads = try? context.fetch(uploadDesc) {
            for item in pendingUploads {
                await uploadSinglePending(item, config: cfg, context: context)
            }
        }

        let deleteDesc = FetchDescriptor<CommunityMeaningCache>(
            predicate: #Predicate { $0.syncState == "pendingDelete" }
        )
        if let pendingDeletes = try? context.fetch(deleteDesc) {
            for item in pendingDeletes {
                await performRemoteDelete(item, config: cfg, context: context)
            }
        }
    }

    private func uploadSinglePending(
        _ item: CommunityMeaningCache,
        config cfg: SupabaseConfig,
        context: ModelContext
    ) async {
        guard cfg.isConfigured,
              let url = makeRESTURL(config: cfg, path: "community_meanings") else { return }
        var req = authorizedRequest(url: url, method: "POST", config: cfg)
        req.setValue("return=representation", forHTTPHeaderField: "Prefer")

        let clampedEntryKey = String(item.entryKey.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        let clampedHeadword = String(item.headword.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        let trimmedMeaning = item.meaningVI.trimmingCharacters(in: .whitespacesAndNewlines)
        let clampedMeaning = String(trimmedMeaning.prefix(280))
        let clampedNote: String?
        if let trimmedNote = item.note?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedNote.isEmpty {
            clampedNote = String(trimmedNote.prefix(500))
        } else {
            clampedNote = nil
        }
        let clampedJP: String?
        if let trimmedJP = item.exampleJP?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedJP.isEmpty {
            clampedJP = String(trimmedJP.prefix(240))
        } else {
            clampedJP = nil
        }
        let clampedVI: String?
        if let trimmedVI = item.exampleVI?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedVI.isEmpty {
            clampedVI = String(trimmedVI.prefix(240))
        } else {
            clampedVI = nil
        }
        let trimmedAuthor = item.authorName.trimmingCharacters(in: .whitespacesAndNewlines)
        let clampedAuthor = trimmedAuthor.isEmpty ? "Bạn học Kotonou" : String(trimmedAuthor.prefix(40))

        let payload = PublishMeaningPayload(
            id: item.remoteID,
            entryKey: clampedEntryKey,
            headword: clampedHeadword,
            meaningVi: clampedMeaning,
            note: clampedNote,
            exampleJp: clampedJP,
            exampleVi: clampedVI,
            authorName: clampedAuthor,
            deviceId: cfg.deviceID
        )

        do {
            req.httpBody = try JSONEncoder().encode(payload)
            let (data, http) = try await SecureNetworkSession.validatedData(
                for: req,
                using: session,
                maxBytes: SecureNetworkSession.maxSyncResponseBytes
            )
            guard (200...299).contains(http.statusCode) else {
                lastSyncError = Self.formatHTTPError(status: http.statusCode, data: data)
                return
            }
            if let created = try? Self.makeJSONDecoder().decode([RemoteCommunityMeaning].self, from: data).first {
                item.remoteID = created.id
                item.upvotes = created.upvotes ?? item.upvotes
                item.updatedAt = created.updatedAt ?? Date()
            }
            item.syncState = "synced"
            lastSyncError = nil
            try? context.save()
        } catch {
            lastSyncError = error.localizedDescription
        }
    }

    // MARK: - Upvote, Edit & Delete RPCs

    public func toggleUpvote(item: CommunityMeaningCache, context: ModelContext) async {
        // Optimistic toggle
        let nextDidUpvote = !item.didUpvoteLocally
        item.didUpvoteLocally = nextDidUpvote
        item.upvotes = max(0, item.upvotes + (nextDidUpvote ? 1 : -1))
        try? context.save()

        let cfg = currentConfig
        guard cfg.isConfigured,
              let url = makeRESTURL(config: cfg, path: "rpc/toggle_meaning_upvote") else { return }

        var req = authorizedRequest(url: url, method: "POST", config: cfg)

        do {
            req.httpBody = try JSONEncoder().encode(
                ToggleUpvotePayload(pMeaningId: item.remoteID, pDeviceId: cfg.deviceID)
            )
            let (data, http) = try await SecureNetworkSession.validatedData(
                for: req,
                using: session,
                maxBytes: SecureNetworkSession.maxSyncResponseBytes
            )
            guard (200...299).contains(http.statusCode) else {
                lastSyncError = Self.formatHTTPError(status: http.statusCode, data: data)
                return
            }
            if let obj = try? JSONDecoder().decode(ToggleUpvoteResponse.self, from: data) {
                item.upvotes = obj.newUpvotes
                item.didUpvoteLocally = obj.didUpvote
                try? context.save()
            } else if let arr = try? JSONDecoder().decode([ToggleUpvoteResponse].self, from: data),
                      let first = arr.first {
                item.upvotes = first.newUpvotes
                item.didUpvoteLocally = first.didUpvote
                try? context.save()
            }
            lastSyncError = nil
        } catch {
            lastSyncError = error.localizedDescription
        }
    }

    public func updateOwnMeaning(
        item: CommunityMeaningCache,
        meaningVI: String,
        note: String?,
        exampleJP: String?,
        exampleVI: String?,
        context: ModelContext
    ) async {
        guard item.isOwnContribution else { return }
        item.meaningVI = meaningVI.trimmingCharacters(in: .whitespacesAndNewlines)
        item.note = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        item.exampleJP = exampleJP?.trimmingCharacters(in: .whitespacesAndNewlines)
        item.exampleVI = exampleVI?.trimmingCharacters(in: .whitespacesAndNewlines)
        item.updatedAt = Date()
        try? context.save()

        let cfg = currentConfig
        guard cfg.isConfigured,
              let url = makeRESTURL(config: cfg, path: "rpc/update_community_meaning") else { return }

        var req = authorizedRequest(url: url, method: "POST", config: cfg)

        let payload = UpdateMeaningPayload(
            pMeaningId: item.remoteID,
            pDeviceId: cfg.deviceID,
            pMeaningVi: item.meaningVI,
            pNote: (item.note?.isEmpty == true) ? nil : item.note,
            pExampleJp: (item.exampleJP?.isEmpty == true) ? nil : item.exampleJP,
            pExampleVi: (item.exampleVI?.isEmpty == true) ? nil : item.exampleVI
        )
        do {
            req.httpBody = try JSONEncoder().encode(payload)
            let (data, http) = try await SecureNetworkSession.validatedData(
                for: req,
                using: session,
                maxBytes: SecureNetworkSession.maxSyncResponseBytes
            )
            if !(200...299).contains(http.statusCode) {
                lastSyncError = Self.formatHTTPError(status: http.statusCode, data: data)
            } else {
                lastSyncError = nil
            }
        } catch {
            lastSyncError = error.localizedDescription
        }
    }

    public func deleteOwnMeaning(item: CommunityMeaningCache, context: ModelContext) async {
        guard item.isOwnContribution else { return }
        let wasPendingUpload = (item.syncState == "pendingUpload")
        if wasPendingUpload {
            context.delete(item)
            try? context.save()
            return
        }

        item.syncState = "pendingDelete"
        item.isHiddenLocally = true
        try? context.save()

        let cfg = currentConfig
        guard cfg.isConfigured else { return }
        await performRemoteDelete(item, config: cfg, context: context)
    }

    private func performRemoteDelete(
        _ item: CommunityMeaningCache,
        config cfg: SupabaseConfig,
        context: ModelContext
    ) async {
        guard let url = makeRESTURL(config: cfg, path: "rpc/delete_community_meaning") else { return }
        var req = authorizedRequest(url: url, method: "POST", config: cfg)

        do {
            req.httpBody = try JSONEncoder().encode(
                DeleteMeaningPayload(pMeaningId: item.remoteID, pDeviceId: cfg.deviceID)
            )
            let (data, http) = try await SecureNetworkSession.validatedData(
                for: req,
                using: session,
                maxBytes: SecureNetworkSession.maxSyncResponseBytes
            )
            if (200...299).contains(http.statusCode) {
                context.delete(item)
                try? context.save()
                lastSyncError = nil
            } else {
                lastSyncError = Self.formatHTTPError(status: http.statusCode, data: data)
            }
        } catch {
            lastSyncError = error.localizedDescription
        }
    }

    // MARK: - Helpers

    private func upsert(
        remotes: [RemoteCommunityMeaning],
        config cfg: SupabaseConfig,
        context: ModelContext
    ) {
        let existing = (try? context.fetch(FetchDescriptor<CommunityMeaningCache>())) ?? []
        var byRemoteID = Dictionary(uniqueKeysWithValues: existing.map { ($0.remoteID, $0) })

        for r in remotes {
            let isMine = (r.deviceId == cfg.deviceID)
            let created = r.createdAt ?? Date()
            let updated = r.updatedAt ?? created

            if let local = byRemoteID[r.id] {
                if local.syncState == "pendingDelete" {
                    continue
                }
                local.entryKey = r.entryKey
                local.headword = r.headword
                local.meaningVI = r.meaningVi
                local.note = r.note
                local.exampleJP = r.exampleJp
                local.exampleVI = r.exampleVi
                local.authorName = r.authorName ?? local.authorName
                local.isOwnContribution = local.isOwnContribution || isMine
                local.upvotes = r.upvotes ?? local.upvotes
                local.syncState = "synced"
                local.updatedAt = updated
            } else {
                let inserted = CommunityMeaningCache(
                    remoteID: r.id,
                    entryKey: r.entryKey,
                    headword: r.headword,
                    meaningVI: r.meaningVi,
                    note: r.note,
                    exampleJP: r.exampleJp,
                    exampleVI: r.exampleVi,
                    authorName: r.authorName ?? "Bạn học Kotonou",
                    isOwnContribution: isMine,
                    upvotes: r.upvotes ?? 0,
                    didUpvoteLocally: false,
                    isHiddenLocally: false,
                    syncState: "synced",
                    createdAt: created,
                    updatedAt: updated
                )
                context.insert(inserted)
                byRemoteID[r.id] = inserted
            }
        }
        try? context.save()
    }

    public nonisolated static func isValidPostgRESTQueryPair(key: String, value: String) -> Bool {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedVal = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty, !trimmedVal.isEmpty else { return false }

        let reservedKeys: Set<String> = ["select", "order", "limit", "offset", "on_conflict", "columns"]
        if reservedKeys.contains(trimmedKey) {
            return true
        }

        let validOperators = [
            "eq.", "neq.", "gt.", "gte.", "lt.", "lte.",
            "like.", "ilike.", "match.", "imatch.", "is.", "in.",
            "cs.", "cd.", "sl.", "sr.", "nxl.", "nxr.", "adj.", "ov.",
            "fts.", "plfts.", "phfts.", "wfts.", "not."
        ]
        return validOperators.contains { trimmedVal.hasPrefix($0) }
    }

    private func makeRESTURL(
        config: SupabaseConfig,
        path: String,
        queryPairs: [(String, String)] = []
    ) -> URL? {
        guard let restBase = config.restBaseURL else { return nil }
        let endpoint = restBase.appendingPathComponent(path)
        let validPairs = queryPairs.filter { Self.isValidPostgRESTQueryPair(key: $0.0, value: $0.1) }
        guard !validPairs.isEmpty else { return endpoint }

        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            return nil
        }

        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: ":/?&=+#%"))
        let encodedQuery: String = validPairs.map { (key, value) -> String in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")

        components.percentEncodedQuery = encodedQuery
        return components.url
    }

    private func authorizedRequest(url: URL, method: String, config: SupabaseConfig) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 8.0
        req.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        if config.isLegacyJWTKey {
            req.setValue("Bearer \(config.anonKey)", forHTTPHeaderField: "Authorization")
        }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return req
    }

    public static func makeJSONDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let str = try container.decode(String.self)
            if let date = parseISO8601(str) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid Postgres ISO8601 date string: \(str)"
            )
        }
        return decoder
    }

    private static func formatHTTPError(status: Int, data: Data) -> String {
        let rawBody = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if rawBody.isEmpty {
            return "Lỗi HTTP \(status)"
        }
        let snippet = rawBody.count > 160 ? String(rawBody.prefix(160)) + "…" : rawBody
        return "Lỗi HTTP \(status): \(snippet)"
    }

    private static func formatISO8601(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    public nonisolated static func parseISO8601(_ string: String?) -> Date? {
        guard let string else { return nil }
        var normalized = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }

        // Expand short timezone offsets like `+00` or `-05` to `+00:00` for ISO8601 compatibility
        if normalized.count >= 3 {
            let suffix3 = String(normalized.suffix(3))
            let chars = Array(suffix3)
            if (chars[0] == "+" || chars[0] == "-") && chars[1].isNumber && chars[2].isNumber {
                normalized += ":00"
            }
        }

        let f1 = ISO8601DateFormatter()
        f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f1.date(from: normalized) { return d }

        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        if let d = f2.date(from: normalized) { return d }

        // Fallback POSIX DateFormatter truncating/padding microseconds to milliseconds
        let compact = Self.normalizeFractionalToMilliseconds(normalized)
        let posix = DateFormatter()
        posix.locale = Locale(identifier: "en_US_POSIX")
        posix.timeZone = TimeZone(secondsFromGMT: 0)
        for fmt in [
            "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX",
            "yyyy-MM-dd'T'HH:mm:ssXXXXX",
            "yyyy-MM-dd HH:mm:ss.SSSXXXXX",
            "yyyy-MM-dd HH:mm:ssXXXXX"
        ] {
            posix.dateFormat = fmt
            if let d = posix.date(from: compact) { return d }
        }
        return nil
    }

    private nonisolated static func normalizeFractionalToMilliseconds(_ input: String) -> String {
        guard let dotIdx = input.firstIndex(of: ".") else { return input }
        let afterDot = input.index(after: dotIdx)
        var digitsEnd = afterDot
        while digitsEnd < input.endIndex && input[digitsEnd].isNumber {
            digitsEnd = input.index(after: digitsEnd)
        }
        let frac = String(input[afterDot..<digitsEnd])
        guard !frac.isEmpty else { return input }
        let ms = String(frac.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0)
        return String(input[..<afterDot]) + ms + String(input[digitsEnd...])
    }
}
