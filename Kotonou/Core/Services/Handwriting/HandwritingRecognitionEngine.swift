import CoreGraphics
import Foundation

/// Serialized background actor wrapping `KanjiHandwritingRecognizer` with monotonic request IDs
/// and cancellation checks so stale candidate frames never overwrite newer strokes.
public actor HandwritingRecognitionEngine {
    public private(set) var latestRequestID: UInt64 = 0
    private var recognizer: KanjiHandwritingRecognizer?
    private var isLoading = false

    public init() {}

    /// Warms the template store once off `@MainActor`.
    public func warmUp(database: DictionaryDatabase?) async -> Bool {
        if recognizer != nil { return true }
        guard let database else { return false }
        if isLoading {
            while isLoading {
                try? await Task.sleep(for: .milliseconds(25))
            }
            return recognizer != nil
        }
        isLoading = true
        defer { isLoading = false }
        recognizer = try? await KanjiHandwritingRecognizer.load(from: database)
        return recognizer != nil
    }

    /// Injects a prebuilt recognizer (for deterministic unit tests).
    public func installForTesting(_ testRecognizer: KanjiHandwritingRecognizer) {
        self.recognizer = testRecognizer
    }

    public func currentRecognizer() -> KanjiHandwritingRecognizer? {
        recognizer
    }

    /// Records the newest user-issued request ID immediately on actor hop and discards stale calls.
    public func recognizeSequence(
        strokes: [[CGPoint]],
        database: DictionaryDatabase?,
        limit: Int = 12,
        strictStrokeCount: Bool = false,
        requestID: UInt64
    ) async -> (requestID: UInt64, candidates: [HandwritingSequenceCandidate])? {
        if requestID < latestRequestID {
            return nil
        }
        latestRequestID = requestID

        guard !strokes.isEmpty else {
            return (requestID, [])
        }

        if recognizer == nil, let database {
            _ = await warmUp(database: database)
        }
        guard !Task.isCancelled, requestID == latestRequestID else {
            return nil
        }
        guard let recognizer else {
            return (requestID, [])
        }

        let results = await recognizer.recognizeSequence(
            userStrokes: strokes,
            database: database,
            limit: limit,
            strictStrokeCount: strictStrokeCount
        )

        guard !Task.isCancelled, requestID == latestRequestID else {
            return nil
        }
        return (requestID, results)
    }

    public func recognizeSingle(
        strokes: [[CGPoint]],
        limit: Int = 10,
        strictStrokeCount: Bool = false,
        includeKana: Bool = false,
        requestID: UInt64
    ) -> (requestID: UInt64, candidates: [KanjiEntry])? {
        guard requestID >= latestRequestID else { return nil }
        latestRequestID = requestID
        guard !strokes.isEmpty, let recognizer else {
            return (requestID, [])
        }
        let results = recognizer.recognize(
            userStrokes: strokes,
            limit: limit,
            strictStrokeCount: strictStrokeCount,
            includeKana: includeKana
        )
        guard requestID == latestRequestID else { return nil }
        return (requestID, results)
    }
}
