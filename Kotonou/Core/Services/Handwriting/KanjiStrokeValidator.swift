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
