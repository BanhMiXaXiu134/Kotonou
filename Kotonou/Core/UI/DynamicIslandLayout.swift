import CoreGraphics
#if os(iOS)
import UIKit
#endif

/// Pure geometry helpers for Dynamic Island vs notched/SE/landscape/iPad top safe-area adaptation.
public enum DynamicIslandLayout {
    public static let dynamicIslandTopInsetThreshold: CGFloat = 54

    public static func hasDynamicIsland(
        topSafeAreaInset: CGFloat,
        isLandscape: Bool,
        isPad: Bool = false
    ) -> Bool {
        !isPad && !isLandscape && topSafeAreaInset >= dynamicIslandTopInsetThreshold
    }

    /// Top breathing room when placing a floating toast inside the safe area.
    public static func toastTopPaddingInsideSafeArea(
        hasIsland: Bool,
        isLandscape: Bool
    ) -> CGFloat {
        if isLandscape { return 6 }
        return hasIsland ? 4 : 8
    }

    /// Absolute top offset from the physical screen top edge for overlay chrome rendered outside safe area.
    public static func toastTopOffset(
        topSafeAreaInset: CGFloat,
        isLandscape: Bool,
        isPad: Bool = false
    ) -> CGFloat {
        let island = hasDynamicIsland(
            topSafeAreaInset: topSafeAreaInset,
            isLandscape: isLandscape,
            isPad: isPad
        )
        if island {
            return max(6, topSafeAreaInset - 6)
        }
        return topSafeAreaInset + toastTopPaddingInsideSafeArea(hasIsland: false, isLandscape: isLandscape)
    }

    /// Extra top padding for `CameraOCRView` floating controls so icons never crowd the Dynamic Island cutout.
    public static func cameraTopBarExtraPadding(
        topSafeAreaInset: CGFloat,
        isLandscape: Bool,
        isPad: Bool = false
    ) -> CGFloat {
        hasDynamicIsland(topSafeAreaInset: topSafeAreaInset, isLandscape: isLandscape, isPad: isPad) ? 8 : 4
    }

    @MainActor
    public static func currentWindowTopSafeAreaInset() -> CGFloat {
        #if os(iOS)
        let scene = activeWindowScene()
        if let window = scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first {
            return window.safeAreaInsets.top
        }
        return 0
        #else
        return 0
        #endif
    }

    @MainActor
    public static func currentIsLandscape() -> Bool {
        #if os(iOS)
        if let orientation = activeWindowScene()?.interfaceOrientation {
            return orientation.isLandscape
        }
        return false
        #else
        return false
        #endif
    }

    @MainActor
    public static func currentIsPad() -> Bool {
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .pad
        #else
        return false
        #endif
    }

    #if os(iOS)
    @MainActor
    private static func activeWindowScene() -> UIWindowScene? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first
    }
    #endif
}
