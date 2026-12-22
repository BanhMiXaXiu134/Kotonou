import Accelerate
import CoreGraphics
import Foundation

/// 120Hz finger-stroke preprocessing, bounding-box normalization, multi-scale directional feature maps,
/// and horizontal stroke clustering for continuous side-by-side Kana + Kanji input.
public enum HandwritingPreprocessor {
    public static let coarseDimension = 8
    public static let directionalChannels = 8
    public static let unsignedChannels = 4
    public static let coarsePlaneLength = coarseDimension * coarseDimension             // 64
    public static let coarseLength = coarsePlaneLength * directionalChannels          // 512
    public static let coarseUnsignedLength = coarsePlaneLength * unsignedChannels     // 256

    public static let fineDimension = 16
    public static let finePlaneLength = fineDimension * fineDimension                 // 256
    public static let fineLength = finePlaneLength * directionalChannels              // 2,048
    public static let fineUnsignedLength = finePlaneLength * unsignedChannels         // 1,024

    public static let intensityDimension = 24
    public static let intensityLength = intensityDimension * intensityDimension         // 576

    /// Compact quantized 16-point resampled stroke trajectory storing `(x, y, unitDX, unitDY)`.
    public struct StrokeTrajectory: Sendable {
        public static let pointCount = 16
        /// Packed 64 bytes: `xs[0..<16]` in `0...127`, `ys[0..<16]` in `0...127`,
        /// `dxs[0..<16]` in `-127...127`, `dys[0..<16]` in `-127...127`.
        public let data: [Int8]

        public init(polyline: [CGPoint]) {
            let resampled: [CGPoint]
            if polyline.isEmpty {
                resampled = Array(repeating: .zero, count: Self.pointCount)
            } else {
                resampled = SVGPathParser.resamplePolyline(polyline, count: Self.pointCount)
            }
            var qxy = [Int8](repeating: 0, count: Self.pointCount * 2)
            for k in 0..<Self.pointCount {
                let pt = resampled[k]
                let nx = max(0.0, min(1.0, Double(pt.x)))
                let ny = max(0.0, min(1.0, Double(pt.y)))
                qxy[k] = Int8(clamping: Int((nx * 127.0).rounded()))
                qxy[Self.pointCount + k] = Int8(clamping: Int((ny * 127.0).rounded()))
            }
            self.init(quantizedXY: qxy)
        }

        /// Reconstructs full 64-byte trajectory `(x, y, unitDX, unitDY)` from 32 quantized `(x, y)` bytes.
        public init(quantizedXY: [Int8]) {
            let n = Self.pointCount
            var packed = [Int8](repeating: 0, count: n * 4)
            let count = min(quantizedXY.count, n * 2)
            for i in 0..<count {
                packed[i] = quantizedXY[i]
            }

            let inv127 = 1.0 / 127.0
            for k in 0..<n {
                let kPrev = max(0, k - 1)
                let kNext = min(n - 1, k + 1)
                let dx = Double(Int(packed[kNext]) - Int(packed[kPrev])) * inv127
                let dy = Double(Int(packed[n + kNext]) - Int(packed[n + kPrev])) * inv127
                let len = hypot(dx, dy)
                if len > 1e-5 {
                    packed[n * 2 + k] = Int8(clamping: Int(((dx / len) * 127.0).rounded()))
                    packed[n * 3 + k] = Int8(clamping: Int(((dy / len) * 127.0).rounded()))
                } else {
                    packed[n * 2 + k] = 0
                    packed[n * 3 + k] = 0
                }
            }
            self.data = packed
        }

        public var quantizedXYSlice: ArraySlice<Int8> {
            data[0..<(Self.pointCount * 2)]
        }

        public var startPoint: CGPoint {
            point(at: 0)
        }

        public var endPoint: CGPoint {
            point(at: Self.pointCount - 1)
        }

        public func point(at index: Int) -> CGPoint {
            let inv = 1.0 / 127.0
            return CGPoint(
                x: Double(data[index]) * inv,
                y: Double(data[Self.pointCount + index]) * inv
            )
        }

        public func tangent(at index: Int) -> CGPoint {
            let inv = 1.0 / 127.0
            return CGPoint(
                x: Double(data[Self.pointCount * 2 + index]) * inv,
                y: Double(data[Self.pointCount * 3 + index]) * inv
            )
        }
    }

