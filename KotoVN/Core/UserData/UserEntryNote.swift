import Foundation
import SwiftData

/// Private on-device personal meanings, mnemonics, and custom examples for a vocabulary or Kanji entry.
@Model
public final class UserEntryNote {
    public var id: UUID = UUID()
    public var entryKey: String = ""
    public var headword: String = ""
    public var customMeanings: [String] = []
    public var personalNote: String = ""
    public var customExampleJP: String?
    public var customExampleVI: String?
    public var updatedAt: Date = Date()

    public init(
        id: UUID = UUID(),
        entryKey: String,
        headword: String,
        customMeanings: [String] = [],
        personalNote: String = "",
        customExampleJP: String? = nil,
        customExampleVI: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.entryKey = entryKey
        self.headword = headword
        self.customMeanings = customMeanings
        self.personalNote = personalNote
        self.customExampleJP = customExampleJP
        self.customExampleVI = customExampleVI
        self.updatedAt = updatedAt
    }
}
