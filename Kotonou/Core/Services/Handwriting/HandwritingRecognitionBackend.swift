import CoreGraphics
import Foundation
#if os(iOS)
import PencilKit
import UIKit
#endif

public typealias HandwritingCandidate = HandwritingSequenceCandidate

/// User-selectable handwriting recognition backend preference.
public enum HandwritingBackendPreference: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto
    case geometric
    case pencilKit

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return "Tự động"
        case .geometric: return "Hình học (Kotonou)"
        case .pencilKit: return "Apple PencilKit (iOS 27+)"
        }
    }

    public var subtitle: String {
        switch self {
        case .auto: return "Ưu tiên PencilKit trên iOS 27+, tự dự phòng Hình học"
        case .geometric: return "Nhanh ~34ms • Ngoại tuyến 100%"
        case .pencilKit: return "Nhận diện gốc của Apple (tự dự phòng nếu chưa hỗ trợ)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .auto: return "Tự động"
        case .geometric: return "Hình học"
        case .pencilKit: return "PencilKit"
        }
    }

    public static func current(defaults: UserDefaults = .standard) -> HandwritingBackendPreference {
        guard let raw = defaults.string(forKey: KotoSettingsKeys.handwritingBackendPreference),
              let parsed = HandwritingBackendPreference(rawValue: raw) else {
            return .auto
        }
        return parsed
    }
}

/// Pluggable handwriting lookup backend protocol (lookup only; strict stroke-order practice
/// continues to use `KanjiStrokeEvaluator`).
public protocol HandwritingRecognitionBackend: Sendable {
    var id: String { get }
    var displayName: String { get }
    func isAvailable() async -> Bool
    func warmUp(database: DictionaryDatabase?) async -> Bool
    func recognize(
        strokes: [[CGPoint]],
        database: DictionaryDatabase?,
        includeKana: Bool,
        strictStrokeCount: Bool,
        limit: Int
    ) async throws -> [HandwritingCandidate]
}

/// Milestone 1's fast (~34ms) two-stage coarse-to-fine offline geometric engine.
public actor GeometricHandwritingBackend: HandwritingRecognitionBackend {
    public nonisolated let id = "geometric"
    public nonisolated let displayName = "Hình học (Kotonou)"

    private var recognizer: KanjiHandwritingRecognizer?
    private var isLoading = false

    public init() {}

    public func isAvailable() async -> Bool {
        true
    }

    public func warmUp(database: DictionaryDatabase?) async -> Bool {
        if recognizer != nil { return true }
        guard let database else { return false }
        if isLoading {
            while isLoading {
                try? await Task.sleep(for: .milliseconds(15))
            }
            return recognizer != nil
        }
        isLoading = true
        defer { isLoading = false }
        recognizer = try? await KanjiHandwritingRecognizer.load(from: database)
        return recognizer != nil
    }

    public func installForTesting(_ testRecognizer: KanjiHandwritingRecognizer) {
        self.recognizer = testRecognizer
    }

    public func currentRecognizer() -> KanjiHandwritingRecognizer? {
        recognizer
    }

    public func recognize(
        strokes: [[CGPoint]],
        database: DictionaryDatabase?,
        includeKana: Bool,
        strictStrokeCount: Bool,
        limit: Int
    ) async throws -> [HandwritingCandidate] {
        guard !strokes.isEmpty else { return [] }
        if recognizer == nil, let database {
            _ = await warmUp(database: database)
        }
        guard !Task.isCancelled, let recognizer else { return [] }

        if includeKana {
            return await recognizer.recognizeSequence(
                userStrokes: strokes,
                database: database,
                limit: limit,
                strictStrokeCount: strictStrokeCount
            )
        }
        let entries = recognizer.recognize(
            userStrokes: strokes,
            limit: limit,
            strictStrokeCount: strictStrokeCount,
            includeKana: false
        )
        return entries.map { entry in
            HandwritingCandidate(
                text: entry.literal,
                hanViet: entry.hanViet,
                isMultiChar: false,
                isDictionaryWord: false,
                entry: entry
            )
        }
    }

    public func recognizeSingleEntries(
        strokes: [[CGPoint]],
        limit: Int,
        strictStrokeCount: Bool,
        includeKana: Bool
    ) -> [KanjiEntry] {
        guard !strokes.isEmpty, let recognizer else { return [] }
        return recognizer.recognize(
            userStrokes: strokes,
            limit: limit,
            strictStrokeCount: strictStrokeCount,
            includeKana: includeKana
        )
    }
}

