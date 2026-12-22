import Foundation
import OSLog

public struct DiscoveredGeminiModel: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let displayName: String
    public let inputTokenLimit: Int?
    public let outputTokenLimit: Int?
    public let supportedGenerationMethods: [String]

    public init(
        id: String,
        displayName: String,
        inputTokenLimit: Int? = nil,
        outputTokenLimit: Int? = nil,
        supportedGenerationMethods: [String] = ["generateContent"]
    ) {
        self.id = GeminiConfigStore.normalizeModelID(id)
        self.displayName = displayName
        self.inputTokenLimit = inputTokenLimit
        self.outputTokenLimit = outputTokenLimit
        self.supportedGenerationMethods = supportedGenerationMethods
    }
}

public struct GeminiModelCatalogSnapshot: Codable, Sendable, Equatable {
    public let models: [DiscoveredGeminiModel]
    public let fetchedAt: Date

    public init(models: [DiscoveredGeminiModel], fetchedAt: Date = Date()) {
        self.models = models
        self.fetchedAt = fetchedAt
    }
}

/// Discovers live Google AI Studio models via `GET /v1beta/models` (key passed strictly in `x-goog-api-key`),
/// caches the catalog for 24h in UserDefaults, and dynamically resolves logical tiers (`.fast`, `.balanced`, `.open`).
/// Never makes network requests on init or cold launch.
public actor GeminiModelCatalogService {
    public static let catalogDefaultsKey = "kotonou.gemini.model_catalog_v1"
    public static let defaultTTL: TimeInterval = 24 * 60 * 60
    public static let defaultRecoveryCooldown: TimeInterval = 60

    private static let logger = Logger(subsystem: "com.kotonou.app", category: "GeminiUsage")

    private static let excludedTokens: [String] = [
        "embedding", "aqa", "imagen", "veo", "tts", "audio",
        "image-generation", "lyria", "robotics", "computer-use",
        "deep-research", "deprecated", "-vision", "vision-only"
    ]

    private let configStore: GeminiConfigStore
    private let session: URLSession
    private let defaultsSuiteName: String?
    private let ttl: TimeInterval
    private let recoveryCooldown: TimeInterval

    private var cached: GeminiModelCatalogSnapshot?
    private var didLoadFromDisk = false
    private var lastRecoveryRefreshAt: Date?

    public init(
        configStore: GeminiConfigStore = GeminiConfigStore(),
        session: URLSession = SecureNetworkSession.makeTranslationSession(),
        defaultsSuiteName: String? = nil,
        ttl: TimeInterval = GeminiModelCatalogService.defaultTTL,
        recoveryCooldown: TimeInterval = GeminiModelCatalogService.defaultRecoveryCooldown
    ) {
        self.configStore = configStore
        self.session = session
        self.defaultsSuiteName = defaultsSuiteName
        self.ttl = ttl
        self.recoveryCooldown = recoveryCooldown
    }

    private var defaults: UserDefaults {
        defaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? configStore.userDefaults
    }

    public func cachedSnapshot() -> GeminiModelCatalogSnapshot? {
        loadFromDiskIfNeeded()
        return cached
    }

    public func isExpired(now: Date = Date()) -> Bool {
        loadFromDiskIfNeeded()
        guard let cached else { return true }
        return now.timeIntervalSince(cached.fetchedAt) >= ttl
    }

    public func refreshCatalog(force: Bool = false, now: Date = Date()) async throws -> GeminiModelCatalogSnapshot {
        loadFromDiskIfNeeded()
        if !force, let cached, now.timeIntervalSince(cached.fetchedAt) < ttl {
            return cached
        }

        let apiKey = configStore.apiKey
        guard !apiKey.isEmpty else {
            throw GeminiClientError.notConfigured
        }
        guard let baseURL = configStore.modelsListEndpointURL else {
            throw GeminiClientError.invalidEndpoint
        }

        var collected: [DiscoveredGeminiModel] = []
        var pageToken: String?
        let maxPages = 5

        for _ in 0..<maxPages {
            var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
            if let pageToken, !pageToken.isEmpty {
                components?.queryItems = [URLQueryItem(name: "pageToken", value: pageToken)]
            }
            guard let pageURL = components?.url else {
                throw GeminiClientError.invalidEndpoint
            }

            var request = URLRequest(url: pageURL)
            request.httpMethod = "GET"
            request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            let (data, http): (Data, HTTPURLResponse)
            do {
                (data, http) = try await SecureNetworkSession.validatedData(for: request, using: session)
            } catch SecureNetworkError.responseTooLarge {
                Self.logger.error("[models] status=-2 responseTooLarge=true")
                throw GeminiClientError.responseTooLarge
            }

            guard (200...299).contains(http.statusCode) else {
                Self.logger.error("[models] status=\(http.statusCode) count=0")
                if http.statusCode == 401 || http.statusCode == 403 {
                    throw GeminiClientError.unauthorized(http.statusCode)
                }
                if http.statusCode == 429 {
                    throw GeminiClientError.rateLimited
                }
                throw GeminiClientError.httpError(http.statusCode)
            }

            let parsed = try Self.parseModelsPage(from: data)
            collected.append(contentsOf: parsed.models)

            if let next = parsed.nextPageToken, !next.isEmpty {
                pageToken = next
            } else {
                break
            }
        }

        // Deduplicate by normalized ID while preserving order, capped defensively for UserDefaults storage
        var seen = Set<String>()
        let uniqueModels = Array(collected.filter { seen.insert($0.id).inserted }
            .sorted { Self.compareModelsForDisplay($0, $1) }
            .prefix(100))

        let snapshot = GeminiModelCatalogSnapshot(models: uniqueModels, fetchedAt: now)
        cached = snapshot
        persistSnapshot(snapshot)

        let resolved = Self.resolveTierModels(from: uniqueModels)
        configStore.updateResolvedTierModels(resolved)
        Self.logger.info("[models] status=200 count=\(uniqueModels.count) fast=\(resolved[.fast] ?? "-", privacy: .public) balanced=\(resolved[.balanced] ?? "-", privacy: .public) open=\(resolved[.open] ?? "-", privacy: .public)")

        return snapshot
    }

    /// Cooldown-guarded refresh invoked exclusively after HTTP 404 (deprecated/renamed model).
    public func refreshForNotFoundRecovery(now: Date = Date()) async -> GeminiModelCatalogSnapshot? {
        if let last = lastRecoveryRefreshAt, now.timeIntervalSince(last) < recoveryCooldown {
            return cachedSnapshot()
        }
        lastRecoveryRefreshAt = now
        return try? await refreshCatalog(force: true, now: now)
    }

    // MARK: - Parsing & Filtering

    public nonisolated static func parseAndFilterModels(from data: Data) throws -> [DiscoveredGeminiModel] {
        try parseModelsPage(from: data).models
    }

    private nonisolated static func parseModelsPage(from data: Data) throws -> (models: [DiscoveredGeminiModel], nextPageToken: String?) {
        let envelope: ModelsListResponse
        do {
            envelope = try JSONDecoder().decode(ModelsListResponse.self, from: data)
        } catch {
            throw GeminiClientError.decodingFailed(error.localizedDescription)
        }

        let filtered = (envelope.models ?? []).compactMap { raw -> DiscoveredGeminiModel? in
            let methods = raw.supportedGenerationMethods ?? []
            guard methods.contains("generateContent") else { return nil }

            let normalizedID = GeminiConfigStore.normalizeModelID(raw.name)
            guard !normalizedID.isEmpty else { return nil }

            let displayName = (raw.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                $0.isEmpty ? nil : $0
            } ?? normalizedID

            let lowerID = normalizedID.lowercased()
            let lowerDisplay = displayName.lowercased()
            if excludedTokens.contains(where: { lowerID.contains($0) || lowerDisplay.contains($0) }) {
                return nil
            }

            return DiscoveredGeminiModel(
                id: normalizedID,
                displayName: displayName,
                inputTokenLimit: raw.inputTokenLimit,
                outputTokenLimit: raw.outputTokenLimit,
                supportedGenerationMethods: methods
            )
        }
        return (filtered, envelope.nextPageToken)
    }

    // MARK: - Version-Aware Logical Tier Resolution

    public nonisolated static func resolveTierModels(from models: [DiscoveredGeminiModel]) -> [GeminiModelTier: String] {
        [
            .fast: resolveModelID(for: .fast, from: models),
            .balanced: resolveModelID(for: .balanced, from: models),
            .open: resolveModelID(for: .open, from: models)
        ]
    }

    public nonisolated static func resolveModelID(for tier: GeminiModelTier, from models: [DiscoveredGeminiModel]) -> String {
        guard !models.isEmpty else {
            return tier.defaultFallbackModelID
        }

        let geminiModels = models.filter { $0.id.lowercased().hasPrefix("gemini") }
        let gemmaModels = models.filter { $0.id.lowercased().contains("gemma") }

        let candidates: [DiscoveredGeminiModel]
        switch tier {
        case .fast:
            let lite = geminiModels.filter {
                let lower = $0.id.lowercased()
                return lower.contains("flash-lite") || lower.contains("flash_lite") || lower.contains("lite")
            }
            if !lite.isEmpty {
                candidates = lite
            } else {
                let flash = geminiModels.filter { $0.id.lowercased().contains("flash") }
                candidates = flash.isEmpty ? geminiModels : flash
            }

        case .balanced:
            let flashNonLite = geminiModels.filter {
                let lower = $0.id.lowercased()
                return lower.contains("flash") && !lower.contains("lite")
            }
            let stableFlashNonLite = flashNonLite.filter { Self.isStableModelID($0.id.lowercased()) }
            if !stableFlashNonLite.isEmpty {
                candidates = stableFlashNonLite
            } else {
                let pro = geminiModels.filter { $0.id.lowercased().contains("pro") }
                if !pro.isEmpty {
                    candidates = pro
                } else {
                    candidates = flashNonLite.isEmpty ? geminiModels : flashNonLite
                }
            }

        case .open:
            candidates = gemmaModels
        }

        guard let best = candidates.max(by: { isLowerRanked($0, than: $1, for: tier) }) else {
            return tier.defaultFallbackModelID
        }
        return best.id
    }

    private struct ModelRankKey: Comparable {
        let isStable: Int          // 1 = GA stable, 0 = preview/exp/beta/alpha
        let isInstructionTuned: Int // 1 = -it (preferred for Gemma)
        let major: Int
        let minor: Int
        let patch: Int
        let paramBillions: Int     // e.g. 31 for 31b, 27 for 27b
        let isExactAlias: Int      // prefer clean alias like gemini-4.0-flash over -001/-latest noise? actually prefer explicit version
        let id: String

        static func < (lhs: ModelRankKey, rhs: ModelRankKey) -> Bool {
            if lhs.isStable != rhs.isStable { return lhs.isStable < rhs.isStable }
            if lhs.isInstructionTuned != rhs.isInstructionTuned { return lhs.isInstructionTuned < rhs.isInstructionTuned }
            if lhs.major != rhs.major { return lhs.major < rhs.major }
            if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
            if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
            if lhs.paramBillions != rhs.paramBillions { return lhs.paramBillions < rhs.paramBillions }
            if lhs.isExactAlias != rhs.isExactAlias { return lhs.isExactAlias < rhs.isExactAlias }
            return lhs.id < rhs.id
        }
    }

    private nonisolated static func isLowerRanked(
        _ lhs: DiscoveredGeminiModel,
        than rhs: DiscoveredGeminiModel,
        for tier: GeminiModelTier
    ) -> Bool {
        rankKey(for: lhs.id, tier: tier) < rankKey(for: rhs.id, tier: tier)
    }

    private nonisolated static func isStableModelID(_ lowerID: String) -> Bool {
        let unstableMarkers = ["exp", "preview", "alpha", "beta"]
        return !unstableMarkers.contains(where: { lowerID.contains($0) })
    }

    private nonisolated static func rankKey(for id: String, tier: GeminiModelTier) -> ModelRankKey {
        let lower = id.lowercased()
        let isStable = isStableModelID(lower) ? 1 : 0
        let isIT = (tier == .open && (lower.hasSuffix("-it") || lower.contains("-it-"))) ? 1 : 0
        let version = parseVersionTuple(from: lower)
        let params = parseParamSize(from: lower)
        let isClean = (lower.contains("-001") || lower.contains("-002") || lower.contains("latest")) ? 0 : 1
        return ModelRankKey(
            isStable: isStable,
            isInstructionTuned: isIT,
            major: version.0,
            minor: version.1,
            patch: version.2,
            paramBillions: params,
            isExactAlias: isClean,
            id: lower
        )
    }

    private nonisolated static func parseVersionTuple(from lowerID: String) -> (Int, Int, Int) {
        // Matches version numbers right after "gemini-" or "gemma-" (e.g. gemini-4.2-flash-lite, gemini-5-flash, gemma-5-27b-it)
        let prefixes = ["gemini-", "gemma-"]
        var tail = lowerID
        for prefix in prefixes {
            if let range = lowerID.range(of: prefix) {
                tail = String(lowerID[range.upperBound...])
                break
            }
        }
        let versionToken = tail.prefix { $0.isNumber || $0 == "." }
        let parts = versionToken.split(separator: ".").compactMap { Int($0) }
        let major = parts.count > 0 ? parts[0] : 0
        let minor = parts.count > 1 ? parts[1] : 0
        let patch = parts.count > 2 ? parts[2] : 0
        return (major, minor, patch)
    }

    private nonisolated static func parseParamSize(from lowerID: String) -> Int {
        // Extracts parameter size like "31b", "27b", "12b", "4b"
        let tokens = lowerID.split { !$0.isLetter && !$0.isNumber }
        for token in tokens {
            if token.hasSuffix("b"), token.count >= 2 {
                let numPart = token.dropLast()
                if let val = Int(numPart), val > 0 && val < 10_000 {
                    return val
                }
            }
        }
        return 0
    }

    private nonisolated static func compareModelsForDisplay(_ lhs: DiscoveredGeminiModel, _ rhs: DiscoveredGeminiModel) -> Bool {
        let lt = GeminiModelTier.inferred(from: lhs.id)
        let rt = GeminiModelTier.inferred(from: rhs.id)
        if lt != rt {
            let order: [GeminiModelTier: Int] = [.fast: 0, .balanced: 1, .open: 2]
            return (order[lt] ?? 9) < (order[rt] ?? 9)
        }
        return rankKey(for: lhs.id, tier: lt) > rankKey(for: rhs.id, tier: rt)
    }

    // MARK: - Persistence

    private func loadFromDiskIfNeeded() {
        guard !didLoadFromDisk else { return }
        didLoadFromDisk = true
        guard let data = defaults.data(forKey: Self.catalogDefaultsKey),
              let decoded = try? JSONDecoder().decode(GeminiModelCatalogSnapshot.self, from: data) else {
            return
        }
        cached = decoded
    }

    private func persistSnapshot(_ snapshot: GeminiModelCatalogSnapshot) {
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: Self.catalogDefaultsKey)
        }
    }
}

private struct ModelsListResponse: Decodable {
    struct ModelDTO: Decodable {
        let name: String
        let displayName: String?
        let inputTokenLimit: Int?
        let outputTokenLimit: Int?
        let supportedGenerationMethods: [String]?
    }
    let models: [ModelDTO]?
    let nextPageToken: String?
}
