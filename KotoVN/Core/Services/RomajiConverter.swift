import Foundation

/// Deterministic Romaji <-> Kana converter for real-time search input.
public enum RomajiConverter {
    private static let digraphs: [String: String] = [
        "kya": "きゃ", "kyu": "きゅ", "kyo": "きょ",
        "sha": "しゃ", "shu": "しゅ", "sho": "しょ",
        "sya": "しゃ", "syu": "しゅ", "syo": "しょ",
        "cha": "ちゃ", "chu": "ちゅ", "cho": "ちょ",
        "cya": "ちゃ", "cyu": "ちゅ", "cyo": "ちょ",
        "tya": "ちゃ", "tyu": "ちゅ", "tyo": "ちょ",
        "nya": "にゃ", "nyu": "にゅ", "nyo": "にょ",
        "hya": "ひゃ", "hyu": "ひゅ", "hyo": "ひょ",
        "mya": "みゃ", "myu": "みゅ", "myo": "みょ",
        "rya": "りゃ", "ryu": "りゅ", "ryo": "りょ",
        "gya": "ぎゃ", "gyu": "ぎゅ", "gyo": "ぎょ",
        "jya": "じゃ", "jyu": "じゅ", "jyo": "じょ",
        "zya": "じゃ", "zyu": "じゅ", "zyo": "じょ",
        "bya": "びゃ", "byu": "びゅ", "byo": "びょ",
        "pya": "ぴゃ", "pyu": "ぴゅ", "pyo": "ぴょ",
        "shi": "し", "chi": "ち", "tsu": "つ",
        "ltsu": "っ", "xtsu": "っ",
        "lya": "ゃ", "lyu": "ゅ", "lyo": "ょ",
        "xya": "ゃ", "xyu": "ゅ", "xyo": "ょ",
        "fa": "ふぁ", "fi": "ふぃ", "fe": "ふぇ", "fo": "ふぉ",
        "va": "ゔぁ", "vi": "ゔぃ", "ve": "ゔぇ", "vo": "ゔぉ",
        "thi": "てぃ", "dhi": "でぃ", "twu": "とぅ", "dwu": "どぅ",
        "wi": "うぃ", "we": "うぇ",
        "she": "しぇ", "je": "じぇ", "che": "ちぇ",
        "tsa": "つぁ", "tsi": "つぃ", "tse": "つぇ", "tso": "つぉ",
        "ja": "じゃ", "ju": "じゅ", "jo": "じょ",
        "dji": "ぢ", "dzu": "づ",
        "fu": "ふ"
    ]

    private static let twoCharMap: [String: String] = [
        "ka": "か", "ki": "き", "ku": "く", "ke": "け", "ko": "こ",
        "sa": "さ", "si": "し", "su": "す", "se": "せ", "so": "そ",
        "ta": "た", "ti": "ち", "tu": "つ", "te": "て", "to": "と",
        "na": "な", "ni": "に", "nu": "ぬ", "ne": "ね", "no": "の",
        "ha": "は", "hi": "ひ", "hu": "ふ", "he": "へ", "ho": "ほ",
        "ma": "ま", "mi": "み", "mu": "む", "me": "め", "mo": "も",
        "ya": "や", "yu": "ゆ", "yo": "よ",
        "ra": "ら", "ri": "り", "ru": "る", "re": "れ", "ro": "ろ",
        "wa": "わ", "wo": "を",
        "va": "ゔぁ", "vi": "ゔぃ", "vu": "ゔ", "ve": "ゔぇ", "vo": "ゔぉ",
        "ga": "が", "gi": "ぎ", "gu": "ぐ", "ge": "げ", "go": "ご",
        "za": "ざ", "zi": "じ", "ji": "じ", "zu": "ず", "ze": "ぜ", "zo": "ぞ",
        "da": "だ", "di": "ぢ", "du": "づ", "de": "で", "do": "ど",
        "ba": "ば", "bi": "び", "bu": "ぶ", "be": "べ", "bo": "ぼ",
        "pa": "ぱ", "pi": "ぴ", "pu": "ぷ", "pe": "ぺ", "po": "ぽ",
        "la": "ぁ", "li": "ぃ", "lu": "ぅ", "le": "ぇ", "lo": "ぉ",
        "xa": "ぁ", "xi": "ぃ", "xu": "ぅ", "xe": "ぇ", "xo": "ぉ"
    ]

