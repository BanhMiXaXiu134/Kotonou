import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Coordinates row action execution cleanly while guaranteeing swipe/copy/pin/delete
/// actions never trigger unintended navigation.
@MainActor
public struct HistoryActionExecutor {
    public static func open(
        entry: SearchHistoryEntry,
        isPerformingSwipeAction: Bool = false,
        onSearchQuery: ((String) -> Void)?,
        onOpenEntry: ((SearchHistoryEntry) -> Void)?
    ) -> Bool {
        guard !isPerformingSwipeAction else { return false }
        if entry.kind == .query {
            onSearchQuery?(entry.title)
        } else {
            onOpenEntry?(entry)
        }
        return true
    }
}

/// Dedicated v1.1 Search History view backed by native lazy SwiftUI `List` `.swipeActions`,
/// inline keyword search, morphing category pills, sort/cleanup menu, and crisp card rows.
public struct SearchHistorySectionView: View {
    public let store: SearchHistoryStore
    public var showsTitleHeader: Bool = true
    public var onOpenHistoryEntry: ((SearchHistoryEntry) -> Void)?
    public var onSearchHistoryQuery: ((String) -> Void)?
    public var onClearHistory: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var historyFilter: HistoryCategoryFilter = .all
    @State private var sortOrder: HistorySortOrder = .newest
    @State private var historySearchText: String = ""
    @State private var isSearchExpanded: Bool = false
    @State private var isConfirmingClearAll: Bool = false
    @State private var cachedSections: [(bucket: HistoryDateBucket, entries: [SearchHistoryEntry])] = []
    @State private var cachedCategoryCounts: [HistoryCategoryFilter: Int] = [:]
    @State private var copiedToastEntryID: String?
    @FocusState private var isHistorySearchFocused: Bool
    @Namespace private var historyFilterNamespace

    public init(
        store: SearchHistoryStore,
        showsTitleHeader: Bool = true,
        onOpenHistoryEntry: ((SearchHistoryEntry) -> Void)? = nil,
        onSearchHistoryQuery: ((String) -> Void)? = nil,
        onClearHistory: (() -> Void)? = nil
    ) {
        self.store = store
        self.showsTitleHeader = showsTitleHeader
        self.onOpenHistoryEntry = onOpenHistoryEntry
        self.onSearchHistoryQuery = onSearchHistoryQuery
        self.onClearHistory = onClearHistory
    }

    public var body: some View {
        let sections = cachedSections

        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                headerRow

                if isSearchExpanded {
                    inlineHistorySearchField
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                if store.entries.count >= 2 {
                    categoryFilterBar
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 10)

            if sections.isEmpty {
                emptyFilterState
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                Spacer(minLength: 0)
            } else {
                List {
                    ForEach(sections, id: \.bucket) { section in
                        Section {
                            ForEach(section.entries) { entry in
                                historyRow(entry)
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                            }
                        } header: {
                            bucketHeader(section.bucket, count: section.entries.count)
                                .padding(.horizontal, 4)
                                .padding(.top, 4)
                                .padding(.bottom, 2)
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .adaptiveSoftScrollEdgeEffect()
            }
        }
        .onAppear {
            recomputeHistoryData()
        }
        .onChange(of: store.entries) { _, _ in
            recomputeHistoryData()
        }
        .onChange(of: historyFilter) { _, _ in
            recomputeHistoryData()
        }
        .onChange(of: historySearchText) { _, _ in
            recomputeHistoryData()
        }
        .onChange(of: sortOrder) { _, _ in
            recomputeHistoryData()
        }
        .confirmationDialog(
            "Xoá toàn bộ lịch sử tra cứu?",
            isPresented: $isConfirmingClearAll,
            titleVisibility: .visible
        ) {
            Button("Xoá lịch sử", role: .destructive) {
                HapticService.selection()
                withAnimation(reduceMotion ? .easeOut(duration: 0.16) : Motion.safariSnappy) {
                    store.clearAll()
                    onClearHistory?()
                }
            }
            Button("Huỷ", role: .cancel) {}
        }
    }

    // MARK: - Native List Row + SwipeActions

    private func historyRow(_ entry: SearchHistoryEntry) -> some View {
        HistoryRowCard(
            entry: entry,
            badgeColor: historyBadgeColor(for: entry.kind),
            didCopy: copiedToastEntryID == entry.id,
            onOpen: {
                HapticService.selection()
                _ = HistoryActionExecutor.open(
                    entry: entry,
                    onSearchQuery: onSearchHistoryQuery,
                    onOpenEntry: onOpenHistoryEntry
                )
            },
            onTogglePin: { togglePin(entry) },
            onCopy: { copyEntryTitle(entry) },
            onDelete: { deleteEntry(entry) }
        )
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                deleteEntry(entry)
            } label: {
                Label("Xoá", systemImage: "trash")
            }

            Button {
                copyEntryTitle(entry)
            } label: {
                Label("Chép", systemImage: "doc.on.doc")
            }
            .tint(KotoTheme.grammarTeal)

            Button {
                togglePin(entry)
            } label: {
                Label(entry.isPinned ? "Bỏ ghim" : "Ghim", systemImage: entry.isPinned ? "pin.slash" : "pin")
            }
            .tint(KotoTheme.aizomeIndigo)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                togglePin(entry)
            } label: {
                Label(entry.isPinned ? "Bỏ ghim" : "Ghim", systemImage: entry.isPinned ? "pin.slash" : "pin")
            }
            .tint(KotoTheme.aizomeIndigo)
        }
        .contextMenu {
            Button {
                togglePin(entry)
            } label: {
                Label(
                    entry.isPinned ? "Bỏ ghim" : "Ghim lên đầu",
                    systemImage: entry.isPinned ? "pin.slash" : "pin"
                )
            }

            Button {
                copyEntryTitle(entry)
            } label: {
                Label("Sao chép từ", systemImage: "doc.on.doc")
            }

            Button {
                HapticService.selection()
                onSearchHistoryQuery?(entry.title)
            } label: {
                Label("Tìm lại từ này", systemImage: "magnifyingglass")
            }

            Divider()

            Button(role: .destructive) {
                deleteEntry(entry)
            } label: {
                Label("Xoá khỏi lịch sử", systemImage: "trash")
            }
        }
    }

