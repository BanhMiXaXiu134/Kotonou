import SwiftData
import SwiftUI

public struct NotebooksView: View {
    public var onSelectEntry: ((DictionarySelection) -> Void)?

    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Notebook.createdAt, order: .forward) private var notebooks: [Notebook]

    @State private var isPresentingCreate = false
    @State private var renamingNotebook: Notebook?
    @State private var draftName = ""
    @State private var draftIcon = "folder.fill"

    private let iconOptions = [
        "folder.fill", "heart.fill", "star.fill",
        "book.fill", "graduationcap.fill", "bookmark.fill"
    ]

    public init(onSelectEntry: ((DictionarySelection) -> Void)? = nil) {
        self.onSelectEntry = onSelectEntry
    }

    public var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                if notebooks.isEmpty {
                    ContentUnavailableView(
                        "Chưa có sổ tay",
                        systemImage: "folder.badge.plus",
                        description: Text("Tạo sổ tay để lưu từ vựng, Hán tự và ngữ pháp.")
                    )
                    .padding(20)
                    .liquidGlassCard(cornerRadius: 18)
                    .padding(.top, 24)
                } else {
                    ForEach(notebooks) { notebook in
                        notebookLink(for: notebook)
                    }
                }
            }
            .padding(16)
        }
        .scrollContentBackground(.hidden)
        .background(LiquidGlassBackdrop())
        .navigationTitle("Sổ tay")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    draftName = ""
                    draftIcon = "folder.fill"
                    isPresentingCreate = true
                } label: {
                    Label("Tạo sổ tay", systemImage: "folder.badge.plus")
                }
            }
        }
        .sheet(isPresented: $isPresentingCreate) {
            createNotebookSheet
        }
        .alert("Đổi tên sổ tay", isPresented: Binding(
            get: { renamingNotebook != nil },
            set: { if !$0 { renamingNotebook = nil } }
        )) {
            TextField("Tên sổ tay", text: $draftName)
            Button("Huỷ", role: .cancel) { renamingNotebook = nil }
            Button("Lưu") {
                if let notebook = renamingNotebook {
                    let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        notebook.name = trimmed
                        try? modelContext.save()
                    }
                }
                renamingNotebook = nil
            }
        }
    }

    private func notebookLink(for notebook: Notebook) -> some View {
        NavigationLink {
            NotebookDetailView(notebook: notebook, onSelectEntry: onSelectEntry)
        } label: {
            notebookRow(notebook)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                renamingNotebook = notebook
                draftName = notebook.name
            } label: {
                Label("Đổi tên", systemImage: "pencil")
            }
            Button(role: .destructive) {
                modelContext.delete(notebook)
                try? modelContext.save()
                WidgetSummaryStore.syncFromContext(modelContext)
            } label: {
                Label("Xoá sổ tay", systemImage: "trash")
            }
        }
    }

    private func notebookRow(_ notebook: Notebook) -> some View {
        let items = notebook.itemList
        let dueCount = items.filter { $0.isDue() }.count

        return HStack(spacing: 14) {
            Image(systemName: notebook.icon)
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .frame(width: 44, height: 44)
                .liquidGlassPill(tint: .accentColor)

            VStack(alignment: .leading, spacing: 4) {
                Text(notebook.name)
                    .font(.headline)
                Text("\(items.count) mục đã lưu")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if dueCount > 0 {
                Text("\(dueCount) cần ôn")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .foregroundStyle(.orange)
                    .liquidGlassPill(tint: .orange)
            }

            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .liquidGlassCard(cornerRadius: 16, interactive: true)
    }

    private var createNotebookSheet: some View {
        NavigationStack {
            Form {
                Section("Thông tin sổ tay") {
                    TextField("Tên sổ tay (vd: JLPT N4)", text: $draftName)
                }
                Section("Biểu tượng") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 48))], spacing: 12) {
                        ForEach(iconOptions, id: \.self) { icon in
                            Button {
                                draftIcon = icon
                            } label: {
                                Image(systemName: icon)
                                    .font(.title3)
                                    .frame(width: 44, height: 44)
                                    .foregroundStyle(draftIcon == icon ? Color.accentColor : Color.primary)
                                    .liquidGlassPill(tint: draftIcon == icon ? .accentColor : nil, interactive: true)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
            .navigationTitle("Tạo sổ tay mới")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Huỷ") { isPresentingCreate = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Tạo") {
                        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        modelContext.insert(Notebook(name: trimmed, icon: draftIcon))
                        try? modelContext.save()
                        isPresentingCreate = false
                    }
                    .disabled(draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 360, minHeight: 280)
        #endif
    }
}
