import Foundation

public struct ConjugationForm: Identifiable, Hashable, Sendable {
    public let id: String
    public let labelVi: String
    public let formNameJp: String
    public let surface: String
    public let reading: String

    public init(id: String, labelVi: String, formNameJp: String, surface: String, reading: String) {
        self.id = id
        self.labelVi = labelVi
        self.formNameJp = formNameJp
        self.surface = surface
        self.reading = reading
    }
}

/// Deterministic offline 12-form Japanese verb & adjective conjugator driven by JMdict POS tags.
public enum ConjugationEngine {
    public enum WordClass: Equatable, Sendable {
        case ichidan            // v1
        case godan(Character)   // v5u, v5k, v5k-s (行く), v5g, v5s, v5t, v5n, v5b, v5m, v5r, v5r-i (ある)
        case kuru               // vk
        case suru               // vs-i
        case iAdjective         // adj-i
        case iiAdjective        // adj-ix (いい / よい)
        case naAdjective        // adj-na
    }

    public static func detectWordClass(headword: String, reading: String, posTags: [String]) -> WordClass? {
        let tags = Set(posTags.map { $0.lowercased() })
        let base = headword.isEmpty ? reading : headword
        let rd = reading.isEmpty ? headword : reading

        if tags.contains("vk") || rd == "くる" && tags.contains(where: { $0.hasPrefix("v") }) {
            return .kuru
        }
        if tags.contains("vs-i") || (rd == "する" && tags.contains(where: { $0.hasPrefix("vs") })) {
            return .suru
        }
        if tags.contains("v1") || tags.contains("v1-s") {
            if base.hasSuffix("る") && rd.hasSuffix("る") {
                return .ichidan
            }
        }
        if tags.contains("v5k-s") || (tags.contains("v5k") && (base.hasSuffix("行く") || base.hasSuffix("いく") || rd.hasSuffix("いく"))) {
            return .godan("k")
        }
        let godanMap: [(String, Character)] = [
            ("v5u", "う"), ("v5k", "く"), ("v5g", "ぐ"), ("v5s", "す"),
            ("v5t", "つ"), ("v5n", "ぬ"), ("v5b", "ぶ"), ("v5m", "む"),
            ("v5r", "る"), ("v5r-i", "る")
        ]
        for (tag, ending) in godanMap where tags.contains(tag) {
            if base.last == ending {
                return .godan(ending)
            }
        }
        if tags.contains("adj-ix") || (tags.contains("adj-i") && (rd == "いい" || base == "いい")) {
            return .iiAdjective
        }
        if tags.contains("adj-i") && base.hasSuffix("い") {
            return .iAdjective
        }
        if tags.contains("adj-na") {
            return .naAdjective
        }
        return nil
    }

    public static func conjugate(entry: VocabEntry) -> [ConjugationForm] {
        conjugate(headword: entry.headword, reading: entry.reading, posTags: entry.posTags)
    }

