import Foundation

public struct ConjugationForm: Identifiable, Hashable, Sendable {
    public let id: String
    public let labelVi: String
    public let formNameJp: String
    public let surface: String
    public let reading: String
    public let stem: String
    public let ending: String
    public let readingStem: String
    public let readingEnding: String
    public let godanShiftLabel: String?
    public let shortPillLabel: String
    public let usageHintVi: String
    public let classBadgeVi: String

    /// Alias matching Milestone 4 API wording (`stem + ending == fullForm`).
    public var fullForm: String { surface }

    public init(
        id: String,
        labelVi: String,
        formNameJp: String,
        surface: String,
        reading: String,
        stem: String = "",
        ending: String? = nil,
        readingStem: String = "",
        readingEnding: String? = nil,
        godanShiftLabel: String? = nil,
        shortPillLabel: String? = nil,
        usageHintVi: String = "",
        classBadgeVi: String = ""
    ) {
        self.id = id
        self.labelVi = labelVi
        self.formNameJp = formNameJp
        self.surface = surface
        self.reading = reading
        self.stem = stem
        self.ending = ending ?? surface
        self.readingStem = readingStem
        self.readingEnding = readingEnding ?? reading
        self.godanShiftLabel = godanShiftLabel
        self.shortPillLabel = shortPillLabel ?? labelVi
        self.usageHintVi = usageHintVi
        self.classBadgeVi = classBadgeVi
    }
}

public typealias ConjugatedForm = ConjugationForm

/// Deterministic offline Japanese verb & adjective conjugator driven by JMdict POS tags,
/// with anchored stem/ending decomposition for the Verb Conjugation Studio.
public enum ConjugationEngine {
    public enum WordClass: Equatable, Sendable {
        case ichidan            // v1, v1-s
        case godan(Character)   // v5u, v5k, v5k-s (行く), v5g, v5s, v5t, v5n, v5b, v5m, v5r, v5r-i (ある)
        case kuru               // vk
        case suru               // vs-i, vs-s
        case iAdjective         // adj-i
        case iiAdjective        // adj-ix (いい / よい)
        case naAdjective        // adj-na
    }

    public static func classBadgeVi(for wordClass: WordClass) -> String {
        switch wordClass {
        case .ichidan: return "Nhóm II · Ichidan"
        case .godan: return "Nhóm I · Godan"
        case .kuru, .suru: return "Bất quy tắc"
        case .iAdjective, .iiAdjective: return "Tính từ đuôi い"
        case .naAdjective: return "Tính từ đuôi な"
        }
    }

