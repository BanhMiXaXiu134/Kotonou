import Foundation

/// Normalizes Vietnamese text for diacritic-insensitive search and FTS5 queries.
public enum VietnameseNormalizer {
    private static let vietnameseSpecificScalars: Set<Unicode.Scalar> = {
        let chars = "ăâêôơưđĂÂÊÔƠƯĐáàảãạắằẳẵặấầẩẫậéèẻẽẹếềểễệíìỉĩịóòỏõọốồổỗộớờởỡợúùủũụứừửữựýỳỷỹỵ"
        return Set(chars.unicodeScalars)
    }()

    /// Strips Vietnamese tone marks and vowel diacritics (including `đ/Đ -> d`), lowercased.
    public static func normalize(_ input: String) -> String {
        guard !input.isEmpty else { return "" }
        let replacedD = input
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Đ", with: "D")

        let decomposed = replacedD.decomposedStringWithCanonicalMapping
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(decomposed.unicodeScalars.count)

        for scalar in decomposed.unicodeScalars where scalar.properties.generalCategory != .nonspacingMark {
            scalars.append(scalar)
        }

        return String(scalars)
            .precomposedStringWithCanonicalMapping
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    /// Returns `true` when the string contains Vietnamese-specific accented characters.
    public static func containsVietnameseDiacritics(_ input: String) -> Bool {
        let precomposed = input.precomposedStringWithCanonicalMapping
        return precomposed.unicodeScalars.contains { vietnameseSpecificScalars.contains($0) }
    }
}