    public static func conjugate(headword: String, reading: String, posTags: [String]) -> [ConjugationForm] {
        guard let wordClass = detectWordClass(headword: headword, reading: reading, posTags: posTags) else {
            return []
        }

        let hw = headword.isEmpty ? reading : headword
        let rd = reading.isEmpty ? headword : reading
        let isSpecialIku = (posTags.contains { $0.lowercased() == "v5k-s" }) || hw.hasSuffix("行く") || rd.hasSuffix("いく")
        let isSpecialAru = (posTags.contains { $0.lowercased() == "v5r-i" }) || (wordClass == .godan("る") && rd == "ある")

        switch wordClass {
        case .ichidan:
            let stemS = String(hw.dropLast())
            let stemR = String(rd.dropLast())
            return build12Forms(
                dict: (hw, rd),
                polite: (stemS + "ます", stemR + "ます"),
                negative: (stemS + "ない", stemR + "ない"),
                politeNeg: (stemS + "ません", stemR + "ません"),
                past: (stemS + "た", stemR + "た"),
                pastNeg: (stemS + "なかった", stemR + "なかった"),
                te: (stemS + "て", stemR + "て"),
                potential: (stemS + "られる", stemR + "られる"),
                passive: (stemS + "られる", stemR + "られる"),
                causative: (stemS + "させる", stemR + "させる"),
                conditional: (stemS + "れば", stemR + "れば"),
                volitional: (stemS + "よう", stemR + "よう"),
                imperative: (stemS + "ろ", stemR + "ろ")
            )

        case .godan(let ending):
            let sStem = String(hw.dropLast())
            let rStem = String(rd.dropLast())
            let actualEnding: Character = (ending == "k") ? "く" : ending

            let aRow = godanRow(actualEnding, row: .a)
            let iRow = godanRow(actualEnding, row: .i)
            let eRow = godanRow(actualEnding, row: .e)
            let oRow = godanRow(actualEnding, row: .o)
            let teSuffix: String
            let taSuffix: String
            if isSpecialIku {
                teSuffix = "って"
                taSuffix = "った"
            } else {
                (teSuffix, taSuffix) = godanTeTa(actualEnding)
            }

            let negS = isSpecialAru ? "ない" : (sStem + aRow + "ない")
            let negR = isSpecialAru ? "ない" : (rStem + aRow + "ない")
            let pastNegS = isSpecialAru ? "なかった" : (sStem + aRow + "なかった")
            let pastNegR = isSpecialAru ? "なかった" : (rStem + aRow + "なかった")

            return build12Forms(
                dict: (hw, rd),
                polite: (sStem + iRow + "ます", rStem + iRow + "ます"),
                negative: (negS, negR),
                politeNeg: (sStem + iRow + "ません", rStem + iRow + "ません"),
                past: (sStem + taSuffix, rStem + taSuffix),
                pastNeg: (pastNegS, pastNegR),
                te: (sStem + teSuffix, rStem + teSuffix),
                potential: (sStem + eRow + "る", rStem + eRow + "る"),
                passive: (sStem + aRow + "れる", rStem + aRow + "れる"),
                causative: (sStem + aRow + "せる", rStem + aRow + "せる"),
                conditional: (sStem + eRow + "ば", rStem + eRow + "ば"),
                volitional: (sStem + oRow + "う", rStem + oRow + "う"),
                imperative: (sStem + eRow, rStem + eRow)
            )

        case .kuru:
            let kanjiPrefix = hw.hasSuffix("来る") ? String(hw.dropLast(2)) : ""
            let rPrefix = rd.hasSuffix("くる") ? String(rd.dropLast(2)) : ""
            return build12Forms(
                dict: (hw, rd),
                polite: (kanjiPrefix + (hw.hasSuffix("来る") ? "来ます" : "きます"), rPrefix + "きます"),
                negative: (kanjiPrefix + (hw.hasSuffix("来る") ? "来ない" : "こない"), rPrefix + "こない"),
                politeNeg: (kanjiPrefix + (hw.hasSuffix("来る") ? "来ません" : "きません"), rPrefix + "きません"),
                past: (kanjiPrefix + (hw.hasSuffix("来る") ? "来た" : "きた"), rPrefix + "きた"),
                pastNeg: (kanjiPrefix + (hw.hasSuffix("来る") ? "来なかった" : "こなかった"), rPrefix + "こなかった"),
                te: (kanjiPrefix + (hw.hasSuffix("来る") ? "来て" : "きて"), rPrefix + "きて"),
                potential: (kanjiPrefix + (hw.hasSuffix("来る") ? "来られる" : "こられる"), rPrefix + "こられる"),
                passive: (kanjiPrefix + (hw.hasSuffix("来る") ? "来られる" : "こられる"), rPrefix + "こられる"),
                causative: (kanjiPrefix + (hw.hasSuffix("来る") ? "来させる" : "こさせる"), rPrefix + "こさせる"),
                conditional: (kanjiPrefix + (hw.hasSuffix("来る") ? "来れば" : "くれば"), rPrefix + "くれば"),
                volitional: (kanjiPrefix + (hw.hasSuffix("来る") ? "来よう" : "こよう"), rPrefix + "こよう"),
                imperative: (kanjiPrefix + (hw.hasSuffix("来る") ? "来い" : "こい"), rPrefix + "こい")
            )

        case .suru:
            let sPrefix = hw.hasSuffix("する") ? String(hw.dropLast(2)) : ""
            let rPrefix = rd.hasSuffix("する") ? String(rd.dropLast(2)) : ""
            return build12Forms(
                dict: (hw, rd),
                polite: (sPrefix + "します", rPrefix + "します"),
                negative: (sPrefix + "しない", rPrefix + "しない"),
                politeNeg: (sPrefix + "しません", rPrefix + "しません"),
                past: (sPrefix + "した", rPrefix + "した"),
                pastNeg: (sPrefix + "しなかった", rPrefix + "しなかった"),
                te: (sPrefix + "して", rPrefix + "して"),
                potential: (sPrefix + "できる", rPrefix + "できる"),
                passive: (sPrefix + "される", rPrefix + "される"),
                causative: (sPrefix + "させる", rPrefix + "させる"),
                conditional: (sPrefix + "すれば", rPrefix + "すれば"),
                volitional: (sPrefix + "しよう", rPrefix + "しよう"),
                imperative: (sPrefix + "しろ", rPrefix + "しろ")
            )

        case .iiAdjective:
            let prefixS = hw.dropLast(2)
            let prefixR = rd.dropLast(2)
            return [
                ConjugationForm(id: "dict", labelVi: "Từ điển (Hiện tại)", formNameJp: "辞書形", surface: hw, reading: rd),
                ConjugationForm(id: "polite", labelVi: "Lịch sự", formNameJp: "丁寧形", surface: hw + "です", reading: rd + "です"),
                ConjugationForm(id: "neg", labelVi: "Phủ định", formNameJp: "ない形", surface: prefixS + "よくない", reading: prefixR + "よくない"),
                ConjugationForm(id: "politeNeg", labelVi: "Lịch sự phủ định", formNameJp: "丁寧否定", surface: prefixS + "よくないです", reading: prefixR + "よくないです"),
                ConjugationForm(id: "past", labelVi: "Quá khứ", formNameJp: "た形", surface: prefixS + "よかった", reading: prefixR + "よかった"),
                ConjugationForm(id: "pastNeg", labelVi: "Quá khứ phủ định", formNameJp: "過去否定", surface: prefixS + "よくなかった", reading: prefixR + "よくなかった"),
                ConjugationForm(id: "te", labelVi: "Thể て", formNameJp: "て形", surface: prefixS + "よくて", reading: prefixR + "よくて"),
                ConjugationForm(id: "cond", labelVi: "Điều kiện (ば)", formNameJp: "ば形", surface: prefixS + "よければ", reading: prefixR + "よければ"),
                ConjugationForm(id: "adv", labelVi: "Trạng từ", formNameJp: "副詞形", surface: prefixS + "よく", reading: prefixR + "よく")
            ]

        case .iAdjective:
            let sStem = String(hw.dropLast())
            let rStem = String(rd.dropLast())
            return [
                ConjugationForm(id: "dict", labelVi: "Từ điển (Hiện tại)", formNameJp: "辞書形", surface: hw, reading: rd),
                ConjugationForm(id: "polite", labelVi: "Lịch sự", formNameJp: "丁寧形", surface: hw + "です", reading: rd + "です"),
                ConjugationForm(id: "neg", labelVi: "Phủ định", formNameJp: "ない形", surface: sStem + "くない", reading: rStem + "くない"),
                ConjugationForm(id: "politeNeg", labelVi: "Lịch sự phủ định", formNameJp: "丁寧否定", surface: sStem + "くないです", reading: rStem + "くないです"),
                ConjugationForm(id: "past", labelVi: "Quá khứ", formNameJp: "た形", surface: sStem + "かった", reading: rStem + "かった"),
                ConjugationForm(id: "pastNeg", labelVi: "Quá khứ phủ định", formNameJp: "過去否定", surface: sStem + "くなかった", reading: rStem + "くなかった"),
                ConjugationForm(id: "te", labelVi: "Thể て", formNameJp: "て形", surface: sStem + "くて", reading: rStem + "くて"),
                ConjugationForm(id: "cond", labelVi: "Điều kiện (ば)", formNameJp: "ば形", surface: sStem + "ければ", reading: rStem + "ければ"),
                ConjugationForm(id: "adv", labelVi: "Trạng từ", formNameJp: "副詞形", surface: sStem + "く", reading: rStem + "く")
            ]

        case .naAdjective:
            let baseS = hw.hasSuffix("な") ? String(hw.dropLast()) : hw
            let baseR = rd.hasSuffix("な") ? String(rd.dropLast()) : rd
            return [
                ConjugationForm(id: "dict", labelVi: "Bổ nghĩa danh từ", formNameJp: "連体形", surface: baseS + "な", reading: baseR + "な"),
                ConjugationForm(id: "polite", labelVi: "Lịch sự", formNameJp: "丁寧形", surface: baseS + "です", reading: baseR + "です"),
                ConjugationForm(id: "neg", labelVi: "Phủ định", formNameJp: "否定形", surface: baseS + "ではない", reading: baseR + "ではない"),
                ConjugationForm(id: "politeNeg", labelVi: "Lịch sự phủ định", formNameJp: "丁寧否定", surface: baseS + "ではありません", reading: baseR + "ではありません"),
                ConjugationForm(id: "past", labelVi: "Quá khứ", formNameJp: "過去形", surface: baseS + "だった", reading: baseR + "だった"),
                ConjugationForm(id: "pastNeg", labelVi: "Quá khứ phủ định", formNameJp: "過去否定", surface: baseS + "ではなかった", reading: baseR + "ではなかった"),
                ConjugationForm(id: "te", labelVi: "Thể で", formNameJp: "で形", surface: baseS + "で", reading: baseR + "で"),
                ConjugationForm(id: "cond", labelVi: "Điều kiện (なら)", formNameJp: "なら形", surface: baseS + "なら", reading: baseR + "なら"),
                ConjugationForm(id: "adv", labelVi: "Trạng từ", formNameJp: "副詞形", surface: baseS + "に", reading: baseR + "に")
            ]
        }
    }

