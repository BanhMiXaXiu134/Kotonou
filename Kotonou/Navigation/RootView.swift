import SwiftData
import SwiftUI
#if os(iOS)
import UIKit
#endif

public struct RootView: View {
    @Environment(AppDependencies.self) private var dependencies
    @Environment(SpeechService.self) private var speechService
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(KotoSettingsKeys.showJLPTBadges) private var showJLPTBadges: Bool = false

    let focusSearchTrigger: Int

    @State private var router = AppNavigationRouter()
    @State private var viewModel: SearchViewModel?
    @State private var launchCoordinator = LaunchTransitionCoordinator()
    @State private var isSearchActive = false
    @Namespace private var heroZoomNamespace
    @FocusState private var isSearchFocused: Bool

    public init(focusSearchTrigger: Int = 0) {
        self.focusSearchTrigger = focusSearchTrigger
    }

    public var body: some View {
        ZStack {
            Group {
                if case .failed(let errorMessage) = dependencies.bootState {
                    ContentUnavailableView {
                        Label("Không thể khởi động từ điển", systemImage: "exclamationmark.triangle.fill")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("Thử lại") {
                            Task { await runBootstrapFlow() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(KotoTheme.aizomeIndigo)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AmbientCanvasView())
                } else if let viewModel {
                    platformBody(viewModel: viewModel)
                        .sheet(isPresented: $router.isShowingHandwritingSheet) {
                            HandwritingCanvasView { recognizedText in
                                let trimmed = recognizedText.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !trimmed.isEmpty else { return }
                                viewModel.selectedTab = .all
                                viewModel.query = trimmed
                                #if os(macOS)
                                router.macSection = .search
                                #else
                                router.iosTab = .search
                                #endif
                                recordSubmittedQueryWhenReady(trimmed, viewModel: viewModel)
                            }
                        }
                        #if os(iOS)
                        .fullScreenCover(isPresented: $router.isShowingOCR) {
                            ocrScannerSheet(viewModel: viewModel)
                        }
                        #else
                        .sheet(isPresented: $router.isShowingOCR) {
                            ocrScannerSheet(viewModel: viewModel)
                        }
                        #endif
                        .sheet(isPresented: $router.isShowingVoiceInput) {
                            VoiceInputSheetView { spokenText in
                                let trimmed = spokenText.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !trimmed.isEmpty else { return }
                                viewModel.selectedTab = .all
                                viewModel.query = trimmed
                                #if os(macOS)
                                router.macSection = .search
                                #else
                                router.iosTab = .search
                                #endif
                                recordSubmittedQueryWhenReady(trimmed, viewModel: viewModel)
                            }
                        }
                        .sheet(isPresented: $router.isShowingSettings) {
                            NavigationStack {
                                SettingsView { selected in
                                    router.isShowingSettings = false
                                    router.navigateToSelection(selected)
                                }
                                .toolbar {
                                    ToolbarItem(placement: .cancellationAction) {
                                        Button("Đóng") { router.isShowingSettings = false }
                                    }
                                }
                            }
                        }
                        .sheet(isPresented: $router.isShowingSavedItems) {
                            SavedItemsSheetView { selected in
                                router.navigateToSelection(selected)
                            }
                        }
                } else {
                    AmbientCanvasView()
                }
            }
            .scaleEffect(launchCoordinator.phase == .holding && !reduceMotion ? 0.985 : 1.0)
            .animation(
                reduceMotion ? nil : .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.30),
                value: launchCoordinator.phase
            )

            KotoIslandToastOverlay(manager: dependencies.islandToastManager)
                .zIndex(9)

            if launchCoordinator.showLaunchOverlay {
                LaunchOverlayView(coordinator: launchCoordinator)
                    .zIndex(10)
            }
        }
        .onAppear {
            launchCoordinator.beginIfNeeded(
                isAppReady: dependencies.isReady,
                reduceMotion: reduceMotion,
                isDeepLink: dependencies.hasPendingDeepLink
            )
        }
        .onChange(of: reduceMotion) { _, newValue in
            launchCoordinator.updateReduceMotion(newValue)
        }
        .onChange(of: launchCoordinator.hasCompletedLaunch) { _, finished in
            guard finished, dependencies.isReady else { return }
            Task {
                await dependencies.warmUpSecondaryServices(modelContext: modelContext)
                await dependencies.studyNotificationManager.refreshScheduleIfEnabled(
                    database: dependencies.database
                )
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                dependencies.studyPinManager.syncActivePin()
                DisplayMotionProfile.shared.refresh()
                let storedLevel = UserDefaults.standard.integer(forKey: "targetJLPTLevel")
                let targetLevel = storedLevel == 0 ? 5 : storedLevel
                Task {
                    await dependencies.dailyKanjiStore.checkMidnightRolloverIfNeeded(
                        database: dependencies.database,
                        targetLevel: targetLevel
                    )
                    if launchCoordinator.hasCompletedLaunch {
                        await dependencies.studyNotificationManager.refreshScheduleIfEnabled(
                            database: dependencies.database
                        )
                    }
                }
            }
        }
        .task {
            await runBootstrapFlow()
        }
        .onChange(of: focusSearchTrigger) { _, _ in
            router.isHandwritingDockOpen = false
            #if os(macOS)
            router.macSection = .search
            #else
            router.iosTab = .search
            #endif
            isSearchFocused = true
        }
        .onChange(of: dependencies.pendingSelection) { _, _ in
            router.consumePendingSelectionIfNeeded(from: dependencies)
        }
        .onChange(of: dependencies.pendingNotificationDeepLink) { _, _ in
            consumePendingNotificationDeepLinkIfNeeded()
        }
        .onChange(of: dependencies.pendingStudyPinDeepLink) { _, _ in
            consumePendingStudyPinDeepLinkIfNeeded()
        }
        .onChange(of: dependencies.requestedSearchQuery) { _, _ in
            router.consumeRequestedSearchIfNeeded(from: dependencies, viewModel: viewModel) {
                isSearchFocused = true
            }
        }
        .onChange(of: dependencies.requestedHandwritingTrigger) { _, _ in
            router.openHandwritingTarget()
            dismissSystemKeyboard()
        }
        .onChange(of: dependencies.requestedTab) { _, newTab in
            guard let newTab, let viewModel else { return }
            router.macSection = .search
            router.iosTab = .search
            viewModel.selectedTab = newTab
            dependencies.requestedTab = nil
        }
        .onChange(of: dependencies.requestedReviewTrigger) { _, _ in
            router.isShowingSavedItems = true
        }
        .onChange(of: dependencies.playAudioTrigger) { _, _ in
            router.speakActiveSelection(using: speechService)
        }
        .onChange(of: dependencies.toggleBookmarkTrigger) { _, _ in
            router.toggleBookmarkForActiveSelection(in: modelContext)
        }
        .onChange(of: isSearchFocused) { _, _ in syncSearchActiveState() }
        .onChange(of: viewModel?.query.isEmpty) { _, _ in syncSearchActiveState() }
        .onChange(of: viewModel?.activeJLPTBrowseLevel) { _, _ in syncSearchActiveState() }
        .onChange(of: router.isHandwritingDockOpen) { _, _ in syncSearchActiveState() }
    }

    private func syncSearchActiveState() {
        let next = isSearchFocused
            || (viewModel?.isQueryActive == true)
            || (viewModel?.activeJLPTBrowseLevel != nil)
            || router.isHandwritingDockOpen
        guard next != isSearchActive else { return }
        withAnimation(Motion.adaptiveQuick(reduceMotion: reduceMotion)) {
            isSearchActive = next
        }
    }

    private func cancelActiveSearch(viewModel: SearchViewModel) {
        withAnimation(Motion.adaptiveQuick(reduceMotion: reduceMotion)) {
            isSearchActive = false
            router.isHandwritingDockOpen = false
            viewModel.clearQuery()
        }
        dismissSystemKeyboard()
    }

    private func runBootstrapFlow() async {
        await dependencies.bootstrap()
        guard !Task.isCancelled else { return }

        if case .failed = dependencies.bootState {
            launchCoordinator.finish()
            return
        }

        guard dependencies.isReady else { return }

        if viewModel == nil {
            let vm = SearchViewModel(database: dependencies.database)
            vm.loadInitialIfNeeded()
            viewModel = vm
        }
        if dependencies.hasPendingDeepLink {
            launchCoordinator.markDeepLinkLaunch()
        }
        launchCoordinator.markAppReady()
        router.consumePendingSelectionIfNeeded(from: dependencies)
        consumePendingNotificationDeepLinkIfNeeded()
        consumePendingStudyPinDeepLinkIfNeeded()
        router.consumeRequestedSearchIfNeeded(from: dependencies, viewModel: viewModel) {
            isSearchFocused = true
        }
        if launchCoordinator.hasCompletedLaunch {
            await dependencies.warmUpSecondaryServices(modelContext: modelContext)
            await dependencies.studyNotificationManager.refreshScheduleIfEnabled(
                database: dependencies.database
            )
        }
    }

    private func consumePendingNotificationDeepLinkIfNeeded() {
        guard let link = dependencies.pendingNotificationDeepLink, let db = dependencies.database else { return }
        dependencies.pendingNotificationDeepLink = nil
        launchCoordinator.markDeepLinkLaunch()
        Task { @MainActor in
            var resolved: DictionarySelection?
            switch link {
            case .vocab(let id):
                if let vocab = try? await db.fetchVocab(id: id) {
                    resolved = .vocab(vocab)
                }
            case .grammar(let id):
                if let grammar = try? await db.fetchGrammar(id: id) {
                    resolved = .grammar(grammar)
                }
            }
            guard let resolved else { return }
            router.navigateToSelection(resolved)
        }
    }

    private func consumePendingStudyPinDeepLinkIfNeeded() {
        guard let pinLink = dependencies.pendingStudyPinDeepLink, let db = dependencies.database else { return }
        dependencies.pendingStudyPinDeepLink = nil
        launchCoordinator.markDeepLinkLaunch()
        Task { @MainActor in
            var resolved: DictionarySelection?
            switch pinLink.kind {
            case .vocab:
                if let id = Int64(pinLink.entryID), let vocab = try? await db.fetchVocab(id: id) {
                    resolved = .vocab(vocab)
                } else if let vocab = try? await db.searchVocab(query: pinLink.entryID, limit: 1).first {
                    resolved = .vocab(vocab)
                }
            case .kanji:
                if let id = Int64(pinLink.entryID), let kanji = try? await db.fetchKanji(id: id) {
                    resolved = .kanji(kanji)
                } else if let kanji = try? await db.searchKanji(query: pinLink.entryID, limit: 1).first {
                    resolved = .kanji(kanji)
                }
            case .grammar:
                if let id = Int64(pinLink.entryID), let grammar = try? await db.fetchGrammar(id: id) {
                    resolved = .grammar(grammar)
                } else if let grammar = try? await db.fetchGrammar(byPattern: pinLink.entryID) {
                    resolved = .grammar(grammar)
                }
            }
            guard let resolved else { return }
            router.navigateToSelection(resolved)
        }
    }

    private func ocrScannerSheet(viewModel: SearchViewModel) -> some View {
        CameraOCRView(
            onSelectWord: { recognizedWord in
                viewModel.selectedTab = .all
                viewModel.query = recognizedWord
                #if os(macOS)
                router.macSection = .search
                #else
                router.iosTab = .search
                #endif
                recordSubmittedQueryWhenReady(recognizedWord, viewModel: viewModel)
            },
            onTranslateText: { text in
                router.pendingTranslateText = text
                #if os(macOS)
                router.macSection = .translate
                #else
                router.iosTab = .translate
                #endif
            }
        )
    }

    private func recordSubmittedQueryWhenReady(_ rawQuery: String, viewModel: SearchViewModel) {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !viewModel.isSearching {
            dependencies.searchHistoryStore.recordSubmittedQuery(trimmed, resultCount: viewModel.totalResultCount)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled else { return }
            let current = viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard current == trimmed, !viewModel.isSearching else { return }
            dependencies.searchHistoryStore.recordSubmittedQuery(trimmed, resultCount: viewModel.totalResultCount)
        }
    }

    private func openHistoryEntry(
        _ entry: SearchHistoryEntry,
        inDiscoverTab: Bool = false,
        viewModel: SearchViewModel
    ) {
        Task { @MainActor in
            if let db = dependencies.database, let entryId = entry.entryId {
                var resolved: DictionarySelection?
                switch entry.kind {
                case .vocab:
                    if let v = try? await db.fetchVocab(id: entryId) { resolved = .vocab(v) }
                case .kanji:
                    if let k = try? await db.fetchKanji(id: entryId) { resolved = .kanji(k) }
                case .grammar:
                    if let g = try? await db.fetchGrammar(id: entryId) { resolved = .grammar(g) }
                case .query:
                    break
                }
                if let resolved {
                    #if os(macOS)
                    router.isShowingMacHistory = false
                    router.selection = resolved
                    #else
                    if inDiscoverTab {
                        router.zoomHeroKanjiID = nil
                        router.discoverPath.append(resolved)
                    } else {
                        router.iosTab = .search
                        router.navigationPath.append(.entry(resolved))
                    }
                    #endif
                    return
                }
            }
            viewModel.query = entry.title
            #if os(macOS)
            router.isShowingMacHistory = false
            router.macSection = .search
            #else
            router.iosTab = .search
            #endif
        }
    }

    private func openHandwritingDock() {
        dismissSystemKeyboard()
        #if os(iOS)
        router.isShowingHandwritingSheet = true
        #else
        let wasFocused = isSearchFocused
        if wasFocused {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(40))
                withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                    router.isHandwritingDockOpen = true
                }
            }
        } else {
            withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                router.isHandwritingDockOpen = true
            }
        }
        #endif
    }

    private func switchToSystemKeyboard() {
        withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
            router.isHandwritingDockOpen = false
        }
        isSearchFocused = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            guard !router.isHandwritingDockOpen else { return }
            isSearchFocused = true
        }
    }

    private func dismissSystemKeyboard() {
        isSearchFocused = false
        #if os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }

    @ViewBuilder
    private func platformBody(viewModel: SearchViewModel) -> some View {
        #if os(macOS)
        macOSTahoeWorkspace(viewModel: viewModel)
        #else
        ios4TabWorkspace(viewModel: viewModel)
        #endif
    }

    // MARK: - macOS Split Workspace

    #if os(macOS)
    private func macOSTahoeWorkspace(viewModel: SearchViewModel) -> some View {
        NavigationSplitView {
            MacSidebarView(
                router: router,
                viewModel: viewModel,
                launchNamespace: nil,
                isLaunchEmblemDocked: true,
                onOpenHistoryEntry: { entry in
                    openHistoryEntry(entry, viewModel: viewModel)
                }
            )
            .navigationSplitViewColumnWidth(min: 200, ideal: 225, max: 270)
        } content: {
            macOSContentColumn(viewModel: viewModel)
                .navigationSplitViewColumnWidth(min: 330, ideal: 370, max: 450)
        } detail: {
            detailPane(
                for: router.selection,
                showsInlineSideContent: !router.isShowingInspector || !supportsInspector(router.selection),
                navigateTo: { router.selection = $0 }
            )
            .inspector(isPresented: inspectorPresentedBinding) {
                if let active = router.selection, supportsInspector(active) {
                    MacContextualInspectorView(selection: active) { next in
                        router.selection = next
                    }
                    .inspectorColumnWidth(min: 265, ideal: 295, max: 350)
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { router.isShowingSavedItems = true } label: {
                    Label("Từ đã lưu", systemImage: "bookmark.fill")
                }
                Button {
                    router.macSection = .search
                    if router.isHandwritingDockOpen {
                        switchToSystemKeyboard()
                    } else {
                        openHandwritingDock()
                    }
                } label: {
                    Label("Vẽ tay", systemImage: "scribble.variable")
                }
                Button { router.isShowingOCR = true } label: {
                    Label("Quét OCR", systemImage: "text.viewfinder")
                }
                Button { router.isShowingVoiceInput = true } label: {
                    Label("Giọng nói", systemImage: dependencies.voiceInputService.isListening ? "waveform" : "mic")
                }
                Button {
                    withAnimation(Motion.fluid) {
                        router.isShowingInspector.toggle()
                    }
                } label: {
                    Label("Thông tin liên quan", systemImage: "sidebar.right")
                }
                Button { router.isShowingSettings = true } label: {
                    Label("Cài đặt", systemImage: "gearshape")
                }
            }
        }
        .onKeyPress(.downArrow) { router.moveSelection(delta: 1, in: viewModel) }
        .onKeyPress(.upArrow) { router.moveSelection(delta: -1, in: viewModel) }
    }

    private var inspectorPresentedBinding: Binding<Bool> {
        Binding(
            get: { router.isShowingInspector && supportsInspector(router.selection) },
            set: { router.isShowingInspector = $0 }
        )
    }

    @ViewBuilder
    private func macOSContentColumn(viewModel: SearchViewModel) -> some View {
        @Bindable var bindableVM = viewModel
        switch router.macSection {
        case .search:
            if router.isShowingMacHistory {
                SearchHistoryScreen(
                    onOpenHistoryEntry: { entry in
                        openHistoryEntry(entry, viewModel: viewModel)
                    },
                    onSearchHistoryQuery: { query in
                        viewModel.query = query
                        router.isShowingMacHistory = false
                    },
                    onClearHistory: { router.clearLegacySearchHistory(in: modelContext) },
                    onDismissMac: { router.isShowingMacHistory = false }
                )
            } else {
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            SearchBarView(
                                query: $bindableVM.query,
                                liveKanaPreview: viewModel.liveKanaPreview,
                                liveRomajiPreview: viewModel.liveRomajiPreview,
                                isSearching: viewModel.isSearching,
                                isListeningVoice: dependencies.voiceInputService.isListening,
                                isHandwritingActive: router.isHandwritingDockOpen,
                                isFocused: $isSearchFocused,
                                isSearchActive: $isSearchActive,
                                promptText: viewModel.directionMode.promptHint,
                                onSubmitSearch: {
                                    recordSubmittedQueryWhenReady(viewModel.query, viewModel: viewModel)
                                },
                                onApplyKanaConversion: { viewModel.applyLiveKanaConversion() },
                                onOpenHandwriting: {
                                    if router.isHandwritingDockOpen {
                                        switchToSystemKeyboard()
                                    } else {
                                        openHandwritingDock()
                                    }
                                },
                                onRequestKeyboardFromHandwriting: {
                                    switchToSystemKeyboard()
                                },
                                onOpenOCR: { router.isShowingOCR = true },
                                onToggleVoice: { router.isShowingVoiceInput = true },
                                onOpenHistory: { router.openFullHistory() },
                                onCancel: {
                                    cancelActiveSearch(viewModel: viewModel)
                                }
                            )

                            searchMenu(viewModel: viewModel)
                        }

                        SearchScopeBar(selectedTab: $bindableVM.selectedTab, viewModel: viewModel)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(.bar)

                    Divider().overlay(KotoTheme.editorialSeparator)

                    SearchResultsListView(
                        viewModel: viewModel,
                        selection: $router.selection,
                        onOpenHistoryEntry: { entry in
                            openHistoryEntry(entry, viewModel: viewModel)
                        },
                        onSearchHistoryQuery: { query in
                            viewModel.query = query
                        },
                        onOpenFullHistory: { router.openFullHistory() },
                        onClearHistory: { router.clearLegacySearchHistory(in: modelContext) },
                        onSelectJLPT: { viewModel.browseJLPTLevel($0) },
                        onOpenHandwriting: {
                            openHandwritingDock()
                        },
                        onOpenOCR: { router.isShowingOCR = true },
                        onOpenVoice: { router.isShowingVoiceInput = true },
                        onSelectForNavigation: { item in
                            router.selection = item
                        }
                    )
                    .background(AmbientCanvasView())
                    .safeAreaInset(edge: .bottom) {
                        if router.isHandwritingDockOpen {
                            HandwritingDockView(
                                query: $bindableVM.query,
                                onSwitchToKeyboard: {
                                    switchToSystemKeyboard()
                                },
                                onFinishSearch: {
                                    withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                                        router.isHandwritingDockOpen = false
                                    }
                                    recordSubmittedQueryWhenReady(viewModel.query, viewModel: viewModel)
                                }
                            )
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                }
            }

        case .grammar:
            JLPTExplorerView(
                initialLevel: router.activeJLPTLevel,
                initialTab: .grammar,
                onSelectEntry: { router.selection = $0 }
            )

        case .translate:
            TranslateView(initialText: router.pendingTranslateText) { router.selection = $0 }
        }
    }

    private func supportsInspector(_ item: DictionarySelection?) -> Bool {
        switch item {
        case .vocab, .kanji: return true
        case .grammar, .none: return false
        }
    }
    #endif

    @ViewBuilder
    private func searchMenu(viewModel: SearchViewModel) -> some View {
        Menu {
            Button {
                HapticService.selection()
                router.openFullHistory()
            } label: {
                Label("Lịch sử tra cứu", systemImage: "clock.arrow.circlepath")
            }

            Menu {
                ForEach(SearchDirectionMode.allCases) { mode in
                    Button {
                        HapticService.selection()
                        viewModel.directionMode = mode
                    } label: {
                        Label(
                            mode.rawValue,
                            systemImage: viewModel.directionMode == mode ? "checkmark" : "arrow.left.arrow.right"
                        )
                    }
                }
            } label: {
                Label("Chế độ tra cứu", systemImage: "arrow.left.arrow.right")
            }

            Menu {
                Button {
                    HapticService.selection()
                    viewModel.jlptFilter = nil
                } label: {
                    Label("Tất cả cấp độ", systemImage: viewModel.jlptFilter == nil ? "checkmark" : "circle")
                }
                ForEach([5, 4, 3, 2, 1], id: \.self) { level in
                    Button {
                        HapticService.selection()
                        viewModel.jlptFilter = level
                    } label: {
                        Label(
                            KotoTheme.studyTierDisplayName(for: level, showJLPT: showJLPTBadges),
                            systemImage: viewModel.jlptFilter == level ? "checkmark" : "circle"
                        )
                    }
                }
            } label: {
                Label("Bộ lọc cấp độ", systemImage: "books.vertical")
            }

            Section("Công cụ nhập liệu") {
                Button {
                    openHandwritingDock()
                } label: {
                    Label("Vẽ tay Kana / Kanji", systemImage: "scribble.variable")
                }
                Button {
                    router.isShowingOCR = true
                } label: {
                    Label("Quét Camera (OCR)", systemImage: "text.viewfinder")
                }
                Button {
                    router.isShowingVoiceInput = true
                } label: {
                    Label("Tìm bằng giọng nói", systemImage: "mic.fill")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(KotoTheme.aizomeIndigo)
        }
        .accessibilityLabel("Tuỳ chọn tra cứu")
        .help("Tuỳ chọn tra cứu")
    }

    // MARK: - iOS 4-Tab Architecture + Inline Wide Handwriting Dock

    #if os(iOS)
    @ViewBuilder
    private func ios4TabWorkspace(viewModel: SearchViewModel) -> some View {
        if #available(iOS 18.0, *) {
            let tabs = TabView(selection: $router.iosTab) {
                Tab("Trang chủ", systemImage: "house.fill", value: IOSTab.discover) {
                    iosDiscoverTab(viewModel: viewModel)
                }

                Tab("Khám phá", systemImage: "books.vertical.fill", value: IOSTab.grammar) {
                    iosGrammarTab()
                }

                Tab("Dịch câu", systemImage: "character.bubble.fill", value: IOSTab.translate) {
                    iosTranslateTab()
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
            TabView(selection: $router.iosTab) {
                iosDiscoverTab(viewModel: viewModel)
                    .tabItem { Label("Trang chủ", systemImage: "house.fill") }
                    .tag(IOSTab.discover)

                iosGrammarTab()
                    .tabItem { Label("Khám phá", systemImage: "books.vertical.fill") }
                    .tag(IOSTab.grammar)

                iosTranslateTab()
                    .tabItem { Label("Dịch câu", systemImage: "character.bubble.fill") }
                    .tag(IOSTab.translate)

                iosSearchTab(viewModel: viewModel)
                    .tabItem { Label("Tìm kiếm", systemImage: "magnifyingglass") }
                    .tag(IOSTab.search)
            }
            .tint(KotoTheme.aizomeIndigo)
        }
    }

    private func iosGrammarTab() -> some View {
        NavigationStack(path: $router.discoveryGrammarPath) {
            JLPTExplorerView(
                initialLevel: router.activeJLPTLevel,
                initialTab: .grammar,
                onSelectEntry: { router.discoveryGrammarPath.append($0) }
            )
            .navigationDestination(for: DictionarySelection.self) { item in
                detailPane(for: item, showsInlineSideContent: true) { next in
                    router.discoveryGrammarPath.append(next)
                }
                .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    private func iosTranslateTab() -> some View {
        NavigationStack(path: $router.translatePath) {
            TranslateView(initialText: router.pendingTranslateText) { resolved in
                router.translatePath.append(resolved)
            }
            .navigationDestination(for: DictionarySelection.self) { item in
                detailPane(for: item, showsInlineSideContent: true) { next in
                    router.translatePath.append(next)
                }
                .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    private func iosDiscoverTab(viewModel: SearchViewModel) -> some View {
        NavigationStack(path: $router.discoverPath) {
            HomeDashboardView(
                heroNamespace: heroZoomNamespace,
                onOpenHandwriting: {
                    router.isShowingHandwritingSheet = true
                },
                onOpenOCR: { router.isShowingOCR = true },
                onOpenVoice: { router.isShowingVoiceInput = true },
                onOpenTranslate: { router.iosTab = .translate },
                onQuickTranslate: { text in
                    router.pendingTranslateText = text
                    router.iosTab = .translate
                },
                onOpenHistoryEntry: { entry in
                    openHistoryEntry(entry, inDiscoverTab: true, viewModel: viewModel)
                },
                onSearchHistoryQuery: { query in
                    viewModel.query = query
                    router.iosTab = .search
                },
                onClearHistory: {
                    router.clearLegacySearchHistory(in: modelContext)
                },
                onSelectJLPT: { level in
                    router.activeJLPTLevel = level
                    router.iosTab = .grammar
                },
                onSelectHeroKanji: { kanji in
                    router.zoomHeroKanjiID = kanji.id
                    router.discoverPath.append(DictionarySelection.kanji(kanji))
                },
                onSelectEntry: { item in
                    router.zoomHeroKanjiID = nil
                    router.discoverPath.append(item)
                },
                onOpenSavedItems: { router.isShowingSavedItems = true },
                onOpenSettings: { router.isShowingSettings = true }
            )
            .navigationDestination(for: DiscoverRoute.self) { route in
                switch route {
                case .translate(let initialText):
                    TranslateView(initialText: initialText) { resolved in
                        router.zoomHeroKanjiID = nil
                        router.discoverPath.append(resolved)
                    }
                case .jlpt(let level):
                    JLPTExplorerView(initialLevel: level, initialTab: .grammar) { resolved in
                        router.zoomHeroKanjiID = nil
                        router.discoverPath.append(resolved)
                    }
                }
            }
            .navigationDestination(for: DictionarySelection.self) { item in
                let dest = detailPane(for: item, showsInlineSideContent: true) { next in
                    router.zoomHeroKanjiID = nil
                    router.discoverPath.append(next)
                }
                .navigationBarTitleDisplayMode(.inline)

                if #available(iOS 18.0, *),
                   case .kanji(let kanji) = item,
                   router.zoomHeroKanjiID == kanji.id {
                    dest.navigationTransition(.zoom(sourceID: "heroKanji-\(kanji.id)", in: heroZoomNamespace))
                } else {
                    dest
                }
            }
        }
    }

    private func iosSearchTab(viewModel: SearchViewModel) -> some View {
        @Bindable var bindableVM = viewModel
        return NavigationStack(path: $router.navigationPath) {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    SearchBarView(
                        query: $bindableVM.query,
                        liveKanaPreview: viewModel.liveKanaPreview,
                        liveRomajiPreview: viewModel.liveRomajiPreview,
                        isSearching: viewModel.isSearching,
                        isListeningVoice: dependencies.voiceInputService.isListening,
                        isHandwritingActive: router.isHandwritingDockOpen,
                        isFocused: $isSearchFocused,
                        isSearchActive: $isSearchActive,
                        promptText: viewModel.directionMode.promptHint,
                        onSubmitSearch: {
                            recordSubmittedQueryWhenReady(viewModel.query, viewModel: viewModel)
                        },
                        onApplyKanaConversion: { viewModel.applyLiveKanaConversion() },
                        onOpenHandwriting: {
                            if router.isHandwritingDockOpen {
                                switchToSystemKeyboard()
                            } else {
                                openHandwritingDock()
                            }
                        },
                        onRequestKeyboardFromHandwriting: {
                            switchToSystemKeyboard()
                        },
                        onOpenOCR: { router.isShowingOCR = true },
                        onToggleVoice: { router.isShowingVoiceInput = true },
                        onOpenHistory: { router.openFullHistory() },
                        onCancel: {
                            cancelActiveSearch(viewModel: viewModel)
                        }
                    )

                    if isSearchActive {
                        SearchScopeBar(selectedTab: $bindableVM.selectedTab, viewModel: viewModel)
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .asymmetric(
                                        insertion: .opacity
                                            .combined(with: .move(edge: .top))
                                            .combined(with: .scale(scale: 0.96, anchor: .top)),
                                        removal: .opacity
                                            .combined(with: .scale(scale: 0.96, anchor: .top))
                                    )
                            )
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(KotoTheme.editorialCanvas)

                Divider().overlay(KotoTheme.editorialSeparator)

                SearchResultsListView(
                    viewModel: viewModel,
                    selection: $router.selection,
                    onOpenHistoryEntry: { entry in
                        openHistoryEntry(entry, viewModel: viewModel)
                    },
                    onSearchHistoryQuery: { query in
                        viewModel.query = query
                    },
                    onOpenFullHistory: { router.openFullHistory() },
                    onClearHistory: { router.clearLegacySearchHistory(in: modelContext) },
                    onSelectJLPT: { viewModel.browseJLPTLevel($0) },
                    onOpenHandwriting: {
                        openHandwritingDock()
                    },
                    onOpenOCR: { router.isShowingOCR = true },
                    onOpenVoice: { router.isShowingVoiceInput = true },
                    onSelectForNavigation: { item in
                        router.navigationPath.append(.entry(item))
                    }
                )
            }
            .background(AmbientCanvasView())
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                if router.isHandwritingDockOpen {
                    HandwritingDockView(
                        query: $bindableVM.query,
                        onSwitchToKeyboard: {
                            switchToSystemKeyboard()
                        },
                        onFinishSearch: {
                            withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                                router.isHandwritingDockOpen = false
                            }
                            recordSubmittedQueryWhenReady(viewModel.query, viewModel: viewModel)
                        }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .onChange(of: isSearchFocused) { _, focused in
                if focused && router.isHandwritingDockOpen {
                    switchToSystemKeyboard()
                }
            }
            .navigationTitle("Tìm kiếm")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    searchMenu(viewModel: viewModel)
                }
            }
            .navigationDestination(for: SearchRoute.self) { route in
                switch route {
                case .history:
                    SearchHistoryScreen(
                        onOpenHistoryEntry: { entry in
                            openHistoryEntry(entry, viewModel: viewModel)
                        },
                        onSearchHistoryQuery: { query in
                            viewModel.query = query
                        },
                        onClearHistory: { router.clearLegacySearchHistory(in: modelContext) }
                    )
                case .entry(let item):
                    detailPane(for: item, showsInlineSideContent: true) { next in
                        router.navigationPath.append(.entry(next))
                    }
                    .navigationBarTitleDisplayMode(.inline)
                }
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
            KanjiDetailView(entry: entry, showsInlineSideContent: showsInlineSideContent) { vocab in
                navigateTo(.vocab(vocab))
            }
        case .grammar(let entry):
            GrammarDetailView(entry: entry, onSelectEntry: navigateTo)
        case nil:
            ContentUnavailableView(
                "Chọn một mục để xem chi tiết",
                systemImage: "book.pages",
                description: Text("Nhấn ⌘K để tìm kiếm, ⌘1–5 để chuyển bộ lọc, ↑/↓ để di chuyển.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AmbientCanvasView())
        }
    }
}
