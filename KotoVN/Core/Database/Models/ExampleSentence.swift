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

    enum CodingKeys: String, CodingKey {
        case id
        case jpText = "jp_text"
        case jpFuriganaJSON = "jp_furigana_json"
        case jpReading = "jp_reading"
        case viText = "vi_text"
        case viTextASCII = "vi_text_ascii"
        case source
    }

    public var furiganaSegments: [FuriganaSegment] {
        guard let data = jpFuriganaJSON.data(using: .utf8), !jpFuriganaJSON.isEmpty else {
            return []
        }
        return (try? JSONDecoder().decode([FuriganaSegment].self, from: data)) ?? []
    }
}
