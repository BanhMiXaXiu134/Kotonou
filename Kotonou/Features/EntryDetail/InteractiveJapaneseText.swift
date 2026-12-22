import SwiftUI

public typealias InteractiveJapaneseTextView = InteractiveJapaneseText

/// Renders a Japanese sentence as one continuous native Core Text (`CTRubyAnnotation`) text flow
/// with optional section-controlled or local Ruby Furigana (`ふりがな`) and tap-to-lookup word spans.
public struct InteractiveJapaneseText: View {
    public let text: String
    public var font: Font = .body.weight(.medium)
    public var baseFontSize: CGFloat? = nil
    public var baseFontWeight: Font.Weight = .medium
    public var highlightedSubstring: String? = nil
    public var precomputedFuriganaSegments: [FuriganaSegment] = []
    public var showsFuriganaToggle: Bool = false
    public var externalShowFurigana: Bool? = nil
    public let onOpenEntry: (DictionarySelection) -> Void

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("showFuriganaByDefault") private var showFuriganaByDefault: Bool = true
    @State private var localShowFurigana = false
    @State private var analyzedTokens: [AnalyzedSentenceToken] = []
    @State private var selectedQuery: String?

    public init(
        text: String,
        font: Font = .body.weight(.medium),
        baseFontSize: CGFloat? = nil,
        baseFontWeight: Font.Weight = .medium,
        highlightedSubstring: String? = nil,
        precomputedFuriganaSegments: [FuriganaSegment] = [],
        showsFuriganaToggle: Bool = false,
        externalShowFurigana: Bool? = nil,
        onOpenEntry: @escaping (DictionarySelection) -> Void
    ) {
        self.text = text
        self.font = font
        self.baseFontSize = baseFontSize
        self.baseFontWeight = baseFontWeight
        self.highlightedSubstring = highlightedSubstring
        self.precomputedFuriganaSegments = precomputedFuriganaSegments
        self.showsFuriganaToggle = showsFuriganaToggle
        self.externalShowFurigana = externalShowFurigana
        self.onOpenEntry = onOpenEntry
    }

    private var effectiveShowFurigana: Bool {
        externalShowFurigana ?? localShowFurigana
    }

    private var plainTokens: [JapaneseSentenceToken] {
        OCRService.tokenizeSentencePreservingOrder(text)
    }

    public nonisolated static func highlightRanges(in sentence: String, needle rawNeedle: String?) -> [NSRange] {
        guard let rawNeedle else { return [] }
        let cleaned = rawNeedle
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "〜", with: "")
            .replacingOccurrences(of: "～", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }

