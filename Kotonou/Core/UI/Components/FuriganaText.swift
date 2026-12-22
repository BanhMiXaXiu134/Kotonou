import CoreText
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - Bounded Thread-Safe Furigana Segmentation Cache

private final class FuriganaSegmentCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: [FuriganaSegment]] = [:]
    private var insertionOrder: [String] = []
    private let capacity: Int

    init(capacity: Int = 1_000) {
        self.capacity = capacity
    }

    func get(_ key: String) -> [FuriganaSegment]? {
        lock.lock()
        defer { lock.unlock() }
        return entries[key]
    }

    func set(_ key: String, value: [FuriganaSegment]) {
        lock.lock()
        defer { lock.unlock() }
        if entries[key] != nil {
            entries[key] = value
            return
        }
        if entries.count >= capacity {
            let trimCount = max(1, capacity / 2)
            for oldKey in insertionOrder.prefix(trimCount) {
                entries.removeValue(forKey: oldKey)
            }
            insertionOrder.removeFirst(min(trimCount, insertionOrder.count))
        }
        entries[key] = value
        insertionOrder.append(key)
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll(keepingCapacity: true)
        insertionOrder.removeAll(keepingCapacity: true)
    }
}

/// Aligns Kana readings strictly over Kanji runs and strips shared prefix/suffix okurigana
/// so words like `食べる`, `新しい`, `申し込み`, and `思い出` never float reading characters over kana.
public enum FuriganaSegmenter {
    private static let cache = FuriganaSegmentCache(capacity: 1_000)

    private struct SurfaceRun {
        let text: String
        let isKanji: Bool
        let hiraChars: [Character]
    }

    public nonisolated static var cacheCount: Int {
        cache.count
    }

    public nonisolated static func clearCache() {
        cache.clear()
    }

    public nonisolated static func segment(surface: String, reading: String) -> [FuriganaSegment] {
        let trimmedSurface = surface.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedReading = reading.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedSurface.isEmpty else { return [] }
        guard !trimmedReading.isEmpty,
              JapaneseCharacterClassifier.containsKanjiOrIteration(trimmedSurface) else {
            return [FuriganaSegment(text: trimmedSurface, reading: nil)]
        }

        let cacheKey = "\(trimmedSurface)\u{0}\(trimmedReading)"
        if let cached = cache.get(cacheKey) {
            return cached
        }

        let normalizedSurface = JapaneseCharacterClassifier.katakanaToHiragana(trimmedSurface)
        let normalizedReading = JapaneseCharacterClassifier.katakanaToHiragana(trimmedReading)
        if normalizedSurface == normalizedReading {
            let result = [FuriganaSegment(text: trimmedSurface, reading: nil)]
            cache.set(cacheKey, value: result)
            return result
        }

        // Peel off non-kana/non-kanji punctuation wrappers if reading omits them.
        var coreSurface = trimmedSurface
        var leadingPunct = ""
        var trailingPunct = ""

        while let first = coreSurface.first,
              isPurePunctuationOrSymbol(first),
              trimmedReading.first != first {
            leadingPunct.append(coreSurface.removeFirst())
        }
        while let last = coreSurface.last,
              isPurePunctuationOrSymbol(last),
              trimmedReading.last != last {
            trailingPunct.insert(coreSurface.removeLast(), at: trailingPunct.startIndex)
        }

        let alignedCore: [FuriganaSegment]
        if coreSurface.isEmpty {
            alignedCore = []
        } else if !JapaneseCharacterClassifier.containsKanjiOrIteration(coreSurface) {
            alignedCore = [FuriganaSegment(text: coreSurface, reading: nil)]
        } else {
            alignedCore = alignKanjiCore(surface: coreSurface, reading: trimmedReading)
        }

        var output: [FuriganaSegment] = []
        if !leadingPunct.isEmpty {
            output.append(FuriganaSegment(text: leadingPunct, reading: nil))
        }
        output.append(contentsOf: alignedCore)
        if !trailingPunct.isEmpty {
            output.append(FuriganaSegment(text: trailingPunct, reading: nil))
        }
        let merged = mergeAdjacentPlainSegments(output)
        cache.set(cacheKey, value: merged)
        return merged
    }

    /// Normalizes pre-existing segments (such as coarse DB or tokenizer segments) so mixed
    /// kanji+kana segments are automatically split into precise ruby/plain units.
    public nonisolated static func normalizedSegments(
        _ segments: [FuriganaSegment],
        fallbackSurface: String,
        fallbackReading: String = ""
    ) -> [FuriganaSegment] {
        if segments.isEmpty {
            if !fallbackReading.isEmpty {
                return segment(surface: fallbackSurface, reading: fallbackReading)
            }
            return fallbackSurface.isEmpty ? [] : [FuriganaSegment(text: fallbackSurface, reading: nil)]
        }

        var refined: [FuriganaSegment] = []
        for seg in segments {
            guard let r = seg.reading, !r.isEmpty else {
                refined.append(seg)
                continue
            }
            let hasKanji = JapaneseCharacterClassifier.containsKanjiOrIteration(seg.text)
            let hasNonKanji = seg.text.unicodeScalars.contains { !JapaneseCharacterClassifier.isKanjiOrIterationScalar($0) }
            if hasKanji && hasNonKanji {
                refined.append(contentsOf: segment(surface: seg.text, reading: r))
            } else {
                refined.append(seg)
            }
        }
        return mergeAdjacentPlainSegments(refined)
    }

    // MARK: - Alignment Engine

