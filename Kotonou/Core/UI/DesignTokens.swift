import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Centralized `@AppStorage` preference keys shared across views.
public enum KotoSettingsKeys {
    public static let showJLPTBadges = "kotonou_show_jlpt_badges"
    public static let autoTranslateEnglishEntries = "kotonou_auto_translate_english_entries"
    public static let handwritingBackendPreference = "kotonou_handwriting_backend_preference"
    public static let notificationsEnabled = "kotonou_notifications_enabled"
    public static let notificationsPerDay = "kotonou_notifications_per_day"
    public static let notificationContentMix = "kotonou_notification_content_mix"
    public static let notificationHistoryIDs = "kotonou_notification_history_ids"

    public static func autoTranslateEnglishEntriesEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: autoTranslateEnglishEntries)
    }
}

/// User-selectable color appearance stored via `@AppStorage("appAppearance")`.
public enum AppAppearance: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: return "Hệ thống"
        case .light: return "Sáng (Giấy Nhật)"
        case .dark: return "Tối (OLED Obsidian)"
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

/// Nintendo Tactile Design System tokens + Japanese editorial typography.
public enum KotoTheme {
    public static let screenHorizontalPadding: CGFloat = 16
    public static let cardCornerRadius: CGFloat = 20
    public static let innerTileCornerRadius: CGFloat = 14
    public static let keycapCornerRadius: CGFloat = 12
    public static let borderWidth: CGFloat = 1.5
    public static let rowVerticalPadding: CGFloat = 8
    public static let sectionSpacing: CGFloat = 18
    public static let cardPadding: CGFloat = 16
    public static let cornerRadius: CGFloat = 20

    // MARK: Adaptive Nintendo Ceramic Paper (Light) & Atlus/Switch OLED Obsidian (Dark)

    public static let editorialCanvas = adaptiveColor(
        light: (0.957, 0.961, 0.973, 1.0), // #F4F5F8 Warm Ceramic Paper
        dark:  (0.051, 0.059, 0.078, 1.0)  // #0D0F14 OLED Obsidian
    )

    public static let editorialSurface = adaptiveColor(
        light: (1.0, 1.0, 1.0, 1.0),       // #FFFFFF Crisp Solid Card
        dark:  (0.094, 0.106, 0.137, 1.0)  // #181B23 Elevated Graphite Card
    )

    public static let editorialSubtleSurface = adaptiveColor(
        light: (0.925, 0.937, 0.957, 1.0), // #ECEFF4
        dark:  (0.122, 0.137, 0.180, 1.0)  // #1F232E
    )

    public static let editorialSeparator = adaptiveColor(
        light: (0.890, 0.902, 0.933, 1.0), // #E3E6EE Crisp 1.5pt border
        dark:  (0.165, 0.184, 0.239, 1.0)  // #2A2F3D 1.5pt Slate border
    )

    public static let cardBottomLip = adaptiveColor(
        light: (0.831, 0.851, 0.902, 1.0), // #D4D9E6 Tactile bottom lip
        dark:  (0.024, 0.027, 0.039, 1.0)  // #06070A Deep OLED lip
    )

    public static let calligraphyPaper = adaptiveColor(
        light: (0.988, 0.984, 0.969, 1.0), // #FCFBF7 Genkouyoushi Paper
        dark:  (0.094, 0.106, 0.137, 1.0)  // #181B23
    )

    // Color aliases preserved for canvas helpers
    public static let washiCanvas = editorialCanvas
    public static let washiElevatedCard = editorialSurface
    public static let washiSubtleSurface = editorialSubtleSurface
    public static let washiBorder = editorialSeparator

    // Confident Nintendo / Atlus Flat Accent Colors
    public static let aizomeIndigo = adaptiveColor(
        light: (0.000, 0.478, 1.000, 1.0), // #007AFF Cobalt
        dark:  (0.180, 0.565, 0.980, 1.0)  // #2E90FA Vivid Cobalt
    )

    public static let aizomeInteractive = adaptiveColor(
        light: (0.000, 0.400, 0.880, 1.0),
        dark:  (0.270, 0.630, 1.000, 1.0)
    )

    public static let aizomeSoftSurface = adaptiveColor(
        light: (0.902, 0.945, 1.000, 1.0),
        dark:  (0.180, 0.565, 0.980, 0.18)
    )

    public static let hanVietAccent = adaptiveColor(
        light: (0.902, 0.000, 0.071, 1.0), // #E60012 Switch Red
        dark:  (1.000, 0.231, 0.188, 1.0)  // #FF3B30 Switch Vermilion
    )

