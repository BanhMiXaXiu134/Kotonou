import SwiftUI

/// Calm idle discovery section showing study tier quick-jump grid and Spotlight vocabulary cards.
public struct SearchQuickToolsView: View {
    public let spotlightVocab: [VocabEntry]
    @Binding public var selection: DictionarySelection?
    public let savedVocabIDs: Set<Int64>
    public let notedEntryKeys: Set<String>
    public var onSelectJLPT: ((Int) -> Void)?
    public let onSelectEntry: (DictionarySelection) -> Void

    @AppStorage(KotoSettingsKeys.showJLPTBadges) private var showJLPTBadges: Bool = false

    public init(
        spotlightVocab: [VocabEntry],
        selection: Binding<DictionarySelection?>,
        savedVocabIDs: Set<Int64>,
        notedEntryKeys: Set<String>,
        onSelectJLPT: ((Int) -> Void)? = nil,
        onOpenHandwriting: (() -> Void)? = nil,
        onOpenOCR: (() -> Void)? = nil,
        onOpenVoice: (() -> Void)? = nil,
        onSelectEntry: @escaping (DictionarySelection) -> Void
    ) {
        self.spotlightVocab = spotlightVocab
        self._selection = selection
        self.savedVocabIDs = savedVocabIDs
        self.notedEntryKeys = notedEntryKeys
        self.onSelectJLPT = onSelectJLPT
        self.onSelectEntry = onSelectEntry
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                DetailSectionHeader("Khám phá theo cấp độ", systemImage: "books.vertical.fill")

                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5),
                    spacing: 8
                ) {
                    ForEach([5, 4, 3, 2, 1], id: \.self) { level in
                        let color = KotoTheme.jlptColor(for: level)
                        Button {
                            HapticService.selection()
                            onSelectJLPT?(level)
                        } label: {
                            Text(KotoTheme.studyTierShortLabel(for: level, showJLPT: showJLPTBadges))
                                .font(.system(size: showJLPTBadges ? 14 : 11, weight: .heavy, design: .rounded))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, 3)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.nintendoKeycap(
                            color: color,
                            foreground: .white,
                            cornerRadius: 12
                        ))
                    }
                }
            }

            if !spotlightVocab.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    DetailSectionHeader("Từ vựng tiêu điểm", systemImage: "sparkles")

                    LazyVStack(spacing: 0) {
                        ForEach(Array(spotlightVocab.enumerated()), id: \.element.id) { idx, entry in
                            let item = DictionarySelection.vocab(entry)
                            VocabResultRow(
                                entry: entry,
                                hanViet: entry.hanViet,
                                isSelected: selection == item,
                                isSaved: savedVocabIDs.contains(entry.id),
                                hasNote: notedEntryKeys.contains("vocab:\(entry.id)"),
                                compactSingleLine: true
                            )
                            .padding(.horizontal, 6)
                            .contentShape(Rectangle())
                            .onTapGesture { onSelectEntry(item) }

                            if idx < spotlightVocab.count - 1 {
                                Divider().overlay(KotoTheme.editorialSeparator)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                    .nintendoCard(cornerRadius: 16)
                }
            }
        }
    }
}