    private nonisolated static func alignKanjiCore(surface: String, reading: String) -> [FuriganaSegment] {
        let runs = buildRuns(from: surface)
        let readingChars = Array(reading)
        let readingHiraChars = Array(JapaneseCharacterClassifier.katakanaToHiragana(reading))

        if let aligned = alignRuns(
            runs[...],
            readingChars: readingChars[...],
            readingHiraChars: readingHiraChars[...]
        ) {
            return aligned
        }

        // Irregular compound fallback (e.g. 今日 / 大人 / 一人): keep outer plain affixes if stripped cleanly.
        var startIdx = runs.startIndex
        var endIdx = runs.endIndex
        var rStart = readingChars.startIndex
        var rEnd = readingChars.endIndex
        var leading: [FuriganaSegment] = []
        var trailing: [FuriganaSegment] = []

        if startIdx < endIdx, !runs[startIdx].isKanji {
            let prefix = runs[startIdx].hiraChars
            if readingHiraChars[rStart..<rEnd].starts(with: prefix) {
                leading.append(FuriganaSegment(text: runs[startIdx].text, reading: nil))
                startIdx += 1
                rStart += prefix.count
            }
        }

        if startIdx < endIdx, !runs[endIdx - 1].isKanji {
            let suffix = runs[endIdx - 1].hiraChars
            if rEnd - rStart > suffix.count,
               Array(readingHiraChars[(rEnd - suffix.count)..<rEnd]) == suffix {
                trailing.insert(FuriganaSegment(text: runs[endIdx - 1].text, reading: nil), at: 0)
                endIdx -= 1
                rEnd -= suffix.count
            }
        }

        let remainingSurface = runs[startIdx..<endIdx].map(\.text).joined()
        let remainingReading = String(readingChars[rStart..<rEnd])

        var result = leading
        if !remainingSurface.isEmpty {
            result.append(
                FuriganaSegment(
                    text: remainingSurface,
                    reading: remainingReading.isEmpty ? nil : remainingReading
                )
            )
        }
        result.append(contentsOf: trailing)
        return result
    }

    private nonisolated static func alignRuns(
        _ runs: ArraySlice<SurfaceRun>,
        readingChars: ArraySlice<Character>,
        readingHiraChars: ArraySlice<Character>
    ) -> [FuriganaSegment]? {
        guard let first = runs.first else {
            return readingChars.isEmpty ? [] : nil
        }

        if runs.count == 1 {
            if first.isKanji {
                guard !readingChars.isEmpty else { return nil }
                return [FuriganaSegment(text: first.text, reading: String(readingChars))]
            } else {
                guard Array(readingHiraChars) == first.hiraChars else { return nil }
                return [FuriganaSegment(text: first.text, reading: nil)]
            }
        }

        if !first.isKanji {
            let prefix = first.hiraChars
            guard readingHiraChars.count >= prefix.count,
                  readingHiraChars.starts(with: prefix),
                  let rest = alignRuns(
                    runs.dropFirst(),
                    readingChars: readingChars.dropFirst(prefix.count),
                    readingHiraChars: readingHiraChars.dropFirst(prefix.count)
                  ) else {
                return nil
            }
            return [FuriganaSegment(text: first.text, reading: nil)] + rest
        }

        if let last = runs.last, !last.isKanji {
            let suffix = last.hiraChars
            guard readingHiraChars.count > suffix.count,
                  Array(readingHiraChars.suffix(suffix.count)) == suffix,
                  let rest = alignRuns(
                    runs.dropLast(),
                    readingChars: readingChars.dropLast(suffix.count),
                    readingHiraChars: readingHiraChars.dropLast(suffix.count)
                  ) else {
                return nil
            }
            return rest + [FuriganaSegment(text: last.text, reading: nil)]
        }

        // First run is kanji; runs[indexAfterFirst] is guaranteed to be a plain anchor run.
        let secondIdx = runs.index(after: runs.startIndex)
        guard secondIdx < runs.endIndex else { return nil }
        let anchor = runs[secondIdx]
        let anchorCount = anchor.hiraChars.count
        guard anchorCount > 0 else { return nil }

        let remainingPlainAndKanji = runs[runs.index(after: secondIdx)...]
        let minTrailingChars = remainingPlainAndKanji.reduce(0) { sum, run in
            sum + (run.isKanji ? 1 : run.hiraChars.count)
        }

        let startOffset = readingHiraChars.startIndex
        let maxReadingOffset = readingHiraChars.endIndex - anchorCount - minTrailingChars
        guard maxReadingOffset > startOffset else { return nil }

        let preferredStart = min(startOffset + max(1, first.text.count), maxReadingOffset)
        var candidateOffsets: [Int] = []
        if preferredStart <= maxReadingOffset {
            candidateOffsets.append(contentsOf: (preferredStart...maxReadingOffset))
        }
        if preferredStart > startOffset + 1 {
            candidateOffsets.append(contentsOf: ((startOffset + 1)..<preferredStart))
        }

        for pos in candidateOffsets {
            let slice = readingHiraChars[pos..<(pos + anchorCount)]
            if Array(slice) == anchor.hiraChars {
                let firstCount = pos - startOffset
                let tailDrop = firstCount + anchorCount
                if let tail = alignRuns(
                    remainingPlainAndKanji,
                    readingChars: readingChars.dropFirst(tailDrop),
                    readingHiraChars: readingHiraChars.dropFirst(tailDrop)
                ) {
                    let firstReading = String(readingChars.prefix(firstCount))
                    return [
                        FuriganaSegment(text: first.text, reading: firstReading),
                        FuriganaSegment(text: anchor.text, reading: nil)
                    ] + tail
                }
            }
        }

        return nil
    }