        let ns = sentence as NSString
        var ranges: [NSRange] = []
        var searchLocation = 0
        while searchLocation < ns.length {
            let found = ns.range(of: cleaned, options: [], range: NSRange(location: searchLocation, length: ns.length - searchLocation))
            guard found.location != NSNotFound else { break }
            ranges.append(found)
            searchLocation = found.location + max(1, found.length)
        }
        return ranges
    }

    private var resolvedContent: (segments: [FuriganaSegment], spans: [CoreTextRubyTokenSpan], selectedRange: NSRange?) {
        var flatSegments: [FuriganaSegment] = []
        var spans: [CoreTextRubyTokenSpan] = []
        var utf16Cursor = 0
        var selectedRange: NSRange?

        let showRuby = effectiveShowFurigana
        if showRuby && !precomputedFuriganaSegments.isEmpty {
            flatSegments = precomputedFuriganaSegments
            for token in plainTokens {
                let utf16Len = (token.text as NSString).length
                let range = NSRange(location: utf16Cursor, length: utf16Len)
                if token.isLookupEligible {
                    spans.append(CoreTextRubyTokenSpan(utf16Range: range, query: token.text))
                    if selectedQuery == token.text && selectedRange == nil {
                        selectedRange = range
                    }
                }
                utf16Cursor += utf16Len
            }
        } else if showRuby && !analyzedTokens.isEmpty {
            for token in analyzedTokens {
                let segs: [FuriganaSegment] = token.isLookupEligible
                    ? token.furiganaSegments
                    : [FuriganaSegment(text: token.surface, reading: nil)]
                let joined = segs.map(\.text).joined()
                let utf16Len = (joined as NSString).length
                let range = NSRange(location: utf16Cursor, length: utf16Len)

                if token.isLookupEligible {
                    spans.append(CoreTextRubyTokenSpan(utf16Range: range, query: token.surface))
                    if selectedQuery == token.surface && selectedRange == nil {
                        selectedRange = range
                    }
                }
                flatSegments.append(contentsOf: segs)
                utf16Cursor += utf16Len
            }
        } else {
            for token in plainTokens {
                let utf16Len = (token.text as NSString).length
                let range = NSRange(location: utf16Cursor, length: utf16Len)
                if token.isLookupEligible {
                    spans.append(CoreTextRubyTokenSpan(utf16Range: range, query: token.text))
                    if selectedQuery == token.text && selectedRange == nil {
                        selectedRange = range
                    }
                }
                flatSegments.append(FuriganaSegment(text: token.text, reading: nil))
                utf16Cursor += utf16Len
            }
        }

        // Preserve target-word / grammar highlight across BOTH showFurigana == true and false.
        let renderedString = flatSegments.map(\.text).joined()
        for hlRange in Self.highlightRanges(in: renderedString, needle: highlightedSubstring) {
            spans.append(
                CoreTextRubyTokenSpan(
                    utf16Range: hlRange,
                    query: "",
                    foregroundColor: KotoTheme.aizomeIndigo,
                    backgroundColor: KotoTheme.aizomeIndigo.opacity(0.14),
                    isUnderlined: true
                )
            )
        }

        return (flatSegments, spans, selectedRange)
    }

    public var body: some View {
        let content = resolvedContent
        let showRuby = effectiveShowFurigana

        VStack(alignment: .leading, spacing: 6) {
            if showsFuriganaToggle {
                HStack(spacing: 8) {
                    Button {
                        HapticService.selection()
                        withAnimation(reduceMotion ? nil : Motion.glassMorph) {
                            localShowFurigana.toggle()
                        }
                    } label: {
                        Text("ふりがな")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(localShowFurigana ? KotoTheme.aizomeIndigo : KotoTheme.inkSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .liquidGlassPill(
                                tint: localShowFurigana ? KotoTheme.aizomeIndigo.opacity(0.20) : nil,
                                interactive: true
                            )
                    }
                    .buttonStyle(.tactile)

                    Spacer()
                }
            }

            FuriganaText(
                segments: content.segments,
                fallbackText: text,
                baseFont: font,
                rubyColor: KotoTheme.inkSecondary,
                textColor: KotoTheme.inkPrimary,
                baseFontSize: baseFontSize,
                baseFontWeight: baseFontWeight,
                lineSpacing: showRuby ? 5 : 4,
                interactiveSpans: content.spans,
                selectedSpanRange: content.selectedRange,
                onTapToken: { query in
                    HapticService.selection()
                    selectedQuery = query
                }
            )
            .popover(
                isPresented: Binding(
                    get: { selectedQuery != nil },
                    set: { if !$0 { selectedQuery = nil } }
                )
            ) {
                if let query = selectedQuery {
                    QuickLookupPopoverView(query: query) { selection in
                        selectedQuery = nil
                        onOpenEntry(selection)
                    }
                }
            }
        }
        .onAppear {
            if externalShowFurigana == nil {
                localShowFurigana = showsFuriganaToggle ? showFuriganaByDefault : false
            }
        }
        .task(id: "\(text)-\(showRuby)") {
            guard showRuby, precomputedFuriganaSegments.isEmpty, analyzedTokens.isEmpty else { return }
            analyzedTokens = await dependencies.sentenceTokenizerService.tokenize(text)
        }
    }
}
