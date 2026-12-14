import SwiftUI

/// Renders a Japanese sentence as tappable `NLTokenizer` word tokens that open a
/// quick-lookup popover on tap.
public struct InteractiveJapaneseText: View {
    public let text: String
    public var font: Font = .body.weight(.medium)
    public let onOpenEntry: (DictionarySelection) -> Void

    @State private var selectedToken: JapaneseSentenceToken?

    public init(
        text: String,
        font: Font = .body.weight(.medium),
        onOpenEntry: @escaping (DictionarySelection) -> Void
    ) {
        self.text = text
        self.font = font
        self.onOpenEntry = onOpenEntry
    }

    private var tokens: [JapaneseSentenceToken] {
        OCRService.tokenizeSentencePreservingOrder(text)
    }

    public var body: some View {
        FlowLayout(horizontalSpacing: 0, verticalSpacing: 4) {
            ForEach(tokens) { token in
                if token.isLookupEligible {
                    Button {
                        HapticService.selection()
                        selectedToken = token
                    } label: {
                        Text(token.text)
                            .font(font)
                            .padding(.horizontal, 1.5)
                            .padding(.vertical, 1)
                            .background(
                                selectedToken?.id == token.id
                                    ? Color.accentColor.opacity(0.22)
                                    : Color.accentColor.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .popover(
                        isPresented: Binding(
                            get: { selectedToken?.id == token.id },
                            set: { if !$0 { selectedToken = nil } }
                        )
                    ) {
                        QuickLookupPopoverView(query: token.text) { selection in
                            selectedToken = nil
                            onOpenEntry(selection)
                        }
                    }
                } else {
                    Text(token.text)
                        .font(font)
                        .foregroundStyle(.primary)
                }
            }
        }
    }
}
