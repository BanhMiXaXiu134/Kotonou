import SwiftData
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Original editorial `Khám phá` home experience built on a living Shinkai ambient canvas
/// paired with floating Liquid Glass controls and anime/JRPG tactile craft (zero horizontal overflow).
public struct HomeDashboardView: View {
    let recentQueries: [String]
    var heroNamespace: Namespace.ID?
    let onOpenHandwriting: () -> Void
    let onOpenOCR: () -> Void
    let onOpenVoice: () -> Void
    let onOpenTranslate: () -> Void
    let onQuickTranslate: (String) -> Void
    let onSelectRecent: (String) -> Void
    let onDeleteRecent: (String) -> Void
    let onClearHistory: () -> Void
    let onSelectJLPT: (Int) -> Void
    let onSelectHeroKanji: (KanjiEntry) -> Void
    let onSelectEntry: (DictionarySelection) -> Void
    let onOpenSettings: () -> Void

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query private var savedItems: [SavedItem]

    @AppStorage("targetJLPTLevel") private var targetJLPTLevel: Int = 5
    @State private var dailyPack: DailyStudyPack?
    @State private var didAppear = false
    @State private var quickTranslateInput = ""

    public init(
        recentQueries: [String],
        heroNamespace: Namespace.ID? = nil,
        onOpenHandwriting: @escaping () -> Void,
        onOpenOCR: @escaping () -> Void,
        onOpenVoice: @escaping () -> Void,
        onOpenTranslate: @escaping () -> Void = {},
        onQuickTranslate: @escaping (String) -> Void = { _ in },
        onSelectRecent: @escaping (String) -> Void,
        onDeleteRecent: @escaping (String) -> Void,
        onClearHistory: @escaping () -> Void,
        onSelectJLPT: @escaping (Int) -> Void,
        onSelectHeroKanji: @escaping (KanjiEntry) -> Void = { _ in },
        onSelectEntry: @escaping (DictionarySelection) -> Void,
        onOpenSettings: @escaping () -> Void
    ) {
        self.recentQueries = recentQueries
        self.heroNamespace = heroNamespace
        self.onOpenHandwriting = onOpenHandwriting
        self.onOpenOCR = onOpenOCR
        self.onOpenVoice = onOpenVoice
        self.onOpenTranslate = onOpenTranslate
        self.onQuickTranslate = onQuickTranslate
        self.onSelectRecent = onSelectRecent
        self.onDeleteRecent = onDeleteRecent
        self.onClearHistory = onClearHistory
        self.onSelectJLPT = onSelectJLPT
        self.onSelectHeroKanji = onSelectHeroKanji
        self.onSelectEntry = onSelectEntry
        self.onOpenSettings = onOpenSettings
    }

    private var dueCount: Int {
        let now = Date()
        return savedItems.filter { $0.nextReviewDate <= now }.count
    }