    private static func build12Forms(
        dict: (String, String),
        polite: (String, String),
        negative: (String, String),
        politeNeg: (String, String),
        past: (String, String),
        pastNeg: (String, String),
        te: (String, String),
        potential: (String, String),
        passive: (String, String),
        causative: (String, String),
        conditional: (String, String),
        volitional: (String, String),
        imperative: (String, String)
    ) -> [ConjugationForm] {
        [
            ConjugationForm(id: "polite", labelVi: "Lịch sự (ます)", formNameJp: "ます形", surface: polite.0, reading: polite.1),
            ConjugationForm(id: "negative", labelVi: "Phủ định (ない)", formNameJp: "ない形", surface: negative.0, reading: negative.1),
            ConjugationForm(id: "politeNeg", labelVi: "Lịch sự phủ định", formNameJp: "ません形", surface: politeNeg.0, reading: politeNeg.1),
            ConjugationForm(id: "past", labelVi: "Quá khứ (た)", formNameJp: "た形", surface: past.0, reading: past.1),
            ConjugationForm(id: "pastNeg", labelVi: "Quá khứ phủ định", formNameJp: "なかった", surface: pastNeg.0, reading: pastNeg.1),
            ConjugationForm(id: "te", labelVi: "Nối câu (て)", formNameJp: "て形", surface: te.0, reading: te.1),
            ConjugationForm(id: "potential", labelVi: "Khả năng", formNameJp: "可能形", surface: potential.0, reading: potential.1),
            ConjugationForm(id: "passive", labelVi: "Bị động", formNameJp: "受身形", surface: passive.0, reading: passive.1),
            ConjugationForm(id: "causative", labelVi: "Sai khiến", formNameJp: "使役形", surface: causative.0, reading: causative.1),
            ConjugationForm(id: "conditional", labelVi: "Điều kiện (ば)", formNameJp: "仮定形", surface: conditional.0, reading: conditional.1),
            ConjugationForm(id: "volitional", labelVi: "Ý chí (よう/おう)", formNameJp: "意向形", surface: volitional.0, reading: volitional.1),
            ConjugationForm(id: "imperative", labelVi: "Mệnh lệnh", formNameJp: "命令形", surface: imperative.0, reading: imperative.1),
            ConjugationForm(id: "dict", labelVi: "Thể từ điển", formNameJp: "辞書形", surface: dict.0, reading: dict.1)
        ]
    }

