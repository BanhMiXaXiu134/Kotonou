import SwiftUI

#if os(macOS)
/// macOS sidebar + Tahoe contextual `.inspector` companion views extracted from `RootView`.
public struct MacSidebarView: View {
    @Bindable public var router: AppNavigationRouter
    public let viewModel: SearchViewModel
    public var launchNamespace: Namespace.ID?
    public var isLaunchEmblemDocked: Bool
    public let onOpenHistoryEntry: (SearchHistoryEntry) -> Void

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(KotoSettingsKeys.showJLPTBadges) private var showJLPTBadges: Bool = false

    public init(
        router: AppNavigationRouter,
        viewModel: SearchViewModel,
        launchNamespace: Namespace.ID? = nil,
        isLaunchEmblemDocked: Bool = true,
        onOpenHistoryEntry: @escaping (SearchHistoryEntry) -> Void
    ) {
        self.router = router
        self.viewModel = viewModel
        self.launchNamespace = launchNamespace
        self.isLaunchEmblemDocked = isLaunchEmblemDocked
        self.onOpenHistoryEntry = onOpenHistoryEntry
    }

    public var body: some View {
        List {
            Section {
                Group {
                    if let launchNamespace, !reduceMotion {
                        if isLaunchEmblemDocked {
                            KotonouBrandMark(size: .compact)
                                .matchedGeometryEffect(id: "kotonouBrandEmblem", in: launchNamespace)
                        } else {
                            KotonouBrandMark(size: .compact)
                                .opacity(0)
                        }
                    } else {
                        KotonouBrandMark(size: .compact)
                            .opacity(isLaunchEmblemDocked ? 1 : 0)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Chức năng") {
                ForEach(MacSidebarSection.allCases) { sec in
                    Button {
                        withAnimation(Motion.nintendoSnap) {
                            router.macSection = sec
                        }
                    } label: {
                        HStack {
                            Label(sec.rawValue, systemImage: sec.systemImage)
                                .foregroundStyle(router.macSection == sec ? KotoTheme.aizomeIndigo : KotoTheme.inkPrimary)
                            Spacer()
                        }
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(router.macSection == sec ? KotoTheme.aizomeSoftSurface : Color.clear)
                }
            }

            Section("Khám phá Tiếng Nhật") {
                ForEach([5, 4, 3, 2, 1], id: \.self) { level in
                    let isSelected = router.macSection == .grammar && router.activeJLPTLevel == level
                    Button {
                        router.activeJLPTLevel = level
                        router.macSection = .grammar
                    } label: {
                        HStack {
                            JLPTBadge(label: "N\(level)")
                            Text(KotoTheme.studyTierDisplayName(for: level, showJLPT: showJLPTBadges))
                                .foregroundStyle(KotoTheme.inkPrimary)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(isSelected ? KotoTheme.aizomeSoftSurface : Color.clear)
                }
            }

            if !dependencies.searchHistoryStore.entries.isEmpty {
                Section("Tra gần đây") {
                    ForEach(dependencies.searchHistoryStore.entries.prefix(10)) { entry in
                        HStack {
                            Button {
                                if entry.kind == .query {
                                    router.macSection = .search
                                    viewModel.query = entry.title
                                } else {
                                    onOpenHistoryEntry(entry)
                                }
                            } label: {
                                Label(entry.title, systemImage: entry.isPinned ? "pin.fill" : "clock")
                                    .lineLimit(1)
                                    .foregroundStyle(KotoTheme.inkPrimary)
                            }
                            .buttonStyle(.plain)

                            Spacer()

                            Button {
                                dependencies.searchHistoryStore.delete(id: entry.id)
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
}

public struct MacContextualInspectorView: View {
    public let selection: DictionarySelection
    public let onSelectEntry: (DictionarySelection) -> Void

    @Environment(AppDependencies.self) private var dependencies
    @AppStorage(KotoSettingsKeys.showJLPTBadges) private var showJLPTBadges: Bool = false
    @State private var constituentKanji: [KanjiEntry] = []
    @State private var relatedVocab: [VocabEntry] = []
    @State private var kanjiCompounds: [VocabEntry] = []

    public init(selection: DictionarySelection, onSelectEntry: @escaping (DictionarySelection) -> Void) {
        self.selection = selection
        self.onSelectEntry = onSelectEntry
    }

    public var body: some View {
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
                    Text(kanji.cleanMeaningVi)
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
                        lineWidth: 1.0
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
                    Text(word.cleanPrimaryGlossVi)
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
