import SwiftData
import SwiftUI

/// Slim router coordinating idle discovery/history, JLPT browse banner, empty/error states,
/// and Safari-style coordinated transitions into `SearchResultsFeedView`.
public struct SearchResultsListView: View {
    private enum DisplayMode: Equatable {
        case error
        case idle
        case searching
        case empty
        case results
    }

    let viewModel: SearchViewModel
    @Binding var selection: DictionarySelection?
    var onOpenHistoryEntry: ((SearchHistoryEntry) -> Void)? = nil
    var onSearchHistoryQuery: ((String) -> Void)? = nil
    var onOpenFullHistory: (() -> Void)? = nil
    var onClearHistory: (() -> Void)? = nil
    var onSelectJLPT: ((Int) -> Void)? = nil
    var onOpenHandwriting: (() -> Void)? = nil
    var onOpenOCR: (() -> Void)? = nil
    var onOpenVoice: (() -> Void)? = nil
    let onSelectForNavigation: ((DictionarySelection) -> Void)?

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(KotoSettingsKeys.showJLPTBadges) private var showJLPTBadges: Bool = false
    @Query private var savedItems: [SavedItem]
    @Query private var userNotes: [UserEntryNote]

    @State private var savedVocabIDs: Set<Int64> = []
    @State private var savedKanjiIDs: Set<Int64> = []
    @State private var savedGrammarIDs: Set<Int64> = []
    @State private var notedEntryKeys: Set<String> = []
    @State private var displayMode: DisplayMode = .idle

