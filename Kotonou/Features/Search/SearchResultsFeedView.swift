import SwiftUI

/// Renders live unified (`Tất cả`) and single-scope search results using shared `Core/UI` rows,
/// guarded pagination (`Tải thêm`), and `MotionTokens` transitions.
public struct SearchResultsFeedView: View {
    public let viewModel: SearchViewModel
    @Binding public var selection: DictionarySelection?
    public let savedVocabIDs: Set<Int64>
    public let savedKanjiIDs: Set<Int64>
    public let savedGrammarIDs: Set<Int64>
    public let notedEntryKeys: Set<String>
    public let onSelectEntry: (DictionarySelection) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        viewModel: SearchViewModel,
        selection: Binding<DictionarySelection?>,
        savedVocabIDs: Set<Int64>,
        savedKanjiIDs: Set<Int64>,
        savedGrammarIDs: Set<Int64>,
        notedEntryKeys: Set<String>,
        onSelectEntry: @escaping (DictionarySelection) -> Void
    ) {
        self.viewModel = viewModel
        self._selection = selection
        self.savedVocabIDs = savedVocabIDs
        self.savedKanjiIDs = savedKanjiIDs
        self.savedGrammarIDs = savedGrammarIDs
        self.notedEntryKeys = notedEntryKeys
        self.onSelectEntry = onSelectEntry
    }

    public var body: some View {
        Group {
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
                        .onTapGesture { onSelectEntry(item) }
                        .onAppear { viewModel.loadMoreVocabIfNeeded(currentItem: entry) }
                    }

                    if viewModel.canLoadMoreVocab || viewModel.isLoadingMoreVocab {
                        loadMoreVocabFooter
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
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
                        .onTapGesture { onSelectEntry(item) }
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
                        .onTapGesture { onSelectEntry(item) }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .adaptiveSoftScrollEdgeEffect()
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.16) : Motion.safariSnappy, value: viewModel.selectedTab)
    }

    private var loadMoreVocabFooter: some View {
        HStack {
            Spacer()
            if viewModel.isLoadingMoreVocab {
                ProgressView()
                    .controlSize(.small)
                    .padding(.vertical, 8)
            } else {
                Button {
                    HapticService.selection()
                    viewModel.loadMoreVocab()
                } label: {
                    Text("Tải thêm từ vựng")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .liquidGlassCapsule(
                            tint: KotoTheme.aizomeIndigo.opacity(0.14),
                            interactive: true
                        )
                }
                .buttonStyle(.tactile)
            }
            Spacer()
        }
        .padding(.vertical, 6)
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
                                    withAnimation(reduceMotion ? .easeOut(duration: 0.16) : Motion.safariSnappy) {
                                        viewModel.selectedTab = .kanji
                                    }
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
                                        onSelectEntry(sel)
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
                                    withAnimation(reduceMotion ? .easeOut(duration: 0.16) : Motion.safariSnappy) {
                                        viewModel.selectedTab = .vocab
                                    }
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
                            .onTapGesture { onSelectEntry(item) }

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
                                    withAnimation(reduceMotion ? .easeOut(duration: 0.16) : Motion.safariSnappy) {
                                        viewModel.selectedTab = .grammar
                                    }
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
                            .onTapGesture { onSelectEntry(item) }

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
                                    withAnimation(reduceMotion ? .easeOut(duration: 0.16) : Motion.safariSnappy) {
                                        viewModel.selectedTab = .examples
                                    }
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
}
