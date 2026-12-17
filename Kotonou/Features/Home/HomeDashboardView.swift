import SwiftData
import SwiftUI

/// Tactile Nintendo-inspired **Kotonou (言能)** home screen:
/// - Japanese greeting + Kotonou wordmark + Dojo Rank
/// - Mon–Sun Hanko `済` attendance strip
/// - Crisp Calligraphy Tile Card for "Hán tự hôm nay" with live stroke animation
/// - Quick-Translate card (no system `PasteButton`)
/// - Collectible Nintendo Stage Tiles for JLPT Grammar (`N5` -> `N1`)
public struct HomeDashboardView: View {
    var heroNamespace: Namespace.ID?
    var launchNamespace: Namespace.ID?
    var isLaunchEmblemDocked: Bool
    let onOpenHandwriting: () -> Void
    let onOpenOCR: () -> Void
    let onOpenVoice: () -> Void
    let onOpenTranslate: () -> Void
    let onQuickTranslate: (String) -> Void
    let onOpenHistoryEntry: (SearchHistoryEntry) -> Void
    let onSearchHistoryQuery: (String) -> Void
    let onClearHistory: () -> Void
    let onSelectJLPTGrammar: (Int) -> Void
    let onSelectHeroKanji: (KanjiEntry) -> Void
    let onSelectEntry: (DictionarySelection) -> Void
    let onOpenSavedItems: () -> Void
    let onOpenSettings: () -> Void

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query private var savedItems: [SavedItem]

    @AppStorage("targetJLPTLevel") private var targetJLPTLevel: Int = 5
    @AppStorage(KotoSettingsKeys.showJLPTBadges) private var showJLPTBadges: Bool = false
    @State private var stampStore = StudyStampStore.shared
    @State private var dailyPack: DailyStudyPack?
    @State private var grammarCountsByLevel: [Int: Int] = [:]
    @State private var didAppear = false
    @State private var isShowingDojoPopover = false
    @State private var hapticTick = 0
    @State private var dojoKanjiEntry: KanjiEntry?

    public init(
        heroNamespace: Namespace.ID? = nil,
        launchNamespace: Namespace.ID? = nil,
        isLaunchEmblemDocked: Bool = true,
        onOpenHandwriting: @escaping () -> Void,
        onOpenOCR: @escaping () -> Void,
        onOpenVoice: @escaping () -> Void,
        onOpenTranslate: @escaping () -> Void = {},
        onQuickTranslate: @escaping (String) -> Void = { _ in },
        onOpenHistoryEntry: @escaping (SearchHistoryEntry) -> Void,
        onSearchHistoryQuery: @escaping (String) -> Void,
        onClearHistory: @escaping () -> Void,
        onSelectJLPT: @escaping (Int) -> Void,
        onSelectHeroKanji: @escaping (KanjiEntry) -> Void = { _ in },
        onSelectEntry: @escaping (DictionarySelection) -> Void,
        onOpenSavedItems: @escaping () -> Void = {},
        onOpenSettings: @escaping () -> Void
    ) {
        self.heroNamespace = heroNamespace
        self.launchNamespace = launchNamespace
        self.isLaunchEmblemDocked = isLaunchEmblemDocked
        self.onOpenHandwriting = onOpenHandwriting
        self.onOpenOCR = onOpenOCR
        self.onOpenVoice = onOpenVoice
        self.onOpenTranslate = onOpenTranslate
        self.onQuickTranslate = onQuickTranslate
        self.onOpenHistoryEntry = onOpenHistoryEntry
        self.onSearchHistoryQuery = onSearchHistoryQuery
        self.onClearHistory = onClearHistory
        self.onSelectJLPTGrammar = onSelectJLPT
        self.onSelectHeroKanji = onSelectHeroKanji
        self.onSelectEntry = onSelectEntry
        self.onOpenSavedItems = onOpenSavedItems
        self.onOpenSettings = onOpenSettings
    }

    private var totalReviewsCount: Int {
        savedItems.reduce(0) { $0 + $1.repetitions }
    }

    private var preferredQuizKanjiLiterals: [String] {
        var literals: [String] = []
        var seen = Set<String>()
        for text in savedItems.map(\.headword) + dependencies.searchHistoryStore.entries.map(\.title) {
            for ch in text where HandwritingTemplateStore.isValidKanjiLiteral(String(ch)) {
                let lit = String(ch)
                if seen.insert(lit).inserted {
                    literals.append(lit)
                    if literals.count >= 25 { return literals }
                }
            }
        }
        return literals
    }

