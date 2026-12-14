import SwiftData
import SwiftUI

private enum MacSidebarSection: String, CaseIterable, Identifiable, Hashable {
    case search = "Tra cứu"
    case translate = "Dịch câu"
    case jlpt = "Luyện thi JLPT"
    case notebooks = "Sổ tay"
    case review = "Ôn tập"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .search: return "magnifyingglass"
        case .translate: return "character.bubble"
        case .jlpt: return "graduationcap"
        case .notebooks: return "bookmark"
        case .review: return "rectangle.stack"
        }
    }
}

private enum DiscoverRoute: Hashable {
    case translate(initialText: String)
    case jlpt(level: Int)
}

private enum IOSTab: Hashable {
    case discover
    case translate
    case notebooks
    case review
    case search
}

public struct RootView: View {
    @Environment(AppDependencies.self) private var dependencies
    @Environment(SpeechService.self) private var speechService
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \SearchHistoryItem.timestamp, order: .reverse) private var searchHistory: [SearchHistoryItem]

    let focusSearchTrigger: Int

    @State private var viewModel: SearchViewModel?
    @State private var selection: DictionarySelection?
    @State private var navigationPath: [DictionarySelection] = []
    @State private var discoverPath = NavigationPath()
    @State private var translatePath: [DictionarySelection] = []
    @State private var macSection: MacSidebarSection = .search
    @State private var activeJLPTLevel: Int = 5
    @State private var pendingTranslateText: String = ""
    @State private var srsFilterKeys: Set<String>? = nil
    @State private var srsFilterTitle: String? = nil
    @State private var isShowingInspector = true
    @State private var iosTab: IOSTab = .discover
    @State private var isShowingHandwriting = false
    @State private var isShowingOCR = false
    @State private var isShowingVoiceInput = false
    @State private var isShowingSettings = false
    @State private var zoomHeroKanjiID: Int64?
    @Namespace private var heroZoomNamespace
    @FocusState private var isSearchFocused: Bool

    public init(focusSearchTrigger: Int = 0) {
        self.focusSearchTrigger = focusSearchTrigger
    }

    private var recentUniqueQueries: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in searchHistory {
            if seen.insert(item.query).inserted {
                result.append(item.query)
            }
        }
        return result
    }

    public var body: some View {
        Group {
            if let viewModel {
                platformBody(viewModel: viewModel)
                    .sheet(isPresented: $isShowingHandwriting) {
                        HandwritingCanvasView { recognizedText in
                            let trimmed = recognizedText.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            viewModel.selectedTab = trimmed.count == 1 ? .kanji : .vocab
                            viewModel.query = trimmed
                            #if os(macOS)
                            macSection = .search
                            #else
                            iosTab = .search
                            #endif
                            recordSearchHistory(trimmed)
                        }
                    }
                    #if os(iOS)
                    .fullScreenCover(isPresented: $isShowingOCR) {
                        OCRScannerView(
                            onSelectWord: { recognizedWord in
                                viewModel.selectedTab = .vocab
                                viewModel.query = recognizedWord
                                iosTab = .search
                                recordSearchHistory(recognizedWord)
                            },
                            onTranslateText: { text in
                                pendingTranslateText = text
                                iosTab = .translate
                            }
                        )
                    }
                    #else
                    .sheet(isPresented: $isShowingOCR) {
                        OCRScannerView(
                            onSelectWord: { recognizedWord in
                                viewModel.selectedTab = .vocab
                                viewModel.query = recognizedWord
                                macSection = .search
                                recordSearchHistory(recognizedWord)
                            },
                            onTranslateText: { text in
                                pendingTranslateText = text
                                macSection = .translate
                            }
                        )
                    }
                    #endif
                    .sheet(isPresented: $isShowingVoiceInput) {
                        VoiceInputSheetView { spokenText in
                            let trimmed = spokenText.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            viewModel.selectedTab = .vocab
                            viewModel.query = trimmed
                            #if os(macOS)
                            macSection = .search
                            #else
                            iosTab = .search
                            #endif
                            recordSearchHistory(trimmed)
                        }
                    }
                    .sheet(isPresented: $isShowingSettings) {
                        NavigationStack {
                            SettingsView()
                                .toolbar {
                                    ToolbarItem(placement: .cancellationAction) {
                                        Button("Đóng") { isShowingSettings = false }
                                    }
                                }
                        }
                    }
            } else {
                ProgressView("Đang tải từ điển...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(LiquidGlassBackdrop())
            }
        }
        .task {
            if viewModel == nil {
                let vm = SearchViewModel(database: dependencies.database)
                vm.loadInitialIfNeeded()
                viewModel = vm
            }
            consumePendingSelectionIfNeeded()
            consumeRequestedSearchIfNeeded()
            Task(priority: .utility) {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                UserDataStore.ensureDefaultNotebookIfNeeded(in: modelContext)
                WidgetSummaryStore.syncFromContext(modelContext)
                _ = await dependencies.handwritingRecognizer()
                await dependencies.supabaseSyncService.syncDelta(context: modelContext)
            }
        }
        .onChange(of: focusSearchTrigger) { _, _ in
            #if os(macOS)
            macSection = .search
            #else
            iosTab = .search
            #endif
            isSearchFocused = true
        }
        .onChange(of: dependencies.pendingSelection) { _, _ in
            consumePendingSelectionIfNeeded()
        }
        .onChange(of: dependencies.requestedSearchQuery) { _, _ in
            consumeRequestedSearchIfNeeded()
        }
        .onChange(of: dependencies.requestedHandwritingTrigger) { _, _ in
            isShowingHandwriting = true
        }
        .onChange(of: dependencies.requestedTab) { _, newTab in
            guard let newTab, let viewModel else { return }
            macSection = .search
            iosTab = .search
            viewModel.selectedTab = newTab
            dependencies.requestedTab = nil
        }
        .onChange(of: dependencies.requestedReviewTrigger) { _, _ in
            macSection = .review
            iosTab = .review
        }
        .onChange(of: dependencies.playAudioTrigger) { _, _ in
            speakActiveSelection()
        }
        .onChange(of: dependencies.toggleBookmarkTrigger) { _, _ in
            toggleBookmarkForActiveSelection()
        }
    }

    @ViewBuilder
    private func platformBody(viewModel: SearchViewModel) -> some View {
        #if os(macOS)
        macOSTahoeWorkspace(viewModel: viewModel)
        #else
        iosLiquidGlassTabWorkspace(viewModel: viewModel)
        #endif
    }

    // MARK: - macOS 26 Tahoe Native NavigationSplitView + Anchored Search + .inspector

    #if os(macOS)
    private func macOSTahoeWorkspace(viewModel: SearchViewModel) -> some View {
        NavigationSplitView {
            macOSSidebar(viewModel: viewModel)
                .navigationSplitViewColumnWidth(min: 200, ideal: 225, max: 270)
        } content: {
            macOSContentColumn(viewModel: viewModel)
                .navigationSplitViewColumnWidth(min: 330, ideal: 370, max: 450)
        } detail: {
            Group {
                if macSection == .review {
                    SRSReviewView(filterEntryKeys: srsFilterKeys, filterTitle: srsFilterTitle)
                } else {
                    detailPane(
                        for: selection,
                        showsInlineSideContent: !isShowingInspector || !supportsInspector(selection),
                        navigateTo: { next in
                            selection = next
                        }
                    )
                }
            }
            .inspector(isPresented: inspectorPresentedBinding) {
                if let active = selection, supportsInspector(active), macSection != .review {
                    MacContextualInspectorView(selection: active) { next in
                        selection = next
                    }
                    .inspectorColumnWidth(min: 265, ideal: 295, max: 350)
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    isShowingHandwriting = true
                } label: {
                    Label("Vẽ Hán tự", systemImage: "scribble.variable")
                }
                .help("Viết tay Hán tự")

                Button {
                    isShowingOCR = true
                } label: {
                    Label("Quét OCR", systemImage: "text.viewfinder")
                }
                .help("Quét chữ tiếng Nhật từ ảnh/clipboard")

                Button {
                    isShowingVoiceInput = true
                } label: {
                    Label(
                        "Giọng nói",
                        systemImage: dependencies.voiceInputService.isListening ? "waveform" : "mic"
                    )
                }
                .help("Tìm kiếm bằng giọng nói")

                Button {
                    withAnimation(Motion.fluid) {
                        isShowingInspector.toggle()
                    }
                } label: {
                    Label("Thông tin liên quan", systemImage: "sidebar.right")
                }
                .help("Ẩn/Hiện bảng Hán tự & từ ghép")

                Button {
                    isShowingSettings = true
                } label: {
                    Label("Cài đặt", systemImage: "gearshape")
                }
                .help("Cài đặt KotoVN")
            }
        }
        .onKeyPress(.downArrow) {
            moveSelection(delta: 1, in: viewModel)
        }
        .onKeyPress(.upArrow) {
            moveSelection(delta: -1, in: viewModel)
        }
    }

    private var inspectorPresentedBinding: Binding<Bool> {
        Binding(
            get: { isShowingInspector && supportsInspector(selection) && macSection != .review },
            set: { isShowingInspector = $0 }
        )
    }

    private func macOSSidebar(viewModel: SearchViewModel) -> some View {
        List {
            Section("Chức năng") {
                ForEach(MacSidebarSection.allCases) { sec in
                    Button {
                        withAnimation(Motion.snappy) {
                            macSection = sec
                        }
                    } label: {
                        HStack {
                            Label(sec.rawValue, systemImage: sec.systemImage)
                                .foregroundStyle(macSection == sec ? KotoTheme.aizomeIndigo : KotoTheme.inkPrimary)
                            Spacer()
                        }
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(macSection == sec ? KotoTheme.aizomeSoftSurface : Color.clear)
                }
            }

            Section("Khám phá JLPT") {
                ForEach([5, 4, 3, 2, 1], id: \.self) { level in
                    let isSelected = macSection == .jlpt && activeJLPTLevel == level
                    Button {
                        activeJLPTLevel = level
                        macSection = .jlpt
                    } label: {
                        HStack {
                            JLPTBadge(label: "N\(level)")
                            Text("Cấp độ N\(level)")
                                .foregroundStyle(KotoTheme.inkPrimary)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(isSelected ? KotoTheme.aizomeSoftSurface : Color.clear)
                }
            }

            if !recentUniqueQueries.isEmpty {
                Section("Tra gần đây") {
                    ForEach(recentUniqueQueries.prefix(10), id: \.self) { recent in
                        HStack {
                            Button {
                                macSection = .search
                                viewModel.query = recent
                            } label: {
                                Label(recent, systemImage: "clock")
                                    .lineLimit(1)
                                    .foregroundStyle(KotoTheme.inkPrimary)
                            }
                            .buttonStyle(.plain)

                            Spacer()

                            Button {
                                deleteSearchHistoryItem(recent)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2)
                                    .foregroundStyle(KotoTheme.inkTertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder
    private func macOSContentColumn(viewModel: SearchViewModel) -> some View {
        @Bindable var bindableVM = viewModel
        switch macSection {
        case .search:
            VStack(spacing: 0) {
                // Anchored cleanly directly above the results column (never stranded over the far-right inspector)
                VStack(alignment: .leading, spacing: 8) {
                    SearchBarView(
                        query: $bindableVM.query,
                        liveKanaPreview: viewModel.liveKanaPreview,
                        liveRomajiPreview: viewModel.liveRomajiPreview,
                        isSearching: viewModel.isSearching,
                        isListeningVoice: dependencies.voiceInputService.isListening,
                        isFocused: $isSearchFocused,
                        onSubmitSearch: {
                            recordSearchHistory(viewModel.query)
                        },
                        onApplyKanaConversion: {
                            viewModel.applyLiveKanaConversion()
                        },
                        onOpenHandwriting: {
                            isShowingHandwriting = true
                        },
                        onOpenOCR: {
                            isShowingOCR = true
                        },
                        onToggleVoice: {
                            isShowingVoiceInput = true
                        }
                    )

                    SearchScopeBar(selectedTab: $bindableVM.selectedTab, viewModel: viewModel)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(.bar)

                Divider().overlay(KotoTheme.editorialSeparator)

                SearchResultsListView(
                    viewModel: viewModel,
                    selection: $selection,
                    recentQueries: recentUniqueQueries,
                    onSelectRecent: { viewModel.query = $0 },
                    onDeleteRecent: { deleteSearchHistoryItem($0) },
                    onClearHistory: { clearSearchHistory() },
                    onSelectJLPT: { viewModel.browseJLPTLevel($0) },
                    onOpenHandwriting: { isShowingHandwriting = true },
                    onOpenOCR: { isShowingOCR = true },
                    onOpenVoice: { isShowingVoiceInput = true },
                    onSelectForNavigation: { item in
                        recordSearchHistory(viewModel.query)
                        selection = item
                    }
                )
                .background(LiquidGlassBackdrop())
            }

        case .translate:
            TranslateView(initialText: pendingTranslateText) { resolved in
                selection = resolved
            }

        case .jlpt:
            JLPTExplorerView(
                initialLevel: activeJLPTLevel,
                onSelectEntry: { resolved in
                    selection = resolved
                },
                onReviewLevel: { keys, title in
                    srsFilterKeys = keys
                    srsFilterTitle = title
                    macSection = .review
                }
            )

        case .notebooks:
            NavigationStack {
                NotebooksView { resolved in
                    selection = resolved
                }
            }

        case .review:
            ContentUnavailableView(
                "Phiên ôn tập SRS",
                systemImage: "rectangle.stack.fill",
                description: Text("Lật thẻ và chấm điểm trí nhớ ở khung bên phải.")
            )
            .background(LiquidGlassBackdrop())
        }
    }

    private func supportsInspector(_ item: DictionarySelection?) -> Bool {
        switch item {
        case .vocab, .kanji: return true
        case .grammar, .none: return false
        }
    }
    #endif

    // MARK: - iOS 26 Liquid Glass TabView (Tab(role: .search) + tabBarMinimizeBehavior)

    #if os(iOS)
    @ViewBuilder
    private func iosLiquidGlassTabWorkspace(viewModel: SearchViewModel) -> some View {
        if #available(iOS 18.0, *) {
            let tabs = TabView(selection: $iosTab) {
                Tab("Trang chủ", systemImage: "house", value: IOSTab.discover) {
                    iosDiscoverTab(viewModel: viewModel)
                }

                Tab("Dịch câu", systemImage: "character.bubble", value: IOSTab.translate) {
                    iosTranslateTab()
                }

                Tab("Sổ tay", systemImage: "bookmark", value: IOSTab.notebooks) {
                    NavigationStack {
                        NotebooksView()
                    }
                }

                Tab("Ôn tập", systemImage: "rectangle.stack", value: IOSTab.review) {
                    NavigationStack {
                        SRSReviewView(filterEntryKeys: srsFilterKeys, filterTitle: srsFilterTitle)
                    }
                }

                Tab("Tìm kiếm", systemImage: "magnifyingglass", value: IOSTab.search, role: .search) {
                    iosSearchTab(viewModel: viewModel)
                }
            }
            .tint(KotoTheme.aizomeIndigo)

            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                tabs.tabBarMinimizeBehavior(.onScrollDown)
            } else {
                tabs
            }
            #else
            tabs
            #endif
        } else {
            TabView(selection: $iosTab) {
                iosDiscoverTab(viewModel: viewModel)
                    .tabItem {
                        Label("Trang chủ", systemImage: "house")
                    }
                    .tag(IOSTab.discover)

                iosTranslateTab()
                    .tabItem {
                        Label("Dịch câu", systemImage: "character.bubble")
                    }
                    .tag(IOSTab.translate)

                NavigationStack {
                    NotebooksView()
                }
                .tabItem {
                    Label("Sổ tay", systemImage: "bookmark")
                }
                .tag(IOSTab.notebooks)

                NavigationStack {
                    SRSReviewView(filterEntryKeys: srsFilterKeys, filterTitle: srsFilterTitle)
                }
                .tabItem {
                    Label("Ôn tập", systemImage: "rectangle.stack")
                }
                .tag(IOSTab.review)

                iosSearchTab(viewModel: viewModel)
                    .tabItem {
                        Label("Tìm kiếm", systemImage: "magnifyingglass")
                    }
                    .tag(IOSTab.search)
            }
            .tint(KotoTheme.aizomeIndigo)
        }
    }

    private func iosTranslateTab() -> some View {
        NavigationStack(path: $translatePath) {
            TranslateView(initialText: pendingTranslateText) { resolved in
                translatePath.append(resolved)
            }
            .navigationDestination(for: DictionarySelection.self) { item in
                detailPane(
                    for: item,
                    showsInlineSideContent: true,
                    navigateTo: { next in
                        translatePath.append(next)
                    }
                )
                .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    private func iosDiscoverTab(viewModel: SearchViewModel) -> some View {
        NavigationStack(path: $discoverPath) {
            HomeDashboardView(
                recentQueries: recentUniqueQueries,
                heroNamespace: heroZoomNamespace,
                onOpenHandwriting: {
                    isShowingHandwriting = true
                },
                onOpenOCR: {
                    isShowingOCR = true
                },
                onOpenVoice: {
                    isShowingVoiceInput = true
                },
                onOpenTranslate: {
                    iosTab = .translate
                },
                onQuickTranslate: { text in
                    pendingTranslateText = text
                    iosTab = .translate
                },
                onSelectRecent: { recent in
                    viewModel.query = recent
                    iosTab = .search
                },
                onDeleteRecent: { recent in
                    deleteSearchHistoryItem(recent)
                },
                onClearHistory: {
                    clearSearchHistory()
                },
                onSelectJLPT: { level in
                    discoverPath.append(DiscoverRoute.jlpt(level: level))
                },
                onSelectHeroKanji: { kanji in
                    zoomHeroKanjiID = kanji.id
                    discoverPath.append(DictionarySelection.kanji(kanji))
                },
                onSelectEntry: { item in
                    zoomHeroKanjiID = nil
                    discoverPath.append(item)
                },
                onOpenSettings: {
                    isShowingSettings = true
                }
            )
            .navigationDestination(for: DiscoverRoute.self) { route in
                switch route {
                case .translate(let initialText):
                    TranslateView(initialText: initialText) { resolved in
                        zoomHeroKanjiID = nil
                        discoverPath.append(resolved)
                    }
                case .jlpt(let level):
                    JLPTExplorerView(
                        initialLevel: level,
                        onSelectEntry: { resolved in
                            zoomHeroKanjiID = nil
                            discoverPath.append(resolved)
                        },
                        onReviewLevel: { keys, title in
                            srsFilterKeys = keys
                            srsFilterTitle = title
                            iosTab = .review
                        }
                    )
                }
            }
            .navigationDestination(for: DictionarySelection.self) { item in
                let dest = detailPane(
                    for: item,
                    showsInlineSideContent: true,
                    navigateTo: { next in
                        zoomHeroKanjiID = nil
                        discoverPath.append(next)
                    }
                )
                .navigationBarTitleDisplayMode(.inline)

                if #available(iOS 18.0, *),
                   case .kanji(let kanji) = item,
                   zoomHeroKanjiID == kanji.id {
                    dest.navigationTransition(.zoom(sourceID: "heroKanji-\(kanji.id)", in: heroZoomNamespace))
                } else {
                    dest
                }
            }
        }
    }

    private func iosSearchTab(viewModel: SearchViewModel) -> some View {
        @Bindable var bindableVM = viewModel
        return NavigationStack(path: $navigationPath) {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    SearchScopeBar(selectedTab: $bindableVM.selectedTab, viewModel: viewModel)
                    if let pair = viewModel.liveRomajiPreview {
                        RomajiConversionPill(romaji: pair.romaji, kana: pair.kana) {
                            viewModel.applyLiveKanaConversion()
                        }
                        .padding(.horizontal, 4)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.clear)

                Divider().overlay(KotoTheme.editorialSeparator)

                SearchResultsListView(
                    viewModel: viewModel,
                    selection: $selection,
                    recentQueries: recentUniqueQueries,
                    onSelectRecent: { viewModel.query = $0 },
                    onDeleteRecent: { deleteSearchHistoryItem($0) },
                    onClearHistory: { clearSearchHistory() },
                    onSelectJLPT: { viewModel.browseJLPTLevel($0) },
                    onOpenHandwriting: { isShowingHandwriting = true },
                    onOpenOCR: { isShowingOCR = true },
                    onOpenVoice: { isShowingVoiceInput = true },
                    onSelectForNavigation: { item in
                        recordSearchHistory(viewModel.query)
                        navigationPath.append(item)
                    }
                )
            }
            .background(LiquidGlassBackdrop())
            .navigationTitle("Tìm kiếm")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $bindableVM.query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Tra Kanji, Kana, Romaji, Tiếng Việt..."
            )
            .onSubmit(of: .search) {
                recordSearchHistory(viewModel.query)
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        isShowingHandwriting = true
                    } label: {
                        Image(systemName: "scribble.variable")
                    }
                    .accessibilityLabel("Viết tay Hán tự")

                    Button {
                        isShowingOCR = true
                    } label: {
                        Image(systemName: "text.viewfinder")
                    }
                    .accessibilityLabel("Quét OCR")

                    Button {
                        isShowingVoiceInput = true
                    } label: {
                        Image(systemName: dependencies.voiceInputService.isListening ? "waveform" : "mic")
                            .foregroundStyle(dependencies.voiceInputService.isListening ? KotoTheme.hanVietAccent : KotoTheme.aizomeIndigo)
                    }
                    .accessibilityLabel("Tìm bằng giọng nói")
                }
            }
            .navigationDestination(for: DictionarySelection.self) { item in
                detailPane(
                    for: item,
                    showsInlineSideContent: true,
                    navigateTo: { next in
                        navigationPath.append(next)
                    }
                )
                .navigationBarTitleDisplayMode(.inline)
            }
        }
    }
    #endif

    // MARK: - Detail Pane

    @ViewBuilder
    private func detailPane(
        for item: DictionarySelection?,
        showsInlineSideContent: Bool,
        navigateTo: @escaping (DictionarySelection) -> Void
    ) -> some View {
        switch item {
        case .vocab(let entry):
            VocabDetailView(
                entry: entry,
                showsInlineSideContent: showsInlineSideContent,
                onSelectKanji: { kanji in navigateTo(.kanji(kanji)) },
                onSelectEntry: navigateTo
            )
        case .kanji(let entry):
            KanjiDetailView(
                entry: entry,
                showsInlineSideContent: showsInlineSideContent
            ) { vocab in
                navigateTo(.vocab(vocab))
            }
        case .grammar(let entry):
            GrammarDetailView(entry: entry, onSelectEntry: navigateTo)
        case nil:
            ContentUnavailableView(
                "Chọn một mục để xem chi tiết",
                systemImage: "book.pages",
                description: Text("Nhấn ⌘K để tìm kiếm, ⌘1–4 để chuyển bộ lọc, ↑/↓ để di chuyển.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LiquidGlassBackdrop())
        }
    }

    // MARK: - Keyboard Actions

    private func moveSelection(delta: Int, in viewModel: SearchViewModel) -> KeyPress.Result {
        let items: [DictionarySelection]
        switch viewModel.selectedTab {
        case .all:
            items = viewModel.displayedVocabResults.prefix(12).map { .vocab($0) }
                + viewModel.displayedGrammarResults.prefix(5).map { .grammar($0) }
        case .vocab:
            items = viewModel.displayedVocabResults.map { .vocab($0) }
        case .kanji:
            items = viewModel.displayedKanjiResults.map { .kanji($0) }
        case .examples:
            return .ignored
        case .grammar:
            items = viewModel.displayedGrammarResults.map { .grammar($0) }
        }

        guard !items.isEmpty else { return .ignored }
        if let current = selection, let idx = items.firstIndex(of: current) {
            let nextIndex = min(max(0, idx + delta), items.count - 1)
            selection = items[nextIndex]
        } else {
            selection = delta >= 0 ? items.first : items.last
        }
        return .handled
    }

    private func speakActiveSelection() {
        let active: DictionarySelection? = selection ?? navigationPath.last
        guard let active else { return }
        switch active {
        case .vocab(let vocab):
            speechService.speakVocab(vocab)
        case .kanji(let kanji):
            speechService.speakKanji(kanji)
        case .grammar(let grammar):
            speechService.speakSentence(grammar.patternKana.isEmpty ? grammar.pattern : grammar.patternKana)
        }
    }

    private func toggleBookmarkForActiveSelection() {
        let active: DictionarySelection? = selection ?? navigationPath.last
        guard let active else { return }

        UserDataStore.ensureDefaultNotebookIfNeeded(in: modelContext)
        let notebookDescriptor = FetchDescriptor<Notebook>(sortBy: [SortDescriptor(\Notebook.createdAt)])
        guard let targetNotebook = try? modelContext.fetch(notebookDescriptor).first else { return }

        let payload: BookmarkPayload
        switch active {
        case .vocab(let vocab):
            payload = BookmarkPayload(
                entryType: .vocab,
                entryID: vocab.id,
                headword: vocab.headword,
                reading: vocab.reading,
                hanViet: vocab.hanViet,
                meaningSummary: vocab.primaryGlossVi
            )
        case .kanji(let kanji):
            payload = BookmarkPayload(
                entryType: .kanji,
                entryID: kanji.id,
                headword: kanji.literal,
                reading: (kanji.onyomi + kanji.kunyomi).joined(separator: ", "),
                hanViet: kanji.hanViet,
                meaningSummary: kanji.meaningVi
            )
        case .grammar(let grammar):
            payload = BookmarkPayload(
                entryType: .grammar,
                entryID: grammar.id,
                headword: grammar.pattern,
                reading: grammar.patternKana,
                meaningSummary: grammar.shortMeaningVi
            )
        }

        let rawType = payload.entryType.rawValue
        let targetID = payload.entryID
        let existingDescriptor = FetchDescriptor<SavedItem>(
            predicate: #Predicate<SavedItem> { item in
                item.entryTypeRaw == rawType && item.entryID == targetID
            }
        )
        let existingItems = (try? modelContext.fetch(existingDescriptor)) ?? []

        if let existing = existingItems.first {
            HapticService.selection()
            modelContext.delete(existing)
        } else {
            HapticService.impact(.medium)
            let saved = SavedItem(
                entryType: payload.entryType,
                entryID: payload.entryID,
                headword: payload.headword,
                reading: payload.reading,
                hanViet: payload.hanViet,
                meaningSummary: payload.meaningSummary,
                notebook: targetNotebook
            )
            modelContext.insert(saved)
        }

        try? modelContext.save()
        WidgetSummaryStore.syncFromContext(modelContext)
    }

    // MARK: - Search History & Deep Links

    private func recordSearchHistory(_ rawQuery: String) {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if searchHistory.first?.query == trimmed {
            return
        }
        modelContext.insert(SearchHistoryItem(query: trimmed))
        try? modelContext.save()
    }

    private func deleteSearchHistoryItem(_ rawQuery: String) {
        for item in searchHistory where item.query == rawQuery {
            modelContext.delete(item)
        }
        try? modelContext.save()
    }

    private func clearSearchHistory() {
        for item in searchHistory {
            modelContext.delete(item)
        }
        try? modelContext.save()
    }

    private func consumePendingSelectionIfNeeded() {
        guard let pending = dependencies.pendingSelection else { return }
        dependencies.pendingSelection = nil
        #if os(macOS)
        macSection = .search
        selection = pending
        #else
        iosTab = .search
        navigationPath.append(pending)
        #endif
    }

    private func consumeRequestedSearchIfNeeded() {
        guard let q = dependencies.requestedSearchQuery, let viewModel else { return }
        dependencies.requestedSearchQuery = nil
        viewModel.query = q
        #if os(macOS)
        macSection = .search
        isSearchFocused = true
        #else
        iosTab = .search
        #endif
    }
}

// MARK: - macOS Tahoe Native .inspector Content with Hover Illumination

#if os(macOS)
private struct MacContextualInspectorView: View {
    let selection: DictionarySelection
    let onSelectEntry: (DictionarySelection) -> Void

    @Environment(AppDependencies.self) private var dependencies
    @State private var constituentKanji: [KanjiEntry] = []
    @State private var relatedVocab: [VocabEntry] = []
    @State private var kanjiCompounds: [VocabEntry] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                switch selection {
                case .vocab:
                    if !constituentKanji.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            DetailSectionHeader("Hán tự trong từ", systemImage: "character.ja", trailingText: "\(constituentKanji.count)")
                            ForEach(constituentKanji) { kanji in
                                InspectorKanjiTile(kanji: kanji) {
                                    onSelectEntry(.kanji(kanji))
                                }
                            }
                        }
                    }

                    if !relatedVocab.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            DetailSectionHeader("Từ ghép liên quan", systemImage: "link", trailingText: "\(relatedVocab.count)")
                            ForEach(relatedVocab) { word in
                                InspectorVocabRow(word: word) {
                                    onSelectEntry(.vocab(word))
                                }
                                Divider().overlay(KotoTheme.editorialSeparator)
                            }
                        }
                    }

                case .kanji(let kanji):
                    VStack(alignment: .leading, spacing: 8) {
                        DetailSectionHeader("Từ ghép với \(kanji.literal)", systemImage: "square.stack.3d.up", trailingText: "\(kanjiCompounds.count)")
                        if kanjiCompounds.isEmpty {
                            Text("Chưa có từ ghép liên kết.")
                                .font(.caption)
                                .foregroundStyle(KotoTheme.inkSecondary)
                        } else {
                            ForEach(kanjiCompounds) { word in
                                InspectorVocabRow(word: word) {
                                    onSelectEntry(.vocab(word))
                                }
                                Divider().overlay(KotoTheme.editorialSeparator)
                            }
                        }
                    }

                case .grammar:
                    EmptyView()
                }
            }
            .padding(14)
        }
        .task(id: selection) {
            await loadInspectorData()
        }
    }

    private func loadInspectorData() async {
        guard let db = dependencies.database else { return }
        constituentKanji = []
        relatedVocab = []
        kanjiCompounds = []

        switch selection {
        case .vocab(let vocab):
            async let kTask = db.fetchKanji(inWord: vocab.headword)
            async let rTask = db.fetchRelatedVocab(for: vocab, limit: 10)
            constituentKanji = (try? await kTask) ?? []
            relatedVocab = (try? await rTask) ?? []
        case .kanji(let kanji):
            kanjiCompounds = (try? await db.fetchCompoundWords(forKanji: kanji.literal, limit: 25)) ?? []
        case .grammar:
            break
        }
    }
}

private struct InspectorKanjiTile: View {
    let kanji: KanjiEntry
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(kanji.literal)
                    .font(.title2.bold())
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                    .frame(width: 42, height: 42)
                    .background(KotoTheme.aizomeSoftSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if !kanji.hanViet.isEmpty {
                            HanVietBadge(kanji.hanViet, tilted: true)
                        }
                        if let jlpt = kanji.jlptLabel {
                            JLPTBadge(label: jlpt)
                        }
                        Spacer(minLength: 0)
                        Text("\(kanji.strokeCount) nét")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(KotoTheme.inkTertiary)
                    }
                    Text(kanji.meaningVi)
                        .font(.caption)
                        .foregroundStyle(KotoTheme.inkSecondary)
                        .lineLimit(1)
                }
            }
            .padding(10)
            .background(
                isHovered ? KotoTheme.editorialSubtleSurface : KotoTheme.editorialSurface,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isHovered ? KotoTheme.aizomeIndigo.opacity(0.35) : KotoTheme.editorialSeparator,
                        lineWidth: 0.7
                    )
            )
            .animation(Motion.snappy, value: isHovered)
        }
        .buttonStyle(.tactile)
        .onHover { isHovered = $0 }
    }
}

private struct InspectorVocabRow: View {
    let word: VocabEntry
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(word.headword)
                        .font(.subheadline.bold())
                        .foregroundStyle(KotoTheme.inkPrimary)
                    if word.headword != word.reading {
                        Text(word.reading)
                            .font(.caption2)
                            .foregroundStyle(KotoTheme.inkSecondary)
                    }
                    Spacer()
                    if let jlpt = word.jlptLabel {
                        JLPTBadge(label: jlpt)
                    }
                }
                HStack(spacing: 6) {
                    if !word.hanViet.isEmpty {
                        HanVietBadge(word.hanViet)
                    }
                    Text(word.primaryGlossVi)
                        .font(.caption)
                        .foregroundStyle(KotoTheme.inkSecondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 6)
            .background(
                isHovered ? KotoTheme.editorialSubtleSurface.opacity(0.65) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .animation(Motion.snappy, value: isHovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
#endif