    /// Ultra-compact 4-point coarse signature per stroke (start, 33%, 66%, end) for Stage 1 pruning.
    public struct CoarseStrokeSignature: Sendable {
        public let x0: Float
        public let y0: Float
        public let x1: Float
        public let y1: Float
        public let x2: Float
        public let y2: Float
        public let x3: Float
        public let y3: Float

        public init(trajectory: StrokeTrajectory) {
            let n = StrokeTrajectory.pointCount
            let inv: Float = 1.0 / 127.0
            let d = trajectory.data
            self.x0 = Float(d[0]) * inv
            self.y0 = Float(d[n]) * inv
            self.x1 = Float(d[5]) * inv
            self.y1 = Float(d[n + 5]) * inv
            self.x2 = Float(d[10]) * inv
            self.y2 = Float(d[n + 10]) * inv
            self.x3 = Float(d[15]) * inv
            self.y3 = Float(d[n + 15]) * inv
        }

        @inline(__always)
        public func squaredDistance(to other: CoarseStrokeSignature) -> Float {
            let dx0 = x0 - other.x0, dy0 = y0 - other.y0
            let dx1 = x1 - other.x1, dy1 = y1 - other.y1
            let dx2 = x2 - other.x2, dy2 = y2 - other.y2
            let dx3 = x3 - other.x3, dy3 = y3 - other.y3
            return (dx0 * dx0 + dy0 * dy0)
                + (dx1 * dx1 + dy1 * dy1)
                + (dx2 * dx2 + dy2 * dy2)
                + (dx3 * dx3 + dy3 * dy3)
        }

        @inline(__always)
        public func distance(to other: CoarseStrokeSignature) -> Float {
            sqrtf(squaredDistance(to: other) * 0.25)
        }
    }

    public static func computeAspectRatio(from trajectories: [StrokeTrajectory]) -> Double {
        var minX: Int8 = 127, maxX: Int8 = 0
        var minY: Int8 = 127, maxY: Int8 = 0
        var hasPoint = false
        let n = StrokeTrajectory.pointCount
        for traj in trajectories {
            let d = traj.data
            for k in 0..<n {
                let x = d[k]
                let y = d[n + k]
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
                hasPoint = true
            }
        }
        guard hasPoint else { return 1.0 }
        let inv127 = 1.0 / 127.0
        let w = max(0.08, Double(Int(maxX) - Int(minX)) * inv127)
        let h = max(0.08, Double(Int(maxY) - Int(minY)) * inv127)
        return w / h
    }

    public static func extractStrokeTrajectories(from normalizedPolylines: [[CGPoint]]) -> [StrokeTrajectory] {
        normalizedPolylines.map { StrokeTrajectory(polyline: $0) }
    }

    /// Cleans 120Hz human finger strokes by running spatial decimation (`2.2%` of canvas span)
    /// and 3-point smoothing while strictly preserving sharp corners (`> 38°` turning angle).
    public static func preprocessFingerStrokes(_ strokes: [[CGPoint]]) -> [[CGPoint]] {
        let nonEmpty = strokes.filter { !$0.isEmpty }
        guard !nonEmpty.isEmpty else { return [] }

        var minX = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for stroke in nonEmpty {
            for p in stroke {
                if p.x < minX { minX = p.x }
                if p.x > maxX { maxX = p.x }
                if p.y < minY { minY = p.y }
                if p.y > maxY { maxY = p.y }
            }
        }
        let span = max(maxX - minX, maxY - minY, 1.0)
        let minStep = span * 0.022
        let cornerDotThreshold: CGFloat = 0.78801 // cos(38°)

        var result: [[CGPoint]] = []
        result.reserveCapacity(nonEmpty.count)

        for stroke in nonEmpty {
            if stroke.count <= 2 {
                result.append(stroke)
                continue
            }

            var decimated: [CGPoint] = [stroke[0]]
            decimated.reserveCapacity(stroke.count)
            for i in 1..<(stroke.count - 1) {
                let last = decimated[decimated.count - 1]
                let p = stroke[i]
                if hypot(p.x - last.x, p.y - last.y) >= minStep {
                    decimated.append(p)
                }
            }
            if let finalPt = stroke.last {
                if let last = decimated.last, hypot(finalPt.x - last.x, finalPt.y - last.y) > 1e-4 {
                    decimated.append(finalPt)
                } else if decimated.count == 1 {
                    decimated.append(finalPt)
                }
            }

            if decimated.count <= 2 {
                result.append(decimated)
                continue
            }

            var smoothed = decimated
            for i in 1..<(decimated.count - 1) {
                let prev = decimated[i - 1]
                let curr = decimated[i]
                let next = decimated[i + 1]

                let uDx = curr.x - prev.x
                let uDy = curr.y - prev.y
                let uLen = hypot(uDx, uDy)
                let vDx = next.x - curr.x
                let vDy = next.y - curr.y
                let vLen = hypot(vDx, vDy)

                guard uLen > 1e-5, vLen > 1e-5 else { continue }
                let dot = (uDx / uLen) * (vDx / vLen) + (uDy / uLen) * (vDy / vLen)
                if dot >= cornerDotThreshold {
                    smoothed[i] = CGPoint(
                        x: 0.25 * prev.x + 0.50 * curr.x + 0.25 * next.x,
                        y: 0.25 * prev.y + 0.50 * curr.y + 0.25 * next.y
                    )
                }
            }
            result.append(smoothed)
        }

        return result
    }

