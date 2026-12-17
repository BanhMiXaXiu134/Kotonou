import CoreGraphics
import Foundation

/// Computes collision-free, outward-normal stroke number badge centers in KanjiVG `109×109`
/// coordinate space and scales them to any target canvas size.
public enum StrokeNumberLayout {
    public static let referenceViewBoxSize: CGFloat = 109.0

    /// Returns one badge center per SVG path in `canvasSize × canvasSize` coordinates.
    public static func badgeCenters(
        for strokePaths: [String],
        in canvasSize: CGFloat = referenceViewBoxSize
    ) -> [CGPoint] {
        guard !strokePaths.isEmpty, canvasSize > 0 else { return [] }
        let normalized = normalizedBadgeCenters(for: strokePaths)
        let scale = canvasSize / referenceViewBoxSize
        return normalized.map { CGPoint(x: $0.x * scale, y: $0.y * scale) }
    }

    /// Computes outward-offset and collision-resolved badge centers in KanjiVG `109×109` space.
    public static func normalizedBadgeCenters(for strokePaths: [String]) -> [CGPoint] {
        guard !strokePaths.isEmpty else { return [] }

        let sampledStrokes: [[CGPoint]] = strokePaths.map { path in
            let pts = SVGPathParser.samplePoints(path, count: 16)
            if !pts.isEmpty { return pts }
            if let start = SVGPathParser.startPoint(path) { return [start] }
            return [CGPoint(x: 54.5, y: 54.5)]
        }

        let allStrokePoints = sampledStrokes.flatMap { $0 }
        let glyphCentroid = centroid(of: allStrokePoints)

        // Initial outward-normal candidate selection per stroke.
        var centers: [CGPoint] = []
        centers.reserveCapacity(sampledStrokes.count)

        let baseOffset: CGFloat = 8.2
        let backOffset: CGFloat = 4.2
        let minSafeMargin: CGFloat = 6.5
        let maxCoord = referenceViewBoxSize - minSafeMargin

        for (strokeIdx, pts) in sampledStrokes.enumerated() {
            let p0 = pts[0]
            let tangent = initialTangent(for: pts)
            let normalA = CGPoint(x: -tangent.y, y: tangent.x)
            let normalB = CGPoint(x: tangent.y, y: -tangent.x)

            let candidateA = clampedPoint(
                CGPoint(
                    x: p0.x + normalA.x * baseOffset - tangent.x * backOffset,
                    y: p0.y + normalA.y * baseOffset - tangent.y * backOffset
                ),
                min: minSafeMargin,
                max: maxCoord
            )
            let candidateB = clampedPoint(
                CGPoint(
                    x: p0.x + normalB.x * baseOffset - tangent.x * backOffset,
                    y: p0.y + normalB.y * baseOffset - tangent.y * backOffset
                ),
                min: minSafeMargin,
                max: maxCoord
            )

            let scoreA = clearanceScore(
                for: candidateA,
                ownStroke: pts,
                allOtherStrokes: sampledStrokes,
                ownIndex: strokeIdx,
                existingCenters: centers,
                glyphCentroid: glyphCentroid,
                normal: normalA
            )
            let scoreB = clearanceScore(
                for: candidateB,
                ownStroke: pts,
                allOtherStrokes: sampledStrokes,
                ownIndex: strokeIdx,
                existingCenters: centers,
                glyphCentroid: glyphCentroid,
                normal: normalB
            )

            centers.append(scoreA >= scoreB ? candidateA : candidateB)
        }

        // Iterative badge-vs-badge and badge-vs-ink repulsion pass so dense Kanji (10-20+ strokes) stay legible.
        let minBadgeDistance: CGFloat = 11.5
        let minInkDistance: CGFloat = 5.2

        for _ in 0..<8 {
            // 1. Repel overlapping badges from one another.
            if centers.count > 1 {
                for i in 0..<(centers.count - 1) {
                    for j in (i + 1)..<centers.count {
                        let dx = centers[j].x - centers[i].x
                        let dy = centers[j].y - centers[i].y
                        let dist = hypot(dx, dy)
                        if dist < minBadgeDistance {
                            let overlap = (minBadgeDistance - dist) * 0.52
                            let ux: CGFloat
                            let uy: CGFloat
                            if dist > 0.001 {
                                ux = dx / dist
                                uy = dy / dist
                            } else {
                                ux = 0.7071
                                uy = 0.7071
                            }
                            centers[i].x -= ux * overlap
                            centers[i].y -= uy * overlap
                            centers[j].x += ux * overlap
                            centers[j].y += uy * overlap
                        }
                    }
                }
            }

            // 2. Gently push badges out of nearby stroke ink if they got nudged onto a line.
            for i in 0..<centers.count {
                for inkPt in allStrokePoints {
                    let dx = centers[i].x - inkPt.x
                    let dy = centers[i].y - inkPt.y
                    let dist = hypot(dx, dy)
                    if dist < minInkDistance && dist > 0.001 {
                        let push = (minInkDistance - dist) * 0.22
                        centers[i].x += (dx / dist) * push
                        centers[i].y += (dy / dist) * push
                    }
                }
                centers[i] = clampedPoint(centers[i], min: minSafeMargin, max: maxCoord)
            }
        }

        return centers
    }

