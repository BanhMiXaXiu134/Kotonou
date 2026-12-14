import SwiftUI

public typealias InteractiveJapaneseTextView = InteractiveJapaneseText

/// Renders a Japanese sentence with optional toggleable Ruby Furigana (`ふりがな`),
/// 1-tap sentence audio, and tappable word tokens opening `QuickLookupPopoverView`.
public struct InteractiveJapaneseText: View {
    public let text: String
    public var font: Font = .body.weight(.medium)
    public var showsFuriganaToggle: Bool = false
    public let onOpenEntry: (DictionarySelection) -> Void

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("showFuriganaByDefault") private var showFuriganaByDefault: Bool = true
    @State private var showFurigana = false
    @State private var analyzedTokens: [AnalyzedSentenceToken] = []
    @State private var selectedQuery: String?

    public init(
        text: String,
        font: Font = .body.weight(.medium),
        showsFuriganaToggle: Bool = false,
        onOpenEntry: @escaping (DictionarySelection) -> Void
    ) {
        self.text = text
        self.font = font
        self.showsFuriganaToggle = showsFuriganaToggle
        self.onOpenEntry = onOpenEntry
    }

    private var plainTokens: [JapaneseSentenceToken] {
        OCRService.tokenizeSentencePreservingOrder(text)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showsFuriganaToggle {
                HStack(spacing: 8) {
                    Button {
                        HapticService.selection()
                        withAnimation(reduceMotion ? nil : Motion.glassMorph) {
                            showFurigana.toggle()
                        }
                    } label: {
                        Text("ふりがな")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(showFurigana ? KotoTheme.aizomeIndigo : KotoTheme.inkSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .liquidGlassPill(
                                tint: showFurigana ? KotoTheme.aizomeIndigo.opacity(0.20) : nil,
                                interactive: true
                            )
                    }
                    .buttonStyle(.tactile)

                    Spacer()
                }
            }

            FlowLayout(horizontalSpacing: 1, verticalSpacing: showFurigana ? 6 : 4) {
                if showFurigana && !analyzedTokens.isEmpty {
                    ForEach(analyzedTokens) { token in
                        if token.isLookupEligible {
                            tokenButton(query: token.surface) {
                                FuriganaText(
                                    segments: token.furiganaSegments,
                                    fallbackText: token.surface,
                                    baseFont: font,
                                    rubyFont: .system(size: 9.5, weight: .medium)
                                )
                            }
                        } else {
                            Text(token.surface)
                                .font(font)
                                .foregroundStyle(KotoTheme.inkPrimary)
                        }
                    }
                } else {
                    ForEach(plainTokens) { token in
                        if token.isLookupEligible {
                            tokenButton(query: token.text) {
                                Text(token.text)
                                    .font(font)
                            }
                        } else {
                            Text(token.text)
                                .font(font)
                                .foregroundStyle(KotoTheme.inkPrimary)
                        }
                    }
                }
            }
        }
        .onAppear {
            showFurigana = showsFuriganaToggle ? showFuriganaByDefault : false
        }
        .task(id: "\(text)-\(showFurigana)") {
            guard showFurigana, analyzedTokens.isEmpty else { return }
            analyzedTokens = await dependencies.sentenceTokenizerService.tokenize(text)
        }
    }

    private func tokenButton<Label: View>(query: String, @ViewBuilder label: () -> Label) -> some View {
        Button {
            HapticService.selection()
            selectedQuery = query
        } label: {
            label()
                .foregroundStyle(KotoTheme.inkPrimary)
                .padding(.horizontal, 2)
                .padding(.vertical, 1)
                .background(
                    selectedQuery == query
                        ? KotoTheme.aizomeIndigo.opacity(0.22)
                        : KotoTheme.aizomeIndigo.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .popover(
            isPresented: Binding(
                get: { selectedQuery == query },
                set: { if !$0 { selectedQuery = nil } }
            )
        ) {
            QuickLookupPopoverView(query: query) { selection in
                selectedQuery = nil
                onOpenEntry(selection)
            }
        }
    }
}
