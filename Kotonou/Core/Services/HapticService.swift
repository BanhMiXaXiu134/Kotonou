import Foundation
#if os(iOS)
import UIKit
#endif

/// Cross-platform haptic feedback service (UIKit feedback generators on iOS; no-op on macOS).
@MainActor
public enum HapticService {
    public enum ImpactStyle: Sendable {
        case light
        case medium
        case heavy
    }

    public enum NotificationType: Sendable {
        case success
        case warning
        case error
    }

    public static func impact(_ style: ImpactStyle) {
        #if os(iOS)
        let uiStyle: UIImpactFeedbackGenerator.FeedbackStyle
        switch style {
        case .light: uiStyle = .light
        case .medium: uiStyle = .medium
        case .heavy: uiStyle = .heavy
        }
        let generator = UIImpactFeedbackGenerator(style: uiStyle)
        generator.prepare()
        generator.impactOccurred()
        #endif
    }

    public static func notification(_ type: NotificationType) {
        #if os(iOS)
        let uiType: UINotificationFeedbackGenerator.FeedbackType
        switch type {
        case .success: uiType = .success
        case .warning: uiType = .warning
        case .error: uiType = .error
        }
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(uiType)
        #endif
    }

    public static func selection() {
        #if os(iOS)
        let generator = UISelectionFeedbackGenerator()
        generator.prepare()
        generator.selectionChanged()
        #endif
    }
}
