#if os(macOS)
import AppKit
import SwiftUI

public struct MacMenuBarLookupView: View {
    @Environment(AppDependencies.self) private var dependencies
    @Environment(SpeechService.self) private var speechService
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var vocabResults: [VocabEntry] = []
    @State private var kanjiResults: [KanjiEntry] = []
    @State private var searchTask: Task<Void, Never>?
    @FocusState private var isSearchFocused: Bool

    public init() {}

    public var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Tra nhanh (⌘⇧J)...", text: $query)
                    .textFieldStyle(.plain)
                    .focused($isSearchFocused)

                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .liquidGlassBar(cornerRadius: 10)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if !kanjiResults.isEmpty {
                        Text("Hán tự")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        ForEach(kanjiResults.prefix(3)) { kanji in
                            kanjiQuickRow(kanji)
                        }
                    }

                    if !vocabResults.isEmpty {
                        Text("Từ vựng")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, kanjiResults.isEmpty ? 0 : 4)

                        ForEach(vocabResults.prefix(8)) { vocab in
                            vocabQuickRow(vocab)
                        }
                    }

                    if vocabResults.isEmpty && kanjiResults.isEmpty && !query.isEmpty {
                        ContentUnavailableView(
                            "Không có kết quả",
                            systemImage: "magnifyingglass",
                            description: Text("Thử Kanji, Kana, Romaji hoặc Tiếng Việt.")
                        )
                        .padding(.top, 24)
                    }
                }
                .padding(.vertical, 4)
            }

            Divider()

            HStack {
                Text("⌘⇧J để ẩn/hiện nhanh")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Mở cửa sổ chính") {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "main")
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 380, height: 440)
        .background(LiquidGlassBackdrop())
        .onAppear {
            isSearchFocused = true
            runSearch(query)
        }
        .onChange(of: query) { _, newValue in
            scheduleSearch(newValue)
        }
    }

    private func vocabQuickRow(_ entry: VocabEntry) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.headword)
                        .font(.headline)
                        .foregroundStyle(KotoTheme.inkPrimary)
                    if entry.headword != entry.reading {
                        Text(entry.reading)
                            .font(.caption)
                            .foregroundStyle(KotoTheme.inkSecondary)
                    }
                    if !entry.hanViet.isEmpty {
                        HanVietBadge(entry.hanViet)
                    }
                    if let jlpt = entry.jlptLabel {
                        JLPTBadge(label: jlpt)
                    }
                }
                Text(entry.primaryGlossVi)
                    .font(.subheadline)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                speechService.speakVocab(entry)
            } label: {
                let speaking = speechService.isSpeaking(entry.reading.isEmpty ? entry.headword : entry.reading)
                Image(systemName: speaking ? "speaker.wave.3.fill" : "speaker.wave.2")
                    .foregroundStyle(KotoTheme.aizomeIndigo)
            }
            .buttonStyle(.borderless)
            .help("Nghe phát âm")

            Button {
                openInMainApp(.vocab(entry))
            } label: {
                Image(systemName: "arrow.up.forward.app")
            }
            .buttonStyle(.borderless)
            .help("Mở chi tiết trong cửa sổ chính")
        }
        .padding(10)
        .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 0.6)
        )
    }

    private func kanjiQuickRow(_ entry: KanjiEntry) -> some View {
        HStack(spacing: 10) {
            Text(entry.literal)
                .font(.title2.weight(.semibold))
                .foregroundStyle(KotoTheme.aizomeIndigo)
                .frame(width: 38, height: 38)
                .background(KotoTheme.aizomeSoftSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                HanVietBadge(entry.hanViet)
                Text(entry.meaningVi)
                    .font(.caption)
                    .foregroundStyle(KotoTheme.inkSecondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                openInMainApp(.kanji(entry))
            } label: {
                Image(systemName: "arrow.up.forward.app")
            }
            .buttonStyle(.borderless)
            .help("Mở chi tiết Hán tự")
        }
        .padding(10)
        .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 0.6)
        )
    }

    private func openInMainApp(_ selection: DictionarySelection) {
        dependencies.pendingSelection = selection
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
        dismiss()
    }

    private func scheduleSearch(_ text: String) {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            runSearch(text)
        }
    }

    private func runSearch(_ text: String) {
        guard let db = dependencies.database else { return }
        Task {
            async let vocab = (try? db.searchVocab(query: text, limit: 8)) ?? []
            async let kanji = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? []
                : ((try? db.searchKanji(query: text, limit: 4)) ?? [])
            vocabResults = await vocab
            kanjiResults = await kanji
        }
    }
}
#endif