    /// Clusters horizontally separated character groups while protecting wide single Kanji (`明`, `語`, `漢`, `川`).
    public static func clusterStrokesHorizontally(_ strokes: [[CGPoint]]) -> [[[CGPoint]]] {
        let nonEmpty = strokes.filter { !$0.isEmpty }
        guard nonEmpty.count > 1 else { return nonEmpty.isEmpty ? [] : [nonEmpty] }

        struct StrokeBox {
            let stroke: [CGPoint]
            let minX: CGFloat
            let maxX: CGFloat
            let minY: CGFloat
            let maxY: CGFloat
            var width: CGFloat { maxX - minX }
            var height: CGFloat { maxY - minY }
            var midX: CGFloat { (minX + maxX) * 0.5 }
        }

        var gMinX = CGFloat.greatestFiniteMagnitude
        var gMaxX = -CGFloat.greatestFiniteMagnitude
        var gMinY = CGFloat.greatestFiniteMagnitude
        var gMaxY = -CGFloat.greatestFiniteMagnitude

        var boxes: [StrokeBox] = []
        boxes.reserveCapacity(nonEmpty.count)
        for s in nonEmpty {
            var sx0 = CGFloat.greatestFiniteMagnitude, sx1 = -CGFloat.greatestFiniteMagnitude
            var sy0 = CGFloat.greatestFiniteMagnitude, sy1 = -CGFloat.greatestFiniteMagnitude
            for p in s {
                if p.x < sx0 { sx0 = p.x }
                if p.x > sx1 { sx1 = p.x }
                if p.y < sy0 { sy0 = p.y }
                if p.y > sy1 { sy1 = p.y }
                if p.x < gMinX { gMinX = p.x }
                if p.x > gMaxX { gMaxX = p.x }
                if p.y < gMinY { gMinY = p.y }
                if p.y > gMaxY { gMaxY = p.y }
            }
            boxes.append(StrokeBox(stroke: s, minX: sx0, maxX: sx1, minY: sy0, maxY: sy1))
        }

        let totalW = gMaxX - gMinX
        let totalH = max(gMaxY - gMinY, 1.0)
        // Wide-Kanji protection: roughly square layouts stay a single unified character
        if totalW / totalH < 1.38 {
            return [nonEmpty]
        }

        let sorted = boxes.sorted { lhs, rhs in
            if lhs.minX != rhs.minX { return lhs.minX < rhs.minX }
            return lhs.midX < rhs.midX
        }

        struct Cluster {
            var boxes: [StrokeBox]
            var minX: CGFloat
            var maxX: CGFloat
            var minY: CGFloat
            var maxY: CGFloat
            var height: CGFloat { maxY - minY }
        }

        var clusters: [Cluster] = []
        for box in sorted {
            if var last = clusters.last {
                let gap = box.minX - last.maxX
                let mergedMinX = min(last.minX, box.minX)
                let mergedMaxX = max(last.maxX, box.maxX)
                let mergedW = mergedMaxX - mergedMinX
                let isSmallDiacritic = box.width < totalH * 0.28 && box.height < totalH * 0.32

                let overlapsOrTouches = box.minX <= last.maxX + 0.04 * totalH && mergedW <= 1.22 * totalH
                let narrowSiblingPair = gap < 0.55 * totalH && (last.maxX - last.minX) < 0.45 * totalH && mergedW <= 1.20 * totalH
                let smallCharacterGap = gap < max(totalH * 0.14, 12.0) && mergedW <= 1.18 * totalH
                let diacriticMerge = isSmallDiacritic && gap < 0.30 * totalH && mergedW <= 1.28 * totalH

                if overlapsOrTouches || narrowSiblingPair || smallCharacterGap || diacriticMerge {
                    last.boxes.append(box)
                    last.minX = mergedMinX
                    last.maxX = mergedMaxX
                    last.minY = min(last.minY, box.minY)
                    last.maxY = max(last.maxY, box.maxY)
                    clusters[clusters.count - 1] = last
                } else {
                    clusters.append(Cluster(boxes: [box], minX: box.minX, maxX: box.maxX, minY: box.minY, maxY: box.maxY))
                }
            } else {
                clusters.append(Cluster(boxes: [box], minX: box.minX, maxX: box.maxX, minY: box.minY, maxY: box.maxY))
            }
        }

        return clusters.map { $0.boxes.map(\.stroke) }
    }

