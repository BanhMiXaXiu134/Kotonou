import Foundation
import Observation
import SwiftUI

public enum KotoIslandToastAccent: Equatable, Sendable {
    case indigo
    case success
    case warning
    case neutral

    public var tintColor: Color {
        switch self {
        case .indigo: return KotoTheme.aizomeIndigo
        case .success: return KotoTheme.jlptColor(for: 5)
        case .warning: return KotoTheme.hanVietAccent
        case .neutral: return KotoTheme.inkSecondary
        }
    }

    public var glassTint: Color? {
        switch self {
        case .indigo: return KotoTheme.aizomeIndigo.opacity(0.14)
        case .success: return KotoTheme.jlptColor(for: 5).opacity(0.14)
        case .warning: return KotoTheme.hanVietAccent.opacity(0.14)
        case .neutral: return nil
        }
    }
}

public struct KotoIslandToast: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let message: String
    public let icon: String
    public let accent: KotoIslandToastAccent

    public init(
        id: UUID = UUID(),
        message: String,
        icon: String = "checkmark.circle.fill",
        accent: KotoIslandToastAccent = .indigo
    ) {
        self.id = id
        self.message = message
        self.icon = icon
        self.accent = accent
    }
}

/// Unified transient toast manager anchored beneath the Dynamic Island (or top status bar on non-Island devices).
@MainActor
@Observable
public final class KotoIslandToastManager {
    public private(set) var currentToast: KotoIslandToast?

    @ObservationIgnored
    private var dismissTask: Task<Void, Never>?

    public init() {}

    public func show(
        _ message: String,
        icon: String = "checkmark.circle.fill",
        accent: KotoIslandToastAccent = .indigo,
        duration: Duration = .milliseconds(1800)
    ) {
        dismissTask?.cancel()
        currentToast = KotoIslandToast(message: message, icon: icon, accent: accent)
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard let self, !Task.isCancelled else { return }
            self.currentToast = nil
        }
    }

    public func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        currentToast = nil
    }
}

private struct IslandEmergeModifier: ViewModifier {
    let scaleX: CGFloat
    let scaleY: CGFloat
    let offsetY: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .scaleEffect(x: scaleX, y: scaleY, anchor: .top)
            .offset(y: offsetY)
            .opacity(opacity)
    }
}

/// Single top-anchored Liquid Glass feedback pill rendered in `RootView`.
public struct KotoIslandToastOverlay: View {
    public let manager: KotoIslandToastManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(manager: KotoIslandToastManager) {
        self.manager = manager
    }

    public var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            let isPad = DynamicIslandLayout.currentIsPad()
            let hasIsland = DynamicIslandLayout.hasDynamicIsland(
                topSafeAreaInset: geo.safeAreaInsets.top,
                isLandscape: isLandscape,
                isPad: isPad
            )
            let topPadding = DynamicIslandLayout.toastTopPaddingInsideSafeArea(
                hasIsland: hasIsland,
                isLandscape: isLandscape
            )

            VStack(spacing: 0) {
                if let toast = manager.currentToast {
                    HStack(spacing: 7) {
                        Image(systemName: toast.icon)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(toast.accent.tintColor)
                        Text(toast.message)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(KotoTheme.inkPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .liquidGlassPill(tint: toast.accent.glassTint, interactive: false)
                    .padding(.top, topPadding)
                    .padding(.horizontal, 20)
                    .id(toast.id)
                    .transition(toastTransition(hasIsland: hasIsland))
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(Motion.adaptiveQuick(reduceMotion: reduceMotion), value: manager.currentToast?.id)
        }
        .allowsHitTesting(false)
    }

    private func toastTransition(hasIsland: Bool) -> AnyTransition {
        if reduceMotion {
            return .opacity
        }
        if hasIsland {
            return .asymmetric(
                insertion: .modifier(
                    active: IslandEmergeModifier(scaleX: 0.84, scaleY: 0.65, offsetY: -8, opacity: 0),
                    identity: IslandEmergeModifier(scaleX: 1.0, scaleY: 1.0, offsetY: 0, opacity: 1)
                ),
                removal: .modifier(
                    active: IslandEmergeModifier(scaleX: 0.88, scaleY: 0.72, offsetY: -6, opacity: 0),
                    identity: IslandEmergeModifier(scaleX: 1.0, scaleY: 1.0, offsetY: 0, opacity: 1)
                )
            )
        }
        return .move(edge: .top).combined(with: .opacity)
    }
}
