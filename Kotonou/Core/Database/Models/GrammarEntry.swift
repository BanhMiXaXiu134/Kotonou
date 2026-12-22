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
    public let nuanceVi: String
    public let relatedPatternsJSON: String
    public let registerTag: String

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
        case nuanceVi = "nuance_vi"
        case relatedPatternsJSON = "related_patterns"
        case registerTag = "register_tag"
    }

    public init(
        id: Int64,
        pattern: String,
        patternKana: String,
        patternRomaji: String,
        jlptLevel: Int? = nil,
        shortMeaningVi: String,
        explanationVi: String,
        explanationViASCII: String = "",
        formation: String = "",
        notesVi: String = "",
        nuanceVi: String = "",
        relatedPatternsJSON: String = "[]",
        registerTag: String = ""
    ) {
        self.id = id
        self.pattern = pattern
        self.patternKana = patternKana
        self.patternRomaji = patternRomaji
        self.jlptLevel = jlptLevel
        self.shortMeaningVi = shortMeaningVi
        self.explanationVi = explanationVi
        self.explanationViASCII = explanationViASCII
        self.formation = formation
        self.notesVi = notesVi
        self.nuanceVi = nuanceVi
        self.relatedPatternsJSON = relatedPatternsJSON
        self.registerTag = registerTag
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(Int64.self, forKey: .id)
        self.pattern = try c.decode(String.self, forKey: .pattern)
        self.patternKana = try c.decode(String.self, forKey: .patternKana)
        self.patternRomaji = try c.decode(String.self, forKey: .patternRomaji)
        self.jlptLevel = try c.decodeIfPresent(Int.self, forKey: .jlptLevel)
        self.shortMeaningVi = try c.decode(String.self, forKey: .shortMeaningVi)
        self.explanationVi = try c.decode(String.self, forKey: .explanationVi)
        self.explanationViASCII = try c.decodeIfPresent(String.self, forKey: .explanationViASCII) ?? ""
        self.formation = try c.decodeIfPresent(String.self, forKey: .formation) ?? ""
        self.notesVi = try c.decodeIfPresent(String.self, forKey: .notesVi) ?? ""
        self.nuanceVi = try c.decodeIfPresent(String.self, forKey: .nuanceVi) ?? ""
        self.relatedPatternsJSON = try c.decodeIfPresent(String.self, forKey: .relatedPatternsJSON) ?? "[]"
        self.registerTag = try c.decodeIfPresent(String.self, forKey: .registerTag) ?? ""
    }

    public var jlptLabel: String? {
        jlptLevel.map { "N\($0)" }
    }

    public var relatedPatterns: [String] {
        guard let data = relatedPatternsJSON.data(using: .utf8), !relatedPatternsJSON.isEmpty else {
            return []
        }
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    public var registerDisplayLabel: String? {
        switch registerTag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "casual": return "Thân mật"
        case "polite": return "Lịch sự"
        case "spoken": return "Văn nói"
        case "colloquial": return "Khẩu ngữ"
        case "written": return "Văn viết"
        case "literary": return "Văn chương"
        default: return nil
        }
    }
}
