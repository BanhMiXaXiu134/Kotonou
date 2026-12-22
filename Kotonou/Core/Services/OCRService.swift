import CoreGraphics
import Foundation
import ImageIO
import NaturalLanguage
import Vision

public enum OCRRecognitionQuality: Sendable {
    case fast
    case accurate
}

public enum OCRPreviewContentMode: Sendable {
    case aspectFit
    case aspectFill
}

public struct OCRTextObservation: Identifiable, Hashable, Sendable {
    public let id: Int
    public let text: String
    /// Normalized bounding box in Vision coordinate space (`origin` bottom-left, `0...1`).
    public let boundingBox: CGRect
    public let tokens: [String]

    public init(id: Int, text: String, boundingBox: CGRect, tokens: [String]) {
        self.id = id
        self.text = text
        self.boundingBox = boundingBox
        self.tokens = tokens
    }
}

public struct OCRResult: Sendable, Equatable {
    public let lines: [String]
    public let fullText: String
    public let wordTokens: [String]
    public let observations: [OCRTextObservation]

    public init(
        lines: [String],
        fullText: String,
        wordTokens: [String],
        observations: [OCRTextObservation] = []
    ) {
        self.lines = lines
        self.fullText = fullText
        self.wordTokens = wordTokens
        self.observations = observations
    }
}

public struct JapaneseSentenceToken: Identifiable, Hashable, Sendable {
    public let id: Int
    public let text: String
    public let isLookupEligible: Bool

    public init(id: Int, text: String, isLookupEligible: Bool) {
        self.id = id
        self.text = text
        self.isLookupEligible = isLookupEligible
    }
}

/// Offline Japanese OCR service backed by Apple's `Vision` (`VNRecognizeTextRequest`)
/// and `NaturalLanguage` (`NLTokenizer`) for word segmentation.
public final class OCRService: Sendable {
    public init() {}

