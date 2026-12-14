import Foundation
import GRDB

/// Read-only Kanji entry mapped to the `kanji` SQLite table.
public struct KanjiEntry: Identifiable, Hashable, Sendable, FetchableRecord, Decodable {
    public let id: Int64
    public let literal: String
    public let hanViet: String
    public let hanVietASCII: String
    public let hanVietAlt: String
    public let hanVietAltASCII: String
    public let onyomiJSON: String
    public let kunyomiJSON: String
    public let onyomiRomaji: String
    public let kunyomiRomaji: String
    public let meaningVi: String
    public let meaningViASCII: String
    public let radicalNumber: Int?
    public let radicalChar: String?
    public let strokeCount: Int
    public let jlptLevel: Int?
    public let grade: Int?
    public let frequencyRank: Int?
    public let strokePathsJSON: String
    public let componentsJSON: String

    enum CodingKeys: String, CodingKey {
        case id
        case literal
        case hanViet = "han_viet"
        case hanVietASCII = "han_viet_ascii"
        case hanVietAlt = "han_viet_alt"
        case hanVietAltASCII = "han_viet_alt_ascii"
        case onyomiJSON = "onyomi"
        case kunyomiJSON = "kunyomi"
        case onyomiRomaji = "onyomi_romaji"
        case kunyomiRomaji = "kunyomi_romaji"
        case meaningVi = "meaning_vi"
        case meaningViASCII = "meaning_vi_ascii"
        case radicalNumber = "radical_number"
        case radicalChar = "radical_char"
        case strokeCount = "stroke_count"
        case jlptLevel = "jlpt_level"
        case grade
        case frequencyRank = "frequency_rank"
        case strokePathsJSON = "stroke_paths_json"
        case componentsJSON = "components_json"
    }

    public var onyomi: [String] {
        Self.decodeStringArray(onyomiJSON)
    }

    public var kunyomi: [String] {
        Self.decodeStringArray(kunyomiJSON)
    }

    /// Ordered KanjiVG SVG path `d` strings in a `0 0 109 109` viewBox.
    public var strokePaths: [String] {
        Self.decodeStringArray(strokePathsJSON)
    }

    public var components: [String] {
        Self.decodeStringArray(componentsJSON)
    }

    public var jlptLabel: String? {
        jlptLevel.map { "N\($0)" }
    }

    public var cleanMeaningVi: String {
        VocabEntry.stripEnglishMarker(meaningVi)
    }

    public var isKanaLiteral: Bool {
        id < 0
    }

    public init(
        id: Int64,
        literal: String,
        hanViet: String,
        hanVietASCII: String = "",
        hanVietAlt: String = "",
        hanVietAltASCII: String = "",
        onyomiJSON: String = "[]",
        kunyomiJSON: String = "[]",
        onyomiRomaji: String = "",
        kunyomiRomaji: String = "",
        meaningVi: String,
        meaningViASCII: String = "",
        radicalNumber: Int? = nil,
        radicalChar: String? = nil,
        strokeCount: Int,
        jlptLevel: Int? = nil,
        grade: Int? = nil,
        frequencyRank: Int? = nil,
        strokePathsJSON: String,
        componentsJSON: String = "[]"
    ) {
        self.id = id
        self.literal = literal
        self.hanViet = hanViet
        self.hanVietASCII = hanVietASCII
        self.hanVietAlt = hanVietAlt
        self.hanVietAltASCII = hanVietAltASCII
        self.onyomiJSON = onyomiJSON
        self.kunyomiJSON = kunyomiJSON
        self.onyomiRomaji = onyomiRomaji
        self.kunyomiRomaji = kunyomiRomaji
        self.meaningVi = meaningVi
        self.meaningViASCII = meaningViASCII
        self.radicalNumber = radicalNumber
        self.radicalChar = radicalChar
        self.strokeCount = strokeCount
        self.jlptLevel = jlptLevel
        self.grade = grade
        self.frequencyRank = frequencyRank
        self.strokePathsJSON = strokePathsJSON
        self.componentsJSON = componentsJSON
    }

    public var alternateHanVietReadings: [String] {
        hanVietAlt
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func decodeStringArray(_ raw: String) -> [String] {
        guard let data = raw.data(using: .utf8), !raw.isEmpty else { return [] }
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }
}