    public static func aspectRatio(of strokes: [[CGPoint]]) -> CGFloat {
        let all = strokes.flatMap { $0 }
        guard let first = all.first else { return 1.0 }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in all {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }
        return (maxX - minX) / max(maxY - minY, 1.0)
    }

    /// Uniform aspect-preserving normalization centered inside `[0, 1] × [0, 1]`.
    public static func normalizePolylines(_ strokes: [[CGPoint]]) -> [[CGPoint]] {
        let allPoints = strokes.flatMap { $0 }
        guard let first = allPoints.first else { return [] }

        var minX = first.x, maxX = first.x
        var minY = first.y, maxY = first.y
        for p in allPoints {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }

        let width = maxX - minX
        let height = maxY - minY
        let span = max(max(width, height), 1e-3)
        let padX = (span - width) * 0.5
        let padY = (span - height) * 0.5

        var normalizedPolylines: [[CGPoint]] = []
        normalizedPolylines.reserveCapacity(strokes.count)
        for stroke in strokes where !stroke.isEmpty {
            normalizedPolylines.append(
                stroke.map { p in
                    CGPoint(
                        x: (p.x - minX + padX) / span,
                        y: (p.y - minY + padY) / span
                    )
                }
            )
        }
        return normalizedPolylines
    }

    public static func buildDirectionalPair(
        _ polylines: [[CGPoint]],
        dim: Int,
        sigma: Float
    ) -> (signed: [Float], unsigned: [Float]) {
        let planeLen = dim * dim
        let signedCount = planeLen * directionalChannels
        let unsignedCount = planeLen * unsignedChannels
        var rawPlanes = [Float](repeating: 0, count: signedCount)
        var activeCoords: [[(Int, Int)]] = Array(repeating: [], count: directionalChannels)

        func splatDir(nx: CGFloat, ny: CGFloat, bin0: Int, bin1: Int, w0: Float, w1: Float) {
            let gx = max(0.0, min(CGFloat(dim - 1), nx * CGFloat(dim - 1)))
            let gy = max(0.0, min(CGFloat(dim - 1), ny * CGFloat(dim - 1)))
            let ix = Int(gx.rounded())
            let iy = Int(gy.rounded())
            let cell = iy * dim + ix

            if w0 > 0.05 {
                let idx0 = bin0 * planeLen + cell
                if rawPlanes[idx0] == 0 {
                    activeCoords[bin0].append((ix, iy))
                    rawPlanes[idx0] = w0
                } else if w0 > rawPlanes[idx0] {
                    rawPlanes[idx0] = w0
                }
            }
            if w1 > 0.05 {
                let idx1 = bin1 * planeLen + cell
                if rawPlanes[idx1] == 0 {
                    activeCoords[bin1].append((ix, iy))
                    rawPlanes[idx1] = w1
                } else if w1 > rawPlanes[idx1] {
                    rawPlanes[idx1] = w1
                }
            }
        }

        let stepsScale = Double(dim) * 2.0
        for poly in polylines where !poly.isEmpty {
            if poly.count == 1 {
                splatDir(nx: poly[0].x, ny: poly[0].y, bin0: 0, bin1: 1, w0: 0.5, w1: 0.5)
                continue
            }
            for i in 0..<(poly.count - 1) {
                let a = poly[i]
                let b = poly[i + 1]
                let dx = b.x - a.x
                let dy = b.y - a.y
                let dist = hypot(dx, dy)
                var angle = atan2(dy, dx)
                if angle < 0 { angle += 2.0 * .pi }
                if angle >= 2.0 * .pi { angle -= 2.0 * .pi }

                let binPos = Double(angle) / (Double.pi / 4.0)
                let b0 = Int(floor(binPos)) % directionalChannels
                let b1 = (b0 + 1) % directionalChannels
                let frac = Float(binPos - floor(binPos))
                let w0 = 1.0 - frac
                let w1 = frac

                let steps = max(2, min(28, Int(ceil(Double(dist) * stepsScale))))
                for s in 0...steps {
                    let t = CGFloat(s) / CGFloat(steps)
                    splatDir(nx: a.x + dx * t, ny: a.y + dy * t, bin0: b0, bin1: b1, w0: w0, w1: w1)
                }
            }
        }

        let denom = 2.0 * sigma * sigma
        let gw1 = exp(-1.0 / denom)
        let gw2 = exp(-2.0 / denom)

        var signedOut = [Float](repeating: 0, count: signedCount)
        for ch in 0..<directionalChannels {
            let offset = ch * planeLen
            for (ix, iy) in activeCoords[ch] {
                let baseVal = rawPlanes[offset + iy * dim + ix]
                for dy in -1...1 {
                    let yy = iy + dy
                    guard yy >= 0 && yy < dim else { continue }
                    for dx in -1...1 {
                        let xx = ix + dx
                        guard xx >= 0 && xx < dim else { continue }
                        let d2 = dx * dx + dy * dy
                        let gWeight: Float = (d2 == 0) ? 1.0 : ((d2 == 1) ? gw1 : gw2)
                        let idx = offset + yy * dim + xx
                        let v = baseVal * gWeight
                        if v > signedOut[idx] { signedOut[idx] = v }
                    }
                }
            }
        }

        var unsignedOut = [Float](repeating: 0, count: unsignedCount)
        foldUnsigned(from: signedOut, into: &unsignedOut, planeLen: planeLen)
        l2Normalize(&signedOut)
        l2Normalize(&unsignedOut)
        return (signedOut, unsignedOut)
    }