    private var reviewedTodayCount: Int {
        let cal = Calendar.current
        return savedItems.filter { item in
            guard let reviewed = item.lastReviewedAt else { return false }
            return cal.isDateInToday(reviewed)
        }.count
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                heroKanjiEditorialFeature
                    .opacity(didAppear ? 1 : 0)
                    .offset(y: didAppear || reduceMotion ? 0 : 10)
                    .animation(reduceMotion ? nil : Motion.fluid, value: didAppear)

                quickTranslateDashboardCard
                    .opacity(didAppear ? 1 : 0)
                    .offset(y: didAppear || reduceMotion ? 0 : 11)
                    .animation(reduceMotion ? nil : Motion.fluid.delay(0.03), value: didAppear)

                floatingInputGlassDock
                    .opacity(didAppear ? 1 : 0)
                    .offset(y: didAppear || reduceMotion ? 0 : 12)
                    .animation(reduceMotion ? nil : Motion.fluid.delay(0.05), value: didAppear)

                bentoStudyShortcuts
                    .opacity(didAppear ? 1 : 0)
                    .animation(reduceMotion ? nil : Motion.gentle.delay(0.07), value: didAppear)

                if !recentQueries.isEmpty {
                    recentSearchesSection
                        .opacity(didAppear ? 1 : 0)
                        .animation(reduceMotion ? nil : Motion.gentle.delay(0.08), value: didAppear)
                }

                jlptExplorerSection
                    .opacity(didAppear ? 1 : 0)
                    .animation(reduceMotion ? nil : Motion.gentle.delay(0.10), value: didAppear)

                if let words = dailyPack?.vocabItems, !words.isEmpty {
                    dailyWordsSection(words)
                        .opacity(didAppear ? 1 : 0)
                        .animation(reduceMotion ? nil : Motion.gentle.delay(0.12), value: didAppear)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .adaptiveSoftScrollEdgeEffect()
        .background(LiquidGlassBackdrop())
        .navigationTitle("KotoVN")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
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
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(KotoTheme.jlptColor(for: targetJLPTLevel))
                }
                .accessibilityLabel("Chọn mục tiêu JLPT N\(targetJLPTLevel)")

                Button {
                    HapticService.selection()
                    onOpenSettings()
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Cài đặt")
            }
        }
        .onAppear {
            didAppear = true
        }
        .task(id: targetJLPTLevel) {
            await loadDailyPack()
        }
    }

    // MARK: - Anime Eyecatch Hero: "Hán tự hôm nay"

    @ViewBuilder
    private var heroKanjiEditorialFeature: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Text("HÁN TỰ HÔM NAY")
                    .font(.caption.weight(.bold))
                    .tracking(1.1)
                    .foregroundStyle(KotoTheme.inkSecondary)

                Spacer()

                // Compact Daily Quest Ring
                HStack(spacing: 5) {
                    let goal = 10
                    let pct = min(1.0, Double(reviewedTodayCount) / Double(goal))
                    ZStack {
                        Circle()
                            .stroke(KotoTheme.editorialSeparator, lineWidth: 2.5)
                        Circle()
                            .trim(from: 0, to: pct)
                            .stroke(KotoTheme.aizomeIndigo, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 14, height: 14)

                    Text(dueCount > 0 ? "\(dueCount) cần ôn" : "\(reviewedTodayCount)/\(goal)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .contentTransition(.numericText())
                        .foregroundStyle(dueCount > 0 ? KotoTheme.hanVietAccent : KotoTheme.aizomeIndigo)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    (dueCount > 0 ? KotoTheme.hanVietSoftSurface : KotoTheme.aizomeSoftSurface),
                    in: Capsule()
                )

                JLPTBadge(label: "N\(targetJLPTLevel)")
            }

            if let kanji = dailyPack?.kanjiOfDay {
                heroKanjiButton(kanji)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
            }
        }
    }

    @ViewBuilder
    private func heroKanjiButton(_ kanji: KanjiEntry) -> some View {
        let card = Button {
            HapticService.selection()
            onSelectHeroKanji(kanji)
        } label: {
            ZStack {
                SeigaihaPatternView(opacity: 0.045)

                HStack(alignment: .top, spacing: 14) {
                    if !kanji.strokePaths.isEmpty {
                        KanjiStrokePreviewView(strokePaths: kanji.strokePaths, size: 96)
                    } else {
                        Text(kanji.literal)
                            .font(.system(size: 54, weight: .semibold))
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                            .frame(width: 96, height: 96)
                            .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            if !kanji.hanViet.isEmpty {
                                HanVietBadge(kanji.hanViet, prominent: true, tilted: true)
                            }
                            Text("\(kanji.strokeCount) nét")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(KotoTheme.inkTertiary)
                        }

                        Text(VocabEntry.stripEnglishMarker(kanji.meaningVi))
                            .font(.body.weight(.semibold))
                            .foregroundStyle(KotoTheme.inkPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        HStack(spacing: 8) {
                            if !kanji.onyomi.isEmpty {
                                Text(kanji.onyomi.prefix(2).joined(separator: "・"))
                                    .font(.caption.weight(.medium))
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
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // Subtle vertical Japanese subtitle motif
                    VStack(spacing: 4) {
                        Text("今\n日\nの\n漢\n字")
                            .font(.system(size: 9, weight: .bold))
                            .lineSpacing(1)
                            .foregroundStyle(KotoTheme.aizomeIndigo.opacity(0.45))
                            .multilineTextAlignment(.center)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(KotoTheme.inkTertiary)
                    }
                }
                .padding(14)
            }
            .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 0.7)
            )
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.tactile)

        if #available(iOS 18.0, macOS 15.0, *), let heroNamespace {
            card.matchedTransitionSource(id: "heroKanji-\(kanji.id)", in: heroNamespace)
        } else {
            card
        }
    }

    // MARK: - Inline Quick-Translate Dashboard Card

    private var quickTranslateDashboardCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                DetailSectionHeader("Dịch nhanh Nhật ↔ Việt", systemImage: "character.bubble.fill")
                Spacer()
                Button("Mở rộng") {
                    HapticService.selection()
                    onQuickTranslate(quickTranslateInput)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(KotoTheme.aizomeIndigo)
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                TextField("Nhập hoặc dán câu Nhật / Việt...", text: $quickTranslateInput)
                    .font(.subheadline)
                    .textFieldStyle(.plain)
                    #if os(iOS)
                    .submitLabel(.go)
                    #endif
                    .onSubmit {
                        let trimmed = quickTranslateInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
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
            .padding(.vertical, 9)
            .background(KotoTheme.editorialSubtleSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))

            HStack(spacing: 8) {
                Button {
                    HapticService.selection()
                    if let pasted = clipboardText(), !pasted.isEmpty {
                        quickTranslateInput = pasted
                        onQuickTranslate(pasted)
                    }
                } label: {
                    Label("Dán", systemImage: "doc.on.clipboard")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(KotoTheme.aizomeIndigo)

                Button {
                    HapticService.selection()
                    onOpenVoice()
                } label: {
                    Label("Nói", systemImage: "mic.fill")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(KotoTheme.aizomeIndigo)

                Button {
                    HapticService.selection()
                    onOpenOCR()
                } label: {
                    Label("Quét ảnh", systemImage: "text.viewfinder")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(KotoTheme.aizomeIndigo)

                Spacer()

                Button {
                    HapticService.impact(.light)
                    onQuickTranslate(quickTranslateInput)
                } label: {
                    Text("Dịch ngay")
                        .font(.caption.weight(.bold))
                }
                .adaptiveGlassButtonStyle(prominent: true)
            }
        }
        .padding(14)
        .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 0.8)
        )
    }

    private func clipboardText() -> String? {
        #if os(macOS)
        return NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        #else
        return UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        #endif
    }

    // MARK: - Morphing Liquid Glass Input Dock

    private var floatingInputGlassDock: some View {
        AdaptiveGlassContainer(spacing: 10) {
            HStack(spacing: 8) {
                glassDockPill(icon: "scribble.variable", title: "Vẽ tay", action: onOpenHandwriting)
                glassDockPill(icon: "text.viewfinder", title: "Quét ảnh", action: onOpenOCR)
                glassDockPill(icon: "mic.fill", title: "Nói", action: onOpenVoice)
            }
        }
    }

    private var bentoStudyShortcuts: some View {
        HStack(spacing: 10) {
            Button {
                HapticService.impact(.light)
                onOpenTranslate()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "character.bubble.fill")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                        .frame(width: 36, height: 36)
                        .background(KotoTheme.aizomeSoftSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Dịch câu")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(KotoTheme.inkPrimary)
                        Text("Phân tích & Furigana")
                            .font(.caption2)
                            .foregroundStyle(KotoTheme.inkSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 0.8)
                )
            }
            .buttonStyle(.tactile)

            Button {
                HapticService.impact(.light)
                onSelectJLPT(targetJLPTLevel)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "graduationcap.fill")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(KotoTheme.hanVietAccent)
                        .frame(width: 36, height: 36)
                        .background(KotoTheme.hanVietSoftSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("JLPT Hub")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(KotoTheme.inkPrimary)
                        Text("Từ • Kanji • Ngữ pháp")
                            .font(.caption2)
                            .foregroundStyle(KotoTheme.inkSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 0.8)
                )
            }
            .buttonStyle(.tactile)
        }
    }

    private func glassDockPill(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button {
            HapticService.impact(.light)
            action()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(KotoTheme.inkPrimary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
            .liquidGlassCapsule(interactive: true)
        }
        .buttonStyle(.tactile)
    }

    // MARK: - Recent Searches Horizontal Rail

    private var recentSearchesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                DetailSectionHeader("Tra gần đây", systemImage: "clock.arrow.circlepath")
                Spacer()
                Button("Xoá tất cả") {
                    HapticService.selection()
                    onClearHistory()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(KotoTheme.hanVietAccent)
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(recentQueries.prefix(12), id: \.self) { recent in
                        HStack(spacing: 6) {
                            Button {
                                HapticService.selection()
                                onSelectRecent(recent)
                            } label: {
                                Text(recent)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(KotoTheme.inkPrimary)
                            }
                            .buttonStyle(.plain)

                            Button {
                                HapticService.selection()
                                onDeleteRecent(recent)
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
                        .overlay(Capsule().strokeBorder(KotoTheme.editorialSeparator, lineWidth: 0.7))
                    }
                }
            }
        }
    }

    // MARK: - Flexible 5-Column JLPT Rarity Emblems

    private var jlptExplorerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailSectionHeader("Khám phá JLPT", systemImage: "graduationcap")

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5),
                spacing: 8
            ) {
                ForEach([5, 4, 3, 2, 1], id: \.self) { level in
                    let color = KotoTheme.jlptColor(for: level)
                    Button {
                        HapticService.selection()
                        onSelectJLPT(level)
                    } label: {
                        Text("N\(level)")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundStyle(color)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(
                                LinearGradient(
                                    colors: [color.opacity(0.20), color.opacity(0.08)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(color.opacity(0.32), lineWidth: 0.8)
                            )
                    }
                    .buttonStyle(.tactile)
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
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if idx < words.count - 1 {
                        Divider().overlay(KotoTheme.editorialSeparator)
                    }
                }
            }
        }
    }

    private func loadDailyPack() async {
        guard dailyPack?.jlptLevel != targetJLPTLevel,
              let db = dependencies.database else { return }
        dailyPack = try? await db.fetchDailyStudyPack(jlptLevel: targetJLPTLevel)
    }
}
