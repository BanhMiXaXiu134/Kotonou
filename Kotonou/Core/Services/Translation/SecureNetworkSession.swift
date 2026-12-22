import Foundation

public enum SecureNetworkError: LocalizedError, Sendable, Equatable {
    case nonHTTPResponse
    case responseTooLarge(limitBytes: Int)

    public var errorDescription: String? {
        switch self {
        case .nonHTTPResponse:
            return "Phản hồi từ máy chủ không phải HTTP hợp lệ."
        case .responseTooLarge(let limitBytes):
            let mb = max(1, limitBytes / (1024 * 1024))
            return "Phản hồi từ máy chủ vượt quá giới hạn an toàn (\(mb) MB)."
        }
    }
}

/// Factory for hardened `URLSession` instances with disabled caches/cookies, TLS 1.2+,
/// bounded timeouts, and defensive response-size validation before JSON decoding.
public enum SecureNetworkSession: Sendable {
    public static let maxResponseBytes: Int = 2 * 1024 * 1024 // 2 MB
    public static let maxSyncResponseBytes: Int = 10 * 1024 * 1024 // 10 MB

    public static func makeTranslationSession(
        requestTimeout: TimeInterval = 20.0,
        resourceTimeout: TimeInterval = 35.0,
        maxConnectionsPerHost: Int = 3
    ) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpCookieStorage = nil
        cfg.tlsMinimumSupportedProtocolVersion = .TLSv12
        cfg.timeoutIntervalForRequest = requestTimeout
        cfg.timeoutIntervalForResource = resourceTimeout
        cfg.waitsForConnectivity = false
        cfg.httpMaximumConnectionsPerHost = maxConnectionsPerHost
        return URLSession(configuration: cfg)
    }

    public static func validatedData(
        for request: URLRequest,
        using session: URLSession,
        maxBytes: Int = maxResponseBytes
    ) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SecureNetworkError.nonHTTPResponse
        }
        if http.expectedContentLength > Int64(maxBytes) || data.count > maxBytes {
            throw SecureNetworkError.responseTooLarge(limitBytes: maxBytes)
        }
        return (data, http)
    }
}
