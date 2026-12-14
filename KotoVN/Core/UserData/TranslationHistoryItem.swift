import Foundation
import SwiftData

@Model
public final class TranslationHistoryItem {
    public var id: UUID = UUID()
    public var sourceText: String = ""
    public var translatedText: String = ""
    public var directionRaw: String = "ja-vi"
    public var createdAt: Date = Date()

    public init(
        id: UUID = UUID(),
        sourceText: String,
        translatedText: String,
        directionRaw: String = "ja-vi",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.directionRaw = directionRaw
        self.createdAt = createdAt
    }
}