    public static let hanVietSoftSurface = adaptiveColor(
        light: (1.000, 0.922, 0.925, 1.0),
        dark:  (1.000, 0.231, 0.188, 0.18)
    )

    public static let grammarTeal = adaptiveColor(
        light: (0.060, 0.460, 0.430, 1.0),
        dark:  (0.176, 0.720, 0.675, 1.0)
    )

    public static let inkPrimary = adaptiveColor(
        light: (0.086, 0.098, 0.133, 1.0), // #161922
        dark:  (0.969, 0.973, 0.980, 1.0)  // #F7F8FA Alabaster Ink
    )

    public static let inkSecondary = adaptiveColor(
        light: (0.333, 0.365, 0.431, 1.0), // #555D6E
        dark:  (0.667, 0.694, 0.761, 1.0)  // #AAB1C2
    )

    public static let inkTertiary = adaptiveColor(
        light: (0.522, 0.557, 0.624, 1.0), // #858E9F
        dark:  (0.471, 0.502, 0.573, 1.0)  // #788092
    )

    // Flat Collectible JLPT Tier Colors (Jade, Cobalt, Gold, Switch Vermilion, Indigo)
    public static func jlptColor(for level: Int?) -> Color {
        switch level {
        case 5:
            return Color(red: 0.086, green: 0.702, blue: 0.478) // #16B37A Jade
        case 4:
            return Color(red: 0.180, green: 0.565, blue: 0.980) // #2E90FA Cobalt
        case 3:
            return Color(red: 0.992, green: 0.690, blue: 0.133) // #FDB022 Gold
        case 2:
            return Color(red: 1.000, green: 0.231, blue: 0.188) // #FF3B30 Switch Vermilion
        case 1:
            return Color(red: 0.388, green: 0.400, blue: 0.945) // #6366F1 Indigo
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

    public struct StageInfo: Sendable {
        public let level: Int
        public let titleVi: String
        public let kanjiSubtitle: String
        public let accent: Color
    }

    public static func jlptStageInfo(for level: Int) -> StageInfo {
        switch level {
        case 5: return StageInfo(level: 5, titleVi: "Nhập môn", kanjiSubtitle: "初級", accent: jlptColor(for: 5))
        case 4: return StageInfo(level: 4, titleVi: "Cơ bản", kanjiSubtitle: "基礎", accent: jlptColor(for: 4))
        case 3: return StageInfo(level: 3, titleVi: "Đời sống", kanjiSubtitle: "中級", accent: jlptColor(for: 3))
        case 2: return StageInfo(level: 2, titleVi: "Tinh tế", kanjiSubtitle: "上級", accent: jlptColor(for: 2))
        default: return StageInfo(level: 1, titleVi: "Văn chương", kanjiSubtitle: "達人", accent: jlptColor(for: 1))
        }
    }

    public static func studyTierDisplayName(for level: Int, showJLPT: Bool) -> String {
        let info = jlptStageInfo(for: level)
        return showJLPT ? "\(info.titleVi) (N\(level))" : info.titleVi
    }

    public static func studyTierShortLabel(for level: Int, showJLPT: Bool) -> String {
        let info = jlptStageInfo(for: level)
        return showJLPT ? "N\(level)" : info.titleVi
    }

    public static func minchoFont(size: CGFloat, weight: Font.Weight = .bold) -> Font {
        Font.custom("Hiragino Mincho ProN", size: size).weight(weight)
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

// MARK: - Signature Nintendo Tactile Card & Pushable Keycap Styles

/// Crisp solid Nintendo card with 1.5pt border and a subtle 2.5pt solid tactile bottom lip.
public struct NintendoCardModifier: ViewModifier {
    public let cornerRadius: CGFloat
    public let borderColor: Color?
    public let lipColor: Color?

    public init(cornerRadius: CGFloat = KotoTheme.cardCornerRadius, borderColor: Color? = nil, lipColor: Color? = nil) {
        self.cornerRadius = cornerRadius
        self.borderColor = borderColor
        self.lipColor = lipColor
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(KotoTheme.editorialSurface, in: shape)
            .overlay(
                shape.strokeBorder(borderColor ?? KotoTheme.editorialSeparator, lineWidth: KotoTheme.borderWidth)
            )
            .background(alignment: .bottom) {
                shape
                    .fill(lipColor ?? KotoTheme.cardBottomLip)
                    .offset(y: 2.5)
            }
            .padding(.bottom, 2.5)
    }
}

/// Pushable Nintendo keycap button with a 3pt darker bottom lip that physically depresses on tap.
public struct NintendoKeycapButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public var color: Color
    public var foreground: Color
    public var cornerRadius: CGFloat

    public init(
        color: Color = KotoTheme.aizomeIndigo,
        foreground: Color = .white,
        cornerRadius: CGFloat = KotoTheme.keycapCornerRadius
    ) {
        self.color = color
        self.foreground = foreground
        self.cornerRadius = cornerRadius
    }

    public func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let effectiveColor = isEnabled ? color : KotoTheme.editorialSubtleSurface
        let effectiveForeground = isEnabled ? foreground : KotoTheme.inkTertiary
        let pressed = configuration.isPressed && isEnabled

        configuration.label
            .foregroundStyle(effectiveForeground)
            .background(effectiveColor, in: shape)
            .overlay(
                shape.strokeBorder(
                    isEnabled ? Color.black.opacity(0.14) : KotoTheme.editorialSeparator,
                    lineWidth: 1.0
                )
            )
            .background(alignment: .bottom) {
                if !pressed {
                    shape
                        .fill(isEnabled ? effectiveColor.opacity(0.65) : KotoTheme.cardBottomLip)
                        .overlay(shape.fill(Color.black.opacity(isEnabled ? 0.24 : 0.0)))
                        .offset(y: 3.0)
                }
            }
            .offset(y: pressed ? 2.0 : 0.0)
            .scaleEffect(pressed && !reduceMotion ? 0.97 : 1.0)
            .animation(reduceMotion ? nil : Motion.nintendoSnap, value: pressed)
            .padding(.bottom, 3.0)
    }
}

public extension View {
    func nintendoCard(
        cornerRadius: CGFloat = KotoTheme.cardCornerRadius,
        borderColor: Color? = nil,
        lipColor: Color? = nil
    ) -> some View {
        modifier(NintendoCardModifier(cornerRadius: cornerRadius, borderColor: borderColor, lipColor: lipColor))
    }
}

public extension ButtonStyle where Self == NintendoKeycapButtonStyle {
    static func nintendoKeycap(
        color: Color = KotoTheme.aizomeIndigo,
        foreground: Color = .white,
        cornerRadius: CGFloat = KotoTheme.keycapCornerRadius
    ) -> NintendoKeycapButtonStyle {
        NintendoKeycapButtonStyle(color: color, foreground: foreground, cornerRadius: cornerRadius)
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

    public static func readString() -> String? {
        #if os(macOS)
        return NSPasteboard.general.string(forType: .string)
        #else
        return UIPasteboard.general.string
        #endif
    }
}

/// Flat collectible JLPT medallion badge (`N5`–`N1`). Hidden by default under Pure Japanese
/// identity unless the user opts in via Settings (`kotonou_show_jlpt_badges`).
public struct JLPTBadge: View {
    public let label: String
    public var alwaysShow: Bool

    @AppStorage(KotoSettingsKeys.showJLPTBadges) private var showJLPTBadges: Bool = false

    public init(label: String, alwaysShow: Bool = false) {
        self.label = label
        self.alwaysShow = alwaysShow
    }

    public var body: some View {
        if showJLPTBadges || alwaysShow {
            let color = KotoTheme.jlptColor(forLabel: label)
            Text(label)
                .font(.system(size: 10.5, weight: .heavy, design: .rounded).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 7.5)
                .padding(.vertical, 3.5)
                .foregroundStyle(.white)
                .background(color, in: Capsule())
        }
    }
}

/// Crisp vermilion Japanese *hanko* ink seal for Hán-Việt readings.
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
            .font(.system(size: prominent ? 12.5 : 10.5, weight: .heavy, design: .rounded))
            .tracking(0.8)
            .foregroundStyle(prominent ? .white : KotoTheme.hanVietAccent)
            .padding(.horizontal, prominent ? 9 : 6.5)
            .padding(.vertical, prominent ? 3.5 : 2)
            .background(
                prominent ? KotoTheme.hanVietAccent : KotoTheme.hanVietSoftSurface,
                in: RoundedRectangle(cornerRadius: prominent ? 6 : 5, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: prominent ? 6 : 5, style: .continuous)
                    .strokeBorder(KotoTheme.hanVietAccent.opacity(prominent ? 0.0 : 0.45), lineWidth: 1.0)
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

/// Editorial section header with flat Cobalt icon accent.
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
