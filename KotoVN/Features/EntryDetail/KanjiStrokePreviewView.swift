import SwiftUI

/// Parses KanjiVG SVG `d` path strings (in a 109x109 viewBox) into SwiftUI `Path`s
/// and renders a static stroke preview grid. (Animated stroke playback arrives in Phase 3.)
public struct KanjiStrokePreviewView: View {
    public let strokePaths: [String]
    public var size: CGFloat = 140

    public init(strokePaths: [String], size: CGFloat = 140) {
        self.strokePaths = strokePaths
        self.size = size
    }

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.quaternary.opacity(0.35))

            // Crosshair guide lines
            Canvas { context, canvasSize in
                let midX = canvasSize.width / 2
                let midY = canvasSize.height / 2
                var guide = Path()
                guide.move(to: CGPoint(x: midX, y: 0))
                guide.addLine(to: CGPoint(x: midX, y: canvasSize.height))
                guide.move(to: CGPoint(x: 0, y: midY))
                guide.addLine(to: CGPoint(x: canvasSize.width, y: midY))
                context.stroke(
                    guide,
                    with: .color(.secondary.opacity(0.25)),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                )

                let scale = min(canvasSize.width, canvasSize.height) / 109.0
                for d in strokePaths {
                    let rawPath = SVGPathParser.parse(d)
                    let scaledPath = rawPath.applying(CGAffineTransform(scaleX: scale, y: scale))
                    context.stroke(
                        scaledPath,
                        with: .color(.primary),
                        style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round)
                    )
                }
            }
        }
        .frame(width: size, height: size)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(.secondary.opacity(0.2), lineWidth: 1)
        )
    }
}

/// Lightweight SVG `d` path parser supporting M/m, L/l, H/h, V/v, C/c, S/s, Q/q, Z/z commands used by KanjiVG.
public enum SVGPathParser {
    public static func startPoint(_ d: String) -> CGPoint? {
        let tokens = tokenize(d)
        guard tokens.count >= 3 else { return nil }
        var idx = 0
        if tokens[0].count == 1, let ch = tokens[0].first, ch.isLetter {
            idx = 1
        }
        guard idx + 1 < tokens.count,
              let x = Double(tokens[idx]),
              let y = Double(tokens[idx + 1]) else {
            return nil
        }
        return CGPoint(x: x, y: y)
    }

    /// Extracts dense raw polyline points by accurately evaluating SVG path commands
    /// (`M/m`, `L/l`, `H/h`, `V/v`, `C/c`, `S/s`, `Q/q`, `T/t`, `Z/z`) with 12-step Bezier subdivision.
    public static func sampleRawPolyline(_ d: String) -> [CGPoint] {
        let cgPath = parse(d).cgPath
        var polyline: [CGPoint] = []
        var current = CGPoint.zero
        let bezierSteps = 12

        cgPath.applyWithBlock { elementPtr in
            let element = elementPtr.pointee
            switch element.type {
            case .moveToPoint:
                current = element.points[0]
                polyline.append(current)
            case .addLineToPoint:
                let p = element.points[0]
                let dist = hypot(p.x - current.x, p.y - current.y)
                if dist > 6.0 {
                    let steps = min(12, max(2, Int(ceil(dist / 6.0))))
                    for step in 1...steps {
                        let t = CGFloat(step) / CGFloat(steps)
                        polyline.append(CGPoint(
                            x: current.x + (p.x - current.x) * t,
                            y: current.y + (p.y - current.y) * t
                        ))
                    }
                } else {
                    polyline.append(p)
                }
                current = p
            case .addQuadCurveToPoint:
                let c = element.points[0]
                let end = element.points[1]
                for step in 1...bezierSteps {
                    let t = CGFloat(step) / CGFloat(bezierSteps)
                    let mt = 1.0 - t
                    let x = mt * mt * current.x + 2 * mt * t * c.x + t * t * end.x
                    let y = mt * mt * current.y + 2 * mt * t * c.y + t * t * end.y
                    polyline.append(CGPoint(x: x, y: y))
                }
                current = end
            case .addCurveToPoint:
                let c1 = element.points[0]
                let c2 = element.points[1]
                let end = element.points[2]
                for step in 1...bezierSteps {
                    let t = CGFloat(step) / CGFloat(bezierSteps)
                    let mt = 1.0 - t
                    let x = mt * mt * mt * current.x
                        + 3 * mt * mt * t * c1.x
                        + 3 * mt * t * t * c2.x
                        + t * t * t * end.x
                    let y = mt * mt * mt * current.y
                        + 3 * mt * mt * t * c1.y
                        + 3 * mt * t * t * c2.y
                        + t * t * t * end.y
                    polyline.append(CGPoint(x: x, y: y))
                }
                current = end
            case .closeSubpath:
                if let first = polyline.first {
                    polyline.append(first)
                    current = first
                }
            @unknown default:
                break
            }
        }

        return polyline
    }