    // MARK: - Header & Inline Search

    private var headerRow: some View {
        HStack(spacing: 8) {
            if showsTitleHeader {
                DetailSectionHeader("Lịch sử tra cứu", systemImage: "clock.arrow.circlepath")

                Text("\(store.entries.count)")
                    .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(KotoTheme.aizomeSoftSurface, in: Capsule())
            } else {
                Text("\(store.entries.count) mục đã lưu")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(KotoTheme.aizomeSoftSurface, in: Capsule())
            }

            Spacer()

            Button {
                HapticService.selection()
                withAnimation(reduceMotion ? .easeOut(duration: 0.16) : Motion.safariSnappy) {
                    isSearchExpanded.toggle()
                    if isSearchExpanded {
                        isHistorySearchFocused = true
                    } else {
                        historySearchText = ""
                        isHistorySearchFocused = false
                    }
                }
            } label: {
                Image(systemName: isSearchExpanded ? "xmark" : "magnifyingglass")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(isSearchExpanded ? KotoTheme.hanVietAccent : KotoTheme.aizomeIndigo)
                    .frame(width: 28, height: 28)
                    .liquidGlassCircle(
                        tint: isSearchExpanded ? KotoTheme.hanVietAccent.opacity(0.14) : KotoTheme.aizomeIndigo.opacity(0.12),
                        interactive: true
                    )
            }
            .buttonStyle(.tactile)
            .accessibilityLabel(isSearchExpanded ? "Đóng tìm lịch sử" : "Tìm trong lịch sử")

            Menu {
                Section("Sắp xếp") {
                    ForEach(HistorySortOrder.allCases) { order in
                        Button {
                            HapticService.selection()
                            withAnimation(reduceMotion ? .easeOut(duration: 0.16) : Motion.safariSnappy) {
                                sortOrder = order
                            }
                        } label: {
                            Label(
                                order.rawValue,
                                systemImage: sortOrder == order ? "checkmark" : "arrow.up.arrow.down"
                            )
                        }
                    }
                }

                Divider()

                let hasUnpinned = store.entries.contains { !$0.isPinned }
                Button(role: .destructive) {
                    HapticService.selection()
                    withAnimation(reduceMotion ? .easeOut(duration: 0.16) : Motion.safariSnappy) {
                        store.clearUnpinned()
                    }
                } label: {
                    Label("Xoá mục chưa ghim", systemImage: "pin.slash")
                }
                .disabled(!hasUnpinned)

                Button(role: .destructive) {
                    HapticService.selection()
                    isConfirmingClearAll = true
                } label: {
                    Label("Xoá toàn bộ lịch sử", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(KotoTheme.inkSecondary)
                    .frame(width: 28, height: 28)
                    .liquidGlassCircle(interactive: true)
            }
            .buttonStyle(.tactile)
            .accessibilityLabel("Tuỳ chọn lịch sử")
        }
    }

    private var inlineHistorySearchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.caption.weight(.semibold))
                .foregroundStyle(KotoTheme.aizomeIndigo)

            TextField("Lọc lịch sử (Kanji, Kana, Romaji, Việt)...", text: $historySearchText)
                .font(.subheadline)
                .foregroundStyle(KotoTheme.inkPrimary)
                .textFieldStyle(.plain)
                .autocorrectionDisabled(true)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .focused($isHistorySearchFocused)

            if !historySearchText.isEmpty {
                Button {
                    HapticService.selection()
                    withAnimation(reduceMotion ? .easeOut(duration: 0.16) : Motion.safariSnappy) {
                        historySearchText = ""
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(KotoTheme.inkTertiary)
                }
                .buttonStyle(.plain)
                .transition(.scale(scale: 0.75).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .liquidGlassCapsule(interactive: false)
    }

    // MARK: - Morphing Category Chips

    private var categoryFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            AdaptiveGlassContainer(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(HistoryCategoryFilter.allCases) { category in
                        let isSelected = historyFilter == category
                        let count = cachedCategoryCounts[category] ?? 0
                        Button {
                            HapticService.selection()
                            withAnimation(reduceMotion ? .easeOut(duration: 0.16) : Motion.safariSnappy) {
                                historyFilter = category
                            }
                        } label: {
                            HStack(spacing: 4) {
                                if category == .pinned {
                                    Image(systemName: "pin.fill")
                                        .font(.system(size: 9, weight: .bold))
                                }
                                Text(category.rawValue)
                                    .font(.caption.weight(isSelected ? .bold : .semibold))
                                    .lineLimit(1)
                                if category != .all && count > 0 {
                                    Text("\(count)")
                                        .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                                        .contentTransition(.numericText())
                                        .opacity(0.85)
                                }
                            }
                            .foregroundStyle(isSelected ? KotoTheme.aizomeIndigo : KotoTheme.inkSecondary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(Color.clear)
                                        .liquidGlassCapsule(
                                            tint: KotoTheme.aizomeIndigo.opacity(0.18),
                                            interactive: true
                                        )
                                        .matchedGeometryEffect(id: "historyCategoryPill", in: historyFilterNamespace)
                                        .adaptiveGlassEffectID("historyCategory", in: historyFilterNamespace)
                                        .adaptiveGlassTransitionMatchedGeometry()
                                } else {
                                    Capsule()
                                        .fill(KotoTheme.editorialSurface.opacity(0.75))
                                }
                            }
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.tactile)
                    }
                }
                .padding(2)
            }
            .animation(reduceMotion ? .easeOut(duration: 0.16) : Motion.safariSnappy, value: historyFilter)
        }
    }

    private func bucketHeader(_ bucket: HistoryDateBucket, count: Int) -> some View {
        HStack(spacing: 5) {
            if bucket == .pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(KotoTheme.hanVietAccent)
            }
            Text(bucket.rawValue)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(bucket == .pinned ? KotoTheme.hanVietAccent : KotoTheme.inkSecondary)

            Text("· \(count)")
                .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(KotoTheme.inkTertiary)
        }
    }

    private var emptyFilterState: some View {
        let message: String
        if !historySearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            message = "Không có mục lịch sử khớp với \"\(historySearchText)\"."
        } else {
            message = "Chưa có mục \(historyFilter.rawValue.lowercased()) trong lịch sử."
        }
        return Text(message)
            .font(.caption.weight(.medium))
            .foregroundStyle(KotoTheme.inkTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .nintendoCard(cornerRadius: 14)
    }

    private func togglePin(_ entry: SearchHistoryEntry) {
        HapticService.selection()
        withAnimation(reduceMotion ? .easeOut(duration: 0.16) : Motion.safariSnappy) {
            store.togglePin(id: entry.id)
        }
    }

    private func deleteEntry(_ entry: SearchHistoryEntry) {
        HapticService.selection()
        withAnimation(reduceMotion ? .easeOut(duration: 0.16) : Motion.safariSnappy) {
            store.delete(id: entry.id)
        }
    }

    private func copyEntryTitle(_ entry: SearchHistoryEntry) {
        HapticService.selection()
        ClipboardHelper.copy(entry.title)
        copiedToastEntryID = entry.id
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            if copiedToastEntryID == entry.id {
                copiedToastEntryID = nil
            }
        }
    }

    private func recomputeHistoryData() {
        cachedSections = store.groupedSections(
            category: historyFilter,
            searchText: historySearchText,
            sortOrder: sortOrder
        )
        var counts: [HistoryCategoryFilter: Int] = [:]
        for category in HistoryCategoryFilter.allCases where category != .all {
            counts[category] = store.filteredEntries(category: category, searchText: historySearchText).count
        }
        cachedCategoryCounts = counts
    }

    private func historyBadgeColor(for kind: HistoryEntryKind) -> Color {
        switch kind {
        case .vocab: return KotoTheme.aizomeIndigo
        case .kanji: return KotoTheme.hanVietAccent
        case .grammar: return KotoTheme.grammarTeal
        case .query: return KotoTheme.inkTertiary
        }
    }
}

