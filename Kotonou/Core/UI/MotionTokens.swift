import Foundation
import Observation
import SwiftUI
#if os(iOS)
import UIKit
#endif

public enum AdaptiveMotionPreset: Sendable {
    case quick
    case smooth
    case gentle
}

public struct MotionSpringParameters: Equatable, Sendable {
    public let response: Double
    public let dampingFraction: Double

    public init(response: Double, dampingFraction: Double) {
        self.response = response
        self.dampingFraction = dampingFraction
    }
}

/// Observes active display refresh rate and Low Power Mode so springs adapt automatically
/// between 120Hz ProMotion and 60Hz / Low Power Mode displays.
@MainActor
@Observable
public final class DisplayMotionProfile {
    public static let shared = DisplayMotionProfile()

    public private(set) var isSixtyHzOrLowPower: Bool = false

    @ObservationIgnored
    nonisolated(unsafe) private var powerObserver: NSObjectProtocol?
    @ObservationIgnored
    nonisolated(unsafe) private var sceneObserver: NSObjectProtocol?

    public init(observeSystemNotifications: Bool = true) {
        self.isSixtyHzOrLowPower = Self.evaluateCurrentState()
        guard observeSystemNotifications else { return }
        powerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
        #if os(iOS)
        sceneObserver = NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
        #endif
    }

    deinit {
        if let powerObserver {
            NotificationCenter.default.removeObserver(powerObserver)
        }
        if let sceneObserver {
            NotificationCenter.default.removeObserver(sceneObserver)
        }
    }

    public func refresh() {
        let next = Self.evaluateCurrentState()
        if next != isSixtyHzOrLowPower {
            isSixtyHzOrLowPower = next
        }
    }

    private static func evaluateCurrentState() -> Bool {
        if ProcessInfo.processInfo.isLowPowerModeEnabled {
            return true
        }
        #if os(iOS)
        let activeWindowScene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first
        let maxFPS = activeWindowScene?.screen.maximumFramesPerSecond ?? UIScreen.main.maximumFramesPerSecond
        return maxFPS <= 60
        #else
        return false
        #endif
    }
}

/// Spring physics & kinetic feedback tokens inspired by tactile Japanese game craft,
/// with adaptive 120Hz / 60Hz / Low Power Mode spring tuning.
public enum Motion {
    public static let snappy = Animation.spring(duration: 0.25, bounce: 0.18)
    public static let glassMorph = Animation.snappy(duration: 0.28, extraBounce: 0.08)
    public static let safariMorph = Animation.spring(response: 0.38, dampingFraction: 0.82, blendDuration: 0.1)
    public static let safariSnappy = Animation.spring(response: 0.28, dampingFraction: 0.84)
    public static let nintendoSnap = Animation.spring(response: 0.23, dampingFraction: 0.68)
    public static let fluid = Animation.spring(duration: 0.38, bounce: 0.16)
    public static let gentle = Animation.spring(duration: 0.45, bounce: 0.05)

    /// Pure spring parameter helper for 120Hz ProMotion vs 60Hz / Low Power Mode calibration.
    public static func springParameters(for preset: AdaptiveMotionPreset, isSixtyHz: Bool) -> MotionSpringParameters {
        switch (preset, isSixtyHz) {
        case (.quick, false):
            return MotionSpringParameters(response: 0.24, dampingFraction: 0.84)
        case (.smooth, false):
            return MotionSpringParameters(response: 0.34, dampingFraction: 0.86)
        case (.gentle, false):
            return MotionSpringParameters(response: 0.44, dampingFraction: 0.88)
        case (.quick, true):
            return MotionSpringParameters(response: 0.29, dampingFraction: 0.88)
        case (.smooth, true):
            return MotionSpringParameters(response: 0.40, dampingFraction: 0.90)
        case (.gentle, true):
            return MotionSpringParameters(response: 0.50, dampingFraction: 0.92)
        }
    }