    private static func initialTangent(for pts: [CGPoint]) -> CGPoint {
        guard pts.count >= 2 else { return CGPoint(x: 1, y: 0) }
        let lookahead = pts[min(3, pts.count - 1)]
        let dx = lookahead.x - pts[0].x
        let dy = lookahead.y - pts[0].y
        let len = hypot(dx, dy)
        if len > 0.001 {
            return CGPoint(x: dx / len, y: dy / len)
        }
        let endDx = pts[pts.count - 1].x - pts[0].x
        let endDy = pts[pts.count - 1].y - pts[0].y
        let endLen = hypot(endDx, endDy)
        guard endLen > 0.001 else { return CGPoint(x: 1, y: 0) }
        return CGPoint(x: endDx / endLen, y: endDy / endLen)
    }

    private static func clearanceScore(
        for candidate: CGPoint,
        ownStroke: [CGPoint],
        allOtherStrokes: [[CGPoint]],
        ownIndex: Int,
        existingCenters: [CGPoint],
        glyphCentroid: CGPoint,
        normal: CGPoint
    ) -> CGFloat {
        // Distance to nearest point on own stroke (avoid covering the stroke itself).
        var minOwnDist = CGFloat.greatestFiniteMagnitude
        for pt in ownStroke {
            minOwnDist = min(minOwnDist, hypot(candidate.x - pt.x, candidate.y - pt.y))
        }

        // Distance to nearest ink on any other stroke.
        var minOtherDist = CGFloat.greatestFiniteMagnitude
        for (idx, stroke) in allOtherStrokes.enumerated() where idx != ownIndex {
            for pt in stroke {
                minOtherDist = min(minOtherDist, hypot(candidate.x - pt.x, candidate.y - pt.y))
            }
        }

        // Distance to already placed badges.
        var minBadgeDist: CGFloat = 20.0
        for placed in existingCenters {
            minBadgeDist = min(minBadgeDist, hypot(candidate.x - placed.x, candidate.y - placed.y))
        }

        // Subtle preference for outward direction away from glyph centroid + slight top-left ergonomic bias.
        let awayDx = candidate.x - glyphCentroid.x
        let awayDy = candidate.y - glyphCentroid.y
        let outwardDot = (awayDx * normal.x + awayDy * normal.y) > 0 ? 1.2 : 0.0
        let readabilityBias = (-normal.y * 0.6) + (-normal.x * 0.4)

        return min(minOwnDist, 10) * 1.4
            + min(minOtherDist, 12) * 1.1
            + min(minBadgeDist, 14) * 1.8
            + outwardDot
            + readabilityBias
    }

    private static func centroid(of points: [CGPoint]) -> CGPoint {
        guard !points.isEmpty else { return CGPoint(x: 54.5, y: 54.5) }
        var sx: CGFloat = 0
        var sy: CGFloat = 0
        for pt in points {
            sx += pt.x
            sy += pt.y
        }
        return CGPoint(x: sx / CGFloat(points.count), y: sy / CGFloat(points.count))
    }

    private static func clampedPoint(_ pt: CGPoint, min minVal: CGFloat, max maxVal: CGFloat) -> CGPoint {
        CGPoint(
            x: Swift.min(maxVal, Swift.max(minVal, pt.x)),
            y: Swift.min(maxVal, Swift.max(minVal, pt.y))
        )
    }
}
