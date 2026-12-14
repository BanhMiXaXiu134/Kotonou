import CoreGraphics
import Foundation
import ImageIO
import NaturalLanguage
import Vision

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
        orientation: CGImagePropertyOrientation = .up
    ) async throws -> OCRResult {
        try await Task.detached(priority: .userInitiated) {
            try autoreleasepool {
                let request = VNRecognizeTextRequest()
                request.recognitionLanguages = ["ja-JP"]
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true

                let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
                try handler.perform([request])

                let rawObservations = (request.results ?? [])
                    .sorted { lhs, rhs in
                        if abs(lhs.boundingBox.midY - rhs.boundingBox.midY) > 0.025 {
                            return lhs.boundingBox.midY > rhs.boundingBox.midY
                        }
                        return lhs.boundingBox.minX < rhs.boundingBox.minX
                    }

                var textObservations: [OCRTextObservation] = []
                var lines: [String] = []
                for (idx, obs) in rawObservations.enumerated() {
                    guard let line = obs.topCandidates(1).first?.string, !line.isEmpty else {
                        continue
                    }
                    lines.append(line)
                    textObservations.append(
                        OCRTextObservation(
                            id: idx,
                            text: line,
                            boundingBox: obs.boundingBox,
                            tokens: Self.tokenizeJapaneseWords(line)
                        )
                    )
                }

                let fullText = lines.joined(separator: "\n")
                let tokens = Self.tokenizeJapaneseWords(fullText)
                return OCRResult(
                    lines: lines,
                    fullText: fullText,
                    wordTokens: tokens,
                    observations: textObservations
                )
            }
        }.value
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
