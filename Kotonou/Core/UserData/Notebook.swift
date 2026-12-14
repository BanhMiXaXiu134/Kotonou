import Foundation
import SwiftData

/// CloudKit-compatible SwiftData folder for user-saved dictionary items.
@Model
public final class Notebook {
    public var id: UUID = UUID()
    public var name: String = ""
    public var icon: String = "folder.fill"
    public var createdAt: Date = Date()

    @Relationship(deleteRule: .cascade, inverse: \SavedItem.notebook)
    public var items: [SavedItem]? = []

    public init(
        id: UUID = UUID(),
        name: String,
        icon: String = "folder.fill",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.createdAt = createdAt
    }

    public var itemList: [SavedItem] {
        (items ?? []).sorted { $0.createdAt > $1.createdAt }
    }
}
