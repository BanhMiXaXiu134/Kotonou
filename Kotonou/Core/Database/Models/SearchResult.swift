import Foundation

/// Filter tabs for the Universal Search bar.
public enum SearchFilterTab: String, CaseIterable, Identifiable, Sendable {
    case all = "Tất cả"
    case vocab = "Từ vựng"
    case kanji = "Hán tự"
    case grammar = "Ngữ pháp"
    case examples = "Ví dụ"

    public var id: String { rawValue }
}

public enum SearchDirectionMode: String, CaseIterable, Identifiable, Sendable {
    case all = "Tất cả"
    case jaToVi = "JP → VI"
    case viToJa = "VI → JP"

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .all: return "Tất cả"
        case .jaToVi: return "JP | VI"
        case .viToJa: return "VI | JP"
        }
    }

    public var promptHint: String {
        switch self {
        case .all: return "Tra Kanji, Kana, Romaji, Tiếng Việt..."
        case .jaToVi: return "Tra từ Nhật, Kana, Romaji, Hán-Việt..."
        case .viToJa: return "Tra nghĩa tiếng Việt, Hán-Việt..."
        }
    }
}

/// Selected dictionary entry displayed in the detail pane or navigation destination.
public enum DictionarySelection: Hashable, Identifiable, Sendable {
    case vocab(VocabEntry)
    case kanji(KanjiEntry)
    case grammar(GrammarEntry)

    public var id: String {
        switch self {
        case .vocab(let entry):
            return "vocab-\(entry.id)"
        case .kanji(let entry):
            return "kanji-\(entry.id)"
        case .grammar(let entry):
            return "grammar-\(entry.id)"
        }
    }
}

/// Detected script category used to route and rank search queries.
public enum QueryScript: Sendable, Equatable {
    case empty
    case kanji
    case kana
    case vietnamese
    case asciiAmbiguous
}