    public static func foldUnsigned(from signed: [Float], into unsignedOut: inout [Float], planeLen: Int) {
        let len = vDSP_Length(planeLen)
        signed.withUnsafeBufferPointer { sBuf in
            unsignedOut.withUnsafeMutableBufferPointer { uBuf in
                guard let sPtr = sBuf.baseAddress, let uPtr = uBuf.baseAddress else { return }
                for ch in 0..<unsignedChannels {
                    let sOffA = ch * planeLen
                    let sOffB = (ch + 4) * planeLen
                    let uOff = ch * planeLen
                    vDSP_vadd(sPtr + sOffA, 1, sPtr + sOffB, 1, uPtr + uOff, 1, len)
                }
            }
        }
    }

    public static func l2Normalize(_ vec: inout [Float]) {
        var sqSum: Float = 0
        vec.withUnsafeBufferPointer { buf in
            if let ptr = buf.baseAddress {
                vDSP_dotpr(ptr, 1, ptr, 1, &sqSum, vDSP_Length(vec.count))
            }
        }
        let norm = sqrt(sqSum)
        if norm > 1e-5 {
            var invNorm = 1.0 / norm
            vDSP_vsmul(vec, 1, &invNorm, &vec, 1, vDSP_Length(vec.count))
        }
    }

    public static func quantizeToUInt8(_ vec: [Float]) -> [UInt8] {
        var maxVal: Float = 0
        vec.withUnsafeBufferPointer { buf in
            if let ptr = buf.baseAddress {
                vDSP_maxv(ptr, 1, &maxVal, vDSP_Length(vec.count))
            }
        }
        let scale: Float = maxVal > 1e-5 ? (255.0 / maxVal) : 0
        return vec.map { v in
            UInt8(max(0, min(255, (v * scale).rounded())))
        }
    }