    /// Extracts uniformly arc-length-resampled points along an SVG path `d` string.
    public static func samplePoints(_ d: String, count: Int = 16) -> [CGPoint] {
        guard count >= 2 else { return [] }
        return resamplePolyline(sampleRawPolyline(d), count: count)
    }

    public static func resamplePolyline(_ points: [CGPoint], count: Int) -> [CGPoint] {
        guard !points.isEmpty, count >= 2 else { return [] }
        if points.count == 1 {
            return Array(repeating: points[0], count: count)
        }

        var cumulative: [CGFloat] = [0]
        cumulative.reserveCapacity(points.count)
        for i in 1..<points.count {
            let dx = points[i].x - points[i - 1].x
            let dy = points[i].y - points[i - 1].y
            cumulative.append(cumulative[i - 1] + hypot(dx, dy))
        }

        let totalLength = cumulative.last ?? 0
        guard totalLength > 0.0001 else {
            return Array(repeating: points[0], count: count)
        }

        var resampled: [CGPoint] = []
        resampled.reserveCapacity(count)

        for sampleIdx in 0..<count {
            let target = totalLength * CGFloat(sampleIdx) / CGFloat(count - 1)
            var segIdx = 1
            while segIdx < cumulative.count - 1 && cumulative[segIdx] < target {
                segIdx += 1
            }
            let prevLen = cumulative[segIdx - 1]
            let segLen = cumulative[segIdx] - prevLen
            let frac = segLen > 0 ? (target - prevLen) / segLen : 0
            let a = points[segIdx - 1]
            let b = points[segIdx]
            resampled.append(CGPoint(x: a.x + (b.x - a.x) * frac, y: a.y + (b.y - a.y) * frac))
        }
        return resampled
    }

