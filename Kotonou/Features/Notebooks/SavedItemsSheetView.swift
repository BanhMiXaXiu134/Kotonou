import SwiftData
import SwiftUI

/// Lightweight sheet displaying bookmarked words, Kanji, and grammar patterns
/// with search filtering, 1-tap navigation to entry detail, and per-item removal.
public struct SavedItemsSheetView: View {
    public var onSelectEntry: ((DictionarySelection) -> Void)?

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \SavedItem.createdAt, order: .reverse) private var savedItems: [SavedItem]

    @State private var filterText = ""
    @State private var selectedType: SavedEntryType? = nil
    @Namespace private var savedFilterNamespace

    public init(onSelectEntry: ((DictionarySelection) -> Void)? = nil) {
        self.onSelectEntry = onSelectEntry
    }

    private var filteredItems: [SavedItem] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return savedItems.filter { item in
            if let selectedType, item.entryType != selectedType {
                return false
            }
            if q.isEmpty { return true }
            return item.headword.lowercased().contains(q)
                || item.reading.lowercased().contains(q)
                || item.hanViet.lowercased().contains(q)
                || item.meaningSummary.lowercased().contains(q)
        }
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !savedItems.isEmpty {
                    filterHeader
                        .padding(.horizontal, KotoTheme.screenHorizontalPadding)
                        .padding(.vertical, 10)
                    Divider().overlay(KotoTheme.editorialSeparator)
                }

                if savedItems.isEmpty {
                    ContentUnavailableView(
                        "Chưa có từ đã lưu",
                        systemImage: "bookmark",
                        description: Text("Bấm nút Lưu ở trang chi tiết Từ vựng, Hán tự hoặc Ngữ pháp để ghi nhớ tại đây.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if filteredItems.isEmpty {
                    ContentUnavailableView(
                        "Không tìm thấy mục phù hợp",
                        systemImage: "magnifyingglass",
                        description: Text("Thử từ khoá khác hoặc bỏ bộ lọc loại từ.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(filteredItems) { item in
                            Button {
                                openItem(item)
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(item.entryType.displayTitle)
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(KotoTheme.aizomeIndigo)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(KotoTheme.aizomeSoftSurface, in: Capsule())

                                            Text(item.headword)
                                                .font(.headline.weight(.bold))
                                                .foregroundStyle(KotoTheme.inkPrimary)

                                            if !item.reading.isEmpty && item.reading != item.headword {
                                                Text(item.reading)
                                                    .font(.caption)
                                                    .foregroundStyle(KotoTheme.inkSecondary)
                                                    .lineLimit(1)
                                            }

                                            if !item.hanViet.isEmpty {
                                                HanVietBadge(item.hanViet)
                                            }
                                        }

                                        Text(VocabEntry.stripEnglishMarker(item.meaningSummary))
                                            .font(.subheadline)
                                            .foregroundStyle(KotoTheme.inkSecondary)
                                            .lineLimit(2)
                                    }
                                    Spacer(minLength: 4)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(KotoTheme.inkTertiary)
                                }
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    deleteItem(item)
                                } label: {
                                    Label("Xoá", systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                Button(role: .destructive) {
                                    deleteItem(item)
                                } label: {
                                    Label("Xoá khỏi mục đã lưu", systemImage: "trash")
                                }
                            }
                        }
                    }
                    #if os(iOS)
                    .listStyle(.insetGrouped)
                    #else
                    .listStyle(.inset)
                    #endif
                    .scrollContentBackground(.hidden)
                }
            }
            .background(KotoTheme.editorialCanvas.ignoresSafeArea())
            .navigationTitle("Từ đã lưu (\(savedItems.count))")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .searchable(text: $filterText, prompt: "Lọc theo từ, cách đọc, nghĩa...")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #endif
    }

    private var filterHeader: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            AdaptiveGlassContainer(spacing: 6) {
                HStack(spacing: 8) {
                    filterChip(title: "Tất cả", selected: selectedType == nil) {
                        withAnimation(reduceMotion ? nil : Motion.glassMorph) {
                            selectedType = nil
                        }
                    }
                    ForEach(SavedEntryType.allCases, id: \.self) { type in
                        filterChip(title: type.displayTitle, selected: selectedType == type) {
                            withAnimation(reduceMotion ? nil : Motion.glassMorph) {
                                selectedType = type
                            }
                        }
                    }
                }
                .padding(2)
            }
            .animation(reduceMotion ? nil : Motion.glassMorph, value: selectedType)
        }
    }

    private func filterChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            HapticService.selection()
            action()
        } label: {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(selected ? KotoTheme.aizomeIndigo : KotoTheme.inkSecondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background {
                    if selected {
                        Capsule()
                            .fill(Color.clear)
                            .liquidGlassCapsule(
                                tint: KotoTheme.aizomeIndigo.opacity(0.18),
                                interactive: true
                            )
                            .adaptiveGlassEffectID("savedFilter", in: savedFilterNamespace)
                    } else {
                        Capsule()
                            .fill(KotoTheme.editorialSurface.opacity(0.75))
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.tactile)
    }

    private func deleteItem(_ item: SavedItem) {
        HapticService.selection()
        modelContext.delete(item)
        try? modelContext.save()
        WidgetSummaryStore.syncFromContext(modelContext)
    }

    private func openItem(_ item: SavedItem) {
        guard let db = dependencies.database else { return }
        HapticService.selection()
        Task {
            let resolved: DictionarySelection?
            switch item.entryType {
            case .vocab:
                if let byID = try? await db.fetchVocab(id: item.entryID) {
                    resolved = .vocab(byID)
                } else if let fallback = try? await db.searchVocab(query: item.headword, limit: 1).first {
                    resolved = .vocab(fallback)
                } else {
                    resolved = nil
                }
            case .kanji:
                resolved = (try? await db.searchKanji(query: item.headword, limit: 1).first).map { .kanji($0) }
            case .grammar:
                if let byID = try? await db.fetchGrammar(id: item.entryID) {
                    resolved = .grammar(byID)
                } else if let fallback = try? await db.searchGrammar(query: item.headword, limit: 1).first {
                    resolved = .grammar(fallback)
                } else {
                    resolved = nil
                }
            }
            if let resolved {
                onSelectEntry?(resolved)
                dismiss()
            }
        }
    }
}
