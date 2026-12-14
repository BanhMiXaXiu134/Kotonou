import SwiftUI

public struct TranslationHistorySection: View {
    public let historyItems: [TranslationHistoryItem]
    public let onSelectItem: (TranslationHistoryItem) -> Void
    public let onDeleteItem: (TranslationHistoryItem) -> Void
    public let onRequestClearAll: () -> Void

    public init(
        historyItems: [TranslationHistoryItem],
        onSelectItem: @escaping (TranslationHistoryItem) -> Void,
        onDeleteItem: @escaping (TranslationHistoryItem) -> Void,
        onRequestClearAll: @escaping () -> Void
    ) {
        self.historyItems = historyItems
        self.onSelectItem = onSelectItem
        self.onDeleteItem = onDeleteItem
        self.onRequestClearAll = onRequestClearAll
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                DetailSectionHeader("Lịch sử dịch gần đây", systemImage: "clock")
                Button("Xoá tất cả") {
                    HapticService.selection()
                    onRequestClearAll()
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(KotoTheme.hanVietAccent)
                .buttonStyle(.plain)
            }

            VStack(spacing: 8) {
                ForEach(historyItems.prefix(15)) { item in
                    HStack(alignment: .center, spacing: 10) {
                        Button {
                            onSelectItem(item)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.sourceText)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(KotoTheme.inkPrimary)
                                    .lineLimit(1)
                                Text(item.translatedText)
                                    .font(.caption)
                                    .foregroundStyle(KotoTheme.inkSecondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            onDeleteItem(item)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(KotoTheme.inkTertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Xoá mục lịch sử này")
                    }
                    .padding(12)
                    .nintendoCard(cornerRadius: 14)
                    .contextMenu {
                        Button(role: .destructive) {
                            onDeleteItem(item)
                        } label: {
                            Label("Xoá mục này", systemImage: "trash")
                        }
                    }
                    .transition(.asymmetric(insertion: .opacity, removal: .move(edge: .trailing).combined(with: .opacity)))
                }
            }
        }
    }
}
