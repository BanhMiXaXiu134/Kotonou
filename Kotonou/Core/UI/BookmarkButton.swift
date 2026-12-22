import SwiftData
import SwiftUI

/// Payload describing an entry that can be saved into a SwiftData `Notebook`.
public struct BookmarkPayload: Sendable {
    public let entryType: SavedEntryType
    public let entryID: Int64
    public let headword: String
    public let reading: String
    public let hanViet: String
    public let meaningSummary: String

    public init(
        entryType: SavedEntryType,
        entryID: Int64,
        headword: String,
        reading: String = "",
        hanViet: String = "",
        meaningSummary: String
    ) {
        self.entryType = entryType
        self.entryID = entryID
        self.headword = headword
        self.reading = reading
        self.hanViet = hanViet
        self.meaningSummary = meaningSummary
    }
}

/// Reusable Liquid Glass bookmark menu allowing users to save/remove an entry across notebooks.
public struct BookmarkButton: View {
    public let payload: BookmarkPayload
    public var compactStyle: Bool = false

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Notebook.createdAt, order: .forward) private var notebooks: [Notebook]
    @Query private var savedItems: [SavedItem]

    @State private var isShowingNewNotebookAlert = false
    @State private var newNotebookName = ""

    public init(payload: BookmarkPayload, compactStyle: Bool = false) {
        self.payload = payload
        self.compactStyle = compactStyle
        let rawType = payload.entryType.rawValue
        let targetID = payload.entryID
        self._savedItems = Query(
            filter: #Predicate<SavedItem> { item in
                item.entryTypeRaw == rawType && item.entryID == targetID
            }
        )
    }

    private var isSaved: Bool {
        !savedItems.isEmpty
    }

    public var body: some View {
        Menu {
            if notebooks.isEmpty {
                Button("Lưu vào Yêu thích") {
                    UserDataStore.ensureDefaultNotebookIfNeeded(in: modelContext)
                    if let first = fetchFirstNotebook() {
                        toggleSave(in: first)
                    }
                }
            } else {
                ForEach(notebooks) { notebook in
                    let savedInNotebook = savedItems.contains { $0.notebook?.id == notebook.id }
                    Button {
                        toggleSave(in: notebook)
                    } label: {
                        Label(
                            notebook.name,
                            systemImage: savedInNotebook ? "checkmark.circle.fill" : notebook.icon
                        )
                    }
                }
            }

            Divider()

            Button {
                newNotebookName = ""
                isShowingNewNotebookAlert = true
            } label: {
                Label("Tạo sổ tay mới...", systemImage: "folder.badge.plus")
            }
        } label: {
            if compactStyle {
                HStack(spacing: 5) {
                    Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                        .font(.subheadline.weight(.semibold))
                        .symbolEffect(.bounce, value: isSaved)
                    Text(isSaved ? "Đã lưu" : "Lưu")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(isSaved ? KotoTheme.aizomeIndigo : KotoTheme.inkPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(Capsule())
            } else {
                Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                    .font(.title3)
                    .symbolEffect(.bounce, value: isSaved)
                    .foregroundStyle(isSaved ? Color.accentColor : Color.primary)
                    .padding(10)
                    .liquidGlassPill(tint: isSaved ? .accentColor : nil, interactive: true)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isSaved ? "Đã lưu vào sổ tay" : "Lưu vào sổ tay")
        .alert("Tạo sổ tay mới", isPresented: $isShowingNewNotebookAlert) {
            TextField("Tên sổ tay (vd: Giao tiếp hằng ngày)", text: $newNotebookName)
            Button("Huỷ", role: .cancel) {}
            Button("Tạo & Lưu") {
                let trimmed = newNotebookName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                let notebook = Notebook(name: trimmed, icon: "folder.fill")
                modelContext.insert(notebook)
                toggleSave(in: notebook)
            }
        }
    }

    private func toggleSave(in notebook: Notebook) {
        if let existing = savedItems.first(where: { $0.notebook?.id == notebook.id }) {
            HapticService.selection()
            modelContext.delete(existing)
            dependencies.islandToastManager.show("Đã bỏ lưu", icon: "bookmark.slash", accent: .neutral)
        } else {
            HapticService.impact(.medium)
            let item = SavedItem(
                entryType: payload.entryType,
                entryID: payload.entryID,
                headword: payload.headword,
                reading: payload.reading,
                hanViet: payload.hanViet,
                meaningSummary: payload.meaningSummary,
                notebook: notebook
            )
            modelContext.insert(item)
            StudyStampStore.shared.recordStudyToday()
            dependencies.islandToastManager.show("Đã lưu", icon: "bookmark.fill", accent: .success)
        }
        try? modelContext.save()
        WidgetSummaryStore.syncFromContext(modelContext)
    }

    private func fetchFirstNotebook() -> Notebook? {
        let descriptor = FetchDescriptor<Notebook>(sortBy: [SortDescriptor(\Notebook.createdAt)])
        return try? modelContext.fetch(descriptor).first
    }
}