    private nonisolated static func buildRuns(from surface: String) -> [SurfaceRun] {
        var runs: [SurfaceRun] = []
        var currentText = ""
        var currentIsKanji: Bool?

        func flush() {
            guard let isKanji = currentIsKanji, !currentText.isEmpty else { return }
            let hira = Array(JapaneseCharacterClassifier.katakanaToHiragana(currentText))
            runs.append(SurfaceRun(text: currentText, isKanji: isKanji, hiraChars: hira))
            currentText = ""
        }

        for ch in surface {
            let isKanji = ch.unicodeScalars.allSatisfy { JapaneseCharacterClassifier.isKanjiOrIterationScalar($0) }
            if currentIsKanji == isKanji {
                currentText.append(ch)
            } else {
                flush()
                currentIsKanji = isKanji
                currentText = String(ch)
            }
        }
        flush()
        return runs
    }

    private nonisolated static func mergeAdjacentPlainSegments(_ segments: [FuriganaSegment]) -> [FuriganaSegment] {
        var merged: [FuriganaSegment] = []
        for seg in segments {
            if seg.reading == nil, let last = merged.last, last.reading == nil {
                merged[merged.count - 1] = FuriganaSegment(text: last.text + seg.text, reading: nil)
            } else {
                merged.append(seg)
            }
        }
        return merged
    }

    private nonisolated static func isPurePunctuationOrSymbol(_ ch: Character) -> Bool {
        ch.unicodeScalars.allSatisfy { scalar in
            !JapaneseCharacterClassifier.isKanjiOrIterationScalar(scalar)
                && !JapaneseCharacterClassifier.isKanaScalar(scalar)
                && (CharacterSet.punctuationCharacters.contains(scalar)
                    || CharacterSet.symbols.contains(scalar)
                    || CharacterSet.whitespaces.contains(scalar))
        }
    }
}

// MARK: - Core Text Native Ruby Annotation Builder

#if os(iOS)
public typealias RubyPlatformColor = UIColor
public typealias RubyPlatformFont = UIFont
#else
public typealias RubyPlatformColor = NSColor
public typealias RubyPlatformFont = NSFont
#endif

public struct CoreTextRubyTokenSpan: Equatable, Sendable {
    public let utf16Range: NSRange
    public let query: String
    public let foregroundColor: Color?
    public let backgroundColor: Color?
    public let isUnderlined: Bool

    public init(
        utf16Range: NSRange,
        query: String,
        foregroundColor: Color? = nil,
        backgroundColor: Color? = nil,
        isUnderlined: Bool = false
    ) {
        self.utf16Range = utf16Range
        self.query = query
        self.foregroundColor = foregroundColor
        self.backgroundColor = backgroundColor
        self.isUnderlined = isUnderlined
    }
}

public struct CoreTextRubyOverlayHighlight: Equatable, Sendable {
    public let utf16Range: NSRange
    public let accentColor: Color
    public let fillColor: Color
    public let isUnderlined: Bool

    public init(
        utf16Range: NSRange,
        accentColor: Color,
        fillColor: Color,
        isUnderlined: Bool
    ) {
        self.utf16Range = utf16Range
        self.accentColor = accentColor
        self.fillColor = fillColor
        self.isUnderlined = isUnderlined
    }
}

public struct CoreTextRubyBuildResult {
    public let attributedString: NSAttributedString
    public let rubyRunRanges: [NSRange]
    public let overlayHighlights: [CoreTextRubyOverlayHighlight]

    public init(
        attributedString: NSAttributedString,
        rubyRunRanges: [NSRange],
        overlayHighlights: [CoreTextRubyOverlayHighlight]
    ) {
        self.attributedString = attributedString
        self.rubyRunRanges = rubyRunRanges
        self.overlayHighlights = overlayHighlights
    }
}

public enum CoreTextRubyBuilder {
    public nonisolated static let rubyAttributeKey = NSAttributedString.Key(rawValue: kCTRubyAnnotationAttributeName as String)
    public nonisolated static let bottomSafetyPadding: CGFloat = 4
    public nonisolated static let drawBottomInset: CGFloat = 2

    public nonisolated static func topHeadroom(
        baseFontSize: CGFloat,
        rubySizeFactor: CGFloat = 0.48,
        hasRuby: Bool
    ) -> CGFloat {
        hasRuby ? ceil(baseFontSize * rubySizeFactor) + 4 : 0
    }

    public nonisolated static func resolveFont(
        size: CGFloat,
        weight: Font.Weight,
        useMincho: Bool,
        scalesWithDynamicType: Bool
    ) -> RubyPlatformFont {
        let baseFont: RubyPlatformFont
        if useMincho {
            let postScript = isBoldWeight(weight) ? "HiraginoMinchoProN-W6" : "HiraginoMinchoProN-W3"
            if let custom = RubyPlatformFont(name: postScript, size: size) {
                baseFont = custom
            } else {
                baseFont = RubyPlatformFont.systemFont(ofSize: size, weight: platformWeight(weight))
            }
        } else {
            baseFont = RubyPlatformFont.systemFont(ofSize: size, weight: platformWeight(weight))
        }

        #if os(iOS)
        if scalesWithDynamicType {
            return UIFontMetrics.default.scaledFont(for: baseFont)
        }
        #endif
        return baseFont
    }