    public func recognizeJapaneseText(
        in cgImage: CGImage,
        orientation: CGImagePropertyOrientation = .up,
        quality: OCRRecognitionQuality = .accurate,
        regionOfInterest: CGRect? = nil,
        requireJapanese: Bool = false
    ) async throws -> OCRResult {
        try await Task.detached(priority: .userInitiated) {
            try autoreleasepool {
                let request = VNRecognizeTextRequest()
                request.recognitionLanguages = ["ja-JP", "en-US", "vi-VN"]
                request.recognitionLevel = (quality == .fast) ? .fast : .accurate
                request.usesLanguageCorrection = true
                if let roi = regionOfInterest {
                    let x = max(0, min(0.95, roi.origin.x))
                    let y = max(0, min(0.95, roi.origin.y))
                    let w = max(0.05, min(1.0 - x, roi.size.width))
                    let h = max(0.05, min(1.0 - y, roi.size.height))
                    request.regionOfInterest = CGRect(x: x, y: y, width: w, height: h)
                }

                let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
                try handler.perform([request])

                let rawObservations: [OCRTextObservation] = (request.results ?? []).enumerated().compactMap { idx, obs in
                    guard let line = obs.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines),
                          !line.isEmpty else {
                        return nil
                    }
                    let mappedBox: CGRect
                    if let roi = regionOfInterest {
                        let rx = max(0, min(0.95, roi.origin.x))
                        let ry = max(0, min(0.95, roi.origin.y))
                        let rw = max(0.05, min(1.0 - rx, roi.size.width))
                        let rh = max(0.05, min(1.0 - ry, roi.size.height))
                        mappedBox = CGRect(
                            x: rx + obs.boundingBox.minX * rw,
                            y: ry + obs.boundingBox.minY * rh,
                            width: obs.boundingBox.width * rw,
                            height: obs.boundingBox.height * rh
                        )
                    } else {
                        mappedBox = obs.boundingBox
                    }
                    return OCRTextObservation(
                        id: idx,
                        text: line,
                        boundingBox: mappedBox,
                        tokens: Self.tokenizeJapaneseWords(line)
                    )
                }

                let filtered = Self.filterJapaneseBlocks(rawObservations, requireJapanese: requireJapanese)
                let ordered = Self.sortInReadingOrder(filtered).enumerated().map { idx, obs in
                    OCRTextObservation(
                        id: idx,
                        text: obs.text,
                        boundingBox: obs.boundingBox,
                        tokens: obs.tokens
                    )
                }

                let lines = ordered.map(\.text)
                let fullText = lines.joined(separator: "\n")
                let tokens = Self.tokenizeJapaneseWords(fullText)
                return OCRResult(
                    lines: lines,
                    fullText: fullText,
                    wordTokens: tokens,
                    observations: ordered
                )
            }
        }.value
    }

    // MARK: - Pure Filtering, Sorting, Selection & Coordinate Mapping Helpers

    public static func containsJapaneseCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (0x3040...0x309F).contains(v) // Hiragana
                || (0x30A0...0x30FF).contains(v) // Katakana
                || (0x31F0...0x31FF).contains(v) // Katakana Phonetic Extensions
                || (0xFF66...0xFF9D).contains(v) // Half-width Katakana
                || (0x3400...0x4DBF).contains(v) // CJK Extension A
                || (0x4E00...0x9FFF).contains(v) // CJK Unified Ideographs
                || (0xF900...0xFAFF).contains(v) // CJK Compatibility Ideographs
        }
    }

    public static func filterJapaneseBlocks(
        _ observations: [OCRTextObservation],
        requireJapanese: Bool = true
    ) -> [OCRTextObservation] {
        observations.filter { obs in
            let trimmed = obs.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            let hasAlnumOrJP = trimmed.unicodeScalars.contains { scalar in
                CharacterSet.alphanumerics.contains(scalar) || containsJapaneseCharacters(String(scalar))
            }
            guard hasAlnumOrJP else { return false }
            if requireJapanese {
                return containsJapaneseCharacters(trimmed)
            }
            if containsJapaneseCharacters(trimmed) {
                return true
            }
            return trimmed.count >= 2
        }
    }

    public static func sortInReadingOrder(_ observations: [OCRTextObservation]) -> [OCRTextObservation] {
        observations.sorted { lhs, rhs in
            if abs(lhs.boundingBox.midY - rhs.boundingBox.midY) > 0.025 {
                return lhs.boundingBox.midY > rhs.boundingBox.midY
            }
            return lhs.boundingBox.minX < rhs.boundingBox.minX
        }
    }

    public static func assembleSelectedText(
        from observations: [OCRTextObservation],
        selectedIDs: Set<Int>
    ) -> String {
        guard !selectedIDs.isEmpty else { return "" }
        let selected = sortInReadingOrder(observations.filter { selectedIDs.contains($0.id) })
        return selected.map(\.text).joined(separator: "\n")
    }

    public static func mapVisionBoxToViewRect(
        _ box: CGRect,
        imageSize: CGSize,
        containerSize: CGSize,
        contentMode: OCRPreviewContentMode
    ) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return .zero
        }
        let scale: CGFloat
        switch contentMode {
        case .aspectFit:
            scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        case .aspectFill:
            scale = max(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        }
        let renderedWidth = imageSize.width * scale
        let renderedHeight = imageSize.height * scale
        let originX = (containerSize.width - renderedWidth) * 0.5
        let originY = (containerSize.height - renderedHeight) * 0.5

        return CGRect(
            x: originX + box.minX * renderedWidth,
            y: originY + (1.0 - box.maxY) * renderedHeight,
            width: box.width * renderedWidth,
            height: box.height * renderedHeight
        )
    }

    public static func tokenizeJapaneseWords(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(.japanese)
        tokenizer.string = text

        var seen = Set<String>()
        var tokens: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let token = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !token.isEmpty && seen.insert(token).inserted {
                tokens.append(token)
            }
            return true
        }
        return tokens
    }

    /// Segments a Japanese sentence into ordered tokens (preserving particles, punctuation, and gaps)
    /// for tap-to-lookup rendering.
    public static func tokenizeSentencePreservingOrder(_ text: String) -> [JapaneseSentenceToken] {
        guard !text.isEmpty else { return [] }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(.japanese)
        tokenizer.string = text

        var result: [JapaneseSentenceToken] = []
        var cursor = text.startIndex
        var nextID = 0

        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            if cursor < range.lowerBound {
                let gap = String(text[cursor..<range.lowerBound])
                result.append(JapaneseSentenceToken(id: nextID, text: gap, isLookupEligible: false))
                nextID += 1
            }
            let word = String(text[range])
            let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
            let isEligible = !trimmed.isEmpty && trimmed.unicodeScalars.contains { scalar in
                !CharacterSet.punctuationCharacters.contains(scalar)
                    && !CharacterSet.whitespacesAndNewlines.contains(scalar)
            }
            result.append(JapaneseSentenceToken(id: nextID, text: word, isLookupEligible: isEligible))
            nextID += 1
            cursor = range.upperBound
            return true
        }

        if cursor < text.endIndex {
            let tail = String(text[cursor..<text.endIndex])
            result.append(JapaneseSentenceToken(id: nextID, text: tail, isLookupEligible: false))
        }

        return result
    }
}