    public init(
        viewModel: SearchViewModel,
        selection: Binding<DictionarySelection?>,
        onOpenHistoryEntry: ((SearchHistoryEntry) -> Void)? = nil,
        onSearchHistoryQuery: ((String) -> Void)? = nil,
        onOpenFullHistory: (() -> Void)? = nil,
        onClearHistory: (() -> Void)? = nil,
        onSelectJLPT: ((Int) -> Void)? = nil,
        onOpenHandwriting: (() -> Void)? = nil,
        onOpenOCR: (() -> Void)? = nil,
        onOpenVoice: (() -> Void)? = nil,
        onSelectForNavigation: ((DictionarySelection) -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self._selection = selection
        self.onOpenHistoryEntry = onOpenHistoryEntry
        self.onSearchHistoryQuery = onSearchHistoryQuery
        self.onOpenFullHistory = onOpenFullHistory
        self.onClearHistory = onClearHistory
        self.onSelectJLPT = onSelectJLPT
        self.onOpenHandwriting = onOpenHandwriting
        self.onOpenOCR = onOpenOCR
        self.onOpenVoice = onOpenVoice
        self.onSelectForNavigation = onSelectForNavigation
    }

    private var resolvedDisplayMode: DisplayMode {
        if viewModel.errorMessage != nil { return .error }
        if !viewModel.isQueryActive && viewModel.activeJLPTBrowseLevel == nil { return .idle }
        if viewModel.isCurrentTabEmpty {
            return viewModel.isSearching ? .searching : .empty
        }
        return .results
    }

    private var savedItemsSignature: Set<String> {
        Set(savedItems.map { "\($0.entryTypeRaw):\($0.entryID)" })
    }

    private var notedKeysSignature: Set<String> {
        Set(userNotes.map(\.entryKey))
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let jlptLevel = viewModel.activeJLPTBrowseLevel {
                HStack(spacing: 8) {
                    JLPTBadge(label: "N\(jlptLevel)")
                    Text("Cấp độ: \(KotoTheme.studyTierDisplayName(for: jlptLevel, showJLPT: showJLPTBadges))")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(KotoTheme.inkSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        HapticService.selection()
                        withAnimation(reduceMotion ? .easeOut(duration: 0.16) : Motion.safariMorph) {
                            viewModel.browseJLPTLevel(nil)
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(KotoTheme.inkTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Thoát duyệt theo cấp độ")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(KotoTheme.aizomeSoftSurface.opacity(0.55))
                .transition(.move(edge: .top).combined(with: .opacity))

                Divider().overlay(KotoTheme.editorialSeparator)
            }

            ZStack {
                switch displayMode {
                case .error:
                    ContentUnavailableView(
                        "Lỗi tra cứu",
                        systemImage: "exclamationmark.triangle",
                        description: Text(viewModel.errorMessage ?? "Đã xảy ra lỗi không xác định.")
                    )
                    .transition(.opacity)

                case .idle:
                    idleDiscoveryView
                        .transition(.opacity)

                case .searching:
                    ProgressView("Đang tra cứu...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)

                case .empty:
                    ContentUnavailableView(
                        "Không tìm thấy kết quả",
                        systemImage: "magnifyingglass",
                        description: Text("Thử từ khoá khác bằng Kanji, Kana, Romaji hoặc Tiếng Việt.")
                    )
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)

                case .results:
                    SearchResultsFeedView(
                        viewModel: viewModel,
                        selection: $selection,
                        savedVocabIDs: savedVocabIDs,
                        savedKanjiIDs: savedKanjiIDs,
                        savedGrammarIDs: savedGrammarIDs,
                        notedEntryKeys: notedEntryKeys,
                        onSelectEntry: handleSelection
                    )
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            rebuildSavedCaches()
            displayMode = resolvedDisplayMode
        }
        .onChange(of: resolvedDisplayMode) { _, next in
            guard next != displayMode else { return }
            withAnimation(.easeOut(duration: 0.14)) {
                displayMode = next
            }
        }
        .onChange(of: savedItemsSignature) { _, _ in
            rebuildSavedCaches()
        }
        .onChange(of: notedKeysSignature) { _, _ in
            rebuildSavedCaches()
        }
    }

    private var idleDiscoveryView: some View {
        let recentEntries = Array(dependencies.searchHistoryStore.entries.prefix(4))
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !recentEntries.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Label("Tra gần đây", systemImage: "clock.arrow.circlepath")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(KotoTheme.inkSecondary)

                            Spacer()

                            if let onOpenFullHistory {
                                Button {
                                    HapticService.selection()
                                    onOpenFullHistory()
                                } label: {
                                    HStack(spacing: 3) {
                                        Text("Xem tất cả")
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 10, weight: .bold))
                                    }
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(KotoTheme.aizomeIndigo)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(recentEntries) { entry in
                                    Button {
                                        HapticService.selection()
                                        if entry.kind == .query {
                                            onSearchHistoryQuery?(entry.title)
                                        } else {
                                            onOpenHistoryEntry?(entry)
                                        }
                                    } label: {
                                        HStack(spacing: 5) {
                                            if entry.isPinned {
                                                Image(systemName: "pin.fill")
                                                    .font(.system(size: 9))
                                                    .foregroundStyle(KotoTheme.hanVietAccent)
                                            }
                                            Text(entry.title)
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(KotoTheme.inkPrimary)
                                                .lineLimit(1)
                                            if let sub = entry.hanViet, !sub.isEmpty {
                                                Text(sub)
                                                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                                    .foregroundStyle(KotoTheme.hanVietAccent)
                                                    .lineLimit(1)
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .nintendoCard(cornerRadius: 12)
                                    }
                                    .buttonStyle(.tactile)
                                }
                            }
                        }
                    }
                }

                SearchQuickToolsView(
                    spotlightVocab: viewModel.spotlightVocab,
                    selection: $selection,
                    savedVocabIDs: savedVocabIDs,
                    notedEntryKeys: notedEntryKeys,
                    onSelectJLPT: onSelectJLPT,
                    onOpenHandwriting: onOpenHandwriting,
                    onOpenOCR: onOpenOCR,
                    onOpenVoice: onOpenVoice,
                    onSelectEntry: handleSelection
                )
            }
            .padding(16)
        }
        .adaptiveSoftScrollEdgeEffect()
    }

    private func rebuildSavedCaches() {
        var v = Set<Int64>()
        var k = Set<Int64>()
        var g = Set<Int64>()
        for item in savedItems {
            switch item.entryTypeRaw {
            case "vocab": v.insert(item.entryID)
            case "kanji": k.insert(item.entryID)
            case "grammar": g.insert(item.entryID)
            default: break
            }
        }
        savedVocabIDs = v
        savedKanjiIDs = k
        savedGrammarIDs = g
        notedEntryKeys = notedKeysSignature
    }

    private func handleSelection(_ item: DictionarySelection) {
        HapticService.selection()
        selection = item
        onSelectForNavigation?(item)
    }
}
