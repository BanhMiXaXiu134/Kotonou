import Foundation
import SwiftData

/// CloudKit-compatible SwiftData record for recent search queries.
@Model
public final class SearchHistoryItem {
    public var id: UUID = UUID()
    public var query: String = ""
    public var timestamp: Date = Date()

    public init(id: UUID = UUID(), query: String, timestamp: Date = Date()) {
        self.id = id
        self.query = query
        self.timestamp = timestamp
    }
}
