import Foundation
import OSLog
import Security

/// Logical AI model slots that dynamically resolve against the live Google AI model catalog
/// so Kotonou never breaks when Google renames or deprecates specific version IDs.
public enum GeminiModelTier: String, CaseIterable, Identifiable, Codable, Sendable {
    case fast
    case balanced
    case open

    public var id: String { rawValue }

    /// Cold-start fallback before the user has refreshed the live catalog.
    public var defaultFallbackModelID: String {
        switch self {
        case .fast: return "gemini-3.5-flash-lite"
        case .balanced: return "gemini-3.8-flash"
        case .open: return "gemma-4-31b-it"
        }
    }

    public static func inferred(from modelID: String) -> GeminiModelTier {
        let lower = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("gemma") {
            return .open
        }
        if lower.contains("lite") {
            return .fast
        }
        if lower.contains("flash") || lower.contains("pro") {
            return .balanced
        }
        return .fast
    }
}

public protocol GeminiAPIKeyStoring: Sendable {
    func read() -> String?
    func save(_ value: String)
    func delete()
}

/// Default production Keychain store enforcing `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`
/// with safe in-place migration and zero secret logging.
public struct KeychainAPIKeyStorage: GeminiAPIKeyStoring {
    private static let logger = Logger(subsystem: "com.kotonou.app", category: "GeminiConfig")
    private let service: String
    private let account: String

    public init(service: String, account: String) {
        self.service = service
        self.account = account
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    public func read() -> String? {
        var query = baseQuery()
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecReturnAttributes as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let dict = item as? [String: Any],
              let data = dict[kSecValueData as String] as? Data else {
            if status != errSecItemNotFound {
                Self.logger.error("Keychain read error: OSStatus \(status)")
            }
            return nil
        }

        // Safely migrate legacy Keychain items in-place without deleting or losing the user's saved key.
        let targetAccessible = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        let currentAccessible = dict[kSecAttrAccessible as String] as? String
        if currentAccessible != targetAccessible {
            let updateAttrs: [String: Any] = [
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]
            let migrateStatus = SecItemUpdate(baseQuery() as CFDictionary, updateAttrs as CFDictionary)
            if migrateStatus != errSecSuccess {
                Self.logger.error("Keychain accessibility migration status: OSStatus \(migrateStatus)")
            }
        }

        return String(data: data, encoding: .utf8)
    }

    public func save(_ value: String) {
        guard let data = value.data(using: .utf8) else { return }
        let query = baseQuery()
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let status = SecItemCopyMatching(query as CFDictionary, nil)
        if status == errSecSuccess {
            let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if updateStatus != errSecSuccess {
                Self.logger.error("Keychain update error: OSStatus \(updateStatus)")
            }
        } else {
            var addQuery = query
            for (k, v) in attributes {
                addQuery[k] = v
            }
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            if addStatus != errSecSuccess {
                Self.logger.error("Keychain add error: OSStatus \(addStatus)")
            }
        }
    }

    public func delete() {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            Self.logger.error("Keychain delete error: OSStatus \(status)")
        }
    }
}

/// Stores the user's optional Google AI Studio API key in the Apple Keychain
/// (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) and non-secret preferences in UserDefaults.
public final class GeminiConfigStore: Sendable {
    public static let defaultModel = GeminiModelTier.fast.defaultFallbackModelID
    public static let modelsListEndpointString = "https://generativelanguage.googleapis.com/v1beta/models"
    public static let defaultEngineKey = "kotonou.translation.default_engine"
    public static let customModelIDKey = "kotonou.gemini.custom_model_id"
    public static let resolvedTierModelsKey = "kotonou.gemini.resolved_tier_models_v1"

    private let keyStorage: any GeminiAPIKeyStoring
    private let defaultsSuiteName: String?
    private let proxyURLKey: String
    private let lock = NSLock()

    public init(
        keychainService: String = "com.personal.kotovn.gemini",
        keychainAccount: String = "gemini_api_key",
        defaultsSuiteName: String? = nil,
        proxyURLKey: String = "kotonou.gemini.proxy_url",
        keyStorage: (any GeminiAPIKeyStoring)? = nil
    ) {
        self.keyStorage = keyStorage ?? KeychainAPIKeyStorage(service: keychainService, account: keychainAccount)
        self.defaultsSuiteName = defaultsSuiteName
        self.proxyURLKey = proxyURLKey
    }

    public var defaultEnginePreference: TranslationEnginePreference {
        get {
            guard let raw = defaults.string(forKey: Self.defaultEngineKey),
                  let pref = TranslationEnginePreference(rawValue: raw) else {
                return .auto
            }
            return pref
        }
        set {
            defaults.set(newValue.rawValue, forKey: Self.defaultEngineKey)
        }
    }

