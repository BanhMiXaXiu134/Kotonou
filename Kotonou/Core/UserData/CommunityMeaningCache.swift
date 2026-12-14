import Foundation
import SwiftData

/// Offline SwiftData mirror + pending upload/delete queue for Supabase shared meanings.
@Model
public final class CommunityMeaningCache {
    public var remoteID: UUID = UUID()
    public var entryKey: String = ""
    public var headword: String = ""
    public var meaningVI: String = ""
    public var note: String?
    public var exampleJP: String?
    public var exampleVI: String?
    public var authorName: String = "Bạn học Kotonou"
    public var isOwnContribution: Bool = false
    public var upvotes: Int = 0
    public var didUpvoteLocally: Bool = false
    public var isHiddenLocally: Bool = false
    /// `"synced"`, `"pendingUpload"`, or `"pendingDelete"`
    public var syncState: String = "synced"
    public var createdAt: Date = Date()
    public var updatedAt: Date = Date()

    public init(
        remoteID: UUID = UUID(),
        entryKey: String,
        headword: String,
        meaningVI: String,
        note: String? = nil,
        exampleJP: String? = nil,
        exampleVI: String? = nil,
        authorName: String = "Bạn học Kotonou",
        isOwnContribution: Bool = false,
        upvotes: Int = 0,
        didUpvoteLocally: Bool = false,
        isHiddenLocally: Bool = false,
        syncState: String = "synced",
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.remoteID = remoteID
        self.entryKey = entryKey
        self.headword = headword
        self.meaningVI = meaningVI
        self.note = note
        self.exampleJP = exampleJP
        self.exampleVI = exampleVI
        self.authorName = authorName
        self.isOwnContribution = isOwnContribution
        self.upvotes = upvotes
        self.didUpvoteLocally = didUpvoteLocally
        self.isHiddenLocally = isHiddenLocally
        self.syncState = syncState
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}
