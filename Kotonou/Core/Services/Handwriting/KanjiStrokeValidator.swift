import CoreGraphics
import Foundation

public enum StrokeValidationResult: Equatable, Sendable {
    case accepted
    case rejected(hintVi: String)
}

/// Validates a user stroke drawn in the Kanji Tracing Dojo against a KanjiVG reference stroke (`109×109` viewBox).
public enum KanjiStrokeValidator {
    public static func validate(
        userStroke: [CGPoint],
        againstKanjiVGPath svgPath: String,
        canvasSize: CGFloat
    ) -> StrokeValidationResult {
        guard canvasSize > 1, userStroke.count >= 2 else {
            return .rejected(hintVi: "Nét vẽ quá ngắn, hãy vẽ lại dứt khoát hơn.")
        }

        let templatePts = SVGPathParser.samplePoints(svgPath, count: 24).map {
            CGPoint(x: $0.x / 109.0, y: $0.y / 109.0)
        }
        guard templatePts.count >= 2 else { return .accepted }

        let normUser = userStroke.map { CGPoint(x: $0.x / canvasSize, y: $0.y / canvasSize) }
        let resampledUser = SVGPathParser.resamplePolyline(normUser, count: 24)
        guard let uStart = resampledUser.first,
              let uEnd = resampledUser.last,
              let tStart = templatePts.first,
              let tEnd = templatePts.last else {
            return .rejected(hintVi: "Không nhận diện được nét vẽ.")
        }

        let startDist = hypot(uStart.x - tStart.x, uStart.y - tStart.y)
        if startDist > 0.24 {
            return .rejected(hintVi: "Hãy đặt bút đúng vị trí chấm đỏ bắt đầu nét.")
        }

        let endDist = hypot(uEnd.x - tEnd.x, uEnd.y - tEnd.y)
        if endDist > 0.26 {
            return .rejected(hintVi: "Điểm kết thúc chưa khớp hướng dẫn, thử viết lại nhé.")
        }

        // Average Euclidean deviation along the 24 resampled points
        var distSum: CGFloat = 0
        for i in 0..<24 {
            distSum += hypot(resampledUser[i].x - templatePts[i].x, resampledUser[i].y - templatePts[i].y)
        }
        let meanDist = distSum / 24.0
        if meanDist > 0.20 {
            return .rejected(hintVi: "Độ cong nét chưa khớp đường nét mẫu.")
        }

        // Direction cosine (relaxed for very short dot strokes)
        let tDx = tEnd.x - tStart.x
        let tDy = tEnd.y - tStart.y
        let tChord = hypot(tDx, tDy)
        let uDx = uEnd.x - uStart.x
        let uDy = uEnd.y - uStart.y
        let uChord = hypot(uDx, uDy)

        if tChord > 0.08 && uChord > 0.05 {
            let cosSim = (uDx / uChord) * (tDx / tChord) + (uDy / uChord) * (tDy / tChord)
            if cosSim < 0.35 {
                return .rejected(hintVi: "Viết đúng chiều mũi tên từ đầu nét đến cuối nét nhé.")
            }
        }

        return .accepted
    }
}

/// Rich stroke evaluation output with numeric accuracy score and directional guidance.
public struct StrokeEvaluationResult: Equatable, Sendable {
    public let isAccepted: Bool
    public let score: Double
    public let directionMatched: Bool
    public let hintVi: String?

    public init(
        isAccepted: Bool,
        score: Double,
        directionMatched: Bool,
        hintVi: String? = nil
    ) {
        self.isAccepted = isAccepted
        self.score = score
        self.directionMatched = directionMatched
        self.hintVi = hintVi
    }
}