    public nonisolated static func build(
        segments: [FuriganaSegment],
        baseFontSize: CGFloat,
        baseFontWeight: Font.Weight = .semibold,
        useMincho: Bool = false,
        textColor: RubyPlatformColor,
        rubyColor: RubyPlatformColor,
        rubySizeFactor: CGFloat = 0.48,
        lineSpacing: CGFloat = 4,
        scalesWithDynamicType: Bool = true,
        spanColors: [(range: NSRange, foreground: RubyPlatformColor?, background: RubyPlatformColor?, isUnderlined: Bool)] = [],
        overlayAccentColors: [Color?] = [],
        overlayFillColors: [Color?] = [],
        selectedRange: NSRange? = nil,
        selectionHighlightColor: RubyPlatformColor? = nil
    ) -> CoreTextRubyBuildResult {
        let font = resolveFont(
            size: baseFontSize,
            weight: baseFontWeight,
            useMincho: useMincho,
            scalesWithDynamicType: scalesWithDynamicType
        )

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = lineSpacing

        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
            .paragraphStyle: paragraph
        ]

        let attributed = NSMutableAttributedString()
        var rubyRunRanges: [NSRange] = []

        for segment in segments where !segment.text.isEmpty {
            let startUTF16 = attributed.length
            attributed.append(NSAttributedString(string: segment.text, attributes: baseAttributes))
            let runRange = NSRange(location: startUTF16, length: attributed.length - startUTF16)

            if let reading = segment.reading, !reading.isEmpty, runRange.length > 0 {
                let rubyAttrs: [CFString: Any] = [
                    kCTRubyAnnotationSizeFactorAttributeName: NSNumber(value: Double(rubySizeFactor)),
                    kCTForegroundColorAttributeName: rubyColor.cgColor
                ]
                let ruby = CTRubyAnnotationCreateWithAttributes(
                    .distributeSpace,
                    .none,
                    .before,
                    reading as CFString,
                    rubyAttrs as CFDictionary
                )
                attributed.addAttribute(rubyAttributeKey, value: ruby, range: runRange)
                rubyRunRanges.append(runRange)
            }
        }

        let totalLength = attributed.length
        var overlayHighlights: [CoreTextRubyOverlayHighlight] = []

        for (index, item) in spanColors.enumerated() {
            let clipped = NSIntersectionRange(item.range, NSRange(location: 0, length: totalLength))
            guard clipped.length > 0 else { continue }

            let hasVisualStyle = item.foreground != nil || item.background != nil || item.isUnderlined
            guard hasVisualStyle else { continue }

            if partiallyOverlapsRubyRun(clipped, rubyRanges: rubyRunRanges) {
                let accent = (index < overlayAccentColors.count ? overlayAccentColors[index] : nil)
                    ?? item.foreground.map { Color($0) }
                    ?? KotoTheme.aizomeIndigo
                let fill = (index < overlayFillColors.count ? overlayFillColors[index] : nil)
                    ?? item.background.map { Color($0) }
                    ?? accent.opacity(0.14)
                overlayHighlights.append(
                    CoreTextRubyOverlayHighlight(
                        utf16Range: clipped,
                        accentColor: accent,
                        fillColor: fill,
                        isUnderlined: item.isUnderlined
                    )
                )
            } else {
                if let fg = item.foreground {
                    attributed.addAttribute(.foregroundColor, value: fg, range: clipped)
                }
                if let bg = item.background {
                    attributed.addAttribute(.backgroundColor, value: bg, range: clipped)
                }
                if item.isUnderlined {
                    attributed.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: clipped)
                }
            }
        }

        if let selectedRange, let selectionHighlightColor {
            let clipped = NSIntersectionRange(selectedRange, NSRange(location: 0, length: totalLength))
            if clipped.length > 0 {
                if partiallyOverlapsRubyRun(clipped, rubyRanges: rubyRunRanges) {
                    overlayHighlights.append(
                        CoreTextRubyOverlayHighlight(
                            utf16Range: clipped,
                            accentColor: KotoTheme.aizomeIndigo,
                            fillColor: Color(selectionHighlightColor),
                            isUnderlined: false
                        )
                    )
                } else {
                    attributed.addAttribute(.backgroundColor, value: selectionHighlightColor, range: clipped)
                }
            }
        }

        return CoreTextRubyBuildResult(
            attributedString: attributed,
            rubyRunRanges: rubyRunRanges,
            overlayHighlights: overlayHighlights
        )
    }

    public nonisolated static func buildAttributedString(
        segments: [FuriganaSegment],
        baseFontSize: CGFloat,
        baseFontWeight: Font.Weight = .semibold,
        useMincho: Bool = false,
        textColor: RubyPlatformColor,
        rubyColor: RubyPlatformColor,
        rubySizeFactor: CGFloat = 0.48,
        lineSpacing: CGFloat = 4,
        scalesWithDynamicType: Bool = true,
        spanColors: [(range: NSRange, foreground: RubyPlatformColor?, background: RubyPlatformColor?, isUnderlined: Bool)] = [],
        selectedRange: NSRange? = nil,
        selectionHighlightColor: RubyPlatformColor? = nil
    ) -> NSAttributedString {
        build(
            segments: segments,
            baseFontSize: baseFontSize,
            baseFontWeight: baseFontWeight,
            useMincho: useMincho,
            textColor: textColor,
            rubyColor: rubyColor,
            rubySizeFactor: rubySizeFactor,
            lineSpacing: lineSpacing,
            scalesWithDynamicType: scalesWithDynamicType,
            spanColors: spanColors,
            selectedRange: selectedRange,
            selectionHighlightColor: selectionHighlightColor
        ).attributedString
    }

    private nonisolated static func partiallyOverlapsRubyRun(_ range: NSRange, rubyRanges: [NSRange]) -> Bool {
        for rubyRange in rubyRanges {
            let intersection = NSIntersectionRange(range, rubyRange)
            if intersection.length > 0 && intersection.length < rubyRange.length {
                return true
            }
        }
        return false
    }

    /// Computes wrapping frame size with ruby headroom, bottom clearance, and slight horizontal safety buffer
    /// so trailing punctuation or overhang never prematurely wraps or clips.
    public nonisolated static func measureSize(
        framesetter: CTFramesetter,
        proposedWidth: CGFloat?,
        topInset: CGFloat
    ) -> CGSize {
        let constraintWidth: CGFloat
        if let proposedWidth, proposedWidth.isFinite, proposedWidth > 1 {
            constraintWidth = proposedWidth
        } else {
            constraintWidth = 10_000
        }
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: 0),
            nil,
            CGSize(width: constraintWidth, height: .greatestFiniteMagnitude),
            nil
        )
        let w = ceil(min(suggested.width + 2, constraintWidth))
        let h = ceil(suggested.height + topInset + bottomSafetyPadding)
        return CGSize(width: max(1, w), height: max(1, h))
    }

    /// Converts a top-down view coordinate inside `bounds` into Core Text bottom-up coordinates
    /// and resolves the hit UTF-16 index across wrapped `CTLine`s (without snapping to trailing whitespace).
    public nonisolated static func hitTestUTF16Index(
        atTopDownPoint point: CGPoint,
        inBounds bounds: CGRect,
        topInset: CGFloat,
        framesetter: CTFramesetter
    ) -> Int? {
        let drawRect = CGRect(
            x: 0,
            y: drawBottomInset,
            width: max(1, bounds.width),
            height: max(1, bounds.height - topInset - drawBottomInset)
        )
        let path = CGPath(rect: drawRect, transform: nil)
        let ctFrame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        let lines = (CTFrameGetLines(ctFrame) as? [CTLine]) ?? []
        let lineCount = lines.count
        guard lineCount > 0 else { return nil }

        var origins = [CGPoint](repeating: .zero, count: lineCount)
        CTFrameGetLineOrigins(ctFrame, CFRange(location: 0, length: 0), &origins)

        // CoreText coordinate flip: visual y = 0 at top -> ctPoint.y = bounds.height.
        let ctPoint = CGPoint(x: point.x, y: bounds.height - point.y)
        let rubySlack = max(8, topInset)

        for i in 0..<lineCount {
            let line = lines[i]
            let origin = origins[i]
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let lineWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))

            let absoluteOriginX = drawRect.origin.x + origin.x
            let absoluteOriginY = drawRect.origin.y + origin.y
            let minY = absoluteOriginY - descent - 4
            let maxY = absoluteOriginY + ascent + rubySlack
            guard ctPoint.y >= minY && ctPoint.y <= maxY else { continue }
            guard ctPoint.x >= absoluteOriginX - 4 && ctPoint.x <= absoluteOriginX + lineWidth + 4 else { continue }

            let relativePoint = CGPoint(x: ctPoint.x - absoluteOriginX, y: ctPoint.y - absoluteOriginY)
            let utf16Index = CTLineGetStringIndexForPosition(line, relativePoint)
            if utf16Index != kCFNotFound {
                return utf16Index
            }
        }
        return nil
    }

    private nonisolated static func isBoldWeight(_ weight: Font.Weight) -> Bool {
        switch weight {
        case .bold, .heavy, .black, .semibold:
            return true
        default:
            return false
        }
    }

    private nonisolated static func platformWeight(_ weight: Font.Weight) -> RubyPlatformFont.Weight {
        switch weight {
        case .ultraLight: return .ultraLight
        case .thin: return .thin
        case .light: return .light
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        case .black: return .black
        default: return .regular
        }
    }
}

