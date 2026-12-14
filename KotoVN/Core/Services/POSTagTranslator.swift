import Foundation

/// Translates raw JMdict part-of-speech / misc codes and long English POS descriptions
/// into concise, natural Vietnamese labels. Returns `nil` for numeric or non-display noise tokens.
public enum POSTagTranslator {
    private static let exactMap: [String: String] = [
        // Short JMdict / Yomitan codes
        "n": "Danh từ",
        "n-adv": "Danh từ phó từ",
        "n-t": "Danh từ chỉ thời gian",
        "n-pref": "Tiền tố danh từ",
        "n-suf": "Hậu tố danh từ",
        "n-pr": "Tên riêng",
        "pn": "Đại từ",
        "num": "Số từ",
        "ctr": "Lượng từ",
        "pref": "Tiền tố",
        "suf": "Hậu tố",
        "conj": "Liên từ",
        "prt": "Trợ từ",
        "int": "Thán từ",
        "exp": "Thành ngữ / Cụm từ",
        "adv": "Phó từ",
        "adv-to": "Phó từ (と)",
        "on-mim": "Từ tượng thanh / tượng hình",
        "adj-i": "Tính từ đuôi -i",
        "adj-ix": "Tính từ đuôi -i (bất quy tắc)",
        "adj-na": "Tính từ đuôi -na",
        "adj-no": "Danh từ bổ nghĩa (の)",
        "adj-pn": "Định từ (trước danh từ)",
        "adj-f": "Bổ nghĩa danh từ",
        "adj-t": "Tính từ -taru",
        "adj-ku": "Tính từ -ku (cổ)",
        "adj-shiku": "Tính từ -shiku (cổ)",
        "v1": "Động từ nhóm II (Ichidan)",
        "v1-s": "Động từ nhóm II (kureru)",
        "v5": "Động từ nhóm I (Godan)",
        "v5aru": "Động từ nhóm I (-aru)",
        "v5b": "Động từ nhóm I (-bu)",
        "v5g": "Động từ nhóm I (-gu)",
        "v5k": "Động từ nhóm I (-ku)",
        "v5k-s": "Động từ nhóm I (iku/yuku)",
        "v5m": "Động từ nhóm I (-mu)",
        "v5n": "Động từ nhóm I (-nu)",
        "v5r": "Động từ nhóm I (-ru)",
        "v5r-i": "Động từ nhóm I (-ru bất quy tắc)",
        "v5s": "Động từ nhóm I (-su)",
        "v5t": "Động từ nhóm I (-tsu)",
        "v5u": "Động từ nhóm I (-u)",
        "v5u-s": "Động từ nhóm I (-u đặc biệt)",
        "v5uru": "Động từ nhóm I (-uru)",
        "vs": "Danh động từ (する)",
        "vs-i": "Động từ -suru",
        "vs-s": "Động từ -suru đặc biệt",
        "vs-c": "Động từ -su (cổ)",
        "vk": "Động từ Kuru (bất quy tắc)",
        "vi": "Tự động từ",
        "vt": "Tha động từ",
        "vz": "Động từ -zuru",
        "aux": "Trợ từ bổ trợ",
        "aux-v": "Trợ động từ",
        "aux-adj": "Trợ tính từ",
        "cop": "Hệ từ",
        "cop-da": "Hệ từ (だ)",
        "abbr": "Từ viết tắt",
        "col": "Khẩu ngữ",
        "sl": "Tiếng lóng",
        "pol": "Lịch sự",
        "hon": "Kính ngữ",
        "hum": "Khiêm nhường ngữ",
        "fem": "Nữ ngữ",
        "male": "Nam ngữ",
        "uk": "Thường viết bằng Kana",
        "arch": "Từ cổ",
        "obs": "Ít dùng",
        "obsc": "Hiếm gặp",
        "fam": "Thân mật",
        "chn": "Ngôn ngữ trẻ em",
        "id": "Thành ngữ",
        "yoji": "Thành ngữ 4 chữ (Yojijukugo)",
        "buddh": "Phật giáo",
        "christn": "Thiên Chúa giáo",
        "shinto": "Thần đạo",
        "derog": "Nghĩa xấu",
        "vulg": "Thô tục",
        "poet": "Thi ca",

        // Long JMdict XML entity descriptions
        "noun (common) (futsuumeishi)": "Danh từ",
        "adverbial noun (fukushitekimeishi)": "Danh từ phó từ",
        "noun, used as a suffix": "Hậu tố danh từ",
        "noun, used as a prefix": "Tiền tố danh từ",
        "noun (temporal) (jisoumeishi)": "Danh từ chỉ thời gian",
        "proper noun": "Tên riêng",
        "pronoun": "Đại từ",
        "numeric": "Số từ",
        "counter": "Lượng từ",
        "prefix": "Tiền tố",
        "suffix": "Hậu tố",
        "conjunction": "Liên từ",
        "particle": "Trợ từ",
        "interjection (kandoushi)": "Thán từ",
        "expressions (phrases, clauses, etc.)": "Thành ngữ / Cụm từ",
        "adverb (fukushi)": "Phó từ",
        "adverb taking the 'to' particle": "Phó từ (と)",
        "adjective (keiyoushi)": "Tính từ đuôi -i",
        "adjective (keiyoushi) - yoi/ii class": "Tính từ đuôi -i",
        "adjectival nouns or quasi-adjectives (keiyodoshi)": "Tính từ đuôi -na",
        "nouns which may take the genitive case particle 'no'": "Danh từ bổ nghĩa (の)",
        "pre-noun adjectival (rentaishi)": "Định từ",
        "noun or verb acting prenominally": "Bổ nghĩa danh từ",
        "'taru' adjective": "Tính từ -taru",
        "'ku' adjective (archaic)": "Tính từ cổ (-ku)",
        "'shiku' adjective (archaic)": "Tính từ cổ (-shiku)",
        "ichidan verb": "Động từ nhóm II (Ichidan)",
        "ichidan verb - kureru special class": "Động từ nhóm II (kureru)",
        "ichidan verb - zuru verb (alternative form of -jiru verbs)": "Động từ nhóm II (-zuru)",
        "kuru verb - special class": "Động từ Kuru",
        "noun or participle which takes the aux. verb suru": "Danh động từ (する)",
        "suru verb - included": "Động từ -suru",
        "suru verb - special class": "Động từ -suru đặc biệt",
        "su verb - precursor to the modern suru": "Động từ cổ (-su)",
        "intransitive verb": "Tự động từ",
        "transitive verb": "Tha động từ",
        "auxiliary verb": "Trợ động từ",
        "auxiliary adjective": "Trợ tính từ",
        "auxiliary": "Trợ từ",
        "copula": "Hệ từ",
        "godan verb - -aru special class": "Động từ nhóm I (-aru)",
        "godan verb - iku/yuku special class": "Động từ nhóm I (iku/yuku)",
        "godan verb with 'bu' ending": "Động từ nhóm I (-bu)",
        "godan verb with 'gu' ending": "Động từ nhóm I (-gu)",
        "godan verb with 'ku' ending": "Động từ nhóm I (-ku)",
        "godan verb with 'mu' ending": "Động từ nhóm I (-mu)",
        "godan verb with 'nu' ending": "Động từ nhóm I (-nu)",
        "godan verb with 'ru' ending": "Động từ nhóm I (-ru)",
        "godan verb with 'ru' ending (irregular verb)": "Động từ nhóm I (-ru)",
        "godan verb with 'su' ending": "Động từ nhóm I (-su)",
        "godan verb with 'tsu' ending": "Động từ nhóm I (-tsu)",
        "godan verb with 'u' ending": "Động từ nhóm I (-u)",
        "godan verb with 'u' ending (special class)": "Động từ nhóm I (-u)",
    ]

