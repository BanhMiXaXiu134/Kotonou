import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

public extension UTType {
    static let kotonouPackage = UTType(filenameExtension: "kotonou", conformingTo: .json) ?? .json
    // Legacy KotoVN migration compatibility
    static let legacyKotovnPackage = UTType(filenameExtension: "kotovn", conformingTo: .json) ?? .json
}

public struct KotonouMeaningPackage: Codable, Sendable {
    public struct ExportedNote: Codable, Sendable {
        public let entryKey: String
        public let headword: String
        public let customMeanings: [String]
        public let personalNote: String
        public let customExampleJP: String?
        public let customExampleVI: String?
        public let updatedAt: Date
    }

    public struct ExportedCommunityMeaning: Codable, Sendable {
        public let remoteID: UUID
        public let entryKey: String
        public let headword: String
        public let meaningVI: String
        public let note: String?
        public let exampleJP: String?
        public let exampleVI: String?
        public let authorName: String
        public let upvotes: Int
        public let createdAt: Date
    }

    public let formatVersion: Int
    public let exportedAt: Date
    public let notes: [ExportedNote]
    public let sharedMeanings: [ExportedCommunityMeaning]
}

public struct KotonouPackageDocument: FileDocument {
    public static var readableContentTypes: [UTType] { [.kotonouPackage, .legacyKotovnPackage, .json] }

    public var data: Data

    public init(data: Data) {
        self.data = data
    }

    public init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    public func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

public struct MeaningImportSummary: Equatable, Sendable {
    public let notesAdded: Int
    public let notesMerged: Int
    public let sharedAdded: Int
}

public enum MeaningTransferService {
    @MainActor
    public static func exportPackageData(context: ModelContext) throws -> Data {
        let notes = (try? context.fetch(FetchDescriptor<UserEntryNote>())) ?? []
        let shared = ((try? context.fetch(FetchDescriptor<CommunityMeaningCache>())) ?? [])
            .filter { $0.syncState != "pendingDelete" && !$0.isHiddenLocally }

        let package = KotonouMeaningPackage(
            formatVersion: 1,
            exportedAt: Date(),
            notes: notes.map {
                KotonouMeaningPackage.ExportedNote(
                    entryKey: $0.entryKey,
                    headword: $0.headword,
                    customMeanings: $0.customMeanings,
                    personalNote: $0.personalNote,
                    customExampleJP: $0.customExampleJP,
                    customExampleVI: $0.customExampleVI,
                    updatedAt: $0.updatedAt
                )
            },
            sharedMeanings: shared.map {
                KotonouMeaningPackage.ExportedCommunityMeaning(
                    remoteID: $0.remoteID,
                    entryKey: $0.entryKey,
                    headword: $0.headword,
                    meaningVI: $0.meaningVI,
                    note: $0.note,
                    exampleJP: $0.exampleJP,
                    exampleVI: $0.exampleVI,
                    authorName: $0.authorName,
                    upvotes: $0.upvotes,
                    createdAt: $0.createdAt
                )
            }
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(package)
    }

    @MainActor
    public static func importPackageData(_ data: Data, into context: ModelContext) throws -> MeaningImportSummary {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let package = try decoder.decode(KotonouMeaningPackage.self, from: data)

        let existingNotes = (try? context.fetch(FetchDescriptor<UserEntryNote>())) ?? []
        var notesByKey = Dictionary(uniqueKeysWithValues: existingNotes.map { ($0.entryKey, $0) })

        var notesAdded = 0
        var notesMerged = 0

        for incoming in package.notes {
            if let existing = notesByKey[incoming.entryKey] {
                var mergedMeanings = existing.customMeanings
                for m in incoming.customMeanings where !mergedMeanings.contains(m) {
                    mergedMeanings.append(m)
                }
                let changedMeanings = mergedMeanings.count != existing.customMeanings.count
                existing.customMeanings = mergedMeanings

                if !incoming.personalNote.isEmpty && existing.personalNote != incoming.personalNote {
                    if existing.personalNote.isEmpty {
                        existing.personalNote = incoming.personalNote
                    } else if !existing.personalNote.contains(incoming.personalNote) {
                        existing.personalNote += "\n" + incoming.personalNote
                    }
                }
                if existing.customExampleJP == nil {
                    existing.customExampleJP = incoming.customExampleJP
                }
                if existing.customExampleVI == nil {
                    existing.customExampleVI = incoming.customExampleVI
                }
                if changedMeanings || incoming.updatedAt > existing.updatedAt {
                    existing.updatedAt = max(existing.updatedAt, incoming.updatedAt)
                    notesMerged += 1
                }
            } else {
                let note = UserEntryNote(
                    entryKey: incoming.entryKey,
                    headword: incoming.headword,
                    customMeanings: incoming.customMeanings,
                    personalNote: incoming.personalNote,
                    customExampleJP: incoming.customExampleJP,
                    customExampleVI: incoming.customExampleVI,
                    updatedAt: incoming.updatedAt
                )
                context.insert(note)
                notesByKey[note.entryKey] = note
                notesAdded += 1
            }
        }

        let existingShared = (try? context.fetch(FetchDescriptor<CommunityMeaningCache>())) ?? []
        var sharedIDs = Set(existingShared.map(\.remoteID))
        var sharedAdded = 0

        for item in package.sharedMeanings where !sharedIDs.contains(item.remoteID) {
            let cached = CommunityMeaningCache(
                remoteID: item.remoteID,
                entryKey: item.entryKey,
                headword: item.headword,
                meaningVI: item.meaningVI,
                note: item.note,
                exampleJP: item.exampleJP,
                exampleVI: item.exampleVI,
                authorName: item.authorName,
                isOwnContribution: false,
                upvotes: item.upvotes,
                didUpvoteLocally: false,
                isHiddenLocally: false,
                syncState: "synced",
                createdAt: item.createdAt,
                updatedAt: item.createdAt
            )
            context.insert(cached)
            sharedIDs.insert(item.remoteID)
            sharedAdded += 1
        }

        try context.save()
        return MeaningImportSummary(notesAdded: notesAdded, notesMerged: notesMerged, sharedAdded: sharedAdded)
    }
}
