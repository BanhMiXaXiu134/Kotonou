import Foundation

/// Detects whether an example sentence's gloss is in English (rather than already in Vietnamese)
/// so UI can surface an inline "Dịch sang tiếng Việt" action without translating Vietnamese lines.
public enum ExampleLanguageDetector {
    private nonisolated static let vietnameseDiacritics = CharacterSet(
        charactersIn: "ăâđêôơưàáảãạằắẳẵặầấẩẫậèéẻẽẹềếểễệìíỉĩịòóỏõọồốổỗộờớởỡợùúủũụừứửữựỳýỷỹỵ"
            + "ĂÂĐÊÔƠƯÀÁẢÃẠẰẮẲẴẶẦẤẨẪẬÈÉẺẼẸỀẾỂỄỆÌÍỈĨỊÒÓỎÕỌỒỐỔỖỘỜỚỞỠỢÙÚỦŨỤỪỨỬỮỰỲÝỶỸỴ"
    )

    public nonisolated static func needsVietnameseTranslation(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasPrefix("[EN]") {
            return true
        }
        if trimmed.rangeOfCharacter(from: vietnameseDiacritics) != nil {
            return false
        }

        var asciiLetters = 0
        for scalar in trimmed.unicodeScalars {
            if (65...90).contains(scalar.value) || (97...122).contains(scalar.value) {
                asciiLetters += 1
                if asciiLetters >= 3 {
                    return true
                }
            }
        }
        return false
    }
}
