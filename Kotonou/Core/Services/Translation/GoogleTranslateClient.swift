import Foundation

public protocol GoogleTranslating: Sendable {
    func translate(text: String, source: String, target: String) async throws -> String
    func translateBatch(texts: [String], source: String, target: String) async throws -> [String]
}

/// Unified HTTP Google Translate client shared across sentence translation, grammar translation, and fallback glosses.
public final class GoogleTranslateClient: GoogleTranslating {
    public static let shared = GoogleTranslateClient()

    private let session: URLSession
    private let timeoutInterval: TimeInterval

    public init(session: URLSession? = nil, timeoutInterval: TimeInterval = 3.0) {
        self.timeoutInterval = timeoutInterval
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = timeoutInterval
            cfg.timeoutIntervalForResource = timeoutInterval + 2.0
            cfg.waitsForConnectivity = false
            cfg.httpMaximumConnectionsPerHost = 3
            self.session = URLSession(configuration: cfg)
        }
    }

    public func translate(text: String, source: String, target: String) async throws -> String {
        let cleaned = VocabEntry.stripEnglishMarker(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "" }

        guard var components = URLComponents(string: "https://translate.googleapis.com/translate_a/single") else {
            throw URLError(.badURL)
        }
        components.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: source),
            URLQueryItem(name: "tl", value: target),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: cleaned)
        ]
        guard let url = components.url else {
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = timeoutInterval

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [Any],
              let sentences = json.first as? [Any] else {
            throw URLError(.badServerResponse)
        }

        let joined = sentences.compactMap { seg -> String? in
            guard let pair = seg as? [Any] else { return nil }
            return pair.first as? String
        }.joined()

        let trimmed = joined.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw URLError(.cannotParseResponse)
        }
        return trimmed
    }

    public func translateBatch(texts: [String], source: String, target: String) async throws -> [String] {
        guard !texts.isEmpty else { return [] }
        if texts.count == 1 {
            return [try await translate(text: texts[0], source: source, target: target)]
        }

        let sentinel = " ⟦KVN_SEP⟧ "
        let joinedInput = texts
            .map { VocabEntry.stripEnglishMarker($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: sentinel)

        let translated = try await translate(text: joinedInput, source: source, target: target)
        let splitParts = translated
            .replacingOccurrences(of: "⟦ KVN_SEP ⟧", with: "⟦KVN_SEP⟧")
            .components(separatedBy: "⟦KVN_SEP⟧")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        if splitParts.count == texts.count {
            return splitParts
        }

        var results: [String] = []
        results.reserveCapacity(texts.count)
        for item in texts {
            results.append(try await translate(text: item, source: source, target: target))
        }
        return results
    }
}
