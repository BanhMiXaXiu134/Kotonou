import SwiftData
import SwiftUI

/// Hairline-separated results list supporting unified `"Tất cả"` search mode,
/// inline audio playback, saved/note status badges, and an intentional idle discovery panel.
public struct SearchResultsListView: View {
    let viewModel: SearchViewModel
    @Binding var selection: DictionarySelection?
    var recentQueries: [String] = []
    var onSelectRecent: ((String) -> Void)? = nil
    var onDeleteRecent: ((String) -> Void)? = nil
    var onClearHistory: (() -> Void)? = nil
    var onSelectJLPT: ((Int) -> Void)? = nil
    var onOpenHandwriting: (() -> Void)? = nil
    var onOpenOCR: (() -> Void)? = nil
    var onOpenVoice: (() -> Void)? = nil
    let onSelectForNavigation: ((DictionarySelection) -> Void)?

    @Query private var savedItems: [SavedItem]
    @Query private var userNotes: [UserEntryNote]

    @State private var savedVocabIDs: Set<Int64> = []
    @State private var savedKanjiIDs: Set<Int64> = []
    @State private var savedGrammarIDs: Set<Int64> = []
    @State private var notedEntryKeys: Set<String> = []

    public init(
        viewModel: SearchViewModel,
        selection: Binding<DictionarySelection?>,
        recentQueries: [String] = [],
        onSelectRecent: ((String) -> Void)? = nil,
        onDeleteRecent: ((String) -> Void)? = nil,
        onClearHistory: (() -> Void)? = nil,
        onSelectJLPT: ((Int) -> Void)? = nil,
        onOpenHandwriting: (() -> Void)? = nil,
        onOpenOCR: (() -> Void)? = nil,
        onOpenVoice: (() -> Void)? = nil,
        onSelectForNavigation: ((DictionarySelection) -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self._selection = selection
        self.recentQueries = recentQueries
        self.onSelectRecent = onSelectRecent
        self.onDeleteRecent = onDeleteRecent
        self.onClearHistory = onClearHistory
        self.onSelectJLPT = onSelectJLPT
        self.onOpenHandwriting = onOpenHandwriting
        self.onOpenOCR = onOpenOCR
        self.onOpenVoice = onOpenVoice
        self.onSelectForNavigation = onSelectForNavigation
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let jlptLevel = viewModel.activeJLPTBrowseLevel {
                HStack(spacing: 8) {
                    JLPTBadge(label: "N\(jlptLevel)")
                    Text("Danh sách theo JLPT N\(jlptLevel)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(KotoTheme.inkSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        HapticService.selection()
                        viewModel.browseJLPTLevel(nil)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(KotoTheme.inkTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Thoát duyệt theo JLPT")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(KotoTheme.aizomeSoftSurface.opacity(0.55))
                Divider().overlay(KotoTheme.editorialSeparator)
            }

            if let errorMessage = viewModel.errorMessage {
                ContentUnavailableView(
                    "Lỗi tra cứu",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
            } else if !viewModel.isQueryActive && viewModel.activeJLPTBrowseLevel == nil {
                idleDiscoveryView
            } else if viewModel.isCurrentTabEmpty && !viewModel.isSearching {
                ContentUnavailableView(
                    "Không tìm thấy kết quả",
                    systemImage: "magnifyingglass",
                    description: Text("Thử từ khoá khác bằng Kanji, Kana, Romaji hoặc Tiếng Việt.")
                )
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                resultsList
            }
        }
        .onAppear {
            rebuildSavedCaches()
        }
        .onChange(of: savedItems.count) { _, _ in
            rebuildSavedCaches()
        }
        .onChange(of: userNotes.count) { _, _ in
            rebuildSavedCaches()
        }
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
        notedEntryKeys = Set(userNotes.map(\.entryKey))
    }

    // MARK: - Intentional Discovery & Recent Panel

    private var idleDiscoveryView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !recentQueries.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            DetailSectionHeader("Tra cứu gần đây", systemImage: "clock.arrow.circlepath")
                            Spacer()
                            if let onClearHistory {
                                Button("Xoá tất cả", action: onClearHistory)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(KotoTheme.hanVietAccent)
                                    .buttonStyle(.plain)
                            }
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(recentQueries.prefix(12), id: \.self) { recent in
                                    HStack(spacing: 5) {
                                        Button {
                                            HapticService.selection()
                                            onSelectRecent?(recent)
                                        } label: {
                                            Text(recent)
                                                .font(.caption.weight(.medium))
                                                .foregroundStyle(KotoTheme.inkPrimary)
                                        }
                                        .buttonStyle(.plain)

                                        if let onDeleteRecent {
                                            Button {
                                                HapticService.selection()
                                                onDeleteRecent(recent)
                                            } label: {
                                                Image(systemName: "xmark")
                                                    .font(.system(size: 9, weight: .bold))
                                                    .foregroundStyle(KotoTheme.inkTertiary)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(KotoTheme.editorialSurface, in: Capsule())
                                    .overlay(Capsule().strokeBorder(KotoTheme.editorialSeparator, lineWidth: 0.7))
                                }
                            }
                        }
                    }
                }

                if onOpenHandwriting != nil || onOpenOCR != nil || onOpenVoice != nil {
                    VStack(alignment: .leading, spacing: 10) {
                        DetailSectionHeader("Công cụ tra nhanh", systemImage: "wand.and.stars")

                        HStack(spacing: 8) {
                            if let onOpenHandwriting {
                                quickToolTile(icon: "scribble.variable", title: "Vẽ chữ Hán", action: onOpenHandwriting)
                            }
                            if let onOpenOCR {
                                quickToolTile(icon: "text.viewfinder", title: "Quét Camera", action: onOpenOCR)
                            }
                            if let onOpenVoice {
                                quickToolTile(icon: "mic.fill", title: "Nói tiếng Nhật", action: onOpenVoice)
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    DetailSectionHeader("Khám phá theo JLPT", systemImage: "graduationcap.fill")

                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5),
                        spacing: 8
                    ) {
                        ForEach([5, 4, 3, 2, 1], id: \.self) { level in
                            let color = KotoTheme.jlptColor(for: level)
                            Button {
                                HapticService.selection()
                                onSelectJLPT?(level)
                            } label: {
                                Text("N\(level)")
                                    .font(.system(size: 14, weight: .bold, design: .rounded))
                                    .foregroundStyle(color)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(
                                        LinearGradient(
                                            colors: [color.opacity(0.18), color.opacity(0.08)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(color.opacity(0.30), lineWidth: 0.7)
                                    )
                            }
                            .buttonStyle(.tactile)
                        }
                    }
                }

                if !viewModel.spotlightVocab.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        DetailSectionHeader("Từ vựng tiêu điểm", systemImage: "sparkles")
                            .padding(.bottom, 4)

                        LazyVStack(spacing: 0) {
                            ForEach(Array(viewModel.spotlightVocab.enumerated()), id: \.element.id) { idx, entry in
                                let item = DictionarySelection.vocab(entry)
                                VocabResultRow(
                                    entry: entry,
                                    hanViet: entry.hanViet,
                                    isSelected: selection == item,
                                    isSaved: savedVocabIDs.contains(entry.id),
                                    hasNote: notedEntryKeys.contains("vocab:\(entry.id)")
                                )
                                .contentShape(Rectangle())
                                .onTapGesture { handleSelection(item) }

                                if idx < viewModel.spotlightVocab.count - 1 {
                                    Divider().overlay(KotoTheme.editorialSeparator)
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .adaptiveSoftScrollEdgeEffect()
    }

    private func quickToolTile(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button {
            HapticService.impact(.light)
            action()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(KotoTheme.inkPrimary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .padding(.horizontal, 6)
            .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 0.7)
            )
        }
        .buttonStyle(.tactile)
    }

    // MARK: - Active Results List

    @ViewBuilder
    private var resultsList: some View {
        switch viewModel.selectedTab {
        case .all:
            unifiedAllResultsList

        case .vocab:
            List(selection: $selection) {
                ForEach(viewModel.displayedVocabResults) { entry in
                    let item = DictionarySelection.vocab(entry)
                    VocabResultRow(
                        entry: entry,
                        hanViet: entry.hanViet.isEmpty ? viewModel.hanVietByHeadword[entry.headword] : entry.hanViet,
                        isSelected: selection == item,
                        isSaved: savedVocabIDs.contains(entry.id),
                        hasNote: notedEntryKeys.contains("vocab:\(entry.id)")
                    )
                    .tag(item)
                    .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 2, trailing: 12))
                    .listRowSeparatorTint(KotoTheme.editorialSeparator)
                    .listRowBackground(selection == item ? KotoTheme.aizomeSoftSurface.opacity(0.75) : Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { handleSelection(item) }
                    .onAppear { viewModel.loadMoreVocabIfNeeded(currentItem: entry) }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .adaptiveSoftScrollEdgeEffect()

        case .kanji:
            List(selection: $selection) {
                ForEach(viewModel.displayedKanjiResults) { entry in
                    let item = DictionarySelection.kanji(entry)
                    KanjiResultRow(
                        entry: entry,
                        isSelected: selection == item,
                        isSaved: savedKanjiIDs.contains(entry.id),
                        hasNote: notedEntryKeys.contains("kanji:\(entry.literal)")
                    )
                    .tag(item)
                    .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 2, trailing: 12))
                    .listRowSeparatorTint(KotoTheme.editorialSeparator)
                    .listRowBackground(selection == item ? KotoTheme.aizomeSoftSurface.opacity(0.75) : Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { handleSelection(item) }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .adaptiveSoftScrollEdgeEffect()

        case .examples:
            List(viewModel.exampleResults) { example in
                ExampleResultRow(example: example)
                    .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                    .listRowSeparatorTint(KotoTheme.editorialSeparator)
                    .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .adaptiveSoftScrollEdgeEffect()

        case .grammar:
            List(selection: $selection) {
                ForEach(viewModel.displayedGrammarResults) { entry in
                    let item = DictionarySelection.grammar(entry)
                    GrammarResultRow(
                        entry: entry,
                        isSelected: selection == item,
                        isSaved: savedGrammarIDs.contains(entry.id)
                    )
                    .tag(item)
                    .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 2, trailing: 12))
                    .listRowSeparatorTint(KotoTheme.editorialSeparator)
                    .listRowBackground(selection == item ? KotoTheme.aizomeSoftSurface.opacity(0.75) : Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { handleSelection(item) }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .adaptiveSoftScrollEdgeEffect()
        }
    }

    // MARK: - Unified "Tất cả" Scroll Layout

    private var unifiedAllResultsList: some View {
        let stripKanji = !viewModel.queryKanjiBreakdown.isEmpty
            ? viewModel.queryKanjiBreakdown
            : Array(viewModel.displayedKanjiResults.prefix(8))
        let topVocab = Array(viewModel.displayedVocabResults.prefix(12))
        let topGrammar = Array(viewModel.displayedGrammarResults.prefix(5))
        let topExamples = Array(viewModel.exampleResults.prefix(5))

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if !stripKanji.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            DetailSectionHeader("Hán tự liên quan", systemImage: "character.ja")
                            Spacer()
                            if viewModel.displayedKanjiResults.count > stripKanji.count {
                                Button("Xem tất cả (\(viewModel.displayedKanjiResults.count))") {
                                    viewModel.selectedTab = .kanji
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(KotoTheme.aizomeIndigo)
                                .buttonStyle(.plain)
                            }
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(stripKanji) { kanji in
                                    let sel = DictionarySelection.kanji(kanji)
                                    Button {
                                        handleSelection(sel)
                                    } label: {
                                        VStack(spacing: 3) {
                                            Text(kanji.literal)
                                                .font(.title3.weight(.bold))
                                                .foregroundStyle(KotoTheme.aizomeIndigo)
                                            if !kanji.hanViet.isEmpty {
                                                Text(kanji.hanViet)
                                                    .font(.system(size: 10, weight: .bold, design: .rounded))
                                                    .foregroundStyle(KotoTheme.hanVietAccent)
                                                    .lineLimit(1)
                                            }
                                            Text(VocabEntry.stripEnglishMarker(kanji.meaningVi.split(separator: ";").first.map(String.init) ?? ""))
                                                .font(.system(size: 10))
                                                .foregroundStyle(KotoTheme.inkSecondary)
                                                .lineLimit(1)
                                        }
                                        .frame(width: 78)
                                        .padding(.vertical, 8)
                                        .padding(.horizontal, 6)
                                        .background(
                                            selection == sel ? KotoTheme.aizomeSoftSurface : KotoTheme.editorialSurface,
                                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .strokeBorder(
                                                    selection == sel ? KotoTheme.aizomeIndigo : KotoTheme.editorialSeparator,
                                                    lineWidth: selection == sel ? 1.1 : 0.7
                                                )
                                        )
                                    }
                                    .buttonStyle(.tactile)
                                }
                            }
                        }
                    }
                }

                if !topVocab.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            DetailSectionHeader("Từ vựng", systemImage: "book.closed", trailingText: "\(viewModel.displayedVocabResults.count)")
                            Spacer()
                            if viewModel.displayedVocabResults.count > topVocab.count {
                                Button("Xem thêm Từ vựng") {
                                    viewModel.selectedTab = .vocab
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(KotoTheme.aizomeIndigo)
                                .buttonStyle(.plain)
                            }
                        }

                        ForEach(Array(topVocab.enumerated()), id: \.element.id) { idx, entry in
                            let item = DictionarySelection.vocab(entry)
                            VocabResultRow(
                                entry: entry,
                                hanViet: entry.hanViet.isEmpty ? viewModel.hanVietByHeadword[entry.headword] : entry.hanViet,
                                isSelected: selection == item,
                                isSaved: savedVocabIDs.contains(entry.id),
                                hasNote: notedEntryKeys.contains("vocab:\(entry.id)")
                            )
                            .background(
                                selection == item ? KotoTheme.aizomeSoftSurface.opacity(0.75) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture { handleSelection(item) }

                            if idx < topVocab.count - 1 {
                                Divider().overlay(KotoTheme.editorialSeparator)
                            }
                        }
                    }
                }

                if !topGrammar.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            DetailSectionHeader("Ngữ pháp", systemImage: "text.alignleft", trailingText: "\(viewModel.displayedGrammarResults.count)")
                            Spacer()
                            if viewModel.displayedGrammarResults.count > topGrammar.count {
                                Button("Xem thêm Ngữ pháp") {
                                    viewModel.selectedTab = .grammar
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(KotoTheme.aizomeIndigo)
                                .buttonStyle(.plain)
                            }
                        }

                        ForEach(Array(topGrammar.enumerated()), id: \.element.id) { idx, entry in
                            let item = DictionarySelection.grammar(entry)
                            GrammarResultRow(
                                entry: entry,
                                isSelected: selection == item,
                                isSaved: savedGrammarIDs.contains(entry.id)
                            )
                            .background(
                                selection == item ? KotoTheme.aizomeSoftSurface.opacity(0.75) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture { handleSelection(item) }

                            if idx < topGrammar.count - 1 {
                                Divider().overlay(KotoTheme.editorialSeparator)
                            }
                        }
                    }
                }

                if !topExamples.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            DetailSectionHeader("Ví dụ", systemImage: "quote.bubble", trailingText: "\(viewModel.exampleResults.count)")
                            Spacer()
                            if viewModel.exampleResults.count > topExamples.count {
                                Button("Xem thêm Ví dụ") {
                                    viewModel.selectedTab = .examples
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(KotoTheme.aizomeIndigo)
                                .buttonStyle(.plain)
                            }
                        }

                        ForEach(Array(topExamples.enumerated()), id: \.element.id) { idx, ex in
                            ExampleResultRow(example: ex)
                            if idx < topExamples.count - 1 {
                                Divider().overlay(KotoTheme.editorialSeparator)
                            }
                        }
                    }
                }
            }
            .padding(14)
        }
        .adaptiveSoftScrollEdgeEffect()
    }

    private func handleSelection(_ item: DictionarySelection) {
        HapticService.selection()
        selection = item
        onSelectForNavigation?(item)
    }
}

// MARK: - Editorial Hairline Result Rows (120Hz Scroll Hygiene + Isolated Audio Button)

struct VocabResultRow: View {
    let entry: VocabEntry
    let hanViet: String?
    var isSelected: Bool = false
    var isSaved: Bool = false
    var hasNote: Bool = false

    @State private var isHovered = false

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(entry.headword)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(isSelected ? KotoTheme.aizomeIndigo : KotoTheme.inkPrimary)
                        .lineLimit(1)

                    if entry.headword != entry.reading && !entry.reading.isEmpty {
                        Text(entry.reading)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(KotoTheme.inkSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if isSaved {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                    }
                    if hasNote {
                        Image(systemName: "note.text")
                            .font(.system(size: 10))
                            .foregroundStyle(KotoTheme.hanVietAccent)
                    }
                    if let hanViet, !hanViet.isEmpty {
                        HanVietBadge(hanViet)
                    }
                    if let jlpt = entry.jlptLabel {
                        JLPTBadge(label: jlpt)
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let primaryPOS = POSTagTranslator.translatedUnique(entry.posTags).first {
                        Text(primaryPOS)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(KotoTheme.aizomeSoftSurface, in: Capsule())
                    }

                    Text(entry.cleanPrimaryGlossVi)
                        .font(.subheadline)
                        .foregroundStyle(KotoTheme.inkSecondary)
                        .lineLimit(2)

                    if entry.isEnglishFallback {
                        Text("EN")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundStyle(KotoTheme.inkTertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(KotoTheme.editorialSubtleSurface, in: Capsule())
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            InlineAudioButton(target: .vocab(entry))
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        #if os(macOS)
        .background(
            isHovered && !isSelected ? KotoTheme.editorialSubtleSurface.opacity(0.65) : Color.clear,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .onHover { isHovered = $0 }
        #endif
    }
}

struct KanjiResultRow: View {
    let entry: KanjiEntry
    var isSelected: Bool = false
    var isSaved: Bool = false
    var hasNote: Bool = false

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 12) {
            Text(entry.literal)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(KotoTheme.aizomeIndigo)
                .frame(width: 44, height: 44)
                .background(KotoTheme.aizomeSoftSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if !entry.hanViet.isEmpty {
                        HanVietBadge(entry.hanViet)
                    }
                    if let jlpt = entry.jlptLabel {
                        JLPTBadge(label: jlpt)
                    }
                    if isSaved {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                    }
                    if hasNote {
                        Image(systemName: "note.text")
                            .font(.system(size: 10))
                            .foregroundStyle(KotoTheme.hanVietAccent)
                    }
                    Spacer(minLength: 4)
                    Text("\(entry.strokeCount) nét")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(KotoTheme.inkTertiary)
                }

                HStack(spacing: 6) {
                    if !entry.onyomi.isEmpty {
                        Text(entry.onyomi.prefix(2).joined(separator: "・"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                            .lineLimit(1)
                    }
                    if !entry.kunyomi.isEmpty {
                        Text(entry.kunyomi.prefix(2).joined(separator: "・"))
                            .font(.caption)
                            .foregroundStyle(KotoTheme.inkSecondary)
                            .lineLimit(1)
                    }
                }

                if !entry.meaningVi.isEmpty {
                    Text(VocabEntry.stripEnglishMarker(entry.meaningVi))
                        .font(.caption)
                        .foregroundStyle(KotoTheme.inkSecondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 6)
        #if os(macOS)
        .background(
            isHovered && !isSelected ? KotoTheme.editorialSubtleSurface.opacity(0.65) : Color.clear,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .onHover { isHovered = $0 }
        #endif
    }
}

struct GrammarResultRow: View {
    let entry: GrammarEntry
    var isSelected: Bool = false
    var isSaved: Bool = false

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(entry.pattern)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(isSelected ? KotoTheme.aizomeIndigo : KotoTheme.inkPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if isSaved {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                }
                if let jlpt = entry.jlptLabel {
                    JLPTBadge(label: jlpt)
                }
            }

            if !entry.formation.isEmpty {
                Text(entry.formation)
                    .font(.caption.monospaced())
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                    .lineLimit(1)
            }

            Text(VocabEntry.stripEnglishMarker(entry.shortMeaningVi))
                .font(.subheadline)
                .foregroundStyle(KotoTheme.inkSecondary)
                .lineLimit(2)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        #if os(macOS)
        .background(
            isHovered && !isSelected ? KotoTheme.editorialSubtleSurface.opacity(0.65) : Color.clear,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .onHover { isHovered = $0 }
        #endif
    }
}

struct ExampleResultRow: View {
    let example: ExampleSentence

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Rectangle()
                .fill(KotoTheme.aizomeIndigo.opacity(0.45))
                .frame(width: 2.5)
                .clipShape(Capsule())

            VStack(alignment: .leading, spacing: 4) {
                Text(example.jpText)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(KotoTheme.inkPrimary)
                Text(example.viText)
                    .font(.caption)
                    .foregroundStyle(KotoTheme.inkSecondary)
            }

            Spacer(minLength: 4)

            InlineAudioButton(target: .sentence(example.jpText))
        }
        .padding(.vertical, 8)
    }
}
