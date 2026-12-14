import Foundation
import SwiftData

public enum SavedEntryType: String, Codable, CaseIterable, Sendable {
    case vocab
    case kanji
    case grammar

    public var displayTitle: String {
        switch self {
        case .vocab: return "Từ vựng"
        case .kanji: return "Hán tự"
        case .grammar: return "Ngữ pháp"
        }
    }
}

/// CloudKit-compatible SwiftData model storing a bookmarked entry and its SM-2 SRS state.
@Model
public final class SavedItem {
    public var id: UUID = UUID()
    public var entryTypeRaw: String = SavedEntryType.vocab.rawValue
    public var entryID: Int64 = 0
    public var headword: String = ""
    public var reading: String = ""
    public var hanViet: String = ""
    public var meaningSummary: String = ""
    public var createdAt: Date = Date()

    // SM-2 Spaced Repetition System fields
    public var repetitions: Int = 0
    public var intervalDays: Int = 0
    public var easeFactor: Double = 2.5
    public var nextReviewDate: Date = Date()
    public var lastReviewedAt: Date?

    public var notebook: Notebook?

    public init(
        id: UUID = UUID(),
        entryType: SavedEntryType,
        entryID: Int64,
        headword: String,
        reading: String = "",
        hanViet: String = "",
        meaningSummary: String,
        createdAt: Date = Date(),
        repetitions: Int = 0,
        intervalDays: Int = 0,
        easeFactor: Double = 2.5,
        nextReviewDate: Date = Date(),
        lastReviewedAt: Date? = nil,
        notebook: Notebook? = nil
    ) {
        self.id = id
        self.entryTypeRaw = entryType.rawValue
        self.entryID = entryID
        self.headword = headword
        self.reading = reading
        self.hanViet = hanViet
        self.meaningSummary = meaningSummary
        self.createdAt = createdAt
        self.repetitions = repetitions
        self.intervalDays = intervalDays
        self.easeFactor = easeFactor
        self.nextReviewDate = nextReviewDate
        self.lastReviewedAt = lastReviewedAt
        self.notebook = notebook
    }

    public var entryType: SavedEntryType {
        get { SavedEntryType(rawValue: entryTypeRaw) ?? .vocab }
        set { entryTypeRaw = newValue.rawValue }
    }

    public func isDue(asOf date: Date = Date()) -> Bool {
        nextReviewDate <= date
    }

    public func applySRSResult(_ result: SRSReviewResult, reviewedAt: Date = Date()) {
        repetitions = result.repetitions
        intervalDays = result.intervalDays
        easeFactor = result.easeFactor
        nextReviewDate = result.nextReviewDate
        lastReviewedAt = reviewedAt
    }
}
