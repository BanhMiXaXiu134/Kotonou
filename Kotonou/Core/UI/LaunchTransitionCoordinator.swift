import Foundation
import Observation
import SwiftUI

/// Coordinates the cold-launch calligraphic emblem draw -> hero morph -> unmount lifecycle.
/// Plays once per app cold launch and respects `@Environment(\.accessibilityReduceMotion)`.
@MainActor
@Observable
public final class LaunchTransitionCoordinator {
    public enum Phase: Equatable, Sendable {
        case drawing
        case morphing
        case completed
    }

    public private(set) var phase: Phase = .drawing
    public private(set) var hasCompletedColdLaunch: Bool = false
    public private(set) var isAppReady: Bool = false
    public private(set) var minimumBeatElapsed: Bool = false

    private var hasStarted: Bool = false
    private var prefersReducedMotion: Bool = false
    private var beatTask: Task<Void, Never>?
    private var completionTask: Task<Void, Never>?

    public init() {}

    /// Remains `true` only until the emblem morph finishes and the overlay should unmount.
    public var showLaunchOverlay: Bool {
        phase != .completed
    }

    /// Becomes `true` the moment `.morphing` starts so the docked brand lockup claims the matched geometry ID.
    public var isEmblemDocked: Bool {
        phase != .drawing
    }

    /// Immediately yields touch/pointer events to the live UI once `.morphing` begins.
    public var blocksInteraction: Bool {
        phase == .drawing
    }

    public func beginIfNeeded(isAppReady: Bool, reduceMotion: Bool) {
        self.prefersReducedMotion = reduceMotion
        if isAppReady {
            self.isAppReady = true
        }
        guard !hasStarted else {
            tryAdvanceIfReady()
            return
        }
        hasStarted = true

        if hasCompletedColdLaunch {
            phase = .completed
            return
        }

        let minBeat: Duration = reduceMotion ? .milliseconds(160) : .milliseconds(420)
        beatTask = Task { [weak self] in
            try? await Task.sleep(for: minBeat)
            guard let self, !Task.isCancelled else { return }
            self.minimumBeatElapsed = true
            self.tryAdvanceIfReady()
        }
    }

    public func markAppReady() {
        isAppReady = true
        tryAdvanceIfReady()
    }

    public func updateReduceMotion(_ reduceMotion: Bool) {
        prefersReducedMotion = reduceMotion
    }

    public func advanceToMorph(reduceMotion: Bool) {
        guard phase == .drawing else { return }
        prefersReducedMotion = reduceMotion
        beatTask?.cancel()
        beatTask = nil

        if reduceMotion {
            withAnimation(.easeOut(duration: 0.22)) {
                phase = .morphing
            }
            scheduleCompletion(after: .milliseconds(220))
        } else {
            withAnimation(Motion.fluid) {
                phase = .morphing
            }
            scheduleCompletion(after: .milliseconds(480))
        }
    }

    public func complete() {
        beatTask?.cancel()
        beatTask = nil
        completionTask?.cancel()
        completionTask = nil
        phase = .completed
        hasCompletedColdLaunch = true
    }

    private func tryAdvanceIfReady() {
        guard phase == .drawing, isAppReady, minimumBeatElapsed else { return }
        advanceToMorph(reduceMotion: prefersReducedMotion)
    }

    private func scheduleCompletion(after delay: Duration) {
        completionTask?.cancel()
        completionTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            self.complete()
        }
    }
}