#if os(iOS)
/// Native iOS 27+ `PencilKit::PKStrokeRecognizer` backend for Japanese (`ja-JP`) multi-character lookup.
/// Verified directly against the iOS 27.2 SDK `PencilKit` `.swiftinterface`.
/// Silently returns empty when the OS asset is unavailable (e.g. Simulator) so the engine falls back
/// to `GeometricHandwritingBackend`.
@available(iOS 27.0, *)
public actor PencilKitHandwritingBackend: HandwritingRecognitionBackend {
    public nonisolated let id = "pencilkit"
    public nonisolated let displayName = "Apple PencilKit (iOS 27+)"

    private var recognizer: PKStrokeRecognizer?

    public init() {}

    public func isAvailable() async -> Bool {
        PKStrokeRecognizer.supportedLanguages.contains { $0.languageCode == .japanese }
    }

    public func warmUp(database _: DictionaryDatabase?) async -> Bool {
        guard await isAvailable() else { return false }
        if recognizer == nil {
            recognizer = PKStrokeRecognizer(preferredLanguages: [Locale.Language(identifier: "ja-JP")])
        }
        return true
    }

    public func recognize(
        strokes: [[CGPoint]],
        database: DictionaryDatabase?,
        includeKana _: Bool,
        strictStrokeCount: Bool,
        limit: Int
    ) async throws -> [HandwritingCandidate] {
        guard !strokes.isEmpty, !strictStrokeCount, limit > 0 else { return [] }
        guard await isAvailable() else { return [] }

        let pkStrokes = Self.makePKStrokes(from: strokes)
        guard !pkStrokes.isEmpty else { return [] }

        if recognizer == nil {
            recognizer = PKStrokeRecognizer(preferredLanguages: [Locale.Language(identifier: "ja-JP")])
        }
        guard let recognizer, !Task.isCancelled else { return [] }

        let drawing = PKDrawing(strokes: pkStrokes)
        await recognizer.updateDrawing(drawing)
        guard !Task.isCancelled else { return [] }

        guard let rawText = await recognizer.recognizedText() else { return [] }
        let cleaned = rawText
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        guard !cleaned.isEmpty else { return [] }

        if cleaned.count == 1, let database {
            let matched = try? await database.searchKanji(query: cleaned, limit: 1).first
            return [
                HandwritingCandidate(
                    text: cleaned,
                    hanViet: matched?.hanViet ?? "",
                    isMultiChar: false,
                    isDictionaryWord: matched != nil,
                    entry: matched,
                    score: 1.0
                )
            ]
        }

        let isMulti = cleaned.count >= 2
        var isDictWord = false
        if isMulti, let database {
            if let matches = try? await database.existingVocabHeadwordsAndPrefixes(for: [cleaned]) {
                isDictWord = matches.exact.contains(cleaned) || matches.prefix.contains(cleaned)
            }
        }
        return [
            HandwritingCandidate(
                text: cleaned,
                hanViet: "",
                isMultiChar: isMulti,
                isDictionaryWord: isDictWord,
                entry: nil,
                score: 1.0
            )
        ]
    }

    private static func makePKStrokes(from strokes: [[CGPoint]]) -> [PKStroke] {
        let ink = PKInk(.pen, color: .black)
        let creationDate = Date()
        let size = CGSize(width: 4, height: 4)
        return strokes.compactMap { points in
            guard !points.isEmpty else { return nil }
            let controlPoints: [PKStrokePoint] = points.enumerated().map { idx, pt in
                PKStrokePoint(
                    location: pt,
                    timeOffset: TimeInterval(idx) * 0.016,
                    size: size,
                    opacity: 1.0,
                    force: 1.0,
                    azimuth: 0.0,
                    altitude: .pi / 2
                )
            }
            let path = PKStrokePath(controlPoints: controlPoints, creationDate: creationDate)
            return PKStroke(ink: ink, path: path)
        }
    }
}
#endif
