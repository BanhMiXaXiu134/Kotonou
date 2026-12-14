import SwiftUI

/// Spring physics & kinetic feedback tokens inspired by tactile Japanese game craft.
public enum Motion {
    public static let snappy = Animation.spring(duration: 0.25, bounce: 0.18)
    public static let fluid = Animation.spring(duration: 0.38, bounce: 0.16)
    public static let gentle = Animation.spring(duration: 0.45, bounce: 0.05)
}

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

    public init(opacity: Double = 0.045) {
        self.opacity = opacity
    }

    public var body: some View {
        Canvas { context, size in
            let radius: CGFloat = 22
            let dx = radius * 2.0
            let dy = radius * 0.95
            let cols = Int(ceil(size.width / dx)) + 2
            let rows = Int(ceil(size.height / dy)) + 2

            let strokeColor = (colorScheme == .dark ? Color.white : KotoTheme.aizomeIndigo)
                .opacity(opacity)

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
        .allowsHitTesting(false)
    }
}

/// Lightweight SwiftUI Canvas sakura petal & sparkle celebration burst triggered
/// on SRS card completion or positive review ratings.
public struct SakuraBurstView: View {
    public let trigger: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startDate: Date?

    private struct Particle {
        let angle: Double
        let speed: Double
        let size: CGFloat
        let spin: Double
        let isPetal: Bool
        let tintIndex: Int
    }

    private let particles: [Particle] = (0..<22).map { idx in
        let angle = (Double(idx) / 22.0) * (.pi * 2.0) + Double((idx * 37) % 10) * 0.04
        let speed = 75.0 + Double((idx * 53) % 115)
        let size = CGFloat(6 + (idx * 3) % 8)
        let spin = Double((idx % 2 == 0 ? 1 : -1)) * (1.8 + Double(idx % 5) * 0.5)
        return Particle(angle: angle, speed: speed, size: size, spin: spin, isPetal: idx % 3 != 0, tintIndex: idx % 3)
    }

    public init(trigger: Int) {
        self.trigger = trigger
    }

    public var body: some View {
        Group {
            if let startDate, !reduceMotion {
                TimelineView(.animation) { timeline in
                    let elapsed = timeline.date.timeIntervalSince(startDate)
                    if elapsed < 1.15 {
                        Canvas { context, size in
                            let progress = elapsed / 1.15
                            let alpha = max(0.0, 1.0 - pow(progress, 1.8))
                            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.48)

                            for p in particles {
                                let dist = p.speed * elapsed * (1.0 - progress * 0.25)
                                let gravity = 46.0 * elapsed * elapsed
                                let x = center.x + CGFloat(cos(p.angle) * dist)
                                let y = center.y + CGFloat(sin(p.angle) * dist + gravity)

                                var ctx = context
                                ctx.translateBy(x: x, y: y)
                                ctx.rotate(by: .radians(p.spin * elapsed))

                                let color: Color
                                switch p.tintIndex {
                                case 0: color = Color(red: 1.0, green: 0.68, blue: 0.78).opacity(alpha)
                                case 1: color = Color(red: 1.0, green: 0.85, blue: 0.45).opacity(alpha)
                                default: color = Color(red: 0.52, green: 0.72, blue: 1.0).opacity(alpha)
                                }

                                if p.isPetal {
                                    var petal = Path()
                                    let w = p.size
                                    let h = p.size * 1.45
                                    petal.move(to: CGPoint(x: 0, y: -h * 0.5))
                                    petal.addQuadCurve(
                                        to: CGPoint(x: 0, y: h * 0.5),
                                        control: CGPoint(x: w * 0.85, y: 0)
                                    )
                                    petal.addQuadCurve(
                                        to: CGPoint(x: 0, y: -h * 0.5),
                                        control: CGPoint(x: -w * 0.85, y: 0)
                                    )
                                    ctx.fill(petal, with: .color(color))
                                } else {
                                    let r = p.size * 0.38
                                    let spark = Path(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2))
                                    ctx.fill(spark, with: .color(color))
                                }
                            }
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .onChange(of: trigger) { _, newVal in
            guard newVal > 0, !reduceMotion else { return }
            startDate = Date()
        }
    }
}