/// Geometry + direction evaluator powering guided and free Kanji writing practice.
public enum KanjiStrokeEvaluator {
    public static func evaluate(
        userStroke: [CGPoint],
        againstKanjiVGPath svgPath: String,
        canvasSize: CGFloat
    ) -> StrokeEvaluationResult {
        guard canvasSize > 0, userStroke.count >= 2 else {
            return StrokeEvaluationResult(
                isAccepted: false,
                score: 0,
                directionMatched: false,
                hintVi: "Nét quá ngắn — hãy kéo nét dài hơn."
            )
        }

        let normUser = userStroke.map { CGPoint(x: $0.x / canvasSize, y: $0.y / canvasSize) }
        let resampledUser = SVGPathParser.resamplePolyline(normUser, count: 24)
        let rawTemplate = SVGPathParser.samplePoints(svgPath, count: 24)
        let templatePts = rawTemplate.map { CGPoint(x: $0.x / 109.0, y: $0.y / 109.0) }

        guard resampledUser.count == 24, templatePts.count == 24,
              let uStart = resampledUser.first, let uEnd = resampledUser.last,
              let tStart = templatePts.first, let tEnd = templatePts.last else {
            return StrokeEvaluationResult(
                isAccepted: false,
                score: 0,
                directionMatched: false,
                hintVi: "Không đọc được hình dạng nét mẫu."
            )
        }

        let uChord = hypot(uEnd.x - uStart.x, uEnd.y - uStart.y)
        let uPathSpan = polylineLength(resampledUser)
        if uPathSpan < 0.025 {
            return StrokeEvaluationResult(
                isAccepted: false,
                score: 0,
                directionMatched: false,
                hintVi: "Nét quá ngắn — hãy đặt bút viết rõ nét."
            )
        }

        let startDist = hypot(uStart.x - tStart.x, uStart.y - tStart.y)
        let endDist = hypot(uEnd.x - tEnd.x, uEnd.y - tEnd.y)

        var forwardDistSum: CGFloat = 0
        var reverseDistSum: CGFloat = 0
        for i in 0..<24 {
            forwardDistSum += hypot(resampledUser[i].x - templatePts[i].x, resampledUser[i].y - templatePts[i].y)
            reverseDistSum += hypot(resampledUser[i].x - templatePts[23 - i].x, resampledUser[i].y - templatePts[23 - i].y)
        }
        let meanDist = forwardDistSum / 24.0
        let reverseMeanDist = reverseDistSum / 24.0

        let tDx = tEnd.x - tStart.x
        let tDy = tEnd.y - tStart.y
        let tChord = hypot(tDx, tDy)
        let uDx = uEnd.x - uStart.x
        let uDy = uEnd.y - uStart.y

        var directionMatched = true
        var cosSim: CGFloat = 1.0
        if tChord > 0.08 && uChord > 0.04 {
            cosSim = (uDx / uChord) * (tDx / tChord) + (uDy / uChord) * (tDy / tChord)
            if cosSim < 0.35 {
                directionMatched = false
            }
        }

        // Convert shape + endpoint geometry into a smooth [0, 1] accuracy score.
        let shapeScore = max(0, 1.0 - Double(meanDist / 0.32))
        let startScore = max(0, 1.0 - Double(startDist / 0.35))
        let endScore = max(0, 1.0 - Double(endDist / 0.38))
        let dirFactor = directionMatched ? 1.0 : max(0.2, (Double(cosSim) + 1.0) * 0.35)
        let rawScore = (shapeScore * 0.55 + startScore * 0.25 + endScore * 0.20) * dirFactor
        let clampedScore = min(1.0, max(0.0, rawScore))

        if !directionMatched || (reverseMeanDist + 0.03 < meanDist && tChord > 0.08) {
            return StrokeEvaluationResult(
                isAccepted: false,
                score: clampedScore,
                directionMatched: false,
                hintVi: "Ngược chiều nét! Hãy viết theo đúng hướng dẫn từ đầu đến cuối nét."
            )
        }
        if startDist > 0.26 {
            return StrokeEvaluationResult(
                isAccepted: false,
                score: clampedScore,
                directionMatched: directionMatched,
                hintVi: "Hãy đặt bút gần điểm bắt đầu của nét mẫu."
            )
        }
        if meanDist > 0.21 {
            return StrokeEvaluationResult(
                isAccepted: false,
                score: clampedScore,
                directionMatched: directionMatched,
                hintVi: "Đường nét chưa khớp — hãy đi theo nét mờ trên khung."
            )
        }
        if endDist > 0.30 {
            return StrokeEvaluationResult(
                isAccepted: false,
                score: clampedScore,
                directionMatched: directionMatched,
                hintVi: "Hãy kết thúc nét gần cuối nét mẫu hơn."
            )
        }

        return StrokeEvaluationResult(
            isAccepted: true,
            score: clampedScore,
            directionMatched: true,
            hintVi: nil
        )
    }

    /// Evaluates a full sequence of strokes drawn in free-practice mode against KanjiVG ground truth.
    public static func evaluateFreePractice(
        userStrokes: [[CGPoint]],
        againstKanjiVGPaths svgPaths: [String],
        canvasSize: CGFloat
    ) -> (overallScore: Double, strokeResults: [StrokeEvaluationResult]) {
        guard !svgPaths.isEmpty else { return (0, []) }
        var results: [StrokeEvaluationResult] = []
        results.reserveCapacity(svgPaths.count)

        for index in 0..<svgPaths.count {
            if index < userStrokes.count {
                results.append(evaluate(userStroke: userStrokes[index], againstKanjiVGPath: svgPaths[index], canvasSize: canvasSize))
            } else {
                results.append(StrokeEvaluationResult(
                    isAccepted: false,
                    score: 0,
                    directionMatched: false,
                    hintVi: "Thiếu nét thứ \(index + 1)."
                ))
            }
        }

        let avg = results.reduce(0.0) { $0 + $1.score } / Double(svgPaths.count)
        let strokeCountPenalty = userStrokes.count > svgPaths.count
            ? Double(userStrokes.count - svgPaths.count) * 0.08
            : 0.0
        return (max(0, avg - strokeCountPenalty), results)
    }

    private static func polylineLength(_ pts: [CGPoint]) -> CGFloat {
        guard pts.count >= 2 else { return 0 }
        var total: CGFloat = 0
        for i in 1..<pts.count {
            total += hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)
        }
        return total
    }
}