// MARK: - Two-Tier Non-Truncated Row Card

private struct HistoryRowCard: View {
    let entry: SearchHistoryEntry
    let badgeColor: Color
    let didCopy: Bool
    let onOpen: () -> Void
    let onTogglePin: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.title)
                            .font(.system(size: 16.5, weight: .bold))
                            .foregroundStyle(KotoTheme.inkPrimary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if hasReadingOrBadges {
                            FlowLayout(horizontalSpacing: 6, verticalSpacing: 4) {
                                if let reading = entry.reading, !reading.isEmpty {
                                    Text(reading)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(KotoTheme.inkSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                if let hv = entry.hanViet, !hv.isEmpty {
                                    HanVietBadge(hv)
                                }
                                if let lvl = entry.jlptLevel {
                                    JLPTBadge(label: "N\(lvl)")
                                }
                            }
                        }
                    }
                    .layoutPriority(1)

                    HStack(spacing: 5) {
                        if didCopy {
                            Text("Đã chép")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(KotoTheme.jlptColor(for: 5))
                                .transition(.opacity)
                        }

                        if entry.isPinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(KotoTheme.hanVietAccent)
                        }

                        Text(entry.kind.shortBadge)
                            .font(.system(size: 10, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(badgeColor, in: Capsule())
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }

                if let meaning = entry.meaning, !meaning.isEmpty {
                    Text(VocabEntry.cleanCompactGloss(meaning))
                        .font(.caption)
                        .foregroundStyle(KotoTheme.inkSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Text(entry.formattedTrackedDate())
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(KotoTheme.inkTertiary)

                    if entry.hasDistinctFirstTrackedDay {
                        Text("· Đầu: \(entry.formattedFirstTrackedDate())")
                            .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                            .foregroundStyle(KotoTheme.inkTertiary)
                    }

                    if entry.lookupCount > 1 {
                        Text("×\(entry.lookupCount)")
                            .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(KotoTheme.aizomeSoftSurface, in: Capsule())
                    }

                    Spacer(minLength: 4)

                    #if os(macOS)
                    if isHovered {
                        HStack(spacing: 4) {
                            hoverIconButton(entry.isPinned ? "pin.slash" : "pin", label: entry.isPinned ? "Bỏ ghim" : "Ghim", action: onTogglePin)
                            hoverIconButton("doc.on.doc", label: "Sao chép", action: onCopy)
                            hoverIconButton("trash", label: "Xoá", tint: KotoTheme.hanVietAccent, action: onDelete)
                        }
                    }
                    #endif
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .nintendoCard(cornerRadius: 15)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .onHover { isHovered = $0 }
        #endif
    }

    private var hasReadingOrBadges: Bool {
        (entry.reading?.isEmpty == false) || (entry.hanViet?.isEmpty == false) || entry.jlptLevel != nil
    }

    #if os(macOS)
    private func hoverIconButton(
        _ systemImage: String,
        label: String,
        tint: Color = KotoTheme.inkSecondary,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 22, height: 22)
                .background(KotoTheme.editorialSubtleSurface, in: Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
    #endif
}
