import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// User-selectable color appearance stored via `@AppStorage("appAppearance")`.
public enum AppAppearance: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: return "Hệ thống"
        case .light: return "Washi (Sáng)"
        case .dark: return "Sumi (Tối)"
        }
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// Editorial Canvas + Kyoto Sumi & Washi visual tokens.
public enum KotoTheme {
    public static let rowVerticalPadding: CGFloat = 8
    public static let sectionSpacing: CGFloat = 18
    public static let cardPadding: CGFloat = 16
    public static let cornerRadius: CGFloat = 16

    // MARK: Adaptive Kyoto Sumi & Washi Canvas Tokens

    public static let editorialCanvas = adaptiveColor(
        light: (0.965, 0.957, 0.933, 1.0), // #F6F4EE Warm Washi Paper
        dark:  (0.055, 0.063, 0.078, 1.0)  // #0E1014 Kyoto Sumi Charcoal
    )

    public static let editorialSurface = adaptiveColor(
        light: (1.0, 1.0, 1.0, 0.94),
        dark:  (0.090, 0.102, 0.133, 1.0)  // #171A22 Matte Slate Card
    )

    public static let editorialSubtleSurface = adaptiveColor(
        light: (0.937, 0.925, 0.890, 1.0), // #EFECE3 Warm Stone Tint
        dark:  (0.118, 0.133, 0.173, 1.0)  // #1E222C Subtle Slate
    )

    public static let editorialSeparator = adaptiveColor(
        light: (0.886, 0.867, 0.820, 0.85), // #E2DDD1 Warm Paper Hairline
        dark:  (1.0, 1.0, 1.0, 0.08)
    )

    // Color aliases preserved for canvas helpers
    public static let washiCanvas = editorialCanvas
    public static let washiElevatedCard = editorialSurface
    public static let washiSubtleSurface = editorialSubtleSurface
    public static let washiBorder = editorialSeparator

    public static let aizomeIndigo = adaptiveColor(
        light: (0.118, 0.227, 0.541, 1.0), // #1E3A8A Deep Aizome
        dark:  (0.478, 0.608, 1.0, 1.0)    // #7A9BFF Restrained Moonlit Indigo
    )

    public static let aizomeInteractive = adaptiveColor(
        light: (0.165, 0.294, 0.659, 1.0),
        dark:  (0.569, 0.678, 1.0, 1.0)
    )

    public static let aizomeSoftSurface = adaptiveColor(
        light: (0.914, 0.933, 0.976, 1.0),
        dark:  (0.478, 0.608, 1.0, 0.14)
    )

    public static let hanVietAccent = adaptiveColor(
        light: (0.788, 0.231, 0.169, 1.0), // #C93B2B Hanko Vermilion
        dark:  (0.878, 0.353, 0.278, 1.0)  // #E05A47 Warm Cinnabar
    )

    public static let hanVietSoftSurface = adaptiveColor(
        light: (0.988, 0.933, 0.925, 1.0),
        dark:  (0.878, 0.353, 0.278, 0.14)
    )

    public static let inkPrimary = adaptiveColor(
        light: (0.086, 0.094, 0.114, 1.0),
        dark:  (0.953, 0.941, 0.910, 1.0)  // #F3F0E8 Warm Ivory
    )

    public static let inkSecondary = adaptiveColor(
        light: (0.357, 0.380, 0.439, 1.0),
        dark:  (0.675, 0.690, 0.729, 1.0)
    )

    public static let inkTertiary = adaptiveColor(
        light: (0.557, 0.584, 0.647, 1.0),
        dark:  (0.478, 0.498, 0.545, 1.0)
    )

