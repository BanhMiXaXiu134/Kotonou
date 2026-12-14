import SwiftData
import SwiftUI

public struct NotebookDetailView: View {
    public let notebook: Notebook
    public var onSelectEntry: ((DictionarySelection) -> Void)?

    @Environment(\.modelContext) private var modelContext
    @Environment(AppDependencies.self) private var dependencies
    @State private var pushedSelection: DictionarySelection?

    public init(notebook: Notebook, onSelectEntry: ((DictionarySelection) -> Void)? = nil) {
        self.notebook = notebook
        self.onSelectEntry = onSelectEntry
    }

    public var body: some View {
        let items = notebook.itemList
        ScrollView {
            LazyVStack(spacing: 10) {
                if items.isEmpty {
                    ContentUnavailableView(
                        "Sổ tay trống",
                        systemImage: "bookmark",
                        description: Text("Mở một mục Từ vựng, Hán tự hoặc Ngữ pháp và nhấn Lưu để thêm vào đây.")
                    )
                    .padding(20)
                    .liquidGlassCard(cornerRadius: 18)
                    .padding(.top, 24)
                } else {
                    ForEach(items) { item in
                        Button {
                            Task {
                                await openItem(item)
                            }
                        } label: {
                            savedItemRow(item)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                modelContext.delete(item)
                                try? modelContext.save()
                                WidgetSummaryStore.syncFromContext(modelContext)
                            } label: {
                                Label("Xoá khỏi sổ tay", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .scrollContentBackground(.hidden)
        .background(LiquidGlassBackdrop())
        .navigationTitle(notebook.name)
        .navigationDestination(item: $pushedSelection) { selection in
            switch selection {
            case .vocab(let entry):
                VocabDetailView(
                    entry: entry,
                    onSelectKanji: { kanji in pushedSelection = .kanji(kanji) },
                    onSelectEntry: { next in pushedSelection = next }
                )
            case .kanji(let entry):
                KanjiDetailView(entry: entry) { vocab in
                    pushedSelection = .vocab(vocab)
                }
            case .grammar(let entry):
                GrammarDetailView(entry: entry) { next in
                    pushedSelection = next
                }
            }
        }
    }

    private func savedItemRow(_ item: SavedItem) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(item.headword)
                        .font(.headline)
                    if !item.reading.isEmpty && item.reading != item.headword {
                        Text(item.reading)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if !item.hanViet.isEmpty {
                        Text(item.hanViet)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                Text(item.meaningSummary)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 4) {
                Text(item.entryType.displayTitle)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .liquidGlassPill()

                if item.isDue() {
                    Text("Đến hạn")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(14)
        .liquidGlassCard(cornerRadius: 14, interactive: true)
    }

    private func openItem(_ item: SavedItem) async {
        guard let db = dependencies.database else { return }
        let resolved: DictionarySelection?
        switch item.entryType {
        case .vocab:
            resolved = try? await db.fetchVocab(id: item.entryID).map { .vocab($0) }
        case .kanji:
            resolved = try? await db.fetchKanji(id: item.entryID).map { .kanji($0) }
        case .grammar:
            resolved = try? await db.fetchGrammar(id: item.entryID).map { .grammar($0) }
        }
        guard let resolved else { return }
        if let onSelectEntry {
            onSelectEntry(resolved)
        } else {
            pushedSelection = resolved
        }
    }
}
