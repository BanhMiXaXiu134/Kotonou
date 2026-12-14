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
    @State private var stampStore = StudyStampStore.shared
    @State private var dailyPack: DailyStudyPack?
    @State private var grammarCountsByLevel: [Int: Int] = [:]
    @State private var didAppear = false
    @State private var quickTranslateInput = ""
    @State private var isShowingDojoPopover = false
    @State private var heroStrokePlayTrigger = 0
    @State private var hapticTick = 0
    @State private var dojoKanjiEntry: KanjiEntry?

    public init(
        heroNamespace: Namespace.ID? = nil,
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

                heroKanjiCalligraphyCard
                    .opacity(didAppear ? 1 : 0)
                    .offset(y: didAppear || reduceMotion ? 0 : 10)
                    .animation(reduceMotion ? nil : Motion.nintendoSnap.delay(0.04), value: didAppear)

                DailyKanjiQuizCard(
                    targetJLPTLevel: targetJLPTLevel,
                    preferredKanjiLiterals: preferredQuizKanjiLiterals,
                    onSelectKanji: onSelectHeroKanji
                )
                .opacity(didAppear ? 1 : 0)
                .offset(y: didAppear || reduceMotion ? 0 : 10)
                .animation(reduceMotion ? nil : Motion.nintendoSnap.delay(0.05), value: didAppear)

                quickTranslateDashboardCard
                    .opacity(didAppear ? 1 : 0)
                    .offset(y: didAppear || reduceMotion ? 0 : 10)
                    .animation(reduceMotion ? nil : Motion.nintendoSnap.delay(0.06), value: didAppear)

                tactileInputDock
                    .opacity(didAppear ? 1 : 0)
                    .offset(y: didAppear || reduceMotion ? 0 : 10)
                    .animation(reduceMotion ? nil : Motion.nintendoSnap.delay(0.07), value: didAppear)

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
                            Label("Mục tiêu JLPT N\(level)", systemImage: targetJLPTLevel == level ? "checkmark" : "circle")
                        }
                    }
                } label: {
                    Text("N\(targetJLPTLevel)")
                        .font(.subheadline.weight(.heavy))
                        .foregroundStyle(KotoTheme.jlptColor(for: targetJLPTLevel))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .liquidGlassPill(
                            tint: KotoTheme.jlptColor(for: targetJLPTLevel).opacity(0.18),
                            interactive: true
                        )
                }
                .accessibilityLabel("Chọn mục tiêu JLPT N\(targetJLPTLevel)")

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
            KanjiTracingDojoView(entry: kanji)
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

                KotonouBrandMark(size: .regular)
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

    // MARK: - Crisp Calligraphy Tile Card: "Hán tự hôm nay" (Zero Gradients)

    @ViewBuilder
    private var heroKanjiCalligraphyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text("HÁN TỰ HÔM NAY")
                    .font(.caption.weight(.bold))
                    .tracking(1.1)
                    .foregroundStyle(KotoTheme.inkSecondary)
                Spacer()
                JLPTBadge(label: "N\(targetJLPTLevel)")
            }

            if let kanji = dailyPack?.kanjiOfDay {
                heroKanjiTile(kanji)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 28)
                    .nintendoCard(cornerRadius: 20)
            }
        }
    }

    @ViewBuilder
    private func heroKanjiTile(_ kanji: KanjiEntry) -> some View {
        let card = HStack(alignment: .center, spacing: 14) {
            HeroKanjiStrokeTile(
                literal: kanji.literal,
                strokePaths: kanji.strokePaths,
                size: 100,
                playTrigger: $heroStrokePlayTrigger
            )

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if !kanji.hanViet.isEmpty {
                        HanVietBadge(kanji.hanViet, prominent: true, tilted: false)
                    }
                    Text("\(kanji.strokeCount) nét")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(KotoTheme.inkTertiary)
                }

                Text(VocabEntry.stripEnglishMarker(kanji.meaningVi))
                    .font(.body.weight(.bold))
                    .foregroundStyle(KotoTheme.inkPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 8) {
                    if !kanji.onyomi.isEmpty {
                        Text(kanji.onyomi.prefix(2).joined(separator: "・"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                            .lineLimit(1)
                    }
                    if !kanji.kunyomi.isEmpty {
                        Text(kanji.kunyomi.prefix(2).joined(separator: "・"))
                            .font(.caption)
                            .foregroundStyle(KotoTheme.inkSecondary)
                            .lineLimit(1)
                    }
                }

                if !kanji.strokePaths.isEmpty {
                    Button {
                        hapticTick += 1
                        HapticService.selection()
                        dojoKanjiEntry = kanji
                    } label: {
                        Label("Luyện viết", systemImage: "pencil.and.outline")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(KotoTheme.hanVietAccent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(KotoTheme.hanVietSoftSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 4) {
                Text("今\n日")
                    .font(KotoTheme.minchoFont(size: 10, weight: .bold))
                    .lineSpacing(1)
                    .foregroundStyle(KotoTheme.inkTertiary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(KotoTheme.inkTertiary)
            }
        }
        .padding(14)
        .nintendoCard(cornerRadius: 20)
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .onTapGesture {
            hapticTick += 1
            HapticService.selection()
            onSelectHeroKanji(kanji)
        }

        if #available(iOS 18.0, macOS 15.0, *), let heroNamespace {
            card.matchedTransitionSource(id: "heroKanji-\(kanji.id)", in: heroNamespace)
        } else {
            card
        }
    }

    // MARK: - Inline Quick-Translate Card (Zero PasteButton)

    private var quickTranslateDashboardCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                DetailSectionHeader("Dịch nhanh Nhật ↔ Việt", systemImage: "character.bubble.fill")
                Spacer()
                Button("Mở rộng") {
                    hapticTick += 1
                    HapticService.selection()
                    onQuickTranslate(quickTranslateInput)
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(KotoTheme.aizomeIndigo)
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                TextField("Nhập câu tiếng Nhật hoặc tiếng Việt...", text: $quickTranslateInput)
                    .font(.subheadline)
                    .textFieldStyle(.plain)
                    #if os(iOS)
                    .submitLabel(.go)
                    #endif
                    .onSubmit {
                        let trimmed = quickTranslateInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            hapticTick += 1
                            HapticService.impact(.light)
                            onQuickTranslate(trimmed)
                        }
                    }

                if !quickTranslateInput.isEmpty {
                    Button {
                        quickTranslateInput = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(KotoTheme.inkTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(KotoTheme.editorialSubtleSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 10) {
                Button {
                    hapticTick += 1
                    HapticService.selection()
                    if let pasted = ClipboardHelper.readString()?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !pasted.isEmpty {
                        quickTranslateInput = pasted
                        onQuickTranslate(pasted)
                    }
                } label: {
                    Label("Dán", systemImage: "doc.on.clipboard")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(KotoTheme.aizomeSoftSurface, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    hapticTick += 1
                    HapticService.selection()
                    onOpenVoice()
                } label: {
                    Label("Nói", systemImage: "mic.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(KotoTheme.inkSecondary)
                }
                .buttonStyle(.plain)

                Button {
                    hapticTick += 1
                    HapticService.selection()
                    onOpenOCR()
                } label: {
                    Label("Quét", systemImage: "text.viewfinder")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(KotoTheme.inkSecondary)
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    hapticTick += 1
                    HapticService.impact(.light)
                    onQuickTranslate(quickTranslateInput)
                } label: {
                    Text("Dịch ngay")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.nintendoKeycap(color: KotoTheme.aizomeIndigo, foreground: .white, cornerRadius: 12))
            }
        }
        .padding(14)
        .nintendoCard(cornerRadius: 20)
    }

    // MARK: - Tactile Input Keycap Dock

    private var tactileInputDock: some View {
        HStack(spacing: 10) {
            dockKeycapButton(icon: "scribble.variable", title: "Vẽ tay", tint: KotoTheme.hanVietAccent, action: onOpenHandwriting)
            dockKeycapButton(icon: "text.viewfinder", title: "Quét ảnh", tint: KotoTheme.aizomeIndigo, action: onOpenOCR)
            dockKeycapButton(icon: "mic.fill", title: "Nói", tint: KotoTheme.jlptColor(for: 5), action: onOpenVoice)
            dockKeycapButton(icon: "character.bubble", title: "Dịch câu", tint: KotoTheme.jlptColor(for: 1), action: onOpenTranslate)
        }
    }

    private func dockKeycapButton(icon: String, title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button {
            hapticTick += 1
            HapticService.impact(.light)
            action()
        } label: {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(KotoTheme.inkPrimary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
        .buttonStyle(.nintendoKeycap(
            color: KotoTheme.editorialSurface,
            foreground: KotoTheme.inkPrimary,
            cornerRadius: 14
        ))
    }

    // MARK: - Collectible Nintendo Stage Tiles: "Ngữ pháp JLPT (N5 -> N1)"

    private var jlptGrammarStageSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailSectionHeader("Ngữ pháp JLPT", systemImage: "book.closed.fill", trailingText: "N5 → N1")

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
                            Text("N\(level)")
                                .font(.system(size: 16, weight: .heavy, design: .rounded))
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .background(info.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text("JLPT N\(level) · \(info.titleVi)")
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

                                Text("\(info.kanjiSubtitle) • \(count > 0 ? "\(count) mẫu ngữ pháp" : "Tổng hợp ngữ pháp cốt lõi")")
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
            DetailSectionHeader("Từ vựng gợi ý hôm nay", systemImage: "book.pages", trailingText: "N\(targetJLPTLevel)")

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

// MARK: - Interactive Calligraphy Stroke Tile for Hero Kanji Card

private struct HeroKanjiStrokeTile: View {
    let literal: String
    let strokePaths: [String]
    let size: CGFloat
    @Binding var playTrigger: Int

    @State private var completedCount: Int = 0
    @State private var activeProgress: CGFloat = 0
    @State private var isPlaying = false
    @State private var playbackTask: Task<Void, Never>?

    private var scaledPaths: [Path] {
        let scale = size / 109.0
        let t = CGAffineTransform(scaleX: scale, y: scale)
        return strokePaths.map { SVGPathParser.parse($0).applying(t) }
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                KotoTheme.calligraphyPaper

                Canvas { ctx, s in
                    var g = Path()
                    g.move(to: CGPoint(x: s.width * 0.5, y: 6))
                    g.addLine(to: CGPoint(x: s.width * 0.5, y: s.height - 6))
                    g.move(to: CGPoint(x: 6, y: s.height * 0.5))
                    g.addLine(to: CGPoint(x: s.width - 6, y: s.height * 0.5))
                    ctx.stroke(g, with: .color(KotoTheme.editorialSeparator), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }

                if strokePaths.isEmpty {
                    Text(literal)
                        .font(KotoTheme.minchoFont(size: 54, weight: .bold))
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                } else {
                    ForEach(Array(scaledPaths.enumerated()), id: \.offset) { _, path in
                        path.stroke(
                            KotoTheme.inkTertiary.opacity(0.28),
                            style: StrokeStyle(lineWidth: 3.4, lineCap: .round, lineJoin: .round)
                        )
                    }

                    ForEach(0..<min(completedCount, scaledPaths.count), id: \.self) { idx in
                        scaledPaths[idx].stroke(
                            KotoTheme.inkPrimary,
                            style: StrokeStyle(lineWidth: 3.8, lineCap: .round, lineJoin: .round)
                        )
                    }

                    if completedCount < scaledPaths.count && activeProgress > 0 {
                        scaledPaths[completedCount]
                            .trimmedPath(from: 0, to: activeProgress)
                            .stroke(
                                KotoTheme.hanVietAccent,
                                style: StrokeStyle(lineWidth: 4.2, lineCap: .round, lineJoin: .round)
                            )
                    }
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 1.5)
            )

            if !strokePaths.isEmpty {
                Button {
                    HapticService.impact(.light)
                    togglePlayback()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(KotoTheme.aizomeIndigo, in: Circle())
                }
                .buttonStyle(.plain)
                .padding(5)
                .accessibilityLabel("Phát thứ tự nét")
            }
        }
        .onAppear {
            completedCount = strokePaths.count
            activeProgress = 0
        }
        .onChange(of: strokePaths) { _, newValue in
            playbackTask?.cancel()
            isPlaying = false
            completedCount = newValue.count
            activeProgress = 0
        }
        .onDisappear {
            playbackTask?.cancel()
        }
    }

    private func togglePlayback() {
        if isPlaying {
            playbackTask?.cancel()
            isPlaying = false
            return
        }
        playTrigger += 1
        playbackTask?.cancel()
        completedCount = 0
        activeProgress = 0
        isPlaying = true

        playbackTask = Task { @MainActor in
            let steps = 22
            for idx in 0..<strokePaths.count {
                guard !Task.isCancelled else { return }
                completedCount = idx
                for s in 1...steps {
                    guard !Task.isCancelled else { return }
                    activeProgress = CGFloat(s) / CGFloat(steps)
                    try? await Task.sleep(for: .milliseconds(22))
                }
                completedCount = idx + 1
                activeProgress = 0
                try? await Task.sleep(for: .milliseconds(70))
            }
            isPlaying = false
        }
    }
}
