import SwiftUI

// MARK: - Genuine iOS 26 / macOS 26 Tahoe Liquid Glass Modifiers

public struct LiquidGlassCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    public let cornerRadius: CGFloat
    public let tint: Color?
    public let interactive: Bool

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #if compiler(>=6.2)
        if #available(macOS 26.0, iOS 26.0, *) {
            content
                .glassEffect(resolvedGlass(tint: tint, interactive: interactive), in: shape)
        } else {
            fallbackBody(content: content, shape: shape)
        }
        #else
        fallbackBody(content: content, shape: shape)
        #endif
    }

    @ViewBuilder
    private func fallbackBody(content: Content, shape: RoundedRectangle) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    if let tint {
                        shape.fill(tint.opacity(colorScheme == .dark ? 0.14 : 0.08))
                    }
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            .white.opacity(colorScheme == .dark ? 0.25 : 0.72),
                            .white.opacity(colorScheme == .dark ? 0.06 : 0.18),
                            .primary.opacity(colorScheme == .dark ? 0.12 : 0.08)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
            )
            .shadow(
                color: .black.opacity(colorScheme == .dark ? 0.28 : 0.07),
                radius: 10,
                x: 0,
                y: 4
            )
    }
}

public struct LiquidGlassPillModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    public let tint: Color?
    public let interactive: Bool

    public func body(content: Content) -> some View {
        let shape = Capsule()
        #if compiler(>=6.2)
        if #available(macOS 26.0, iOS 26.0, *) {
            content
                .glassEffect(resolvedGlass(tint: tint, interactive: interactive), in: shape)
        } else {
            fallbackBody(content: content, shape: shape)
        }
        #else
        fallbackBody(content: content, shape: shape)
        #endif
    }

    @ViewBuilder
    private func fallbackBody(content: Content, shape: Capsule) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    if let tint {
                        shape.fill(tint.opacity(colorScheme == .dark ? 0.18 : 0.11))
                    }
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            .white.opacity(colorScheme == .dark ? 0.28 : 0.75),
                            .primary.opacity(colorScheme == .dark ? 0.14 : 0.09)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
            )
            .shadow(
                color: .black.opacity(colorScheme == .dark ? 0.22 : 0.06),
                radius: 6,
                x: 0,
                y: 2
            )
    }
}

public struct LiquidGlassCircleModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    public let tint: Color?
    public let interactive: Bool

    public func body(content: Content) -> some View {
        let shape = Circle()
        #if compiler(>=6.2)
        if #available(macOS 26.0, iOS 26.0, *) {
            content
                .glassEffect(resolvedGlass(tint: tint, interactive: interactive), in: shape)
        } else {
            fallbackBody(content: content, shape: shape)
        }
        #else
        fallbackBody(content: content, shape: shape)
        #endif
    }

    @ViewBuilder
    private func fallbackBody(content: Content, shape: Circle) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    if let tint {
                        shape.fill(tint.opacity(colorScheme == .dark ? 0.20 : 0.12))
                    }
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            .white.opacity(colorScheme == .dark ? 0.28 : 0.75),
                            .primary.opacity(colorScheme == .dark ? 0.14 : 0.09)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
            )
            .shadow(
                color: .black.opacity(colorScheme == .dark ? 0.22 : 0.06),
                radius: 6,
                x: 0,
                y: 2
            )
    }
}

public struct LiquidGlassBarModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    public let cornerRadius: CGFloat

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #if compiler(>=6.2)
        if #available(macOS 26.0, iOS 26.0, *) {
            content
                .glassEffect(.regular.interactive(), in: shape)
        } else {
            fallbackBody(content: content, shape: shape)
        }
        #else
        fallbackBody(content: content, shape: shape)
        #endif
    }

    @ViewBuilder
    private func fallbackBody(content: Content, shape: RoundedRectangle) -> some View {
        content
            .background(.thinMaterial, in: shape)
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            .white.opacity(colorScheme == .dark ? 0.22 : 0.65),
                            .primary.opacity(0.08)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
            )
            .shadow(
                color: .black.opacity(colorScheme == .dark ? 0.24 : 0.06),
                radius: 8,
                x: 0,
                y: 3
            )
    }
}