// MARK: - Core Text Cross-Platform Ruby Drawing View

private struct CoreTextRubyConfiguration: Equatable {
    let segments: [FuriganaSegment]
    let baseFontSize: CGFloat
    let baseFontWeight: Font.Weight
    let useMincho: Bool
    let textColor: Color
    let rubyColor: Color
    let rubySizeFactor: CGFloat
    let lineSpacing: CGFloat
    let interactiveSpans: [CoreTextRubyTokenSpan]
    let selectedSpanRange: NSRange?
    let colorScheme: ColorScheme
    let dynamicTypeSize: DynamicTypeSize
}

#if os(iOS)
private final class CoreTextRubyDrawingView: UIView {
    private var config: CoreTextRubyConfiguration?
    private var attributedString = NSAttributedString()
    private var overlayHighlights: [CoreTextRubyOverlayHighlight] = []
    private var framesetter: CTFramesetter?
    private var topInset: CGFloat = 0
    private var interactiveSpans: [CoreTextRubyTokenSpan] = []
    private var onTapToken: ((String) -> Void)?
    private var tapRecognizer: UITapGestureRecognizer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(config: CoreTextRubyConfiguration, onTapToken: ((String) -> Void)?) {
        self.onTapToken = onTapToken
        self.interactiveSpans = config.interactiveSpans
        let tappableSpansExist = config.interactiveSpans.contains { !$0.query.isEmpty }
        configureTapGesture(enabled: onTapToken != nil && tappableSpansExist)

        guard self.config != config else { return }
        self.config = config

        let hasRuby = config.segments.contains { ($0.reading ?? "").isEmpty == false }
        let resolvedFont = CoreTextRubyBuilder.resolveFont(
            size: config.baseFontSize,
            weight: config.baseFontWeight,
            useMincho: config.useMincho,
            scalesWithDynamicType: true
        )
        self.topInset = CoreTextRubyBuilder.topHeadroom(
            baseFontSize: resolvedFont.pointSize,
            rubySizeFactor: config.rubySizeFactor,
            hasRuby: hasRuby
        )

        let spanColors: [(range: NSRange, foreground: UIColor?, background: UIColor?, isUnderlined: Bool)] = config.interactiveSpans.map { span in
            (
                range: span.utf16Range,
                foreground: span.foregroundColor.map { UIColor($0) },
                background: span.backgroundColor.map { UIColor($0) },
                isUnderlined: span.isUnderlined
            )
        }
        let accentColors = config.interactiveSpans.map(\.foregroundColor)
        let fillColors = config.interactiveSpans.map(\.backgroundColor)

        let built = CoreTextRubyBuilder.build(
            segments: config.segments,
            baseFontSize: config.baseFontSize,
            baseFontWeight: config.baseFontWeight,
            useMincho: config.useMincho,
            textColor: UIColor(config.textColor),
            rubyColor: UIColor(config.rubyColor),
            rubySizeFactor: config.rubySizeFactor,
            lineSpacing: config.lineSpacing,
            scalesWithDynamicType: true,
            spanColors: spanColors,
            overlayAccentColors: accentColors,
            overlayFillColors: fillColors,
            selectedRange: config.selectedSpanRange,
            selectionHighlightColor: UIColor(KotoTheme.aizomeIndigo.opacity(0.20))
        )
        self.attributedString = built.attributedString
        self.overlayHighlights = built.overlayHighlights
        self.framesetter = CTFramesetterCreateWithAttributedString(built.attributedString as CFAttributedString)
        invalidateIntrinsicContentSize()
        setNeedsLayout()
        setNeedsDisplay()
    }

