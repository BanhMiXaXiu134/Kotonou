import Foundation
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif

public enum StudyPinEntryKind: String, Codable, Hashable, Sendable {
    case vocab
    case kanji
    case grammar

    public var categoryLabel: String {
        switch self {
        case .vocab: return "Từ vựng"
        case .kanji: return "Hán tự"
        case .grammar: return "Ngữ pháp"
        }
    }
}

public struct StudyPinDeepLink: Equatable, Sendable {
    public let kind: StudyPinEntryKind
    public let entryID: String

    public init(kind: StudyPinEntryKind, entryID: String) {
        self.kind = kind
        self.entryID = entryID
    }

    public var url: URL {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        let encoded = entryID.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        var components = URLComponents()
        components.scheme = "kotonou"
        components.host = "study"
        components.percentEncodedPath = "/\(kind.rawValue)/\(encoded)"
        if let built = components.url {
            return built
        }
        var fallback = URLComponents()
        fallback.scheme = "kotonou"
        fallback.host = "study"
        fallback.path = "/\(kind.rawValue)/0"
        return fallback.url ?? URL(fileURLWithPath: "/")
    }

    public static func parse(_ url: URL) -> StudyPinDeepLink? {
        guard url.scheme?.lowercased() == "kotonou",
              url.host?.lowercased() == "study" else {
            return nil
        }
        let segments = url.pathComponents.filter { $0 != "/" }
        guard segments.count == 2,
              let kind = StudyPinEntryKind(rawValue: segments[0].lowercased()) else {
            return nil
        }
        let rawID = segments[1]
        let decodedID = (rawID.removingPercentEncoding ?? rawID)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decodedID.isEmpty,
              decodedID.count <= 64,
              !decodedID.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0)
              }) else {
            return nil
        }

        switch kind {
        case .vocab, .grammar:
            guard decodedID.unicodeScalars.allSatisfy({ (48...57).contains($0.value) }),
                  let numericID = Int64(decodedID),
                  numericID > 0 else {
                return nil
            }
            return StudyPinDeepLink(kind: kind, entryID: String(numericID))

        case .kanji:
            if decodedID.unicodeScalars.allSatisfy({ (48...57).contains($0.value) }),
               let numericID = Int64(decodedID),
               numericID > 0 {
                return StudyPinDeepLink(kind: .kanji, entryID: String(numericID))
            }
            guard decodedID.count == 1,
                  decodedID.unicodeScalars.allSatisfy({ scalar in
                      let v = scalar.value
                      return (0x3400...0x4DBF).contains(v)
                          || (0x4E00...0x9FFF).contains(v)
                          || (0xF900...0xFAFF).contains(v)
                          || (0x20000...0x2A6DF).contains(v)
                  }) else {
                return nil
            }
            return StudyPinDeepLink(kind: .kanji, entryID: decodedID)
        }
    }
}

public struct KotonouStudyPinContentState: Codable, Hashable, Sendable {
    public let term: String
    public let reading: String
    public let meaningVi: String
    public let categoryLabel: String
    public let entryKind: StudyPinEntryKind
    public let entryID: String
    public let deepLinkURL: URL

    public init(
        term: String,
        reading: String,
        meaningVi: String,
        categoryLabel: String,
        entryKind: StudyPinEntryKind,
        entryID: String,
        deepLinkURL: URL
    ) {
        self.term = term
        self.reading = reading
        self.meaningVi = meaningVi
        self.categoryLabel = categoryLabel
        self.entryKind = entryKind
        self.entryID = entryID
        self.deepLinkURL = deepLinkURL
    }
}

#if canImport(ActivityKit) && os(iOS)
public struct KotonouStudyPinAttributes: ActivityAttributes, Codable, Hashable, Sendable {
    public typealias ContentState = KotonouStudyPinContentState

    public let pinID: String

    public init(pinID: String) {
        self.pinID = pinID
    }
}
#endif
