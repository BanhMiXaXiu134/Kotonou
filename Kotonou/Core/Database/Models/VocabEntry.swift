import Foundation
import GRDB

/// A single ruby-annotated segment inside a Japanese headword or sentence.
/// Matches `furigana_json` objects: `{"t": "日", "r": "に"}`.
public struct FuriganaSegment: Codable, Hashable, Sendable {
    public let text: String
    public let reading: String?

    enum CodingKeys: String, CodingKey {
        case text = "t"
        case reading = "r"
    }

    public init(text: String, reading: String? = nil) {
        self.text = text
        self.reading = reading
    }
}

/// A single sense (meaning group) inside a vocabulary entry's `senses_json`.
public struct VocabSense: Codable, Hashable, Sendable {
    public let pos: [String]
    public let glossVi: [String]
    public let notes: String?

    enum CodingKeys: String, CodingKey {
        case pos
        case glossVi = "gloss_vi"
        case notes
    }

    public init(pos: [String], glossVi: [String], notes: String? = nil) {
        self.pos = pos
        self.glossVi = glossVi
        self.notes = notes
    }
}

/// Read-only vocabulary entry mapped to the `vocab` SQLite table.
public struct VocabEntry: Identifiable, Hashable, Sendable, FetchableRecord, Decodable {
    public let id: Int64
    public let headword: String
    public let reading: String
    public let furiganaJSON: String
    public let altFormsJSON: String
    public let romaji: String
    public let jlptLevel: Int?
    public let isCommon: Bool
    public let frequencyRank: Int?
    public let posTagsJSON: String
    public let primaryGlossVi: String
    public let meaningsVi: String
    public let meaningsViASCII: String
    public let hanViet: String
    public let hanVietASCII: String
    public let sensesJSON: String

    enum CodingKeys: String, CodingKey {
        case id
        case headword
        case reading
        case furiganaJSON = "furigana_json"
        case altFormsJSON = "alt_forms"
        case romaji
        case jlptLevel = "jlpt_level"
        case isCommon = "is_common"
        case frequencyRank = "frequency_rank"
        case posTagsJSON = "pos_tags"
        case primaryGlossVi = "primary_gloss_vi"
        case meaningsVi = "meanings_vi"
        case meaningsViASCII = "meanings_vi_ascii"
        case hanViet = "han_viet"
        case hanVietASCII = "han_viet_ascii"
        case sensesJSON = "senses_json"
    }

    public var furiganaSegments: [FuriganaSegment] {
        Self.decodeJSONArray(furiganaJSON)
    }

    public var altForms: [String] {
        Self.decodeJSONArray(altFormsJSON)
    }

    public var posTags: [String] {
        Self.decodeJSONArray(posTagsJSON)
    }

    public var senses: [VocabSense] {
        Self.decodeJSONArray(sensesJSON)
    }

    public var jlptLabel: String? {
        jlptLevel.map { "N\($0)" }
    }

    public var isEnglishFallback: Bool {
        let trimmed = primaryGlossVi.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.hasPrefix("[EN]")
    }

    public var cleanPrimaryGlossVi: String {
        Self.stripEnglishMarker(primaryGlossVi)
    }

    public var compactPrimaryGlossVi: String {
        Self.cleanCompactGloss(primaryGlossVi)
    }

    public var cleanMeaningsVi: String {
        meaningsVi
            .replacingOccurrences(of: "[EN] ", with: "")
            .replacingOccurrences(of: "[EN]", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func stripEnglishMarker(_ text: String) -> String {
        text
            .replacingOccurrences(of: "[EN] ", with: "")
            .replacingOccurrences(of: "[EN]", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Strips `[EN]` markers and noisy JMdict parenthetical qualifiers so compact cards stay clean.
    public static func cleanCompactGloss(_ text: String) -> String {
        let stripped = stripEnglishMarker(text)
        guard !stripped.isEmpty else { return "" }

        let pattern = #"\((?:esp\.|usu\.|e\.g\.|i\.e\.|lit\.|fig\.|arch\.|col\.|colloq\.|orig\.|abbr\.|often|also|only|obs\.|hum\.|hon\.|pol\.|sl\.|vulg\.|derog\.|fam\.|form\.|onom\.|sens\.|oft\.|usu\b)[^)]*\)|\s*\(\s*\)"#
        var cleaned = stripped
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
        }

        cleaned = cleaned
            .replacingOccurrences(of: "  ", with: " ")
            .replacingOccurrences(of: " ;", with: ";")
            .replacingOccurrences(of: " ,", with: ",")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ";,")))

        return cleaned.isEmpty ? stripped : cleaned
    }

    private static func decodeJSONArray<T: Decodable>(_ raw: String) -> [T] {
        guard let data = raw.data(using: .utf8), !raw.isEmpty else { return [] }
        return (try? JSONDecoder().decode([T].self, from: data)) ?? []
    }
}
