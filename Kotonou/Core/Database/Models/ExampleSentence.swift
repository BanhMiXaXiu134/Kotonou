import Foundation
import GRDB

/// Read-only Japanese-Vietnamese example sentence mapped to the `examples` SQLite table.
public struct ExampleSentence: Identifiable, Hashable, Sendable, FetchableRecord, Decodable {
    public let id: Int64
    public let jpText: String
    public let jpFuriganaJSON: String
    public let jpReading: String
    public let viText: String
    public let viTextASCII: String
    public let source: String
    public let registerTag: String

    enum CodingKeys: String, CodingKey {
        case id
        case jpText = "jp_text"
        case jpFuriganaJSON = "jp_furigana_json"
        case jpReading = "jp_reading"
        case viText = "vi_text"
        case viTextASCII = "vi_text_ascii"
        case source
        case registerTag = "register_tag"
    }

    public init(
        id: Int64,
        jpText: String,
        jpFuriganaJSON: String = "[]",
        jpReading: String = "",
        viText: String,
        viTextASCII: String = "",
        source: String = "tatoeba",
        registerTag: String = ""
    ) {
        self.id = id
        self.jpText = jpText
        self.jpFuriganaJSON = jpFuriganaJSON
        self.jpReading = jpReading
        self.viText = viText
        self.viTextASCII = viTextASCII
        self.source = source
        self.registerTag = registerTag
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(Int64.self, forKey: .id)
        self.jpText = try c.decode(String.self, forKey: .jpText)
        self.jpFuriganaJSON = try c.decodeIfPresent(String.self, forKey: .jpFuriganaJSON) ?? "[]"
        self.jpReading = try c.decodeIfPresent(String.self, forKey: .jpReading) ?? ""
        self.viText = try c.decode(String.self, forKey: .viText)
        self.viTextASCII = try c.decodeIfPresent(String.self, forKey: .viTextASCII) ?? ""
        self.source = try c.decodeIfPresent(String.self, forKey: .source) ?? "tatoeba"
        self.registerTag = try c.decodeIfPresent(String.self, forKey: .registerTag) ?? ""
    }

    public var furiganaSegments: [FuriganaSegment] {
        guard let data = jpFuriganaJSON.data(using: .utf8), !jpFuriganaJSON.isEmpty else {
            return []
        }
        return (try? JSONDecoder().decode([FuriganaSegment].self, from: data)) ?? []
    }

    public var registerDisplayLabel: String? {
        switch registerTag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "daily": return "Đời thường"
        case "polite": return "Lịch sự"
        case "casual": return "Thân mật"
        case "written": return "Văn viết"
        case "idiom": return "Thành ngữ"
        default: return nil
        }
    }
}
