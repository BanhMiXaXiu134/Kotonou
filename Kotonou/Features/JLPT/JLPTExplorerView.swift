import SwiftData
import SwiftUI

public enum JLPTStudyTab: String, CaseIterable, Identifiable, Sendable {
    case grammar = "Ngữ pháp"
    case vocab = "Từ vựng"
    case kanji = "Hán tự"

    public var id: String { rawValue }
}

public enum JLPTStudyFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "Tất cả"
    case unlearned = "Chưa học"
    case saved = "Đã lưu"

    public var id: String { rawValue }
}

/// Browsable Pure Japanese Study Library (`Nhập môn`–`Văn chương`) across Grammar, Vocabulary, and Kanji.
public struct JLPTExplorerView: View {
    public var initialLevel: Int
    public var onSelectEntry: ((DictionarySelection) -> Void)?
    public var onReviewLevel: ((Set<String>, String) -> Void)?

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(KotoSettingsKeys.showJLPTBadges) private var showJLPTBadges: Bool = false
    @Query private var savedItems: [SavedItem]

    @State private var selectedLevel: Int
    @State private var selectedTab: JLPTStudyTab
    @State private var studyFilter: JLPTStudyFilter = .all
    @State private var selectedRadical: String? = nil
    @State private var useKanjiGrid: Bool = true

    @State private var vocabItems: [VocabEntry] = []
    @State private var kanjiItems: [KanjiEntry] = []
    @State private var grammarItems: [GrammarEntry] = []
    @State private var cachedFilteredVocab: [VocabEntry] = []
    @State private var cachedFilteredKanji: [KanjiEntry] = []
    @State private var cachedFilteredGrammar: [GrammarEntry] = []
    @State private var cachedSavedCount: Int = 0

    @State private var totalCounts: (vocab: Int, kanji: Int, grammar: Int) = (0, 0, 0)
    @State private var loadedLevel: Int? = nil
    @State private var cachedSavedVocabIDs: Set<Int64> = []
    @State private var cachedSavedKanjiIDs: Set<Int64> = []
    @State private var cachedSavedGrammarIDs: Set<Int64> = []
    @State private var isLoading = false
    @State private var isLoadingMore = false

    @Namespace private var tabNamespace
    @Namespace private var levelNamespace

    public init(
        initialLevel: Int = 5,
        initialTab: JLPTStudyTab = .grammar,
        onSelectEntry: ((DictionarySelection) -> Void)? = nil,
        onReviewLevel: ((Set<String>, String) -> Void)? = nil
    ) {
        self.initialLevel = initialLevel
        self.onSelectEntry = onSelectEntry
        self.onReviewLevel = onReviewLevel
        self._selectedLevel = State(initialValue: min(5, max(1, initialLevel)))
        self._selectedTab = State(initialValue: initialTab)
    }

    private var savedVocabIDs: Set<Int64> { cachedSavedVocabIDs }
    private var savedKanjiIDs: Set<Int64> { cachedSavedKanjiIDs }
    private var savedGrammarIDs: Set<Int64> { cachedSavedGrammarIDs }

    private func rebuildSavedIDs() {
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
        cachedSavedVocabIDs = v
        cachedSavedKanjiIDs = k
        cachedSavedGrammarIDs = g
        rebuildFilteredItems()
    }

    private func rebuildFilteredItems() {
        switch studyFilter {
        case .all:
            cachedFilteredVocab = vocabItems
            cachedFilteredKanji = kanjiItems
            cachedFilteredGrammar = grammarItems
        case .saved:
            cachedFilteredVocab = vocabItems.filter { cachedSavedVocabIDs.contains($0.id) }
            cachedFilteredKanji = kanjiItems.filter { cachedSavedKanjiIDs.contains($0.id) }
            cachedFilteredGrammar = grammarItems.filter { cachedSavedGrammarIDs.contains($0.id) }
        case .unlearned:
            cachedFilteredVocab = vocabItems.filter { !cachedSavedVocabIDs.contains($0.id) }
            cachedFilteredKanji = kanjiItems.filter { !cachedSavedKanjiIDs.contains($0.id) }
            cachedFilteredGrammar = grammarItems.filter { !cachedSavedGrammarIDs.contains($0.id) }
        }
        if let rad = selectedRadical, !rad.isEmpty {
            cachedFilteredKanji = cachedFilteredKanji.filter { $0.radicalChar == rad }
        }
        cachedSavedCount = vocabItems.count { cachedSavedVocabIDs.contains($0.id) }
            + kanjiItems.count { cachedSavedKanjiIDs.contains($0.id) }
            + grammarItems.count { cachedSavedGrammarIDs.contains($0.id) }
    }