    public static func unpackAndNormalizeDirectional(
        _ quantized: [UInt8],
        signedOut: inout [Float],
        unsignedOut: inout [Float],
        dim: Int
    ) {
        let planeLen = dim * dim
        let signedLen = planeLen * directionalChannels
        quantized.withUnsafeBufferPointer { qBuf in
            signedOut.withUnsafeMutableBufferPointer { sBuf in
                if let qPtr = qBuf.baseAddress, let sPtr = sBuf.baseAddress {
                    vDSP_vfltu8(qPtr, 1, sPtr, 1, vDSP_Length(signedLen))
                }
            }
        }
        foldUnsigned(from: signedOut, into: &unsignedOut, planeLen: planeLen)
        l2Normalize(&signedOut)
        l2Normalize(&unsignedOut)
    }

    public static func buildIntensityVector(_ polylines: [[CGPoint]]) -> [Float] {
        let dim = intensityDimension
        var binary = [Bool](repeating: false, count: intensityLength)
        var activeCells: [(Int, Int)] = []
        activeCells.reserveCapacity(72)

        func mark(nx: CGFloat, ny: CGFloat) {
            let gx = max(0.0, min(CGFloat(dim - 1), nx * CGFloat(dim - 1)))
            let gy = max(0.0, min(CGFloat(dim - 1), ny * CGFloat(dim - 1)))
            let ix = Int(gx.rounded())
            let iy = Int(gy.rounded())
            let idx = iy * dim + ix
            if !binary[idx] {
                binary[idx] = true
                activeCells.append((ix, iy))
            }
        }

        for poly in polylines where !poly.isEmpty {
            if poly.count == 1 {
                mark(nx: poly[0].x, ny: poly[0].y)
                continue
            }
            for i in 0..<(poly.count - 1) {
                let a = poly[i]
                let b = poly[i + 1]
                let dist = hypot(b.x - a.x, b.y - a.y)
                let steps = max(2, min(32, Int(ceil(dist * 32.0))))
                for s in 0...steps {
                    let t = CGFloat(s) / CGFloat(steps)
                    mark(nx: a.x + (b.x - a.x) * t, ny: a.y + (b.y - a.y) * t)
                }
            }
        }

        var grid = [Float](repeating: 0, count: intensityLength)
        for (ix, iy) in activeCells {
            for dy in -2...2 {
                let yy = iy + dy
                guard yy >= 0 && yy < dim else { continue }
                for dx in -2...2 {
                    let xx = ix + dx
                    guard xx >= 0 && xx < dim else { continue }
                    let weight: Float
                    switch dx * dx + dy * dy {
                    case 0: weight = 1.0
                    case 1: weight = 0.7261
                    case 2: weight = 0.5273
                    case 4: weight = 0.2780
                    case 5: weight = 0.2019
                    default: continue
                    }
                    let idx = yy * dim + xx
                    if weight > grid[idx] { grid[idx] = weight }
                }
            }
        }
        return grid
    }

    public static func computeCenterRatio(_ intensityVector: [Float]) -> Float {
        let dim = intensityDimension
        guard intensityVector.count == intensityLength else { return 0 }
        var total: Float = 0
        var center: Float = 0
        for y in 0..<dim {
            let rowOffset = y * dim
            let inCenterY = (6..<18).contains(y)
            for x in 0..<dim {
                let val = intensityVector[rowOffset + x]
                total += val
                if inCenterY && (6..<18).contains(x) { center += val }
            }
        }
        return total > 1e-4 ? (center / total) : 0
    }

    public static func computeQuadrantDensity(_ intensityVector: [Float]) -> (Float, Float, Float, Float) {
        let dim = intensityDimension
        let half = dim / 2
        guard intensityVector.count == intensityLength else { return (0.25, 0.25, 0.25, 0.25) }
        var tl: Float = 0, tr: Float = 0, bl: Float = 0, br: Float = 0
        for y in 0..<dim {
            let rowOffset = y * dim
            for x in 0..<dim {
                let v = intensityVector[rowOffset + x]
                if y < half {
                    if x < half { tl += v } else { tr += v }
                } else {
                    if x < half { bl += v } else { br += v }
                }
            }
        }
        let total = max(tl + tr + bl + br, 1e-4)
        return (tl / total, tr / total, bl / total, br / total)
    }
}
