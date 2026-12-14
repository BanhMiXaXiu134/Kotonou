import SwiftUI

/// Renders Japanese text with ruby furigana aligned neatly above Kanji segments.
public struct FuriganaText: View {
    public let segments: [FuriganaSegment]
    public let fallbackText: String
    public let baseFont: Font
    public let rubyFont: Font

    public init(
        segments: [FuriganaSegment],
        fallbackText: String = "",
        baseFont: Font = .system(size: 32, weight: .semibold),
        rubyFont: Font = .caption
    ) {
        self.segments = segments
        self.fallbackText = fallbackText
        self.baseFont = baseFont
        self.rubyFont = rubyFont
    }

    public var body: some View {
        if segments.isEmpty {
            Text(fallbackText)
                .font(baseFont)
        } else {
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    VStack(spacing: 1) {
                        if let reading = segment.reading, !reading.isEmpty {
                            Text(reading)
                                .font(rubyFont)
                                .foregroundStyle(.secondary)
                        } else {
                            // Keep vertical alignment consistent with ruby-annotated segments
                            Text(" ")
                                .font(rubyFont)
                                .hidden()
                        }
                        Text(segment.text)
                            .font(baseFont)
                    }
                }
            }
        }
    }
}
