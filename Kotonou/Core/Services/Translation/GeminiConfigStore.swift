import Foundation
import OSLog
import Security

/// Stores the user's optional Gemini API key in the Apple Keychain and optional HTTPS proxy URL in UserDefaults.
public final class GeminiConfigStore: Sendable {
    public static let defaultModel = "gemini-3.5-flash-lite"
    public static let directEndpointString = "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent"
    public static let defaultEngineKey = "kotonou.translation.default_engine"
    public static let customModelIDKey = "kotonou.gemini.custom_model_id"
    private static let logger = Logger(subsystem: "com.kotonou.app", category: "GeminiConfig")

    private let keychainService: String
    private let keychainAccount: String
    private let defaultsSuiteName: String?
    private let proxyURLKey: String

    public init(
        keychainService: String = "com.personal.kotovn.gemini",
        keychainAccount: String = "gemini_api_key",
        defaultsSuiteName: String? = nil,
        proxyURLKey: String = "kotonou.gemini.proxy_url"
    ) {
        self.keychainService = keychainService
        self.keychainAccount = keychainAccount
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
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                defaults.removeObject(forKey: Self.customModelIDKey)
            } else {
                defaults.set(trimmed, forKey: Self.customModelIDKey)
            }
        }
    }

    public func resolvedModelID(for preference: TranslationEnginePreference) -> String {
        switch preference {
        case .geminiFlashLite:
            return "gemini-3.5-flash-lite"
        case .geminiFlash:
            return "gemini-3.8-flash"
        case .gemma4:
            let custom = customModelID
            return custom.isEmpty ? "gemma-4-31b-it" : custom
        case .auto, .appleIntelligence, .googleOnline, .appleOffline:
            return Self.defaultModel
        }
    }

    public func endpointURL(for modelID: String) -> URL? {
        if !proxyURLString.isEmpty {
            return validProxyURL
        }
        let cleaned = modelID
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "models/", with: "")
        let target = cleaned.isEmpty ? Self.defaultModel : cleaned
        guard let encoded = target.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return URL(string: Self.directEndpointString)
        }
        return URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encoded):generateContent")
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
        if !proxyURLString.isEmpty {
            return validProxyURL
        }
        return URL(string: Self.directEndpointString)
    }

    public var isConfigured: Bool {
        !apiKey.isEmpty || validProxyURL != nil
    }

    public func clearConfiguration() {
        deleteKeychainValue()
        defaults.removeObject(forKey: proxyURLKey)
    }

    private var defaults: UserDefaults {
        defaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    // MARK: - Keychain Helpers

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
    }

    private func readKeychainValue() -> String? {
        var query = baseQuery()
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            if status != errSecItemNotFound {
                Self.logger.error("Keychain read error: OSStatus \(status)")
            }
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func saveKeychainValue(_ value: String) {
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

    private func deleteKeychainValue() {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            Self.logger.error("Keychain delete error: OSStatus \(status)")
        }
    }
}