    func measureSize(proposedWidth: CGFloat?) -> CGSize {
        guard let framesetter else { return .zero }
        return CoreTextRubyBuilder.measureSize(
            framesetter: framesetter,
            proposedWidth: proposedWidth,
            topInset: topInset
        )
    }

    override func draw(_ rect: CGRect) {
        guard let framesetter, let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1.0, y: -1.0)

        let drawRect = CGRect(
            x: 0,
            y: CoreTextRubyBuilder.drawBottomInset,
            width: max(1, bounds.width),
            height: max(1, bounds.height - topInset - CoreTextRubyBuilder.drawBottomInset)
        )
        let path = CGPath(rect: drawRect, transform: nil)
        let ctFrame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)

        var computedHighlights: [(highlight: CoreTextRubyOverlayHighlight, pillRect: CGRect, startX: CGFloat, endX: CGFloat, underlineY: CGFloat)] = []
        if !overlayHighlights.isEmpty {
            if let lines = CTFrameGetLines(ctFrame) as? [CTLine], !lines.isEmpty {
                let lineCount = lines.count
                var origins = [CGPoint](repeating: .zero, count: lineCount)
                CTFrameGetLineOrigins(ctFrame, CFRange(location: 0, length: 0), &origins)

                for i in 0..<lineCount {
                    let line = lines[i]
                    let cfLineRange = CTLineGetStringRange(line)
                    let lineNSRange = NSRange(location: cfLineRange.location, length: cfLineRange.length)
                    let origin = origins[i]

                    var ascent: CGFloat = 0
                    var descent: CGFloat = 0
                    var leading: CGFloat = 0
                    _ = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)

                    let absX = drawRect.origin.x + origin.x
                    let absY = drawRect.origin.y + origin.y

                    for overlay in overlayHighlights {
                        let inter = NSIntersectionRange(overlay.utf16Range, lineNSRange)
                        guard inter.length > 0 else { continue }
                        let x1 = CTLineGetOffsetForStringIndex(line, inter.location, nil)
                        let x2 = CTLineGetOffsetForStringIndex(line, NSMaxRange(inter), nil)
                        let minX = min(x1, x2)
                        let maxX = max(x1, x2)
                        guard maxX - minX >= 2 else { continue }

                        let pillRect = CGRect(
                            x: absX + minX - 1.5,
                            y: absY - descent * 0.85,
                            width: (maxX - minX) + 3.0,
                            height: ascent + descent * 0.85
                        )
                        let underlineY = absY - max(1.5, descent * 0.55)
                        computedHighlights.append((
                            highlight: overlay,
                            pillRect: pillRect,
                            startX: absX + minX + 0.5,
                            endX: absX + maxX - 0.5,
                            underlineY: underlineY
                        ))
                    }
                }
            }
        }

        // Pass 1: Soft background pills behind intact single-CTRun target characters.
        for item in computedHighlights {
            let pillPath = UIBezierPath(roundedRect: item.pillRect, cornerRadius: 4).cgPath
            ctx.setFillColor(UIColor(item.highlight.fillColor).cgColor)
            ctx.addPath(pillPath)
            ctx.fillPath()
        }

        // Pass 2: Draw intact glyphs + single CTRubyAnnotation per compound span.
        CTFrameDraw(ctFrame, ctx)

        // Pass 3: Crisp accent underline directly beneath target characters without altering advance width.
        ctx.setLineWidth(1.75)
        ctx.setLineCap(.round)
        for item in computedHighlights where item.highlight.isUnderlined {
            ctx.setStrokeColor(UIColor(item.highlight.accentColor).cgColor)
            ctx.move(to: CGPoint(x: item.startX, y: item.underlineY))
            ctx.addLine(to: CGPoint(x: item.endX, y: item.underlineY))
            ctx.strokePath()
        }

        ctx.restoreGState()
    }

    private func configureTapGesture(enabled: Bool) {
        if enabled {
            if tapRecognizer == nil {
                let rec = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
                rec.cancelsTouchesInView = false
                rec.delaysTouchesBegan = false
                addGestureRecognizer(rec)
                tapRecognizer = rec
            }
            isUserInteractionEnabled = true
        } else {
            if let tapRecognizer {
                removeGestureRecognizer(tapRecognizer)
                self.tapRecognizer = nil
            }
            isUserInteractionEnabled = false
        }
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended,
              let onTapToken,
              let framesetter,
              !interactiveSpans.isEmpty else { return }
        let point = recognizer.location(in: self)
        guard let utf16Index = CoreTextRubyBuilder.hitTestUTF16Index(
            atTopDownPoint: point,
            inBounds: bounds,
            topInset: topInset,
            framesetter: framesetter
        ) else { return }

        for probe in [utf16Index, max(0, utf16Index - 1)] {
            if let match = interactiveSpans.first(where: { !$0.query.isEmpty && NSLocationInRange(probe, $0.utf16Range) }) {
                onTapToken(match.query)
                return
            }
        }
    }
}