    /// Canonicalizes verbose JMdict English POS strings to compact codes (belt-and-suspenders alongside v4 DB).
    public static func canonicalizePOSTag(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "ichidan verb": return "v1"
        case "ichidan verb - kureru special class": return "v1-s"
        case "ichidan verb - zuru verb (alternative form of -jiru verbs)": return "vz"
        case "godan verb with 'u' ending": return "v5u"
        case "godan verb with 'u' ending (special class)": return "v5u-s"
        case "godan verb with 'ku' ending": return "v5k"
        case "godan verb - iku/yuku special class": return "v5k-s"
        case "godan verb with 'gu' ending": return "v5g"
        case "godan verb with 'su' ending": return "v5s"
        case "godan verb with 'tsu' ending": return "v5t"
        case "godan verb with 'nu' ending": return "v5n"
        case "godan verb with 'bu' ending": return "v5b"
        case "godan verb with 'mu' ending": return "v5m"
        case "godan verb with 'ru' ending": return "v5r"
        case "godan verb with 'ru' ending (irregular verb)": return "v5r-i"
        case "godan verb - -aru special class": return "v5aru"
        case "godan verb - uru old class verb (old form of eru)": return "v5uru"
        case "kuru verb - special class": return "vk"
        case "noun or participle which takes the aux. verb suru": return "vs"
        case "suru verb - included": return "vs-i"
        case "suru verb - special class": return "vs-s"
        case "su verb - precursor to the modern suru": return "vs-c"
        case "adjective (keiyoushi)": return "adj-i"
        case "adjective (keiyoushi) - yoi/ii class": return "adj-ix"
        case "adjectival nouns or quasi-adjectives (keiyodoshi)": return "adj-na"
        default: return raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    public static func detectWordClass(headword: String, reading: String, posTags: [String]) -> WordClass? {
        let tags = Set(posTags.map(canonicalizePOSTag))
        let base = headword.isEmpty ? reading : headword
        let rd = reading.isEmpty ? headword : reading

        if tags.contains("vk") || (rd.hasSuffix("くる") && base.hasSuffix("来る") && tags.contains(where: { $0.hasPrefix("v") })) || (rd == "くる" && tags.contains(where: { $0.hasPrefix("v") })) {
            return .kuru
        }
        if tags.contains("vs-i") || (tags.contains("vs-s") && base.hasSuffix("する")) || (rd == "する" && tags.contains(where: { $0.hasPrefix("vs") })) {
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
        let canonicalTags = Set(posTags.map(canonicalizePOSTag))
        let isSpecialIku = canonicalTags.contains("v5k-s") || hw.hasSuffix("行く") || rd.hasSuffix("いく")
        let isSpecialAru = canonicalTags.contains("v5r-i") || (wordClass == .godan("る") && rd == "ある")
        let badge = classBadgeVi(for: wordClass)

        switch wordClass {
        case .ichidan:
            let stemS = String(hw.dropLast())
            let stemR = String(rd.dropLast())
            return build13Forms(
                classBadge: badge,
                polite: (stemS, "ます", stemR, "ます", nil),
                negative: (stemS, "ない", stemR, "ない", nil),
                politeNeg: (stemS, "ません", stemR, "ません", nil),
                past: (stemS, "た", stemR, "た", nil),
                pastNeg: (stemS, "なかった", stemR, "なかった", nil),
                te: (stemS, "て", stemR, "て", nil),
                potential: (stemS, "られる", stemR, "られる", nil),
                passive: (stemS, "られる", stemR, "られる", nil),
                causative: (stemS, "させる", stemR, "させる", nil),
                conditional: (stemS, "れば", stemR, "れば", nil),
                volitional: (stemS, "よう", stemR, "よう", nil),
                imperative: (stemS, "ろ", stemR, "ろ", nil),
                dict: (stemS, "る", stemR, "る", nil)
            )

        case .godan(let ending):
            let sStem = String(hw.dropLast())
            let rStem = String(rd.dropLast())
            let actualEnding: Character = (ending == "k") ? "く" : ending
            let dictSuffix = String(actualEnding)

            let aRow = godanRow(actualEnding, row: .a)
            let iRow = godanRow(actualEnding, row: .i)
            let eRow = godanRow(actualEnding, row: .e)
            let oRow = godanRow(actualEnding, row: .o)

            let teSuffix: String
            let taSuffix: String
            let teShiftLead: String
            if isSpecialIku {
                teSuffix = "って"
                taSuffix = "った"
                teShiftLead = "っ"
            } else {
                (teSuffix, taSuffix) = godanTeTa(actualEnding)
                teShiftLead = teSuffix.first.map(String.init) ?? ""
            }

            let negSpec: FormSpec = isSpecialAru
                ? ("", "ない", "", "ない", nil)
                : (sStem, aRow + "ない", rStem, aRow + "ない", "\(dictSuffix) → \(aRow)")
            let pastNegSpec: FormSpec = isSpecialAru
                ? ("", "なかった", "", "なかった", nil)
                : (sStem, aRow + "なかった", rStem, aRow + "なかった", "\(dictSuffix) → \(aRow)")

            return build13Forms(
                classBadge: badge,
                polite: (sStem, iRow + "ます", rStem, iRow + "ます", "\(dictSuffix) → \(iRow)"),
                negative: negSpec,
                politeNeg: (sStem, iRow + "ません", rStem, iRow + "ません", "\(dictSuffix) → \(iRow)"),
                past: (sStem, taSuffix, rStem, taSuffix, "\(dictSuffix) → \(teShiftLead)"),
                pastNeg: pastNegSpec,
                te: (sStem, teSuffix, rStem, teSuffix, "\(dictSuffix) → \(teShiftLead)"),
                potential: (sStem, eRow + "る", rStem, eRow + "る", "\(dictSuffix) → \(eRow)"),
                passive: (sStem, aRow + "れる", rStem, aRow + "れる", "\(dictSuffix) → \(aRow)"),
                causative: (sStem, aRow + "せる", rStem, aRow + "せる", "\(dictSuffix) → \(aRow)"),
                conditional: (sStem, eRow + "ば", rStem, eRow + "ば", "\(dictSuffix) → \(eRow)"),
                volitional: (sStem, oRow + "う", rStem, oRow + "う", "\(dictSuffix) → \(oRow)"),
                imperative: (sStem, eRow, rStem, eRow, "\(dictSuffix) → \(eRow)"),
                dict: (sStem, dictSuffix, rStem, dictSuffix, nil)
            )

        case .kuru:
            let hasKanji = hw.hasSuffix("来る")
            let kanjiStem = hasKanji ? String(hw.dropLast(1)) : String(hw.dropLast(2))
            let rPrefix = rd.hasSuffix("くる") ? String(rd.dropLast(2)) : ""
            return build13Forms(
                classBadge: badge,
                polite: (kanjiStem, hasKanji ? "ます" : "きます", rPrefix, "きます", hasKanji ? "く → き" : nil),
                negative: (kanjiStem, hasKanji ? "ない" : "こない", rPrefix, "こない", hasKanji ? "く → こ" : nil),
                politeNeg: (kanjiStem, hasKanji ? "ません" : "きません", rPrefix, "きません", hasKanji ? "く → き" : nil),
                past: (kanjiStem, hasKanji ? "た" : "きた", rPrefix, "きた", hasKanji ? "く → き" : nil),
                pastNeg: (kanjiStem, hasKanji ? "なかった" : "こなかった", rPrefix, "こなかった", hasKanji ? "く → こ" : nil),
                te: (kanjiStem, hasKanji ? "て" : "きて", rPrefix, "きて", hasKanji ? "く → き" : nil),
                potential: (kanjiStem, hasKanji ? "られる" : "こられる", rPrefix, "こられる", hasKanji ? "く → こ" : nil),
                passive: (kanjiStem, hasKanji ? "られる" : "こられる", rPrefix, "こられる", hasKanji ? "く → こ" : nil),
                causative: (kanjiStem, hasKanji ? "させる" : "こさせる", rPrefix, "こさせる", hasKanji ? "く → こ" : nil),
                conditional: (kanjiStem, hasKanji ? "れば" : "くれば", rPrefix, "くれば", nil),
                volitional: (kanjiStem, hasKanji ? "よう" : "こよう", rPrefix, "こよう", hasKanji ? "く → こ" : nil),
                imperative: (kanjiStem, hasKanji ? "い" : "こい", rPrefix, "こい", hasKanji ? "く → こ" : nil),
                dict: (kanjiStem, hasKanji ? "る" : "くる", rPrefix, "くる", nil)
            )

        case .suru:
            let sPrefix = hw.hasSuffix("する") ? String(hw.dropLast(2)) : ""
            let rPrefix = rd.hasSuffix("する") ? String(rd.dropLast(2)) : ""
            return build13Forms(
                classBadge: badge,
                polite: (sPrefix, "します", rPrefix, "します", nil),
                negative: (sPrefix, "しない", rPrefix, "しない", nil),
                politeNeg: (sPrefix, "しません", rPrefix, "しません", nil),
                past: (sPrefix, "した", rPrefix, "した", nil),
                pastNeg: (sPrefix, "しなかった", rPrefix, "しなかった", nil),
                te: (sPrefix, "して", rPrefix, "して", nil),
                potential: (sPrefix, "できる", rPrefix, "できる", nil),
                passive: (sPrefix, "される", rPrefix, "される", nil),
                causative: (sPrefix, "させる", rPrefix, "させる", nil),
                conditional: (sPrefix, "すれば", rPrefix, "すれば", nil),
                volitional: (sPrefix, "しよう", rPrefix, "しよう", nil),
                imperative: (sPrefix, "しろ", rPrefix, "しろ", nil),
                dict: (sPrefix, "する", rPrefix, "する", nil)
            )

        case .iiAdjective:
            let sPrefix = String(hw.dropLast(2))
            let rPrefix = String(rd.dropLast(2))
            return [
                makeAdjForm(id: "dict", labelVi: "Từ điển (Hiện tại)", short: "Từ điển", jp: "辞書形", sStem: sPrefix, sEnd: String(hw.suffix(2)), rStem: rPrefix, rEnd: String(rd.suffix(2)), hint: "Dạng nguyên thể tính từ", badge: badge),
                makeAdjForm(id: "polite", labelVi: "Lịch sự", short: "Lịch sự", jp: "丁寧形", sStem: hw, sEnd: "です", rStem: rd, rEnd: "です", hint: "Giao tiếp lịch sự hằng ngày", badge: badge),
                makeAdjForm(id: "neg", labelVi: "Phủ định", short: "Phủ định", jp: "ない形", sStem: sPrefix, sEnd: "よくない", rStem: rPrefix, rEnd: "よくない", hint: "Thể phủ định thân mật (đổi từ よい)", badge: badge),
                makeAdjForm(id: "politeNeg", labelVi: "Lịch sự phủ định", short: "LS phủ định", jp: "丁寧否定", sStem: sPrefix, sEnd: "よくないです", rStem: rPrefix, rEnd: "よくないです", hint: "Phủ định lịch sự", badge: badge),
                makeAdjForm(id: "past", labelVi: "Quá khứ", short: "Quá khứ", jp: "た形", sStem: sPrefix, sEnd: "よかった", rStem: rPrefix, rEnd: "よかった", hint: "Đã tốt / đã hay", badge: badge),
                makeAdjForm(id: "pastNeg", labelVi: "Quá khứ phủ định", short: "QK phủ định", jp: "過去否定", sStem: sPrefix, sEnd: "よくなかった", rStem: rPrefix, rEnd: "よくなかった", hint: "Đã không tốt", badge: badge),
                makeAdjForm(id: "te", labelVi: "Thể て", short: "Thể て", jp: "て形", sStem: sPrefix, sEnd: "よくて", rStem: rPrefix, rEnd: "よくて", hint: "Nối câu / nêu lý do", badge: badge),
                makeAdjForm(id: "cond", labelVi: "Điều kiện (ば)", short: "Điều kiện", jp: "ば形", sStem: sPrefix, sEnd: "よければ", rStem: rPrefix, rEnd: "よければ", hint: "Nếu tốt / nếu được", badge: badge),
                makeAdjForm(id: "adv", labelVi: "Trạng từ", short: "Trạng từ", jp: "副詞形", sStem: sPrefix, sEnd: "よく", rStem: rPrefix, rEnd: "よく", hint: "Bổ nghĩa cho động từ", badge: badge)
            ]

        case .iAdjective:
            let sStem = String(hw.dropLast())
            let rStem = String(rd.dropLast())
            return [
                makeAdjForm(id: "dict", labelVi: "Từ điển (Hiện tại)", short: "Từ điển", jp: "辞書形", sStem: sStem, sEnd: "い", rStem: rStem, rEnd: "い", hint: "Dạng nguyên thể tính từ", badge: badge),
                makeAdjForm(id: "polite", labelVi: "Lịch sự", short: "Lịch sự", jp: "丁寧形", sStem: sStem, sEnd: "いです", rStem: rStem, rEnd: "いです", hint: "Giao tiếp lịch sự hằng ngày", badge: badge),
                makeAdjForm(id: "neg", labelVi: "Phủ định", short: "Phủ định", jp: "ない形", sStem: sStem, sEnd: "くない", rStem: rStem, rEnd: "くない", hint: "Dạng phủ định thân mật", badge: badge),
                makeAdjForm(id: "politeNeg", labelVi: "Lịch sự phủ định", short: "LS phủ định", jp: "丁寧否定", sStem: sStem, sEnd: "くないです", rStem: rStem, rEnd: "くないです", hint: "Phủ định lịch sự", badge: badge),
                makeAdjForm(id: "past", labelVi: "Quá khứ", short: "Quá khứ", jp: "た形", sStem: sStem, sEnd: "かった", rStem: rStem, rEnd: "かった", hint: "Diễn tả trạng thái đã qua", badge: badge),
                makeAdjForm(id: "pastNeg", labelVi: "Quá khứ phủ định", short: "QK phủ định", jp: "過去否定", sStem: sStem, sEnd: "くなかった", rStem: rStem, rEnd: "くなかった", hint: "Phủ định ở quá khứ", badge: badge),
                makeAdjForm(id: "te", labelVi: "Thể て", short: "Thể て", jp: "て形", sStem: sStem, sEnd: "くて", rStem: rStem, rEnd: "くて", hint: "Nối tính từ hoặc nêu lý do", badge: badge),
                makeAdjForm(id: "cond", labelVi: "Điều kiện (ば)", short: "Điều kiện", jp: "ば形", sStem: sStem, sEnd: "ければ", rStem: rStem, rEnd: "ければ", hint: "Diễn tả giả định 'nếu...'", badge: badge),
                makeAdjForm(id: "adv", labelVi: "Trạng từ", short: "Trạng từ", jp: "副詞形", sStem: sStem, sEnd: "く", rStem: rStem, rEnd: "く", hint: "Bổ nghĩa cho động từ", badge: badge)
            ]

        case .naAdjective:
            let baseS = hw.hasSuffix("な") ? String(hw.dropLast()) : hw
            let baseR = rd.hasSuffix("な") ? String(rd.dropLast()) : rd
            return [
                makeAdjForm(id: "dict", labelVi: "Bổ nghĩa danh từ", short: "Bổ nghĩa", jp: "連体形", sStem: baseS, sEnd: "な", rStem: baseR, rEnd: "な", hint: "Đứng trước danh từ", badge: badge),
                makeAdjForm(id: "polite", labelVi: "Lịch sự", short: "Lịch sự", jp: "丁寧形", sStem: baseS, sEnd: "です", rStem: baseR, rEnd: "です", hint: "Giao tiếp lịch sự hằng ngày", badge: badge),
                makeAdjForm(id: "neg", labelVi: "Phủ định", short: "Phủ định", jp: "否定形", sStem: baseS, sEnd: "ではない", rStem: baseR, rEnd: "ではない", hint: "Khẩu ngữ: じゃない", badge: badge),
                makeAdjForm(id: "politeNeg", labelVi: "Lịch sự phủ định", short: "LS phủ định", jp: "丁寧否定", sStem: baseS, sEnd: "ではありません", rStem: baseR, rEnd: "ではありません", hint: "Phủ định trang trọng", badge: badge),
                makeAdjForm(id: "past", labelVi: "Quá khứ", short: "Quá khứ", jp: "過去形", sStem: baseS, sEnd: "だった", rStem: baseR, rEnd: "だった", hint: "Lịch sự: でした", badge: badge),
                makeAdjForm(id: "pastNeg", labelVi: "Quá khứ phủ định", short: "QK phủ định", jp: "過去否定", sStem: baseS, sEnd: "ではなかった", rStem: baseR, rEnd: "ではなかった", hint: "Lịch sự: ではありませんでした", badge: badge),
                makeAdjForm(id: "te", labelVi: "Thể で", short: "Thể で", jp: "で形", sStem: baseS, sEnd: "で", rStem: baseR, rEnd: "で", hint: "Nối tính từ / câu", badge: badge),
                makeAdjForm(id: "cond", labelVi: "Điều kiện (なら)", short: "Điều kiện", jp: "なら形", sStem: baseS, sEnd: "なら", rStem: baseR, rEnd: "なら", hint: "Diễn tả giả định 'nếu...'", badge: badge),
                makeAdjForm(id: "adv", labelVi: "Trạng từ", short: "Trạng từ", jp: "副詞形", sStem: baseS, sEnd: "に", rStem: baseR, rEnd: "に", hint: "Bổ nghĩa cho động từ", badge: badge)
            ]
        }
    }

    private typealias FormSpec = (sStem: String, sEnd: String, rStem: String, rEnd: String, shift: String?)

    private static func makeForm(
        id: String,
        labelVi: String,
        short: String,
        jp: String,
        spec: FormSpec,
        hint: String,
        badge: String
    ) -> ConjugationForm {
        ConjugationForm(
            id: id,
            labelVi: labelVi,
            formNameJp: jp,
            surface: spec.sStem + spec.sEnd,
            reading: spec.rStem + spec.rEnd,
            stem: spec.sStem,
            ending: spec.sEnd,
            readingStem: spec.rStem,
            readingEnding: spec.rEnd,
            godanShiftLabel: spec.shift,
            shortPillLabel: short,
            usageHintVi: hint,
            classBadgeVi: badge
        )
    }

    private static func makeAdjForm(
        id: String,
        labelVi: String,
        short: String,
        jp: String,
        sStem: String,
        sEnd: String,
        rStem: String,
        rEnd: String,
        hint: String,
        badge: String
    ) -> ConjugationForm {
        ConjugationForm(
            id: id,
            labelVi: labelVi,
            formNameJp: jp,
            surface: sStem + sEnd,
            reading: rStem + rEnd,
            stem: sStem,
            ending: sEnd,
            readingStem: rStem,
            readingEnding: rEnd,
            godanShiftLabel: nil,
            shortPillLabel: short,
            usageHintVi: hint,
            classBadgeVi: badge
        )
    }

    private static func build13Forms(
        classBadge: String,
        polite: FormSpec,
        negative: FormSpec,
        politeNeg: FormSpec,
        past: FormSpec,
        pastNeg: FormSpec,
        te: FormSpec,
        potential: FormSpec,
        passive: FormSpec,
        causative: FormSpec,
        conditional: FormSpec,
        volitional: FormSpec,
        imperative: FormSpec,
        dict: FormSpec
    ) -> [ConjugationForm] {
        [
            makeForm(id: "polite", labelVi: "Lịch sự (ます)", short: "Lịch sự", jp: "ます形", spec: polite, hint: "Dùng trong giao tiếp lịch sự hằng ngày", badge: classBadge),
            makeForm(id: "negative", labelVi: "Phủ định (ない)", short: "Phủ định", jp: "ない形", spec: negative, hint: "Phủ định thân mật — ghép được 〜なければ", badge: classBadge),
            makeForm(id: "politeNeg", labelVi: "Lịch sự phủ định", short: "LS phủ định", jp: "ません形", spec: politeNeg, hint: "Phủ định lịch sự trong hội thoại", badge: classBadge),
            makeForm(id: "past", labelVi: "Quá khứ (た)", short: "Quá khứ", jp: "た形", spec: past, hint: "Hành động đã hoàn thành hoặc kinh nghiệm", badge: classBadge),
            makeForm(id: "pastNeg", labelVi: "Quá khứ phủ định", short: "QK phủ định", jp: "なかった", spec: pastNeg, hint: "Hành động đã không xảy ra", badge: classBadge),
            makeForm(id: "te", labelVi: "Nối câu (て)", short: "Thể て", jp: "て形", spec: te, hint: "Nối hành động, nhờ vả 〜てください", badge: classBadge),
            makeForm(id: "potential", labelVi: "Khả năng", short: "Khả năng", jp: "可能形", spec: potential, hint: "Diễn tả 'có thể làm...'", badge: classBadge),
            makeForm(id: "passive", labelVi: "Bị động", short: "Bị động", jp: "受身形", spec: passive, hint: "Bị/được ai đó tác động", badge: classBadge),
            makeForm(id: "causative", labelVi: "Sai khiến", short: "Sai khiến", jp: "使役形", spec: causative, hint: "Bắt hoặc cho phép ai đó làm", badge: classBadge),
            makeForm(id: "conditional", labelVi: "Điều kiện (ば)", short: "Điều kiện", jp: "仮定形", spec: conditional, hint: "Giả định 'nếu làm... thì...'", badge: classBadge),
            makeForm(id: "volitional", labelVi: "Ý chí (よう/おう)", short: "Ý chí", jp: "意向形", spec: volitional, hint: "Rủ rê 'hãy cùng...' hoặc dự định", badge: classBadge),
            makeForm(id: "imperative", labelVi: "Mệnh lệnh", short: "Mệnh lệnh", jp: "命令形", spec: imperative, hint: "Mệnh lệnh trực tiếp, biển báo, cổ vũ", badge: classBadge),
            makeForm(id: "dict", labelVi: "Thể từ điển", short: "Từ điển", jp: "辞書形", spec: dict, hint: "Dạng nguyên thể dùng tra từ điển", badge: classBadge)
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
        default: return ("て", "た")
        }
    }
}