    public var customModelID: String {
        get {
            defaults.string(forKey: Self.customModelIDKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        set {
            let trimmed = Self.normalizeModelID(newValue)
            if trimmed.isEmpty {
                defaults.removeObject(forKey: Self.customModelIDKey)
            } else {
                defaults.set(trimmed, forKey: Self.customModelIDKey)
            }
        }
    }

    public static func normalizeModelID(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("models/") {
            cleaned = String(cleaned.dropFirst("models/".count))
        }
        return cleaned
    }

    // MARK: - Dynamic Tier Model Resolution

    public func resolvedTierModels() -> [GeminiModelTier: String] {
        lock.lock()
        defer { lock.unlock() }
        return readTierModelsUnlocked()
    }

    public func resolvedModelID(for tier: GeminiModelTier) -> String {
        let map = resolvedTierModels()
        if let stored = map[tier], !stored.isEmpty {
            return stored
        }
        return tier.defaultFallbackModelID
    }

    public func setResolvedModelID(_ modelID: String, for tier: GeminiModelTier) {
        let normalized = Self.normalizeModelID(modelID)
        guard !normalized.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var map = readTierModelsUnlocked()
        map[tier] = normalized
        writeTierModelsUnlocked(map)
    }

    public func updateResolvedTierModels(_ updates: [GeminiModelTier: String]) {
        guard !updates.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var map = readTierModelsUnlocked()
        for (tier, rawID) in updates {
            let normalized = Self.normalizeModelID(rawID)
            if !normalized.isEmpty {
                map[tier] = normalized
            }
        }
        writeTierModelsUnlocked(map)
    }

    public func resolvedModelID(for preference: TranslationEnginePreference) -> String {
        switch preference {
        case .geminiFlashLite:
            return resolvedModelID(for: .fast)
        case .geminiFlash:
            return resolvedModelID(for: .balanced)
        case .gemma4:
            let custom = customModelID
            if !custom.isEmpty && custom.lowercased().contains("gemma") {
                return custom
            }
            return resolvedModelID(for: .open)
        case .customModel:
            let custom = customModelID
            return custom.isEmpty ? resolvedModelID(for: .fast) : custom
        case .auto, .appleIntelligence, .googleOnline, .appleOffline:
            return resolvedModelID(for: .fast)
        }
    }

    public var modelsListEndpointURL: URL? {
        URL(string: Self.modelsListEndpointString)
    }

    public func endpointURL(for modelID: String) -> URL? {
        if !proxyURLString.isEmpty {
            return validProxyURL
        }
        let cleaned = Self.normalizeModelID(modelID)
        let target = cleaned.isEmpty ? resolvedModelID(for: .fast) : cleaned
        guard let encoded = target.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return nil
        }
        return URL(string: "\(Self.modelsListEndpointString)/\(encoded):generateContent")
    }

    public var apiKey: String {
        get { readKeychainValue() ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                deleteKeychainValue()
            } else {
                saveKeychainValue(trimmed)
            }
        }
    }

    public var proxyURLString: String {
        get {
            defaults.string(forKey: proxyURLKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                defaults.removeObject(forKey: proxyURLKey)
            } else {
                defaults.set(trimmed, forKey: proxyURLKey)
            }
        }
    }

    public var validProxyURL: URL? {
        let raw = proxyURLString
        guard !raw.isEmpty,
              let components = URLComponents(string: raw),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty else {
            return nil
        }
        return components.url
    }

    public var resolvedEndpointURL: URL? {
        endpointURL(for: resolvedModelID(for: .fast))
    }

    public var isConfigured: Bool {
        !apiKey.isEmpty || validProxyURL != nil
    }

    public func clearConfiguration() {
        deleteKeychainValue()
        defaults.removeObject(forKey: proxyURLKey)
    }

    // MARK: - UserDefaults Helpers

    var userDefaults: UserDefaults {
        defaults
    }

    private var defaults: UserDefaults {
        defaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    private func readTierModelsUnlocked() -> [GeminiModelTier: String] {
        guard let data = defaults.data(forKey: Self.resolvedTierModelsKey),
              let raw = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        var out: [GeminiModelTier: String] = [:]
        for (k, v) in raw {
            if let tier = GeminiModelTier(rawValue: k) {
                let norm = Self.normalizeModelID(v)
                if !norm.isEmpty {
                    out[tier] = norm
                }
            }
        }
        return out
    }

    private func writeTierModelsUnlocked(_ map: [GeminiModelTier: String]) {
        let raw = Dictionary(uniqueKeysWithValues: map.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(raw) {
            defaults.set(data, forKey: Self.resolvedTierModelsKey)
        }
    }

    // MARK: - Keychain Helpers (never log key values)

    private func readKeychainValue() -> String? {
        keyStorage.read()
    }

    private func saveKeychainValue(_ value: String) {
        keyStorage.save(value)
    }

    private func deleteKeychainValue() {
        keyStorage.delete()
    }
}
