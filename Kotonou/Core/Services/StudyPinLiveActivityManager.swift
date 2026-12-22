import Foundation
import Observation
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif

public enum StudyPinToggleOutcome: Equatable, Sendable {
    case pinned
    case unpinned
    case unavailable(String)
}

/// Manages Kotonou's single active "Ghim lên Dynamic Island" Study Pin (`ActivityKit`).
/// Strictly enforces at most 1 active pin at a time and degrades gracefully when disabled or unsupported.
@MainActor
@Observable
public final class StudyPinLiveActivityManager {
    public private(set) var activePinKey: String?

    public init() {
        syncActivePin()
    }

    public static func pinKey(kind: StudyPinEntryKind, entryID: String) -> String {
        "\(kind.rawValue):\(entryID)"
    }

    public func isPinned(kind: StudyPinEntryKind, entryID: String) -> Bool {
        activePinKey == Self.pinKey(kind: kind, entryID: entryID)
    }

    public func syncActivePin() {
        #if canImport(ActivityKit) && os(iOS)
        if let active = Activity<KotonouStudyPinAttributes>.activities.first {
            activePinKey = active.attributes.pinID
        } else {
            activePinKey = nil
        }
        #else
        activePinKey = nil
        #endif
    }

    public func togglePin(
        kind: StudyPinEntryKind,
        entryID: String,
        term: String,
        reading: String,
        meaningVi: String,
        categoryLabel: String? = nil
    ) async -> StudyPinToggleOutcome {
        let key = Self.pinKey(kind: kind, entryID: entryID)
        #if canImport(ActivityKit) && os(iOS)
        if activePinKey == key {
            await endAllActivePins()
            activePinKey = nil
            return .unpinned
        }

        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            return .unavailable("Live Activities đang tắt trong Cài đặt")
        }

        await endAllActivePins()

        let resolvedCategory = categoryLabel ?? kind.categoryLabel
        let deepLink = StudyPinDeepLink(kind: kind, entryID: entryID).url
        let cleanMeaning = meaningVi.trimmingCharacters(in: .whitespacesAndNewlines)
        let conciseMeaning = cleanMeaning.isEmpty ? "Chạm để mở trong Kotonou" : cleanMeaning
        let state = KotonouStudyPinContentState(
            term: term,
            reading: reading.trimmingCharacters(in: .whitespacesAndNewlines),
            meaningVi: conciseMeaning,
            categoryLabel: resolvedCategory,
            entryKind: kind,
            entryID: entryID,
            deepLinkURL: deepLink
        )
        let attributes = KotonouStudyPinAttributes(pinID: key)
        let content = ActivityContent(
            state: state,
            staleDate: Date().addingTimeInterval(8 * 3600)
        )

        do {
            _ = try Activity<KotonouStudyPinAttributes>.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
            activePinKey = key
            return .pinned
        } catch {
            activePinKey = nil
            return .unavailable("Không thể ghim lên Dynamic Island trên thiết bị này")
        }
        #else
        return .unavailable("Dynamic Island chỉ hỗ trợ trên iOS")
        #endif
    }

    public func unpinAll() async {
        #if canImport(ActivityKit) && os(iOS)
        await endAllActivePins()
        #endif
        activePinKey = nil
    }

    #if canImport(ActivityKit) && os(iOS)
    private func endAllActivePins() async {
        for activity in Activity<KotonouStudyPinAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
    #endif
}