    private var availableRadicals: [(char: String, count: Int)] {
        var counts: [String: Int] = [:]
        for k in kanjiItems {
            if let rad = k.radicalChar, !rad.isEmpty {
                counts[rad, default: 0] += 1
            }
        }
        return counts
            .map { (char: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.char < $1.char }
    }

    private var savedCountInLoadedLevel: Int {
        cachedSavedCount
    }

    private var currentTierTitle: String {
        KotoTheme.studyTierDisplayName(for: selectedLevel, showJLPT: showJLPTBadges)
    }

    private var totalEntriesInLevel: Int {
        totalCounts.vocab + totalCounts.kanji + totalCounts.grammar
    }

    private var levelSavedEntryKeys: Set<String> {
        var keys = Set<String>()
        for v in vocabItems where savedVocabIDs.contains(v.id) {
            keys.insert("vocab:\(v.id)")
        }
        for k in kanjiItems where savedKanjiIDs.contains(k.id) {
            keys.insert("kanji:\(k.id)")
        }
        for g in grammarItems where savedGrammarIDs.contains(g.id) {
            keys.insert("grammar:\(g.id)")
        }
        return keys
    }

    public var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                levelPickerRow

                masteryHeaderCard

                scopeAndFilterRow
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 10)

            Divider().overlay(KotoTheme.editorialSeparator)