    private var currentDojoRank: DojoRank {
        stampStore.dojoRank(savedCount: savedItems.count, totalReviews: totalReviewsCount)
    }

    private var japaneseGreeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 4..<11: return "おはようございます"
        case 11..<18: return "こんにちは"
        default: return "こんばんは"
        }
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                editorialBrandHeader
                    .opacity(didAppear ? 1 : 0)
                    .offset(y: didAppear || reduceMotion ? 0 : 8)
                    .animation(reduceMotion ? nil : Motion.nintendoSnap, value: didAppear)

                StudyStampCardView(
                    savedCount: savedItems.count,
                    onOpenSavedItems: onOpenSavedItems
                )
                .opacity(didAppear ? 1 : 0)
                .offset(y: didAppear || reduceMotion ? 0 : 10)
                .animation(reduceMotion ? nil : Motion.nintendoSnap.delay(0.02), value: didAppear)

                DailyKanjiCardView(
                    targetLevel: targetJLPTLevel,
                    preferredLiterals: preferredQuizKanjiLiterals,
                    onSelectKanji: onSelectHeroKanji,
                    onOpenWritingPractice: { kanji in
                        dojoKanjiEntry = kanji
                    }
                )
                .opacity(didAppear ? 1 : 0)
                .offset(y: didAppear || reduceMotion ? 0 : 10)
                .animation(reduceMotion ? nil : Motion.nintendoSnap.delay(0.04), value: didAppear)

                jlptGrammarStageSection
                    .opacity(didAppear ? 1 : 0)
                    .offset(y: didAppear || reduceMotion ? 0 : 10)
                    .animation(reduceMotion ? nil : Motion.gentle.delay(0.09), value: didAppear)

                if !dependencies.searchHistoryStore.entries.isEmpty {
                    recentSearchesSection
                        .opacity(didAppear ? 1 : 0)
                        .offset(y: didAppear || reduceMotion ? 0 : 10)
                        .animation(reduceMotion ? nil : Motion.gentle.delay(0.10), value: didAppear)
                }

                if let words = dailyPack?.vocabItems, !words.isEmpty {
                    dailyWordsSection(words)
                        .opacity(didAppear ? 1 : 0)
                        .offset(y: didAppear || reduceMotion ? 0 : 10)
                        .animation(reduceMotion ? nil : Motion.gentle.delay(0.12), value: didAppear)
                }
            }
            .padding(.horizontal, KotoTheme.screenHorizontalPadding)
            .padding(.top, 6)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .adaptiveSoftScrollEdgeEffect()
        .background(AmbientCanvasView())
        .navigationTitle("")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.impact(flexibility: .soft), trigger: hapticTick)
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    ForEach([5, 4, 3, 2, 1], id: \.self) { level in
                        Button {
                            HapticService.selection()
                            targetJLPTLevel = level
                        } label: {
                            Label(
                                "Mục tiêu \(KotoTheme.studyTierDisplayName(for: level, showJLPT: showJLPTBadges))",
                                systemImage: targetJLPTLevel == level ? "checkmark" : "circle"
                            )
                        }
                    }
                } label: {
                    Text(KotoTheme.studyTierShortLabel(for: targetJLPTLevel, showJLPT: showJLPTBadges))
                        .font(.subheadline.weight(.heavy))
                        .foregroundStyle(KotoTheme.jlptColor(for: targetJLPTLevel))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .liquidGlassPill(
                            tint: KotoTheme.jlptColor(for: targetJLPTLevel).opacity(0.18),
                            interactive: true
                        )
                }
                .accessibilityLabel("Chọn mục tiêu \(KotoTheme.studyTierDisplayName(for: targetJLPTLevel, showJLPT: showJLPTBadges))")

                Button {
                    HapticService.selection()
                    onOpenSavedItems()
                } label: {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                        .frame(width: 30, height: 30)
                        .liquidGlassCircle(interactive: true)
                }
                .accessibilityLabel("Từ đã lưu")

                Button {
                    HapticService.selection()
                    onOpenSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(KotoTheme.inkPrimary)
                        .frame(width: 30, height: 30)
                        .liquidGlassCircle(interactive: true)
                }
                .accessibilityLabel("Cài đặt")
            }
        }
        .onAppear {
            didAppear = true
            stampStore.syncReviewedDates(savedItems.compactMap(\.lastReviewedAt))
        }
        .task(id: targetJLPTLevel) {
            await loadDailyPack()
        }
        .task {
            await loadAllGrammarCounts()
        }
        .sheet(item: $dojoKanjiEntry) { kanji in
            KanjiWritingPracticeView(entry: kanji)
        }
    }

    // MARK: - Editorial Header + Dojo Rank

    private var editorialBrandHeader: some View {
        let rank = currentDojoRank
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(japaneseGreeting)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(KotoTheme.inkSecondary)

                if let launchNamespace, !reduceMotion {
                    if isLaunchEmblemDocked {
                        KotonouBrandMark(size: .regular)
                            .matchedGeometryEffect(id: "kotonouBrandEmblem", in: launchNamespace)
                    } else {
                        KotonouBrandMark(size: .regular)
                            .opacity(0)
                    }
                } else {
                    KotonouBrandMark(size: .regular)
                        .opacity(isLaunchEmblemDocked ? 1 : 0)
                }
            }

            Spacer(minLength: 8)

            Button {
                hapticTick += 1
                HapticService.selection()
                isShowingDojoPopover.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text(rank.kanji)
                        .font(KotoTheme.minchoFont(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(KotoTheme.aizomeIndigo, in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                    VStack(alignment: .leading, spacing: 1) {
                        Text(rank.titleVi)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(KotoTheme.inkPrimary)
                        Text("\(stampStore.totalStampedDays) ngày học")
                            .font(.system(size: 10, design: .rounded).monospacedDigit())
                            .foregroundStyle(KotoTheme.inkSecondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 1.5)
                )
            }
            .buttonStyle(.plain)
            .popover(isPresented: $isShowingDojoPopover) {
                dojoRankPopover(rank: rank)
            }
        }
        .padding(.top, 2)
    }

    private func dojoRankPopover(rank: DojoRank) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(rank.kanji)
                    .font(KotoTheme.minchoFont(size: 22, weight: .bold))
                    .foregroundStyle(KotoTheme.hanVietAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cấp bậc Võ đường: \(rank.titleVi)")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(KotoTheme.inkPrimary)
                    Text("\(rank.currentScore) / \(rank.nextMilestoneScore) điểm rèn luyện")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(KotoTheme.inkSecondary)
                }
            }

            ProgressView(value: Double(rank.currentScore), total: Double(max(1, rank.nextMilestoneScore)))
                .tint(KotoTheme.aizomeIndigo)

            Text("Lưu từ yêu thích hoặc dịch câu hằng ngày để đóng dấu 済 và thăng cấp.")
                .font(.caption)
                .foregroundStyle(KotoTheme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 270)
        .presentationCompactAdaptation(.popover)
    }

    // MARK: - Collectible Nintendo Stage Tiles: "Thư viện Tiếng Nhật"

    private var jlptGrammarStageSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailSectionHeader(
                "Thư viện Tiếng Nhật",
                systemImage: "books.vertical.fill",
                trailingText: showJLPTBadges ? "N5 → N1" : "Nhập môn → Văn chương"
            )

            VStack(spacing: 10) {
                ForEach([5, 4, 3, 2, 1], id: \.self) { level in
                    let info = KotoTheme.jlptStageInfo(for: level)
                    let count = grammarCountsByLevel[level] ?? 0
                    let isTarget = targetJLPTLevel == level

                    Button {
                        hapticTick += 1
                        HapticService.impact(.light)
                        onSelectJLPTGrammar(level)
                    } label: {
                        HStack(spacing: 12) {
                            Text(showJLPTBadges ? "N\(level)" : info.kanjiSubtitle)
                                .font(showJLPTBadges ? .system(size: 16, weight: .heavy, design: .rounded) : KotoTheme.minchoFont(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .background(info.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(KotoTheme.studyTierDisplayName(for: level, showJLPT: showJLPTBadges))
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(KotoTheme.inkPrimary)

                                    if isTarget {
                                        Text("Mục tiêu")
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundStyle(info.accent)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(info.accent.opacity(0.14), in: Capsule())
                                    }
                                }

                                Text("\(info.kanjiSubtitle) • \(count > 0 ? "\(count) mẫu diễn đạt" : "Ngữ pháp & Hán tự cốt lõi")")
                                    .font(.caption)
                                    .foregroundStyle(KotoTheme.inkSecondary)
                            }

                            Spacer(minLength: 4)

                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(KotoTheme.inkTertiary)
                        }
                        .padding(12)
                        .nintendoCard(
                            cornerRadius: 16,
                            borderColor: isTarget ? info.accent.opacity(0.55) : KotoTheme.editorialSeparator
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Recent Searches Horizontal Rail

    private var recentSearchesSection: some View {
        let store = dependencies.searchHistoryStore
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                DetailSectionHeader("Tra gần đây", systemImage: "clock.arrow.circlepath")
                Spacer()
                Button("Xoá tất cả") {
                    hapticTick += 1
                    HapticService.selection()
                    withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                        store.clearAll()
                        onClearHistory()
                    }
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(KotoTheme.hanVietAccent)
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(store.entries.prefix(12)) { entry in
                        HStack(spacing: 6) {
                            Button {
                                hapticTick += 1
                                HapticService.selection()
                                if entry.kind == .query {
                                    onSearchHistoryQuery(entry.title)
                                } else {
                                    onOpenHistoryEntry(entry)
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    if entry.isPinned {
                                        Image(systemName: "pin.fill")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(KotoTheme.hanVietAccent)
                                    }
                                    Text(entry.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(KotoTheme.inkPrimary)
                                    if let hv = entry.hanViet, !hv.isEmpty {
                                        Text(hv)
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundStyle(KotoTheme.hanVietAccent)
                                    }
                                }
                            }
                            .buttonStyle(.plain)

                            Button {
                                HapticService.selection()
                                withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                                    store.delete(id: entry.id)
                                }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(KotoTheme.inkTertiary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(KotoTheme.editorialSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(KotoTheme.editorialSeparator, lineWidth: 1.5))
                    }
                }
            }
        }
    }

    // MARK: - Curated Daily Vocabulary

    private func dailyWordsSection(_ words: [VocabEntry]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailSectionHeader(
                "Từ vựng gợi ý hôm nay",
                systemImage: "book.pages",
                trailingText: KotoTheme.studyTierShortLabel(for: targetJLPTLevel, showJLPT: showJLPTBadges)
            )

            VStack(spacing: 0) {
                ForEach(Array(words.enumerated()), id: \.element.id) { idx, vocab in
                    Button {
                        hapticTick += 1
                        HapticService.selection()
                        onSelectEntry(.vocab(vocab))
                    } label: {
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(vocab.headword)
                                        .font(.headline)
                                        .foregroundStyle(KotoTheme.inkPrimary)
                                        .lineLimit(1)
                                    if vocab.headword != vocab.reading && !vocab.reading.isEmpty {
                                        Text(vocab.reading)
                                            .font(.caption)
                                            .foregroundStyle(KotoTheme.inkSecondary)
                                            .lineLimit(1)
                                    }
                                    if !vocab.hanViet.isEmpty {
                                        HanVietBadge(vocab.hanViet)
                                    }
                                }
                                Text(vocab.cleanPrimaryGlossVi)
                                    .font(.subheadline)
                                    .foregroundStyle(KotoTheme.inkSecondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            InlineAudioButton(target: .vocab(vocab))
                        }
                        .padding(.vertical, 10)
                        .padding(.horizontal, 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if idx < words.count - 1 {
                        Divider().overlay(KotoTheme.editorialSeparator)
                    }
                }
            }
            .nintendoCard(cornerRadius: 20)
        }
    }

    private func loadDailyPack() async {
        guard dailyPack?.jlptLevel != targetJLPTLevel,
              let db = dependencies.database else { return }
        dailyPack = try? await db.fetchDailyStudyPack(jlptLevel: targetJLPTLevel)
    }

    private func loadAllGrammarCounts() async {
        guard grammarCountsByLevel.isEmpty, let db = dependencies.database else { return }
        var map: [Int: Int] = [:]
        for level in [5, 4, 3, 2, 1] {
            if let counts = try? await db.fetchJLPTCounts(jlptLevel: level) {
                map[level] = counts.grammar
            }
        }
        grammarCountsByLevel = map
    }
}