    private enum KanaRow { case a, i, e, o }

    private static func godanRow(_ uChar: Character, row: KanaRow) -> String {
        switch (uChar, row) {
        case ("う", .a): return "わ"
        case ("う", .i): return "い"
        case ("う", .e): return "え"
        case ("う", .o): return "お"

        case ("く", .a): return "か"
        case ("く", .i): return "き"
        case ("く", .e): return "け"
        case ("く", .o): return "こ"

        case ("ぐ", .a): return "が"
        case ("ぐ", .i): return "ぎ"
        case ("ぐ", .e): return "げ"
        case ("ぐ", .o): return "ご"

        case ("す", .a): return "さ"
        case ("す", .i): return "し"
        case ("す", .e): return "せ"
        case ("す", .o): return "そ"

        case ("つ", .a): return "た"
        case ("つ", .i): return "ち"
        case ("つ", .e): return "て"
        case ("つ", .o): return "と"

        case ("ぬ", .a): return "な"
        case ("ぬ", .i): return "に"
        case ("ぬ", .e): return "ね"
        case ("ぬ", .o): return "の"

        case ("ぶ", .a): return "ば"
        case ("ぶ", .i): return "び"
        case ("ぶ", .e): return "べ"
        case ("ぶ", .o): return "ぼ"

        case ("む", .a): return "ま"
        case ("む", .i): return "み"
        case ("む", .e): return "め"
        case ("む", .o): return "も"

        default: // る
            switch row {
            case .a: return "ら"
            case .i: return "り"
            case .e: return "れ"
            case .o: return "ろ"
            }
        }
    }

    private static func godanTeTa(_ uChar: Character) -> (String, String) {
        switch uChar {
        case "う", "つ", "る": return ("って", "った")
        case "む", "ぶ", "ぬ": return ("んで", "んだ")
        case "く": return ("いて", "いた")
        case "ぐ": return ("いで", "いだ")
        case "す": return ("して", "した")
        default: return ("って", "った")
        }
    }
}
