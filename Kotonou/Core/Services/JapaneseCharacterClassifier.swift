import Foundation

/// Canonical Japanese & CJK Unicode character classifier used across database queries,
/// handwriting template filtering, tokenization, and furigana segmentation.
public enum JapaneseCharacterClassifier {
    /// CJK Unified Ideographs + Extension A + Compatibility Ideographs.
    public nonisolated static func isKanjiScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0xF900...0xFAFF).contains(v)
    }

    /// Kanji iteration mark (`々`, U+3005).
    public nonisolated static func isIterationMark(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value == 0x3005
    }

    public nonisolated static func isKanjiOrIterationScalar(_ scalar: Unicode.Scalar) -> Bool {
        isKanjiScalar(scalar) || isIterationMark(scalar)
    }

    public nonisolated static func isHiraganaScalar(_ scalar: Unicode.Scalar) -> Bool {
        (0x3040...0x309F).contains(scalar.value)
    }

    public nonisolated static func isKatakanaScalar(_ scalar: Unicode.Scalar) -> Bool {
        (0x30A0...0x30FF).contains(scalar.value)
    }

    public nonisolated static func isKanaScalar(_ scalar: Unicode.Scalar) -> Bool {
        isHiraganaScalar(scalar) || isKatakanaScalar(scalar)
    }

    /// Strict single-character Kana range accepted by handwriting recognition templates.
    public nonisolated static func isValidKanaRecognitionScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x3041...0x3096).contains(v) || (0x30A1...0x30FA).contains(v)
    }

    public nonisolated static func containsKanji(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: isKanjiScalar)
    }

    public nonisolated static func containsKanjiOrIteration(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: isKanjiOrIterationScalar)
    }

    public nonisolated static func isKanaOnly(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            isKanaScalar(scalar) || scalar.value == 0x30FC // ー prolonged sound mark
        }
    }

    public nonisolated static func isSingleKanji(_ literal: String) -> Bool {
        guard literal.count == 1, let scalar = literal.unicodeScalars.first else { return false }
        return isKanjiScalar(scalar)
    }

    public nonisolated static func isSingleKana(_ literal: String) -> Bool {
        guard literal.count == 1, let scalar = literal.unicodeScalars.first else { return false }
        return isValidKanaRecognitionScalar(scalar)
    }

    /// Extracts Kanji characters in order, expanding iteration mark `々` to the preceding Kanji.
    public nonisolated static func extractOrderedKanjiSequence(_ text: String) -> [String] {
        var result: [String] = []
        for scalar in text.unicodeScalars {
            if isKanjiScalar(scalar) {
                result.append(String(scalar))
            } else if isIterationMark(scalar), let prev = result.last {
                result.append(prev)
            }
        }
        return result
    }

    /// Extracts unique Kanji characters in first-seen order (expanding `々`).
    public nonisolated static func extractUniqueKanjiLiterals(_ text: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for ch in extractOrderedKanjiSequence(text) {
            if seen.insert(ch).inserted {
                result.append(ch)
            }
        }
        return result
    }

    /// Converts Katakana characters (`ァ`–`ヶ`) to Hiragana while keeping all other scalars intact.
    public nonisolated static func katakanaToHiragana(_ text: String) -> String {
        var output = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if (0x30A1...0x30F6).contains(scalar.value),
               let converted = Unicode.Scalar(scalar.value - 0x60) {
                output.append(converted)
            } else {
                output.append(scalar)
            }
        }
        return String(output)
    }
}