private struct CoreTextRubyView: UIViewRepresentable {
    let config: CoreTextRubyConfiguration
    let onTapToken: ((String) -> Void)?

    func makeUIView(context: Context) -> CoreTextRubyDrawingView {
        let view = CoreTextRubyDrawingView()
        view.update(config: config, onTapToken: onTapToken)
        return view
    }

    func updateUIView(_ uiView: CoreTextRubyDrawingView, context: Context) {
        uiView.update(config: config, onTapToken: onTapToken)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: CoreTextRubyDrawingView, context: Context) -> CGSize? {
        uiView.measureSize(proposedWidth: proposal.width)
    }
}

#elseif os(macOS)
private final class CoreTextRubyDrawingView: NSView {
    private var config: CoreTextRubyConfiguration?
    private var attributedString = NSAttributedString()
    private var framesetter: CTFramesetter?
    private var topInset: CGFloat = 0
    private var interactiveSpans: [CoreTextRubyTokenSpan] = []
    private var onTapToken: ((String) -> Void)?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(config: CoreTextRubyConfiguration, onTapToken: ((String) -> Void)?) {
        self.onTapToken = onTapToken
        self.interactiveSpans = config.interactiveSpans

        guard self.config != config else { return }
        self.config = config

        let hasRuby = config.segments.contains { ($0.reading ?? "").isEmpty == false }
        let resolvedFont = CoreTextRubyBuilder.resolveFont(
            size: config.baseFontSize,
            weight: config.baseFontWeight,
            useMincho: config.useMincho,
            scalesWithDynamicType: false
        )
        self.topInset = CoreTextRubyBuilder.topHeadroom(
            baseFontSize: resolvedFont.pointSize,
            rubySizeFactor: config.rubySizeFactor,
            hasRuby: hasRuby
        )

        let spanColors: [(range: NSRange, foreground: NSColor?, background: NSColor?, isUnderlined: Bool)] = config.interactiveSpans.map { span in
            (
                range: span.utf16Range,
                foreground: span.foregroundColor.map { NSColor($0) },
                background: span.backgroundColor.map { NSColor($0) },
                isUnderlined: span.isUnderlined
            )
        }

        let built = CoreTextRubyBuilder.buildAttributedString(
            segments: config.segments,
            baseFontSize: config.baseFontSize,
            baseFontWeight: config.baseFontWeight,
            useMincho: config.useMincho,
            textColor: NSColor(config.textColor),
            rubyColor: NSColor(config.rubyColor),
            rubySizeFactor: config.rubySizeFactor,
            lineSpacing: config.lineSpacing,
            scalesWithDynamicType: false,
            spanColors: spanColors,
            selectedRange: config.selectedSpanRange,
            selectionHighlightColor: NSColor(KotoTheme.aizomeIndigo.opacity(0.20))
        )
        self.attributedString = built
        self.framesetter = CTFramesetterCreateWithAttributedString(built as CFAttributedString)
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    func measureSize(proposedWidth: CGFloat?) -> CGSize {
        guard let framesetter else { return .zero }
        return CoreTextRubyBuilder.measureSize(
            framesetter: framesetter,
            proposedWidth: proposedWidth,
            topInset: topInset
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let framesetter, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1.0, y: -1.0)

        let drawRect = CGRect(
            x: 0,
            y: CoreTextRubyBuilder.drawBottomInset,
            width: max(1, bounds.width),
            height: max(1, bounds.height - topInset - CoreTextRubyBuilder.drawBottomInset)
        )
        let path = CGPath(rect: drawRect, transform: nil)
        let ctFrame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        CTFrameDraw(ctFrame, ctx)
        ctx.restoreGState()
    }

    override func mouseUp(with event: NSEvent) {
        guard let onTapToken, let framesetter, !interactiveSpans.isEmpty else {
            super.mouseUp(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        guard let utf16Index = CoreTextRubyBuilder.hitTestUTF16Index(
            atTopDownPoint: point,
            inBounds: bounds,
            topInset: topInset,
            framesetter: framesetter
        ) else {
            super.mouseUp(with: event)
            return
        }

        for probe in [utf16Index, max(0, utf16Index - 1)] {
            if let match = interactiveSpans.first(where: { !$0.query.isEmpty && NSLocationInRange(probe, $0.utf16Range) }) {
                onTapToken(match.query)
                return
            }
        }
        super.mouseUp(with: event)
    }
}

private struct CoreTextRubyView: NSViewRepresentable {
    let config: CoreTextRubyConfiguration
    let onTapToken: ((String) -> Void)?

    func makeNSView(context: Context) -> CoreTextRubyDrawingView {
        let view = CoreTextRubyDrawingView()
        view.update(config: config, onTapToken: onTapToken)
        return view
    }

    func updateNSView(_ nsView: CoreTextRubyDrawingView, context: Context) {
        nsView.update(config: config, onTapToken: onTapToken)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CoreTextRubyDrawingView, context: Context) -> CGSize? {
        nsView.measureSize(proposedWidth: proposal.width)
    }
}
#endif

// MARK: - Book-Grade SwiftUI FuriganaText Component

/// Renders continuous Japanese text with native Core Text `CTRubyAnnotation` furigana attached
/// strictly to Kanji runs so baseline alignment, okurigana flow, and kinsoku line breaking match print books.
public struct FuriganaText: View {
    public let segments: [FuriganaSegment]
    public let fallbackText: String
    public let baseFont: Font
    public let rubyFont: Font
    public let rubyColor: Color
    public let textColor: Color
    public let baseFontSize: CGFloat?
    public let baseFontWeight: Font.Weight
    public let useMincho: Bool
    public let rubySizeFactor: CGFloat
    public let segmentSpacing: CGFloat
    public let lineSpacing: CGFloat
    public let interactiveSpans: [CoreTextRubyTokenSpan]
    public let selectedSpanRange: NSRange?
    public let onTapToken: ((String) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(
        segments: [FuriganaSegment],
        fallbackText: String = "",
        baseFont: Font = .system(size: 32, weight: .semibold),
        rubyFont: Font = .caption,
        rubyColor: Color = KotoTheme.inkSecondary,
        textColor: Color = KotoTheme.inkPrimary,
        baseFontSize: CGFloat? = nil,
        baseFontWeight: Font.Weight = .semibold,
        useMincho: Bool = false,
        rubySizeFactor: CGFloat = 0.48,
        segmentSpacing: CGFloat = 1,
        lineSpacing: CGFloat = 4,
        interactiveSpans: [CoreTextRubyTokenSpan] = [],
        selectedSpanRange: NSRange? = nil,
        onTapToken: ((String) -> Void)? = nil
    ) {
        self.segments = FuriganaSegmenter.normalizedSegments(segments, fallbackSurface: fallbackText)
        self.fallbackText = fallbackText
        self.baseFont = baseFont
        self.rubyFont = rubyFont
        self.rubyColor = rubyColor
        self.textColor = textColor
        self.baseFontSize = baseFontSize
        self.baseFontWeight = baseFontWeight
        self.useMincho = useMincho
        self.rubySizeFactor = rubySizeFactor
        self.segmentSpacing = segmentSpacing
        self.lineSpacing = lineSpacing
        self.interactiveSpans = interactiveSpans
        self.selectedSpanRange = selectedSpanRange
        self.onTapToken = onTapToken
    }

    public init(
        surface: String,
        reading: String,
        baseFont: Font = .system(size: 32, weight: .semibold),
        rubyFont: Font = .caption,
        rubyColor: Color = KotoTheme.inkSecondary,
        textColor: Color = KotoTheme.inkPrimary,
        baseFontSize: CGFloat? = nil,
        baseFontWeight: Font.Weight = .semibold,
        useMincho: Bool = false,
        rubySizeFactor: CGFloat = 0.48,
        segmentSpacing: CGFloat = 1,
        lineSpacing: CGFloat = 4,
        interactiveSpans: [CoreTextRubyTokenSpan] = [],
        selectedSpanRange: NSRange? = nil,
        onTapToken: ((String) -> Void)? = nil
    ) {
        self.segments = FuriganaSegmenter.segment(surface: surface, reading: reading)
        self.fallbackText = surface
        self.baseFont = baseFont
        self.rubyFont = rubyFont
        self.rubyColor = rubyColor
        self.textColor = textColor
        self.baseFontSize = baseFontSize
        self.baseFontWeight = baseFontWeight
        self.useMincho = useMincho
        self.rubySizeFactor = rubySizeFactor
        self.segmentSpacing = segmentSpacing
        self.lineSpacing = lineSpacing
        self.interactiveSpans = interactiveSpans
        self.selectedSpanRange = selectedSpanRange
        self.onTapToken = onTapToken
    }

    private var hasAnyRuby: Bool {
        segments.contains { $0.reading != nil && !($0.reading ?? "").isEmpty }
    }

    private var resolvedPointSize: CGFloat {
        if let baseFontSize {
            return baseFontSize
        }
        switch baseFont {
        case .largeTitle: return 34
        case .title: return 28
        case .title2: return 22
        case .title3: return 20
        case .headline: return 17
        case .body: return 17
        case .callout: return 16
        case .subheadline: return 15
        case .footnote: return 13
        case .caption: return 12
        case .caption2: return 11
        default: return 18
        }
    }

    public var body: some View {
        let effectiveSegments = segments.isEmpty && !fallbackText.isEmpty
            ? [FuriganaSegment(text: fallbackText, reading: nil)]
            : segments

        if effectiveSegments.isEmpty || (!hasAnyRuby && interactiveSpans.isEmpty && selectedSpanRange == nil) {
            Text(effectiveSegments.isEmpty ? fallbackText : effectiveSegments.map(\.text).joined())
                .font(baseFont)
                .foregroundStyle(textColor)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            CoreTextRubyView(
                config: CoreTextRubyConfiguration(
                    segments: effectiveSegments,
                    baseFontSize: resolvedPointSize,
                    baseFontWeight: baseFontWeight,
                    useMincho: useMincho,
                    textColor: textColor,
                    rubyColor: rubyColor,
                    rubySizeFactor: rubySizeFactor,
                    lineSpacing: lineSpacing,
                    interactiveSpans: interactiveSpans,
                    selectedSpanRange: selectedSpanRange,
                    colorScheme: colorScheme,
                    dynamicTypeSize: dynamicTypeSize
                ),
                onTapToken: onTapToken
            )
            .accessibilityLabel(effectiveSegments.map(\.text).joined())
        }
    }
}
