import SwiftUI

/// Compact Liquid Glass popover displayed when tapping a word inside a Japanese example sentence.
public struct QuickLookupPopoverView: View {
    public let query: String
    public let onOpenEntry: (DictionarySelection) -> Void

    @Environment(AppDependencies.self) private var dependencies
    @Environment(SpeechService.self) private var speechService
    @Environment(\.dismiss) private var dismiss

    @State private var matchedSelection: DictionarySelection?
    @State private var isLoading = true

    public init(query: String, onOpenEntry: @escaping (DictionarySelection) -> Void) {
        self.query = query
        self.onOpenEntry = onOpenEntry
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isLoading {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Đang tra \"\(query)\"...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            } else if let selection = matchedSelection {
                entryPreview(selection)
            } else {
                notFoundView
            }
        }
        .padding(14)
        .frame(minWidth: 250, maxWidth: 320, alignment: .leading)
        .task(id: query) {
            await performLookup()
        }
    }

    @ViewBuilder
    private func entryPreview(_ selection: DictionarySelection) -> some View {
        switch selection {
        case .vocab(let vocab):
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 8) {
                    FuriganaText(
                        segments: vocab.furiganaSegments,
                        fallbackText: vocab.headword,
                        baseFont: .title3.bold(),
                        rubyFont: .caption2,
                        rubyColor: KotoTheme.inkSecondary,
                        textColor: KotoTheme.inkPrimary,
                        baseFontSize: 20,
                        baseFontWeight: .bold
                    )
                    if let jlpt = vocab.jlptLabel {
                        JLPTBadge(label: jlpt)
                    }
                    Spacer()
                    speakButton(vocab.reading.isEmpty ? vocab.headword : vocab.reading)
                }

                Text(vocab.cleanMeaningsVi)
                    .font(.subheadline)
                    .lineLimit(3)

                openFullEntryButton(selection)
            }

        case .kanji(let kanji):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text(kanji.literal)
                        .font(.title.bold())
                        .frame(width: 42, height: 42)
                        .liquidGlassCard(cornerRadius: 10, tint: .accentColor)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(kanji.hanViet)
                                .font(.headline)
                                .foregroundStyle(Color.accentColor)
                            if let jlpt = kanji.jlptLabel {
                                JLPTBadge(label: jlpt)
                            }
                        }
                        if !kanji.onyomi.isEmpty || !kanji.kunyomi.isEmpty {
                            Text((kanji.onyomi + kanji.kunyomi).prefix(3).joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    speakButton(kanji.onyomi.first ?? kanji.kunyomi.first ?? kanji.literal)
                }

                Text(VocabEntry.stripEnglishMarker(kanji.meaningVi))
                    .font(.subheadline)
                    .lineLimit(2)

                openFullEntryButton(selection)
            }

        case .grammar(let grammar):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(grammar.pattern)
                        .font(.headline)
                    if let jlpt = grammar.jlptLabel {
                        JLPTBadge(label: jlpt)
                    }
                    Spacer()
                }
                Text(grammar.shortMeaningVi)
                    .font(.subheadline)
                openFullEntryButton(selection)
            }
        }
    }

    private var notFoundView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(query)
                    .font(.headline)
                Spacer()
                speakButton(query)
            }
            Text("Chưa có mục từ khớp trực tiếp trong bộ dữ liệu hiện tại.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func speakButton(_ text: String) -> some View {
        Button {
            speechService.speak(text)
        } label: {
            Image(systemName: "speaker.wave.2.fill")
                .font(.subheadline)
                .padding(7)
                .liquidGlassPill(tint: .accentColor, interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Nghe phát âm \(text)")
    }

    private func openFullEntryButton(_ selection: DictionarySelection) -> some View {
        Button {
            dismiss()
            onOpenEntry(selection)
        } label: {
            Label("Mở chi tiết", systemImage: "arrow.up.forward.square")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .liquidGlassPill(tint: .accentColor, interactive: true)
        }
        .buttonStyle(.plain)
    }

    private func performLookup() async {
        isLoading = true
        defer { isLoading = false }
        guard let db = dependencies.database else { return }

        if let vocab = try? await db.searchVocab(query: query, limit: 1).first {
            let sel = DictionarySelection.vocab(vocab)
            matchedSelection = sel
            dependencies.searchHistoryStore.recordSelection(sel)
            return
        }
        if let kanji = try? await db.searchKanji(query: query, limit: 1).first {
            let sel = DictionarySelection.kanji(kanji)
            matchedSelection = sel
            dependencies.searchHistoryStore.recordSelection(sel)
            return
        }
        matchedSelection = nil
    }
}