public struct AdaptiveGlassEffectIDModifier<ID: Hashable & Sendable>: ViewModifier {
    public let id: ID
    public let namespace: Namespace.ID

    public func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, iOS 26.0, *) {
            content.glassEffectID(id, in: namespace)
        } else {
            content.matchedGeometryEffect(id: id, in: namespace)
        }
        #else
        content.matchedGeometryEffect(id: id, in: namespace)
        #endif
    }
}

public struct AdaptiveGlassTransitionModifier: ViewModifier {
    public func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, iOS 26.0, *) {
            content.glassEffectTransition(.matchedGeometry)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

public struct AdaptiveGlassButtonStyleModifier: ViewModifier {
    public let prominent: Bool

    public func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, iOS 26.0, *) {
            if prominent {
                content.buttonStyle(.glassProminent)
            } else {
                content.buttonStyle(.glass)
            }
        } else {
            fallbackStyled(content)
        }
        #else
        fallbackStyled(content)
        #endif
    }

    @ViewBuilder
    private func fallbackStyled(_ content: Content) -> some View {
        if prominent {
            content.buttonStyle(.borderedProminent)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

#if compiler(>=6.2)
@available(macOS 26.0, iOS 26.0, *)
private func resolvedGlass(tint: Color?, interactive: Bool) -> Glass {
    var glass = Glass.regular
    if let tint {
        glass = glass.tint(tint)
    }
    if interactive {
        glass = glass.interactive()
    }
    return glass
}
#endif

/// Wrapper that adopts native `GlassEffectContainer` on macOS 26 / iOS 26+ for coordinated morphing & refraction.
public struct AdaptiveGlassContainer<Content: View>: View {
    public let spacing: CGFloat?
    @ViewBuilder public let content: () -> Content

    public init(spacing: CGFloat? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    public var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

public struct AdaptiveSoftScrollEdgeModifier: ViewModifier {
    public func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .all)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// Living Shinkai atmospheric backdrop so floating Liquid Glass controls refract rich light & color.
public struct LiquidGlassBackdrop: View {
    public init() {}

    public var body: some View {
        AmbientCanvasView()
    }
}

// MARK: - View Extensions

public extension View {
    nonisolated func liquidGlassCard(
        cornerRadius: CGFloat = 16,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(LiquidGlassCardModifier(cornerRadius: cornerRadius, tint: tint, interactive: interactive))
    }

    nonisolated func liquidGlassPill(
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(LiquidGlassPillModifier(tint: tint, interactive: interactive))
    }

    nonisolated func liquidGlassCapsule(
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(LiquidGlassPillModifier(tint: tint, interactive: interactive))
    }

    nonisolated func liquidGlassCircle(
        tint: Color? = nil,
        interactive: Bool = true
    ) -> some View {
        modifier(LiquidGlassCircleModifier(tint: tint, interactive: interactive))
    }

    nonisolated func liquidGlassBar(cornerRadius: CGFloat = 14) -> some View {
        modifier(LiquidGlassBarModifier(cornerRadius: cornerRadius))
    }

    nonisolated func adaptiveGlassEffectID<ID: Hashable & Sendable>(
        _ id: ID,
        in namespace: Namespace.ID
    ) -> some View {
        modifier(AdaptiveGlassEffectIDModifier(id: id, namespace: namespace))
    }

    nonisolated func adaptiveGlassTransitionMatchedGeometry() -> some View {
        modifier(AdaptiveGlassTransitionModifier())
    }

    nonisolated func adaptiveGlassButtonStyle(prominent: Bool = false) -> some View {
        modifier(AdaptiveGlassButtonStyleModifier(prominent: prominent))
    }

    nonisolated func adaptiveSoftScrollEdgeEffect() -> some View {
        modifier(AdaptiveSoftScrollEdgeModifier())
    }
}