    private static let ignoredTokens: Set<String> = ["1", "2", "3", "ma", "p", "n/a", ""]

    /// Returns a clean Vietnamese label for a JMdict POS/misc tag, or `nil` if the tag is internal noise.
    public static func translate(_ rawTag: String) -> String? {
        let trimmed = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if ignoredTokens.contains(lower) {
            return nil
        }
        if let mapped = exactMap[lower] {
            return mapped
        }
        // Heuristic patterns for long JMdict descriptions & archaic classes
        if lower.hasPrefix("godan verb") {
            return "Động từ nhóm I (Godan)"
        }
        if lower.hasPrefix("ichidan verb") {
            return "Động từ nhóm II (Ichidan)"
        }
        if lower.hasPrefix("nidan verb") || lower.hasPrefix("yodan verb") {
            return "Động từ cổ"
        }
        if lower.contains("suru verb") || lower.hasPrefix("vs-") {
            return "Động từ -suru"
        }
        if lower.hasPrefix("v5") {
            return "Động từ nhóm I (Godan)"
        }
        if lower.contains("archaic") || lower.contains("obsolete") {
            return "Từ cổ"
        }
        if lower.hasPrefix("động từ") || lower.hasPrefix("danh từ") || lower.hasPrefix("tính từ")
            || lower.hasPrefix("phó từ") || lower.hasPrefix("trợ từ") || lower.hasPrefix("liên từ") {
            return trimmed
        }
        return nil
    }

    /// Translates and deduplicates a list of raw POS tags while preserving order.
    public static func translatedUnique(_ rawTags: [String]) -> [String] {
        var seen = Set<String>()
        var output: [String] = []
        for tag in rawTags {
            // Support comma-separated strings if present (e.g., "danh từ, tính từ")
            let subParts = tag.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            for part in subParts {
                guard let vi = translate(part), seen.insert(vi).inserted else { continue }
                output.append(vi)
            }
        }
        return output
    }
}