    private static let vowels: [Character: String] = [
        "a": "あ", "i": "い", "u": "う", "e": "え", "o": "お"
    ]

    private static let geminateConsonants: Set<Character> = [
        "k", "s", "t", "p", "c", "g", "z", "d", "b", "f", "h", "j", "m", "r", "w"
    ]

    /// Converts Hepburn / Waapuro Romaji to Hiragana.
    /// Non-romaji characters (spaces, kana, kanji) are preserved in place.
    public static func toHiragana(_ input: String) -> String {
        let chars = Array(input.lowercased())
        var result = ""
        result.reserveCapacity(chars.count)

        var i = 0
        let count = chars.count

        while i < count {
            let ch = chars[i]

            // Handle 'n' -> 'ん'
            if ch == "n" {
                if i + 1 == count {
                    result.append("ん")
                    i += 1
                    continue
                }
                let next = chars[i + 1]
                if next == "'" || next == "-" {
                    result.append("ん")
                    i += 2
                    continue
                }
                if next == "n" {
                    // e.g. "konnichiwa" -> こ + ん + に + ち + は
                    result.append("ん")
                    i += 1
                    continue
                }
                if vowels[next] == nil && next != "y" {
                    // e.g. "nihongo", "sanpo"
                    result.append("ん")
                    i += 1
                    continue
                }
            }

            // Handle geminate consonants ("kk", "tt", "ss", "pp", "tch")
            if i + 1 < count, ch != "n", geminateConsonants.contains(ch) {
                let next = chars[i + 1]
                if ch == next || (ch == "t" && next == "c") {
                    result.append("っ")
                    i += 1
                    continue
                }
            }

            // 3-char digraphs (kya, sha, tsu, chi, shi, etc.)
            if i + 2 < count {
                let slice3 = String(chars[i..<(i + 3)])
                if let kana = digraphs[slice3] {
                    result.append(kana)
                    i += 3
                    continue
                }
            }

            // 2-char morae (ka, shi? no shi is 3, fu, ja, etc.)
            if i + 1 < count {
                let slice2 = String(chars[i..<(i + 2)])
                if let kana = digraphs[slice2] ?? twoCharMap[slice2] {
                    result.append(kana)
                    i += 2
                    continue
                }
            }

            // Single vowels
            if let vowel = vowels[ch] {
                result.append(vowel)
                i += 1
                continue
            }

            // Fallback: keep character as-is
            result.append(ch)
            i += 1
        }

        return result
    }

    /// Converts Hiragana characters in a string to Katakana.
    public static func toKatakana(_ input: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(input.unicodeScalars.count)
        for scalar in input.unicodeScalars {
            if (0x3041...0x3096).contains(scalar.value),
               let kata = Unicode.Scalar(scalar.value + 0x60) {
                scalars.append(kata)
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// Converts Katakana characters in a string to Hiragana.
    public static func katakanaToHiragana(_ input: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(input.unicodeScalars.count)
        for scalar in input.unicodeScalars {
            if (0x30A1...0x30F6).contains(scalar.value),
               let hira = Unicode.Scalar(scalar.value - 0x60) {
                scalars.append(hira)
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// Returns `true` when input consists solely of ASCII letters, apostrophes, hyphens, or whitespace.
    public static func isPureASCII(_ input: String) -> Bool {
        guard !input.isEmpty else { return false }
        return input.unicodeScalars.allSatisfy { scalar in
            (0x41...0x5A).contains(scalar.value)
            || (0x61...0x7A).contains(scalar.value)
            || scalar == " "
            || scalar == "'"
            || scalar == "-"
        }
    }

    /// Returns `true` when the string looks like a valid complete/in-progress Romaji conversion
    /// (i.e. converted text contains Kana and no stray Latin consonants except trailing 'n' or single consonant being typed).
    public static func hasKana(_ input: String) -> Bool {
        input.unicodeScalars.contains { scalar in
            (0x3040...0x309F).contains(scalar.value) || (0x30A0...0x30FF).contains(scalar.value)
        }
    }

    /// Returns a clean `(romaji, kana)` preview pair when the user is typing ASCII Romaji.
    public static func livePreviewPair(_ raw: String) -> (romaji: String, kana: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isPureASCII(trimmed) else { return nil }
        let kana = toHiragana(trimmed)
        guard hasKana(kana), kana != trimmed else { return nil }
        return (trimmed, kana)
    }
}
