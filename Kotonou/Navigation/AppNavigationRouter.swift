import Observation
import SwiftData
import SwiftUI

public enum MacSidebarSection: String, CaseIterable, Identifiable, Hashable {
    case search = "Tra cứu"
    case grammar = "Ngữ pháp"
    case translate = "Dịch câu"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .search: return "magnifyingglass"
        case .grammar: return "book.closed"
        case .translate: return "character.bubble"
        }
    }
}

public enum DiscoverRoute: Hashable {
    case translate(initialText: String)
    case jlpt(level: Int)
}

public enum IOSTab: Hashable {
    case discover
    case grammar
    case translate
    case search
}

/// Central navigation, deep-link, keyboard-shortcut, and search-history router shared across iOS and macOS `RootView`.
@MainActor
@Observable
public final class AppNavigationRouter {
    public var selection: DictionarySelection?
    public var navigationPath: [DictionarySelection] = []
    public var discoverPath = NavigationPath()
    public var translatePath: [DictionarySelection] = []
    public var discoveryGrammarPath: [DictionarySelection] = []

    public var macSection: MacSidebarSection = .search
    public var iosTab: IOSTab = .discover
    public var activeJLPTLevel: Int = 5
    public var pendingTranslateText: String = ""
    public var isShowingInspector = true

    public var isHandwritingDockOpen = false
    public var isShowingHandwritingSheet = false
    public var isShowingOCR = false
    public var isShowingVoiceInput = false
    public var isShowingSettings = false
    public var isShowingSavedItems = false
    public var zoomHeroKanjiID: Int64?

    public init() {}

    public func openHandwritingTarget() {
        #if os(iOS)
        iosTab = .search
        isHandwritingDockOpen = true
        #else
        macSection = .search
        isHandwritingDockOpen = true
        #endif
    }

    public func navigateToSelection(_ next: DictionarySelection, from source: DictionarySelection? = nil) {
        #if os(macOS)
        macSection = .search
        selection = next
        #else
        iosTab = .search
        navigationPath.append(next)
        #endif
    }

    public func moveSelection(delta: Int, in viewModel: SearchViewModel) -> KeyPress.Result {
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

    public func speakActiveSelection(using speechService: SpeechService) {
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

    public func toggleBookmarkForActiveSelection(in modelContext: ModelContext) {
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

    public func consumePendingSelectionIfNeeded(from dependencies: AppDependencies) {
        guard let pending = dependencies.pendingSelection else { return }
        dependencies.pendingSelection = nil
        navigateToSelection(pending)
    }

    public func consumeRequestedSearchIfNeeded(from dependencies: AppDependencies, viewModel: SearchViewModel?, focusSearch: @escaping () -> Void) {
        guard let q = dependencies.requestedSearchQuery, let viewModel else { return }
        dependencies.requestedSearchQuery = nil
        viewModel.query = q
        #if os(macOS)
        macSection = .search
        focusSearch()
        #else
        iosTab = .search
        #endif
    }

    public func recordSearchHistory(_ rawQuery: String, searchHistory: [SearchHistoryItem], in modelContext: ModelContext) {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if searchHistory.first?.query == trimmed { return }
        modelContext.insert(SearchHistoryItem(query: trimmed))
        try? modelContext.save()
    }

    public func deleteSearchHistoryItem(_ rawQuery: String, searchHistory: [SearchHistoryItem], in modelContext: ModelContext) {
        for item in searchHistory where item.query == rawQuery {
            modelContext.delete(item)
        }
        try? modelContext.save()
    }

    public func clearSearchHistory(_ searchHistory: [SearchHistoryItem], in modelContext: ModelContext) {
        for item in searchHistory {
            modelContext.delete(item)
        }
        try? modelContext.save()
    }
}
