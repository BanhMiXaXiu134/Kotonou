import Foundation
import GRDB

/// Read-only grammar pattern entry mapped to the `grammar` SQLite table.
public struct GrammarEntry: Identifiable, Hashable, Sendable, FetchableRecord, Decodable {
    public let id: Int64
    public let pattern: String
    public let patternKana: String
    public let patternRomaji: String
    public let jlptLevel: Int?
    public let shortMeaningVi: String
    public let explanationVi: String
    public let explanationViASCII: String
    public let formation: String
    public let notesVi: String

    enum CodingKeys: String, CodingKey {
        case id
        case pattern
        case patternKana = "pattern_kana"
        case patternRomaji = "pattern_romaji"
        case jlptLevel = "jlpt_level"
        case shortMeaningVi = "short_meaning_vi"
        case explanationVi = "explanation_vi"
        case explanationViASCII = "explanation_vi_ascii"
        case formation
        case notesVi = "notes_vi"
    }

    public var jlptLabel: String? {
        jlptLevel.map { "N\($0)" }
    }
}
