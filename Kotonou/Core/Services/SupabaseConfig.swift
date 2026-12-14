import Foundation

/// Configuration & anonymous device identity for optional Supabase shared meanings sync.
/// Unconfigured builds run 100% locally without errors or network noise.
public struct SupabaseConfig: Sendable, Equatable {
    // Paste your personal Supabase project URL and public anon key below if you want compile-time defaults,
    // or configure them at runtime in Settings -> "Đồng bộ & Chia sẻ nghĩa".
    public static let defaultProjectURL = "https://jbhpwfsezgjhgunmrkpx.supabase.co/rest/v1/"
    public static let defaultAnonKey = "sb_publishable_PDLbCArIVaRyQGdrNQkMMA_hsqBZD59"

    public static let urlOverrideKey = "kotonou_supabase_url"
    public static let anonKeyOverrideKey = "kotonou_supabase_anon_key"
    public static let authorNameKey = "kotonou_author_name"
    public static let deviceIDKey = "kotonou_anonymous_device_id"
    public static let lastSyncISOKey = "kotonou_supabase_last_sync_iso"

    public let projectURLString: String
    public let anonKey: String
    public let deviceID: String
    public let displayName: String

    public var baseURL: URL? {
        let trimmed = projectURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed)
    }

    /// Normalized PostgREST base URL ending cleanly with `/rest/v1` (avoiding `/rest/v1/rest/v1/`).
    public var restBaseURL: URL? {
        guard let url = baseURL,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        if !path.lowercased().hasSuffix("/rest/v1") {
            path += "/rest/v1"
        }
        components.path = path
        components.query = nil
        components.fragment = nil
        return components.url
    }

    /// True only when `anonKey` is a legacy 3-segment JWT starting with `eyJ`.
    /// Modern `sb_publishable_...` keys must only be sent via the `apikey` header.
    public var isLegacyJWTKey: Bool {
        let trimmed = anonKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("eyJ") else { return false }
        return trimmed.filter { $0 == "." }.count == 2
    }

    public var isConfigured: Bool {
        guard let url = restBaseURL,
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              url.host != nil else {
            return false
        }
        return !anonKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public init(
        projectURLString: String,
        anonKey: String,
        deviceID: String,
        displayName: String = "Bạn học Kotonou"
    ) {
        self.projectURLString = projectURLString
        self.anonKey = anonKey
        self.deviceID = deviceID
        self.displayName = displayName
    }

    public static func current(defaults: UserDefaults = .standard) -> SupabaseConfig {
        let overrideURL = defaults.string(forKey: urlOverrideKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let overrideKey = defaults.string(forKey: anonKeyOverrideKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let urlStr = overrideURL.isEmpty ? defaultProjectURL : overrideURL
        let keyStr = overrideKey.isEmpty ? defaultAnonKey : overrideKey

        let deviceID = persistentDeviceID(defaults: defaults)
        let savedName = defaults.string(forKey: authorNameKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = (savedName?.isEmpty == false) ? savedName! : "Bạn học Kotonou"

        return SupabaseConfig(
            projectURLString: urlStr,
            anonKey: keyStr,
            deviceID: deviceID,
            displayName: displayName
        )
    }

    public static func persistentDeviceID(defaults: UserDefaults = .standard) -> String {
        if let existing = defaults.string(forKey: deviceIDKey), existing.count >= 36 {
            return existing
        }
        let generated = UUID().uuidString.lowercased()
        defaults.set(generated, forKey: deviceIDKey)
        return generated
    }
}