    /// Pure animation resolver honoring `isSixtyHz` and `reduceMotion`.
    public static func adaptiveAnimation(
        _ preset: AdaptiveMotionPreset,
        isSixtyHz: Bool,
        reduceMotion: Bool
    ) -> Animation {
        if reduceMotion {
            return .easeOut(duration: 0.16)
        }
        let params = springParameters(for: preset, isSixtyHz: isSixtyHz)
        return .spring(response: params.response, dampingFraction: params.dampingFraction)
    }

    @MainActor
    public static var adaptiveQuick: Animation {
        adaptiveQuick(reduceMotion: false)
    }

    @MainActor
    public static var adaptiveSmooth: Animation {
        adaptiveSmooth(reduceMotion: false)
    }

    @MainActor
    public static var adaptiveGentle: Animation {
        adaptiveGentle(reduceMotion: false)
    }

    @MainActor
    public static func adaptiveQuick(reduceMotion: Bool) -> Animation {
        adaptiveAnimation(.quick, isSixtyHz: DisplayMotionProfile.shared.isSixtyHzOrLowPower, reduceMotion: reduceMotion)
    }

    @MainActor
    public static func adaptiveSmooth(reduceMotion: Bool) -> Animation {
        adaptiveAnimation(.smooth, isSixtyHz: DisplayMotionProfile.shared.isSixtyHzOrLowPower, reduceMotion: reduceMotion)
    }

    @MainActor
    public static func adaptiveGentle(reduceMotion: Bool) -> Animation {
        adaptiveAnimation(.gentle, isSixtyHz: DisplayMotionProfile.shared.isSixtyHzOrLowPower, reduceMotion: reduceMotion)
    }
}

public typealias MotionTokens = Motion

/// Tactile RPG-inspired button press style with subtle scale compression and glow,
/// respecting `@Environment(\.accessibilityReduceMotion)`.
public struct TactilePressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public var pressedScale: CGFloat

    public init(pressedScale: CGFloat = 0.95) {
        self.pressedScale = pressedScale
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? pressedScale : 1.0)
            .brightness(configuration.isPressed ? 0.04 : 0.0)
            .animation(reduceMotion ? nil : Motion.snappy, value: configuration.isPressed)
    }
}

public extension ButtonStyle where Self == TactilePressStyle {
    static var tactile: TactilePressStyle { TactilePressStyle() }
}

/// Whisper-light procedural traditional Japanese *seigaiha* wave motif (3–5% opacity)
/// for hero showcases and SRS cards.
public struct SeigaihaPatternView: View {
    @Environment(\.colorScheme) private var colorScheme
    public var opacity: Double
    public var tint: Color?

    public init(opacity: Double = 0.045, tint: Color? = nil) {
        self.opacity = opacity
        self.tint = tint
    }

    public var body: some View {
        Canvas { context, size in
            let radius: CGFloat = 22
            let dx = radius * 2.0
            let dy = radius * 0.95
            let cols = Int(ceil(size.width / dx)) + 2
            let rows = Int(ceil(size.height / dy)) + 2

            let baseColor = tint ?? (colorScheme == .dark ? Color.white : KotoTheme.aizomeIndigo)
            let strokeColor = baseColor.opacity(opacity)

            for row in 0..<rows {
                let xShift: CGFloat = (row % 2 == 0) ? 0 : radius
                let cy = CGFloat(row) * dy
                for col in -1..<cols {
                    let cx = CGFloat(col) * dx + xShift
                    for ring in 1...3 {
                        let r = radius * CGFloat(ring) / 3.0
                        var arc = Path()
                        arc.addArc(
                            center: CGPoint(x: cx, y: cy),
                            radius: r,
                            startAngle: .degrees(180),
                            endAngle: .degrees(360),
                            clockwise: false
                        )
                        context.stroke(arc, with: .color(strokeColor), lineWidth: 0.9)
                    }
                }
            }
        }
        .drawingGroup()
        .allowsHitTesting(false)
    }
}