    public static func parse(_ d: String) -> Path {
        var path = Path()
        let tokens = tokenize(d)
        var idx = 0
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var lastCubicControl: CGPoint?
        var lastQuadControl: CGPoint?
        var currentCmd: Character?

        func hasNumber() -> Bool {
            idx < tokens.count && Double(tokens[idx]) != nil
        }

        func nextDouble() -> CGFloat {
            guard idx < tokens.count, let val = Double(tokens[idx]) else { return 0 }
            idx += 1
            return CGFloat(val)
        }

        while idx < tokens.count {
            let tok = tokens[idx]
            if tok.count == 1, let ch = tok.first, ch.isLetter {
                currentCmd = ch
                idx += 1
            } else if currentCmd == nil {
                idx += 1
                continue
            }

            guard let cmd = currentCmd else { break }

            switch cmd {
            case "M", "m":
                let isRel = (cmd == "m")
                let x = nextDouble() + (isRel ? current.x : 0)
                let y = nextDouble() + (isRel ? current.y : 0)
                current = CGPoint(x: x, y: y)
                subpathStart = current
                path.move(to: current)
                lastCubicControl = nil
                lastQuadControl = nil
                // Subsequent coordinate pairs after M/m are treated as L/l per SVG spec
                currentCmd = isRel ? "l" : "L"

            case "L", "l":
                let isRel = (cmd == "l")
                repeat {
                    let x = nextDouble() + (isRel ? current.x : 0)
                    let y = nextDouble() + (isRel ? current.y : 0)
                    current = CGPoint(x: x, y: y)
                    path.addLine(to: current)
                } while hasNumber()
                lastCubicControl = nil
                lastQuadControl = nil

            case "H", "h":
                let isRel = (cmd == "h")
                repeat {
                    let x = nextDouble() + (isRel ? current.x : 0)
                    current = CGPoint(x: x, y: current.y)
                    path.addLine(to: current)
                } while hasNumber()
                lastCubicControl = nil
                lastQuadControl = nil

            case "V", "v":
                let isRel = (cmd == "v")
                repeat {
                    let y = nextDouble() + (isRel ? current.y : 0)
                    current = CGPoint(x: current.x, y: y)
                    path.addLine(to: current)
                } while hasNumber()
                lastCubicControl = nil
                lastQuadControl = nil

            case "C", "c":
                let isRel = (cmd == "c")
                repeat {
                    let base = isRel ? current : .zero
                    let c1 = CGPoint(x: nextDouble() + base.x, y: nextDouble() + base.y)
                    let c2 = CGPoint(x: nextDouble() + base.x, y: nextDouble() + base.y)
                    let end = CGPoint(x: nextDouble() + base.x, y: nextDouble() + base.y)
                    path.addCurve(to: end, control1: c1, control2: c2)
                    lastCubicControl = c2
                    current = end
                } while hasNumber()
                lastQuadControl = nil

            case "S", "s":
                let isRel = (cmd == "s")
                repeat {
                    let base = isRel ? current : .zero
                    let c1: CGPoint
                    if let prev = lastCubicControl {
                        c1 = CGPoint(x: 2 * current.x - prev.x, y: 2 * current.y - prev.y)
                    } else {
                        c1 = current
                    }
                    let c2 = CGPoint(x: nextDouble() + base.x, y: nextDouble() + base.y)
                    let end = CGPoint(x: nextDouble() + base.x, y: nextDouble() + base.y)
                    path.addCurve(to: end, control1: c1, control2: c2)
                    lastCubicControl = c2
                    current = end
                } while hasNumber()
                lastQuadControl = nil

            case "Q", "q":
                let isRel = (cmd == "q")
                repeat {
                    let base = isRel ? current : .zero
                    let ctrl = CGPoint(x: nextDouble() + base.x, y: nextDouble() + base.y)
                    let end = CGPoint(x: nextDouble() + base.x, y: nextDouble() + base.y)
                    path.addQuadCurve(to: end, control: ctrl)
                    lastQuadControl = ctrl
                    current = end
                } while hasNumber()
                lastCubicControl = nil

            case "T", "t":
                let isRel = (cmd == "t")
                repeat {
                    let base = isRel ? current : .zero
                    let ctrl: CGPoint
                    if let prev = lastQuadControl {
                        ctrl = CGPoint(x: 2 * current.x - prev.x, y: 2 * current.y - prev.y)
                    } else {
                        ctrl = current
                    }
                    let end = CGPoint(x: nextDouble() + base.x, y: nextDouble() + base.y)
                    path.addQuadCurve(to: end, control: ctrl)
                    lastQuadControl = ctrl
                    current = end
                } while hasNumber()
                lastCubicControl = nil

            case "Z", "z":
                path.closeSubpath()
                current = subpathStart
                lastCubicControl = nil
                lastQuadControl = nil

            default:
                idx += 1
            }
        }

        return path
    }

    private static func tokenize(_ d: String) -> [String] {
        var tokens: [String] = []
        var numberBuffer = ""

        func flushNumber() {
            if !numberBuffer.isEmpty {
                tokens.append(numberBuffer)
                numberBuffer.removeAll(keepingCapacity: true)
            }
        }

        for ch in d {
            if ch.isLetter && ch != "e" && ch != "E" {
                flushNumber()
                tokens.append(String(ch))
            } else if ch == "," || ch.isWhitespace {
                flushNumber()
            } else if ch == "-" {
                if let last = numberBuffer.last, last == "e" || last == "E" {
                    numberBuffer.append(ch)
                } else {
                    flushNumber()
                    numberBuffer.append(ch)
                }
            } else if ch == "." {
                if numberBuffer.contains(".") {
                    flushNumber()
                }
                numberBuffer.append(ch)
            } else {
                numberBuffer.append(ch)
            }
        }
        flushNumber()
        return tokens
    }
}