    // JRPG Rarity Tier Colors (N5 Jade Emerald -> N1 Royal Amethyst)
    public static func jlptColor(for level: Int?) -> Color {
        switch level {
        case 5:
            return adaptiveColor(light: (0.063, 0.725, 0.506, 1.0), dark: (0.204, 0.827, 0.600, 1.0)) // #10B981 Jade
        case 4:
            return adaptiveColor(light: (0.055, 0.647, 0.914, 1.0), dark: (0.220, 0.741, 0.973, 1.0)) // #0EA5E9 Azure
        case 3:
            return adaptiveColor(light: (0.851, 0.514, 0.024, 1.0), dark: (0.984, 0.749, 0.141, 1.0)) // #F59E0B Amber
        case 2:
            return adaptiveColor(light: (0.957, 0.247, 0.369, 1.0), dark: (0.984, 0.443, 0.522, 1.0)) // #F43F5E Crimson Flame
        case 1:
            return adaptiveColor(light: (0.545, 0.361, 0.965, 1.0), dark: (0.655, 0.545, 0.980, 1.0)) // #8B5CF6 Amethyst
        default:
            return inkSecondary
        }
    }

    public static func jlptColor(forLabel label: String) -> Color {
        switch label.uppercased() {
        case "N5": return jlptColor(for: 5)
        case "N4": return jlptColor(for: 4)
        case "N3": return jlptColor(for: 3)
        case "N2": return jlptColor(for: 2)
        case "N1": return jlptColor(for: 1)
        default: return inkSecondary
        }
    }

    private static func adaptiveColor(
        light: (CGFloat, CGFloat, CGFloat, CGFloat),
        dark: (CGFloat, CGFloat, CGFloat, CGFloat)
    ) -> Color {
        #if os(macOS)
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: c.3)
        })
        #else
        return Color(uiColor: UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: c.3)
        })
        #endif
    }
}

/// Cross-platform clipboard copy helper.
public enum ClipboardHelper {
    public static func copy(_ text: String) {
        #if os(macOS)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

/// RPG-tier jewel gradient JLPT rarity emblem (`N5`–`N1`).
public struct JLPTBadge: View {
    public let label: String

    public init(label: String) {
        self.label = label
    }

    public var body: some View {
        let color = KotoTheme.jlptColor(forLabel: label)
        Text(label)
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .foregroundStyle(color)
            .background(
                LinearGradient(
                    colors: [color.opacity(0.20), color.opacity(0.09)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(color.opacity(0.38), lineWidth: 0.7)
            )
    }
}

/// Authentic minimalist Japanese *hanko* ink seal for Hán-Việt readings.
public struct HanVietBadge: View {
    public let text: String
    public var prominent: Bool = false
    public var tilted: Bool = false

    public init(_ text: String, prominent: Bool = false, tilted: Bool = false) {
        self.text = text
        self.prominent = prominent
        self.tilted = tilted
    }

    public var body: some View {
        Text(text.uppercased())
            .font(.system(size: prominent ? 13 : 10.5, weight: prominent ? .bold : .semibold, design: .rounded))
            .tracking(0.8)
            .foregroundStyle(KotoTheme.hanVietAccent)
            .padding(.horizontal, prominent ? 9 : 6.5)
            .padding(.vertical, prominent ? 3.5 : 2)
            .background(
                KotoTheme.hanVietSoftSurface,
                in: RoundedRectangle(cornerRadius: prominent ? 5 : 4, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: prominent ? 5 : 4, style: .continuous)
                    .strokeBorder(KotoTheme.hanVietAccent.opacity(0.45), lineWidth: prominent ? 1.1 : 0.8)
            )
            .rotationEffect(.degrees(tilted ? -1.5 : 0))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }
}

/// Clean small-caps Part-of-Speech capsule chip, automatically translating raw JMdict codes to Vietnamese.
public struct POSTagChip: View {
    public let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        if let translated = POSTagTranslator.translate(text) {
            Text(translated)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(KotoTheme.inkSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(KotoTheme.editorialSubtleSurface, in: Capsule())
        }
    }
}

/// Editorial section header with Aizome indigo icon accent.
public struct DetailSectionHeader: View {
    public let title: String
    public let systemImage: String
    public var trailingText: String?

    public init(_ title: String, systemImage: String, trailingText: String? = nil) {
        self.title = title
        self.systemImage = systemImage
        self.trailingText = trailingText
    }

    public var body: some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage)
                .font(.caption.weight(.bold))
                .foregroundStyle(KotoTheme.aizomeIndigo)
            Text(title)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(KotoTheme.inkPrimary)
            Spacer()
            if let trailingText {
                Text(trailingText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(KotoTheme.inkSecondary)
            }
        }
    }
}
