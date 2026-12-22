import CoreGraphics
import Foundation

/// Serialized background actor coordinating pluggable handwriting recognition backends
/// (`GeometricHandwritingBackend` default on iOS 26 / fallback everywhere, plus optional
/// `PencilKitHandwritingBackend` on iOS 27+) with monotonic request IDs and cooperative cancellation.
public actor HandwritingRecognitionEngine {
    public private(set) var latestRequestID: UInt64 = 0
    public let geometricBackend: GeometricHandwritingBackend
    private let secondaryBackend: (any HandwritingRecognitionBackend)?
    private let defaultsSuiteName: String?
    private var activeSequenceTask: Task<[HandwritingSequenceCandidate], Never>?
    private var activeSingleTask: Task<[KanjiEntry], Never>?

    public init(
        geometricBackend: GeometricHandwritingBackend = GeometricHandwritingBackend(),
        secondaryBackend: (any HandwritingRecognitionBackend)? = nil,
        useDefaultSecondary: Bool = true,
        defaultsSuiteName: String? = nil
    ) {
        self.geometricBackend = geometricBackend
        self.defaultsSuiteName = defaultsSuiteName
        if let secondaryBackend {
            self.secondaryBackend = secondaryBackend
        } else if useDefaultSecondary {
            #if os(iOS)
            if #available(iOS 27.0, *) {
                self.secondaryBackend = PencilKitHandwritingBackend()
            } else {
                self.secondaryBackend = nil
            }
            #else
            self.secondaryBackend = nil
            #endif
        } else {
            self.secondaryBackend = nil
        }
    }

    private var activeDefaults: UserDefaults {
        defaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    /// Warms the template store (and optional secondary backend when available) off `@MainActor`.
    public func warmUp(database: DictionaryDatabase?) async -> Bool {
        let geometricReady = await geometricBackend.warmUp(database: database)
        if let secondaryBackend, await secondaryBackend.isAvailable() {
            _ = await secondaryBackend.warmUp(database: database)
        }
        return geometricReady
    }

    /// Injects a prebuilt geometric recognizer (for deterministic unit tests).
    public func installForTesting(_ testRecognizer: KanjiHandwritingRecognizer) async {
        await geometricBackend.installForTesting(testRecognizer)
    }

    public func currentRecognizer() async -> KanjiHandwritingRecognizer? {
        await geometricBackend.currentRecognizer()
    }

    public func resolvedBackendDisplayName(for preference: HandwritingBackendPreference) async -> String {
        switch preference {
        case .geometric:
            return geometricBackend.displayName
        case .auto, .pencilKit:
            if let secondaryBackend, await secondaryBackend.isAvailable() {
                return secondaryBackend.displayName
            }
            return geometricBackend.displayName
        }
    }

    /// Records the newest user-issued request ID immediately on actor hop, cancels any older
    /// in-flight recognition task, and discards stale calls cleanly.
    public func recognizeSequence(
        strokes: [[CGPoint]],
        database: DictionaryDatabase?,
        limit: Int = 12,
        strictStrokeCount: Bool = false,
        backendPreference: HandwritingBackendPreference? = nil,
        requestID: UInt64
    ) async -> (requestID: UInt64, candidates: [HandwritingSequenceCandidate])? {
        if requestID < latestRequestID {
            return nil
        }
        latestRequestID = requestID
        activeSequenceTask?.cancel()
        activeSequenceTask = nil

        guard !strokes.isEmpty else {
            return (requestID, [])
        }

        let effectivePreference = backendPreference ?? HandwritingBackendPreference.current(defaults: activeDefaults)
        let shouldTrySecondary = !strictStrokeCount && effectivePreference != .geometric
        let geo = geometricBackend
        let secondary = shouldTrySecondary ? secondaryBackend : nil

        let work = Task.detached(priority: .userInitiated) { () -> [HandwritingSequenceCandidate] in
            if Task.isCancelled { return [] }

            var merged: [HandwritingSequenceCandidate] = []
            var seen = Set<String>()

            if let secondary, await secondary.isAvailable() {
                if let primaryResults = try? await secondary.recognize(
                    strokes: strokes,
                    database: database,
                    includeKana: true,
                    strictStrokeCount: strictStrokeCount,
                    limit: limit
                ), !Task.isCancelled {
                    for cand in primaryResults {
                        let trimmed = cand.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
                        let boosted = HandwritingSequenceCandidate(
                            text: trimmed,
                            hanViet: cand.hanViet,
                            isMultiChar: cand.isMultiChar || trimmed.count >= 2,
                            isDictionaryWord: cand.isDictionaryWord,
                            entry: cand.entry,
                            score: merged.isEmpty ? 1.0 : cand.score
                        )
                        merged.append(boosted)
                        if merged.count >= limit { break }
                    }
                }
            }

            if Task.isCancelled { return [] }

            // Always run the fast geometric backend when secondary is unavailable, empty, failed,
            // or to fill out remaining ranked candidate tiles.
            if merged.count < limit {
                let fallbackLimit = max(limit, 12)
                if let geoResults = try? await geo.recognize(
                    strokes: strokes,
                    database: database,
                    includeKana: true,
                    strictStrokeCount: strictStrokeCount,
                    limit: fallbackLimit
                ) {
                    for cand in geoResults where seen.insert(cand.text).inserted {
                        merged.append(cand)
                        if merged.count >= limit { break }
                    }
                }
            }

            return Array(merged.prefix(limit))
        }
        activeSequenceTask = work

        let results = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }

        if activeSequenceTask == work {
            activeSequenceTask = nil
        }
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
    ) async -> (requestID: UInt64, candidates: [KanjiEntry])? {
        guard requestID >= latestRequestID else { return nil }
        latestRequestID = requestID
        activeSingleTask?.cancel()
        activeSingleTask = nil

        guard !strokes.isEmpty else {
            return (requestID, [])
        }
        let geo = geometricBackend

        let work = Task.detached(priority: .userInitiated) {
            await geo.recognizeSingleEntries(
                strokes: strokes,
                limit: limit,
                strictStrokeCount: strictStrokeCount,
                includeKana: includeKana
            )
        }
        activeSingleTask = work

        let results = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }

        if activeSingleTask == work {
            activeSingleTask = nil
        }
        guard !Task.isCancelled, requestID == latestRequestID else {
            return nil
        }
        return (requestID, results)
    }
}