            contentArea
        }
        .background(AmbientCanvasView())
        .navigationTitle("Khám phá Tiếng Nhật")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            rebuildSavedIDs()
        }
        .onChange(of: savedItems.count) { _, _ in
            rebuildSavedIDs()
        }
        .onChange(of: studyFilter) { _, _ in
            rebuildFilteredItems()
        }
        .onChange(of: selectedRadical) { _, _ in
            rebuildFilteredItems()
        }
        .onChange(of: initialLevel) { _, newLevel in
            selectedLevel = min(5, max(1, newLevel))
        }
        .task(id: selectedLevel) {
            await loadInitialLevelData()
        }
        .onDisappear {
            TranslationCoordinator.shared.cancelPrefetch()
        }
    }

    // MARK: - Header Controls

    private var levelPickerRow: some View {
        AdaptiveGlassContainer(spacing: 6) {
            HStack(spacing: 6) {
                ForEach([5, 4, 3, 2, 1], id: \.self) { level in
                    let active = selectedLevel == level
                    let color = KotoTheme.jlptColor(for: level)
                    Button {
                        HapticService.selection()
                        withAnimation(reduceMotion ? nil : Motion.glassMorph) {
                            selectedLevel = level
                        }
                    } label: {
                        Text(KotoTheme.studyTierShortLabel(for: level, showJLPT: showJLPTBadges))
                            .font(.system(size: showJLPTBadges ? 14 : 11, weight: .heavy, design: .rounded))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .foregroundStyle(active ? color : KotoTheme.inkSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 9)
                            .background {
                                if active {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color.clear)
                                        .liquidGlassCard(
                                            cornerRadius: 12,
                                            tint: color.opacity(0.22),
                                            interactive: true
                                        )
                                        .adaptiveGlassEffectID("jlptLevel", in: levelNamespace)
                                } else {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(KotoTheme.editorialSurface.opacity(0.68))
                                }
                            }
                    }
                    .buttonStyle(.tactile)
                }
            }
            .padding(3)
        }
        .animation(reduceMotion ? nil : Motion.glassMorph, value: selectedLevel)
    }

    private var masteryHeaderCard: some View {
        let info = KotoTheme.jlptStageInfo(for: selectedLevel)
        return HStack(spacing: 12) {
            Text(info.kanjiSubtitle)
                .font(KotoTheme.minchoFont(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .background(info.accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(currentTierTitle)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(KotoTheme.inkPrimary)

                Text("Ngữ pháp \(totalCounts.grammar) • Từ vựng \(totalCounts.vocab) • Hán tự \(totalCounts.kanji)")
                    .font(.caption.monospacedDigit())
                    .contentTransition(.numericText())
                    .foregroundStyle(KotoTheme.inkSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)
        }
        .padding(12)
        .nintendoCard(cornerRadius: 16)
    }

    private var scopeAndFilterRow: some View {
        VStack(spacing: 8) {
            AdaptiveGlassContainer(spacing: 6) {
                HStack(spacing: 4) {
                    ForEach(JLPTStudyTab.allCases) { tab in
                        let active = selectedTab == tab
                        Button {
                            HapticService.selection()
                            withAnimation(reduceMotion ? nil : Motion.glassMorph) {
                                selectedTab = tab
                            }
                        } label: {
                            Text(tab.rawValue)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(active ? KotoTheme.aizomeIndigo : KotoTheme.inkSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background {
                                    if active {
                                        Capsule()
                                            .fill(Color.clear)
                                            .liquidGlassCapsule(
                                                tint: KotoTheme.aizomeIndigo.opacity(0.18),
                                                interactive: true
                                            )
                                            .adaptiveGlassEffectID("jlptTab", in: tabNamespace)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(KotoTheme.editorialSubtleSurface.opacity(0.85), in: Capsule())
            }
            .animation(reduceMotion ? nil : Motion.glassMorph, value: selectedTab)

            HStack(spacing: 8) {
                ForEach(JLPTStudyFilter.allCases) { f in
                    let active = studyFilter == f
                    Button {
                        HapticService.selection()
                        studyFilter = f
                    } label: {
                        Text(f.rawValue)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(active ? Color.white : KotoTheme.inkSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                active ? KotoTheme.aizomeIndigo : KotoTheme.editorialSubtleSurface,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.tactile)
                }

                Spacer()

                if selectedTab == .kanji {
                    Button {
                        HapticService.selection()
                        withAnimation(reduceMotion ? nil : Motion.snappy) {
                            useKanjiGrid.toggle()
                        }
                    } label: {
                        Image(systemName: useKanjiGrid ? "list.bullet" : "square.grid.3x3")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Đổi kiểu xem Hán tự")
                }
            }

            if selectedTab == .kanji && !availableRadicals.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Button {
                            HapticService.selection()
                            selectedRadical = nil
                        } label: {
                            Text("Bộ thủ: Tất cả")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(selectedRadical == nil ? .white : KotoTheme.inkSecondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background(
                                    selectedRadical == nil ? KotoTheme.aizomeIndigo : KotoTheme.editorialSubtleSurface,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)

                        ForEach(availableRadicals.prefix(18), id: \.char) { item in
                            let isActive = selectedRadical == item.char
                            Button {
                                HapticService.selection()
                                selectedRadical = isActive ? nil : item.char
                            } label: {
                                HStack(spacing: 3) {
                                    Text(item.char)
                                        .font(KotoTheme.minchoFont(size: 13, weight: .bold))
                                    Text("\(item.count)")
                                        .font(.system(size: 9.5, weight: .bold, design: .rounded).monospacedDigit())
                                        .opacity(0.8)
                                }
                                .foregroundStyle(isActive ? .white : KotoTheme.inkPrimary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    isActive ? KotoTheme.hanVietAccent : KotoTheme.editorialSurface,
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().strokeBorder(
                                        isActive ? Color.clear : KotoTheme.editorialSeparator,
                                        lineWidth: 0.8
                                    )
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 1)
                }
            }
        }
    }

    // MARK: - Content Lists & Grids

    @ViewBuilder
    private var contentArea: some View {
        if isLoading {
            VStack {
                Spacer()
                ProgressView("Đang tải dữ liệu \(currentTierTitle)...")
                Spacer()
            }
        } else {
            switch selectedTab {
            case .vocab:
                vocabListView
            case .kanji:
                if useKanjiGrid {
                    kanjiGridView
                } else {
                    kanjiListView
                }
            case .grammar:
                grammarListView
            }
        }
    }

    private var filteredVocab: [VocabEntry] { cachedFilteredVocab }
    private var filteredKanji: [KanjiEntry] { cachedFilteredKanji }
    private var filteredGrammar: [GrammarEntry] { cachedFilteredGrammar }

    private var vocabListView: some View {
        Group {
            if filteredVocab.isEmpty {
                emptyFilterState
            } else {
                List {
                    ForEach(filteredVocab) { entry in
                        Button {
                            HapticService.selection()
                            onSelectEntry?(.vocab(entry))
                        } label: {
                            HStack(spacing: 10) {
                                VocabResultRow(entry: entry, hanViet: entry.hanViet, isSaved: savedVocabIDs.contains(entry.id))
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(KotoTheme.editorialSeparator)
                    }

                    if vocabItems.count < totalCounts.vocab {
                        loadMoreRow(title: "Tải thêm từ vựng \(currentTierTitle)") {
                            await loadMoreVocab()
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .adaptiveSoftScrollEdgeEffect()
            }
        }
    }

    private var kanjiGridView: some View {
        Group {
            if filteredKanji.isEmpty {
                emptyFilterState
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4),
                        spacing: 10
                    ) {
                        ForEach(filteredKanji) { kanji in
                            let saved = savedKanjiIDs.contains(kanji.id)
                            Button {
                                HapticService.selection()
                                onSelectEntry?(.kanji(kanji))
                            } label: {
                                ZStack(alignment: .topTrailing) {
                                    VStack(spacing: 4) {
                                        Text(kanji.literal)
                                            .font(.system(size: 30, weight: .semibold))
                                            .foregroundStyle(KotoTheme.aizomeIndigo)
                                        if !kanji.hanViet.isEmpty {
                                            Text(kanji.hanViet)
                                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                                .foregroundStyle(KotoTheme.hanVietAccent)
                                                .lineLimit(1)
                                        }
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .strokeBorder(saved ? KotoTheme.aizomeIndigo : KotoTheme.editorialSeparator, lineWidth: saved ? 1.2 : 0.7)
                                    )

                                    if saved {
                                        Circle()
                                            .fill(KotoTheme.aizomeIndigo)
                                            .frame(width: 7, height: 7)
                                            .padding(6)
                                    }
                                }
                            }
                            .buttonStyle(.tactile)
                        }
                    }
                    .padding(16)

                    if kanjiItems.count < totalCounts.kanji {
                        Button("Tải thêm Hán tự \(currentTierTitle)") {
                            Task { await loadMoreKanji() }
                        }
                        .adaptiveGlassButtonStyle()
                        .padding(.bottom, 24)
                    }
                }
                .adaptiveSoftScrollEdgeEffect()
            }
        }
    }

    private var kanjiListView: some View {
        Group {
            if filteredKanji.isEmpty {
                emptyFilterState
            } else {
                List {
                    ForEach(filteredKanji) { entry in
                        Button {
                            HapticService.selection()
                            onSelectEntry?(.kanji(entry))
                        } label: {
                            HStack(spacing: 10) {
                                KanjiResultRow(entry: entry)
                                if savedKanjiIDs.contains(entry.id) {
                                    Image(systemName: "bookmark.fill")
                                        .font(.caption)
                                        .foregroundStyle(KotoTheme.aizomeIndigo)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(KotoTheme.editorialSeparator)
                    }

                    if kanjiItems.count < totalCounts.kanji {
                        loadMoreRow(title: "Tải thêm Hán tự \(currentTierTitle)") {
                            await loadMoreKanji()
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .adaptiveSoftScrollEdgeEffect()
            }
        }
    }

    private var grammarListView: some View {
        Group {
            if filteredGrammar.isEmpty {
                emptyFilterState
            } else {
                List {
                    ForEach(filteredGrammar) { entry in
                        Button {
                            HapticService.selection()
                            onSelectEntry?(.grammar(entry))
                        } label: {
                            HStack(spacing: 10) {
                                GrammarResultRow(entry: entry)
                                if savedGrammarIDs.contains(entry.id) {
                                    Image(systemName: "bookmark.fill")
                                        .font(.caption)
                                        .foregroundStyle(KotoTheme.aizomeIndigo)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(KotoTheme.editorialSeparator)
                    }

                    if grammarItems.count < totalCounts.grammar {
                        loadMoreRow(title: "Tải thêm ngữ pháp \(currentTierTitle)") {
                            await loadMoreGrammar()
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .adaptiveSoftScrollEdgeEffect()
            }
        }
    }

    private var emptyFilterState: some View {
        ContentUnavailableView(
            "Không có mục phù hợp",
            systemImage: "tray",
            description: Text("Thử chuyển bộ lọc sang 'Tất cả' hoặc lưu thêm mục từ \(currentTierTitle).")
        )
    }

    private func loadMoreRow(title: String, action: @escaping () async -> Void) -> some View {
        HStack {
            Spacer()
            if isLoadingMore {
                ProgressView()
            } else {
                Button(title) {
                    Task { await action() }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(KotoTheme.aizomeIndigo)
            }
            Spacer()
        }
        .padding(.vertical, 8)
        .listRowBackground(Color.clear)
    }

    // MARK: - Data Loading

    private func loadInitialLevelData() async {
        guard loadedLevel != selectedLevel,
              let db = dependencies.database else { return }
        isLoading = true
        let lvl = selectedLevel
        do {
            async let counts = db.fetchJLPTCounts(jlptLevel: lvl)
            async let vocabs = db.fetchVocab(jlptLevel: lvl, limit: 80, offset: 0)
            async let kanjis = db.fetchKanji(jlptLevel: lvl, limit: 120, offset: 0)
            async let grammars = db.fetchGrammar(jlptLevel: lvl, limit: 120, offset: 0)

            totalCounts = try await counts
            vocabItems = try await vocabs
            kanjiItems = try await kanjis
            grammarItems = try await grammars
            loadedLevel = lvl
            rebuildFilteredItems()
            TranslationCoordinator.shared.prefetchGrammarLevel(grammarItems, database: db)
        } catch {
            vocabItems = []
            kanjiItems = []
            grammarItems = []
            rebuildFilteredItems()
        }
        isLoading = false
    }

    private func loadMoreVocab() async {
        guard !isLoadingMore, let db = dependencies.database else { return }
        isLoadingMore = true
        if let more = try? await db.fetchVocab(jlptLevel: selectedLevel, limit: 80, offset: vocabItems.count) {
            let existingIDs = Set(vocabItems.map(\.id))
            vocabItems.append(contentsOf: more.filter { !existingIDs.contains($0.id) })
            rebuildFilteredItems()
        }
        isLoadingMore = false
    }

    private func loadMoreKanji() async {
        guard !isLoadingMore, let db = dependencies.database else { return }
        isLoadingMore = true
        if let more = try? await db.fetchKanji(jlptLevel: selectedLevel, limit: 120, offset: kanjiItems.count) {
            let existingIDs = Set(kanjiItems.map(\.id))
            kanjiItems.append(contentsOf: more.filter { !existingIDs.contains($0.id) })
            rebuildFilteredItems()
        }
        isLoadingMore = false
    }

    private func loadMoreGrammar() async {
        guard !isLoadingMore, let db = dependencies.database else { return }
        isLoadingMore = true
        if let more = try? await db.fetchGrammar(jlptLevel: selectedLevel, limit: 100, offset: grammarItems.count) {
            let existingIDs = Set(grammarItems.map(\.id))
            grammarItems.append(contentsOf: more.filter { !existingIDs.contains($0.id) })
            rebuildFilteredItems()
            TranslationCoordinator.shared.prefetchGrammarLevel(grammarItems, database: db)
        }
        isLoadingMore = false
    }
}
