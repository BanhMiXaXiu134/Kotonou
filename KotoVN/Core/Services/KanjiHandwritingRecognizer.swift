import Accelerate
import CoreGraphics
import Foundation
import Vision

/// 3-Signal Offline Hybrid Kanji Handwriting Recognizer (`templates_v8.bin`):
/// 1) Apple Vision on-device neural `VNRecognizeTextRequest` (`ja-JP`, `.accurate`, `minimumTextHeight = 0.25`)
/// 2) Stroke-count-independent 4-channel `16×16×4` directional cosine + crisp `24×24` intensity Tanimoto (`vDSP_dotpr`)
/// 3) Order-tolerant KanjiVG Bezier stroke-geometry soft boost (`N = 16`, Hungarian up to 16 strokes)
/// Fused via Reciprocal Rank Fusion (RRF) with Joyo/frequency tie-breaking.
public final class KanjiHandwritingRecognizer: Sendable {
    public static let defaultSampleCount = 16
    public static let directionalDimension = 16
    public static let directionalChannels = 4
    public static let directionalPlaneLength = directionalDimension * directionalDimension // 256
    public static let directionalLength = directionalPlaneLength * directionalChannels  // 1,024

    public static let intensityDimension = 24
    public static let intensityLength = intensityDimension * intensityDimension         // 576

    public struct NormalizedStroke: Sendable, Codable {
        public let points: [CGPoint]
        public let start: CGPoint
        public let end: CGPoint
        public let tangents: [CGPoint]
        public let length: Double

        public init(points: [CGPoint]) {
            self.points = points
            self.start = points.first ?? .zero
            self.end = points.last ?? .zero

            var tangents: [CGPoint] = []
            tangents.reserveCapacity(max(0, points.count - 1))
            var totalLength = 0.0

            if points.count >= 2 {
                for i in 0..<(points.count - 1) {
                    let dx = Double(points[i + 1].x - points[i].x)
                    let dy = Double(points[i + 1].y - points[i].y)
                    let segLen = hypot(dx, dy)
                    totalLength += segLen
                    if segLen > 1e-5 {
                        tangents.append(CGPoint(x: dx / segLen, y: dy / segLen))
                    } else {
                        tangents.append(.zero)
                    }
                }
            }

            self.tangents = tangents
            self.length = totalLength
        }
    }

    public struct KanjiTemplate: Sendable {
        public let entry: KanjiEntry
        public let strokes: [NormalizedStroke]
        public let dirVector: [Float]
        public let intensityVector: [Float]
        public let intensitySqNorm: Float
        public let centerRatio: Float
        public let isJoyo: Bool
        public let frequencyBonus: Double

        public init(
            entry: KanjiEntry,
            strokes: [NormalizedStroke],
            dirVector: [Float],
            intensityVector: [Float]
        ) {
            self.entry = entry
            self.strokes = strokes
            self.dirVector = dirVector
            self.intensityVector = intensityVector

            var sqSum: Float = 0
            intensityVector.withUnsafeBufferPointer { buf in
                if let ptr = buf.baseAddress {
                    vDSP_dotpr(ptr, 1, ptr, 1, &sqSum, vDSP_Length(intensityVector.count))
                }
            }
            self.intensitySqNorm = max(sqSum, 1e-4)
            self.centerRatio = KanjiHandwritingRecognizer.computeCenterRatio(intensityVector)
            self.isJoyo = entry.grade.map { (1...6).contains($0) || $0 == 8 } ?? false
            let freqRank = min(Double(entry.frequencyRank ?? 4500), 4500.0)
            self.frequencyBonus = (1.0 - freqRank / 4500.0) * 0.015
        }

        public init?(entry: KanjiEntry, samplesPerStroke: Int = KanjiHandwritingRecognizer.defaultSampleCount) {
            guard !entry.strokePaths.isEmpty,
                  KanjiHandwritingRecognizer.isValidKanjiLiteral(entry.literal) else {
                return nil
            }

            let rawPolylines = entry.strokePaths
                .map { SVGPathParser.sampleRawPolyline($0) }
                .filter { !$0.isEmpty }
            guard rawPolylines.count == entry.strokePaths.count else {
                return nil
            }

            let (normalized, dirVec, intVec) = KanjiHandwritingRecognizer.normalizeAndExtractFeatures(
                rawPolylines,
                samplesPerStroke: samplesPerStroke
            )
            guard !normalized.isEmpty else { return nil }

            self.init(entry: entry, strokes: normalized, dirVector: dirVec, intensityVector: intVec)
        }
    }

    /// Flat list of all valid Kanji templates (for stroke-count-independent directional + intensity matching).
    public let allTemplates: [KanjiTemplate]
    /// Templates indexed by exact stroke count (for fast stroke-geometry soft boost).
    public let templatesByStrokeCount: [Int: [KanjiTemplate]]
    private let templatesByLiteral: [String: KanjiTemplate]
    private let samplesPerStroke: Int

    public init(kanjiEntries: [KanjiEntry], samplesPerStroke: Int = KanjiHandwritingRecognizer.defaultSampleCount) {
        self.samplesPerStroke = max(4, samplesPerStroke)

        let built = Self.buildOrLoadTemplates(kanjiEntries: kanjiEntries, samplesPerStroke: self.samplesPerStroke)
        var buckets: [Int: [KanjiTemplate]] = [:]
        var byLit: [String: KanjiTemplate] = [:]
        byLit.reserveCapacity(built.count)

        for tmpl in built {
            buckets[tmpl.strokes.count, default: []].append(tmpl)
            byLit[tmpl.entry.literal] = tmpl
        }

        self.allTemplates = built
        self.templatesByStrokeCount = buckets
        self.templatesByLiteral = byLit
    }

    public static func load(
        from database: DictionaryDatabase,
        samplesPerStroke: Int = KanjiHandwritingRecognizer.defaultSampleCount
    ) async throws -> KanjiHandwritingRecognizer {
        try await Task.detached(priority: .userInitiated) {
            let entries = try await database.fetchAllKanjiWithStrokes()
            return KanjiHandwritingRecognizer(kanjiEntries: entries, samplesPerStroke: samplesPerStroke)
        }.value
    }

    /// Excludes `々` (U+3005), kana, and symbols; allows only true CJK Unified Ideographs.
    public static func isValidKanjiLiteral(_ literal: String) -> Bool {
        guard literal.count == 1, let scalar = literal.unicodeScalars.first else {
            return false
        }
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0x20000...0x2A6DF).contains(v)
    }

    /// Hybrid recognition fusing Apple Vision OCR (`ja-JP`), stroke-count-independent 4-channel directional +
    /// `24×24` intensity matching, and order-tolerant KanjiVG Bezier geometry via RRF.
    public func recognize(userStrokes: [[CGPoint]], limit: Int = 12) -> [KanjiEntry] {
        let validStrokes = userStrokes.filter { !$0.isEmpty }
        guard !validStrokes.isEmpty else { return [] }

        let normalizedPolylines = Self.normalizePolylines(validStrokes)
        let (normalizedUser, userDir, userInt) = Self.normalizeAndExtractFeatures(
            validStrokes,
            samplesPerStroke: samplesPerStroke
        )
        let userCount = normalizedUser.count
        guard userCount > 0 else { return [] }

        var rrfScores: [String: Double] = [:]
        rrfScores.reserveCapacity(128)
        let kRRF = 12.0

        // Signal 1: Apple Vision on-device Japanese OCR (completely immune to stroke order/count)
        let visionLiterals = Self.recognizeWithVision(normalizedPolylines: normalizedPolylines)
        for (rank, lit) in visionLiterals.enumerated() where templatesByLiteral[lit] != nil {
            rrfScores[lit, default: 0.0] += 1.55 / (kRRF + Double(rank + 1))
        }

        // Signal 2: 4-Channel 16×16×4 Directional Cosine + Crisp 24×24 Intensity Tanimoto across ALL templates
        var userIntSqNorm: Float = 0
        userInt.withUnsafeBufferPointer { buf in
            if let ptr = buf.baseAddress {
                vDSP_dotpr(ptr, 1, ptr, 1, &userIntSqNorm, vDSP_Length(Self.intensityLength))
            }
        }
        let uIntNorm = max(userIntSqNorm, 1e-4)
        let userCenterRatio = Self.computeCenterRatio(userInt)

        var featureRanked: [(literal: String, adjCombined: Double, sortScore: Double)] = []
        featureRanked.reserveCapacity(allTemplates.count)

        userDir.withUnsafeBufferPointer { uDirBuf in
            userInt.withUnsafeBufferPointer { uIntBuf in
                guard let uDirPtr = uDirBuf.baseAddress,
                      let uIntPtr = uIntBuf.baseAddress else { return }

                for tmpl in allTemplates {
                    var dirDot: Float = 0
                    tmpl.dirVector.withUnsafeBufferPointer { tDirBuf in
                        if let tDirPtr = tDirBuf.baseAddress {
                            vDSP_dotpr(uDirPtr, 1, tDirPtr, 1, &dirDot, vDSP_Length(Self.directionalLength))
                        }
                    }

                    var intDot: Float = 0
                    tmpl.intensityVector.withUnsafeBufferPointer { tIntBuf in
                        if let tIntPtr = tIntBuf.baseAddress {
                            vDSP_dotpr(uIntPtr, 1, tIntPtr, 1, &intDot, vDSP_Length(Self.intensityLength))
                        }
                    }

                    let dirCosine = Double(max(0.0, dirDot))
                    let intDenom = max(uIntNorm + tmpl.intensitySqNorm - intDot, 1e-4)
                    let intTanimoto = Double(max(0.0, intDot / intDenom))

                    let combined = 0.52 * dirCosine + 0.48 * intTanimoto
                    let strokeDiff = abs(tmpl.strokes.count - userCount)
                    let softStrokePenalty = Double(max(0, strokeDiff - 1)) * 0.014
                    let centerPenalty = Double(abs(userCenterRatio - tmpl.centerRatio)) * 0.35
                    let adjCombined = max(0.0, combined - softStrokePenalty - centerPenalty)
                    let commonBoost = (tmpl.isJoyo ? 0.115 : 0.0) + tmpl.frequencyBonus * 3.8
                    featureRanked.append((tmpl.entry.literal, adjCombined, adjCombined + commonBoost))
                }
            }
        }
        featureRanked.sort { $0.sortScore > $1.sortScore }

        for (rank, item) in featureRanked.prefix(80).enumerated() {
            rrfScores[item.literal, default: 0.0] += 1.25 / (kRRF + Double(rank + 1))
                + item.adjCombined * 0.22
        }

        // Signal 3: Order-tolerant KanjiVG Bezier stroke-geometry soft boost (never hard-excludes outside ±2)
        let strokeProbeCounts = Set([max(1, userCount - 2), max(1, userCount - 1), userCount, userCount + 1, userCount + 2])
        var geomRanked: [(literal: String, cost: Double, rawCost: Double, diff: Int)] = []
        geomRanked.reserveCapacity(512)

        for count in strokeProbeCounts {
            guard let bucket = templatesByStrokeCount[count] else { continue }
            let diff = abs(count - userCount)
            let softDiffPenalty = Double(diff) * 0.14

            for tmpl in bucket {
                let geomCost = Self.characterMatchCost(user: normalizedUser, template: tmpl.strokes)
                geomRanked.append((tmpl.entry.literal, geomCost + softDiffPenalty, geomCost, diff))
            }
        }
        geomRanked.sort { $0.cost < $1.cost }

        for (rank, item) in geomRanked.prefix(60).enumerated() {
            let quality = max(0.0, min(1.0, (0.58 - item.rawCost) / 0.40))
            guard quality > 0.0 else { continue }
            let exactBonus = (item.diff == 0) ? 0.048 : (item.diff == 1 ? 0.015 : 0.0)
            rrfScores[item.literal, default: 0.0] += (1.35 / (kRRF + Double(rank + 1)) + exactBonus) * quality
        }

        // Joyo & frequency tie-breaker across fused candidates
        var finalScored: [(score: Double, entry: KanjiEntry)] = []
        finalScored.reserveCapacity(rrfScores.count)

        for (lit, baseScore) in rrfScores {
            guard let tmpl = templatesByLiteral[lit] else { continue }
            let joyoBonus = tmpl.isJoyo ? 0.032 : 0.0
            finalScored.append((baseScore + joyoBonus + tmpl.frequencyBonus * 1.8, tmpl.entry))
        }

        return finalScored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.entry.literal < rhs.entry.literal
            }
            .prefix(limit)
            .map(\.entry)
    }

    /// Aspect-preserving normalization centered inside `[0, 1] × [0, 1]`, returning 16-point resampled strokes.
    public static func normalizeStrokes(
        _ strokes: [[CGPoint]],
        samplesPerStroke: Int = KanjiHandwritingRecognizer.defaultSampleCount
    ) -> [NormalizedStroke] {
        normalizeAndExtractFeatures(strokes, samplesPerStroke: samplesPerStroke).0
    }

    private static func normalizePolylines(_ strokes: [[CGPoint]]) -> [[CGPoint]] {
        let allPoints = strokes.flatMap { $0 }
        guard let first = allPoints.first else {
            return []
        }

        var minX = first.x
        var maxX = first.x
        var minY = first.y
        var maxY = first.y

        for p in allPoints {
            minX = min(minX, p.x)
            maxX = max(maxX, p.x)
            minY = min(minY, p.y)
            maxY = max(maxY, p.y)
        }

        let width = maxX - minX
        let height = maxY - minY
        // Smooth aspect-bounded normalization: 2D Kanji (ratio >= 0.45) fill [0, 1]² evenly
        // so slightly wider/taller drawings (like 口 vs 囗/団) align edge-to-edge, while
        // extreme 1D strokes (一, 丨) keep their centered line proportions.
        let spanX = max(width, height * 0.45, 1e-3)
        let spanY = max(height, width * 0.45, 1e-3)
        let normWidth = width / spanX
        let normHeight = height / spanY
        let offsetX = (1.0 - normWidth) * 0.5
        let offsetY = (1.0 - normHeight) * 0.5

        var normalizedPolylines: [[CGPoint]] = []
        normalizedPolylines.reserveCapacity(strokes.count)
        for stroke in strokes where !stroke.isEmpty {
            let norm = stroke.map { p in
                CGPoint(
                    x: (p.x - minX) / spanX + offsetX,
                    y: (p.y - minY) / spanY + offsetY
                )
            }
            normalizedPolylines.append(norm)
        }
        return normalizedPolylines
    }

    public static func normalizeAndExtractFeatures(
        _ strokes: [[CGPoint]],
        samplesPerStroke: Int = KanjiHandwritingRecognizer.defaultSampleCount
    ) -> ([NormalizedStroke], [Float], [Float]) {
        let normalizedPolylines = normalizePolylines(strokes)
        guard !normalizedPolylines.isEmpty else {
            return (
                [],
                Array(repeating: 0, count: directionalLength),
                Array(repeating: 0, count: intensityLength)
            )
        }

        var sampledStrokes: [NormalizedStroke] = []
        sampledStrokes.reserveCapacity(normalizedPolylines.count)
        for norm in normalizedPolylines {
            let resampled = SVGPathParser.resamplePolyline(norm, count: samplesPerStroke)
            sampledStrokes.append(NormalizedStroke(points: resampled))
        }

        let dirVec = buildDirectionalVector(normalizedPolylines)
        let intVec = buildIntensityVector(normalizedPolylines)
        return (sampledStrokes, dirVec, intVec)
    }

    // MARK: - Signal 1: Apple Vision On-Device OCR (Calibrated for Single Kanji)

    private static func recognizeWithVision(normalizedPolylines: [[CGPoint]]) -> [String] {
        autoreleasepool {
            let side = 256
            let padding: CGFloat = 44.0
            let drawSpan = CGFloat(side) - padding * 2.0

            guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(
                    data: nil,
                    width: side,
                    height: side,
                    bitsPerComponent: 8,
                    bytesPerRow: side * 4,
                    space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return []
            }

            ctx.setFillColor(CGColor(colorSpace: cs, components: [1, 1, 1, 1])!)
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))

            ctx.setStrokeColor(CGColor(colorSpace: cs, components: [0, 0, 0, 1])!)
            ctx.setLineWidth(11.5)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            for poly in normalizedPolylines where !poly.isEmpty {
                let pts = poly.map { p in
                    CGPoint(
                        x: padding + p.x * drawSpan,
                        y: CGFloat(side) - (padding + p.y * drawSpan)
                    )
                }
                ctx.beginPath()
                ctx.move(to: pts[0])
                for pt in pts.dropFirst() {
                    ctx.addLine(to: pt)
                }
                ctx.strokePath()
            }

            guard let cgImage = ctx.makeImage() else { return [] }

            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["ja-JP"]
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.minimumTextHeight = 0.25

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                return []
            }

            let katakanaToKanjiLookalike: [String: String] = [
                "ロ": "口", "□": "口", "■": "口",
                "エ": "工", "ニ": "二", "カ": "力",
                "タ": "夕", "ト": "卜", "ハ": "八"
            ]

            var seen = Set<String>()
            var literals: [String] = []
            guard let observations = request.results else { return [] }
            for obs in observations {
                for candidate in obs.topCandidates(10) {
                    for ch in candidate.string {
                        let raw = String(ch)
                        let mapped = katakanaToKanjiLookalike[raw] ?? raw
                        if isValidKanjiLiteral(mapped), seen.insert(mapped).inserted {
                            literals.append(mapped)
                        }
                    }
                }
            }
            return literals
        }
    }

    // MARK: - Signal 2A: 4-Channel 16×16×4 Directional Feature Map (sigma = 0.9, d² <= 4)

    private static func buildDirectionalVector(_ polylines: [[CGPoint]]) -> [Float] {
        let dim = directionalDimension
        let planeLen = directionalPlaneLength
        var rawPlanes = Array(repeating: Float(0), count: directionalLength)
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
                if angle < 0 { angle += .pi }
                if angle >= .pi { angle -= .pi }

                let binPos = Double(angle) / (Double.pi / 4.0)
                let b0 = Int(floor(binPos)) % directionalChannels
                let b1 = (b0 + 1) % directionalChannels
                let frac = Float(binPos - floor(binPos))
                let w0 = 1.0 - frac
                let w1 = frac

                let steps = max(2, min(24, Int(ceil(dist * 24.0))))
                for s in 0...steps {
                    let t = CGFloat(s) / CGFloat(steps)
                    splatDir(
                        nx: a.x + dx * t,
                        ny: a.y + dy * t,
                        bin0: b0,
                        bin1: b1,
                        w0: w0,
                        w1: w1
                    )
                }
            }
        }

        // Apply Gaussian blur (sigma = 1.15, d² <= 5) over active cells per orientation channel
        var output = Array(repeating: Float(0), count: directionalLength)
        for ch in 0..<directionalChannels {
            let offset = ch * planeLen
            for (ix, iy) in activeCoords[ch] {
                let baseVal = rawPlanes[offset + iy * dim + ix]
                for dy in -2...2 {
                    let yy = iy + dy
                    guard yy >= 0 && yy < dim else { continue }
                    for dx in -2...2 {
                        let xx = ix + dx
                        guard xx >= 0 && xx < dim else { continue }
                        let gWeight: Float
                        switch dx * dx + dy * dy {
                        case 0: gWeight = 1.0
                        case 1: gWeight = 0.6852
                        case 2: gWeight = 0.4695
                        case 4: gWeight = 0.2204
                        case 5: gWeight = 0.1510
                        default: continue
                        }
                        let idx = offset + yy * dim + xx
                        let v = baseVal * gWeight
                        if v > output[idx] { output[idx] = v }
                    }
                }
            }
        }

        // L2-normalize directional vector for fast vDSP_dotpr cosine matching
        var sqSum: Float = 0
        output.withUnsafeBufferPointer { buf in
            if let ptr = buf.baseAddress {
                vDSP_dotpr(ptr, 1, ptr, 1, &sqSum, vDSP_Length(directionalLength))
            }
        }
        let norm = sqrt(sqSum)
        if norm > 1e-5 {
            var invNorm = 1.0 / norm
            vDSP_vsmul(output, 1, &invNorm, &output, 1, vDSP_Length(directionalLength))
        }
        return output
    }

    // MARK: - Signal 2B: Crisp 24×24 Intensity Feature Map (sigma = 1.0, d² <= 4)

    private static func buildIntensityVector(_ polylines: [[CGPoint]]) -> [Float] {
        let dim = intensityDimension
        var binary = Array(repeating: false, count: intensityLength)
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

        var grid = Array(repeating: Float(0), count: intensityLength)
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
                    if weight > grid[idx] {
                        grid[idx] = weight
                    }
                }
            }
        }
        return grid
    }

    private static func computeCenterRatio(_ intensityVector: [Float]) -> Float {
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
                if inCenterY && (6..<18).contains(x) {
                    center += val
                }
            }
        }
        return total > 1e-4 ? (center / total) : 0
    }

    // MARK: - Signal 3: Order-Tolerant Stroke Geometry Scoring

    private static func characterMatchCost(
        user: [NormalizedStroke],
        template: [NormalizedStroke]
    ) -> Double {
        let uCount = user.count
        let tCount = template.count
        guard uCount > 0, tCount > 0 else { return 999.0 }

        var matrix = Array(repeating: Array(repeating: 0.0, count: tCount), count: uCount)
        for i in 0..<uCount {
            for j in 0..<tCount {
                matrix[i][j] = strokePairCost(user[i], template[j])
            }
        }

        let matchedCount = min(uCount, tCount)
        let orderedMean = bestOrderedMeanCost(matrix: matrix, uCount: uCount, tCount: tCount)

        if max(uCount, tCount) <= 16 {
            let assignmentMean = hungarianMinCost(matrix: matrix) / Double(matchedCount)
            return 0.45 * orderedMean + 0.55 * assignmentMean
        } else {
            return orderedMean
        }
    }

    private static func bestOrderedMeanCost(
        matrix: [[Double]],
        uCount: Int,
        tCount: Int
    ) -> Double {
        if uCount == tCount {
            var sum = 0.0
            for i in 0..<uCount { sum += matrix[i][i] }
            return sum / Double(uCount)
        }
        if abs(uCount - tCount) == 1 {
            if uCount < tCount {
                var best = Double.greatestFiniteMagnitude
                for skip in 0..<tCount {
                    var sum = 0.0
                    for i in 0..<uCount {
                        let j = (i < skip) ? i : (i + 1)
                        sum += matrix[i][j]
                    }
                    best = min(best, sum / Double(uCount))
                }
                return best
            } else {
                var best = Double.greatestFiniteMagnitude
                for skip in 0..<uCount {
                    var sum = 0.0
                    for j in 0..<tCount {
                        let i = (j < skip) ? j : (j + 1)
                        sum += matrix[i][j]
                    }
                    best = min(best, sum / Double(tCount))
                }
                return best
            }
        }
        var sum = 0.0
        let matched = min(uCount, tCount)
        for idx in 0..<matched {
            let i = min(uCount - 1, Int((Double(idx) / Double(max(1, matched))) * Double(uCount)))
            let j = min(tCount - 1, Int((Double(idx) / Double(max(1, matched))) * Double(tCount)))
            sum += matrix[i][j]
        }
        return sum / Double(max(1, matched))
    }

    private static func strokePairCost(_ u: NormalizedStroke, _ r: NormalizedStroke) -> Double {
        let n = min(u.points.count, r.points.count)
        guard n > 0 else { return 10.0 }

        var pointDistSum = 0.0
        for i in 0..<n {
            let dx = Double(u.points[i].x - r.points[i].x)
            let dy = Double(u.points[i].y - r.points[i].y)
            pointDistSum += hypot(dx, dy)
        }
        let meanPointDist = pointDistSum / Double(n)

        let startDist = hypot(Double(u.start.x - r.start.x), Double(u.start.y - r.start.y))
        let endDist = hypot(Double(u.end.x - r.end.x), Double(u.end.y - r.end.y))
        let anchorDist = (startDist + endDist) * 0.5

        let tCount = min(u.tangents.count, r.tangents.count)
        var tangentDissim = 0.0
        if tCount > 0 {
            var sum = 0.0
            for i in 0..<tCount {
                let ut = u.tangents[i]
                let rt = r.tangents[i]
                let dot = max(-1.0, min(1.0, Double(ut.x * rt.x + ut.y * rt.y)))
                sum += 0.5 * (1.0 - dot)
            }
            tangentDissim = sum / Double(tCount)
        }

        let maxLen = max(u.length, r.length, 0.05)
        let lengthDiff = abs(u.length - r.length) / maxLen

        return 0.50 * meanPointDist
            + 0.22 * anchorDist
            + 0.20 * tangentDissim
            + 0.08 * lengthDiff
    }

    private static func hungarianMinCost(matrix: [[Double]]) -> Double {
        let rows = matrix.count
        let cols = matrix.first?.count ?? 0
        guard rows > 0, cols > 0 else { return 0.0 }

        let transpose = rows > cols
        let n = min(rows, cols)
        let m = max(rows, cols)

        func costAt(_ i: Int, _ j: Int) -> Double {
            transpose ? matrix[j][i] : matrix[i][j]
        }

        var u = Array(repeating: 0.0, count: n + 1)
        var v = Array(repeating: 0.0, count: m + 1)
        var p = Array(repeating: 0, count: m + 1)
        var way = Array(repeating: 0, count: m + 1)

        for i in 1...n {
            p[0] = i
            var j0 = 0
            var minv = Array(repeating: Double.greatestFiniteMagnitude, count: m + 1)
            var used = Array(repeating: false, count: m + 1)

            repeat {
                used[j0] = true
                let i0 = p[j0]
                var delta = Double.greatestFiniteMagnitude
                var j1 = 0

                for j in 1...m where !used[j] {
                    let cur = costAt(i0 - 1, j - 1) - u[i0] - v[j]
                    if cur < minv[j] {
                        minv[j] = cur
                        way[j] = j0
                    }
                    if minv[j] < delta {
                        delta = minv[j]
                        j1 = j
                    }
                }

                for j in 0...m {
                    if used[j] {
                        u[p[j]] += delta
                        v[j] -= delta
                    } else {
                        minv[j] -= delta
                    }
                }
                j0 = j1
            } while p[j0] != 0

            repeat {
                let j1 = way[j0]
                p[j0] = p[j1]
                j0 = j1
            } while j0 != 0
        }

        return -v[0]
    }

    // MARK: - Background Binary Template Cache in Library/Caches (`templates_v10.bin`)

    private static var diskCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("KotoVN_Handwriting", isDirectory: true)
            .appendingPathComponent("templates_v10.bin")
    }

    private static let cacheMagic: [UInt8] = [0x4B, 0x56, 0x48, 0x57] // "KVHW"
    private static let cacheVersion: UInt32 = 10

    private static func buildOrLoadTemplates(
        kanjiEntries: [KanjiEntry],
        samplesPerStroke: Int
    ) -> [KanjiTemplate] {
        let validEntries = kanjiEntries.filter { !$0.strokePaths.isEmpty && isValidKanjiLiteral($0.literal) }
        let byID = Dictionary(uniqueKeysWithValues: validEntries.map { ($0.id, $0) })

        if samplesPerStroke == defaultSampleCount,
           let cacheURL = diskCacheURL,
           let data = try? Data(contentsOf: cacheURL),
           let restored = decodeBinaryCache(data: data, expectedEntryCount: validEntries.count, entriesByID: byID) {
            return restored
        }

        var built: [KanjiTemplate] = []
        built.reserveCapacity(validEntries.count)

        for entry in validEntries {
            guard let tmpl = KanjiTemplate(entry: entry, samplesPerStroke: samplesPerStroke) else {
                continue
            }
            built.append(tmpl)
        }

        if samplesPerStroke == defaultSampleCount, let cacheURL = diskCacheURL {
            let dir = cacheURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = encodeBinaryCache(templates: built, entryCount: validEntries.count)
            try? data.write(to: cacheURL, options: .atomic)
        }

        return built
    }

    private static func appendBinaryValue<T>(_ value: T, to data: inout Data) {
        var copy = value
        withUnsafeBytes(of: &copy) { ptr in
            data.append(contentsOf: ptr)
        }
    }

    private static func encodeBinaryCache(templates: [KanjiTemplate], entryCount: Int) -> Data {
        var data = Data()
        let perTemplateBytes = 10 + (directionalLength + intensityLength) * 4 + 8 * defaultSampleCount * 8
        data.reserveCapacity(16 + templates.count * perTemplateBytes)
        data.append(contentsOf: cacheMagic)
        appendBinaryValue(cacheVersion.littleEndian, to: &data)
        appendBinaryValue(UInt32(entryCount).littleEndian, to: &data)
        appendBinaryValue(UInt32(templates.count).littleEndian, to: &data)

        for tmpl in templates {
            appendBinaryValue(tmpl.entry.id.littleEndian, to: &data)
            appendBinaryValue(UInt16(tmpl.strokes.count).littleEndian, to: &data)
            for v in tmpl.dirVector {
                appendBinaryValue(v.bitPattern.littleEndian, to: &data)
            }
            for v in tmpl.intensityVector {
                appendBinaryValue(v.bitPattern.littleEndian, to: &data)
            }
            for stroke in tmpl.strokes {
                for pt in stroke.points {
                    appendBinaryValue(Float(pt.x).bitPattern.littleEndian, to: &data)
                    appendBinaryValue(Float(pt.y).bitPattern.littleEndian, to: &data)
                }
            }
        }
        return data
    }

    private static func decodeBinaryCache(
        data: Data,
        expectedEntryCount: Int,
        entriesByID: [Int64: KanjiEntry]
    ) -> [KanjiTemplate]? {
        guard data.count >= 16 else { return nil }
        return data.withUnsafeBytes { rawBuf -> [KanjiTemplate]? in
            guard let base = rawBuf.baseAddress else { return nil }
            let bytes = rawBuf.bindMemory(to: UInt8.self)
            guard bytes[0] == cacheMagic[0],
                  bytes[1] == cacheMagic[1],
                  bytes[2] == cacheMagic[2],
                  bytes[3] == cacheMagic[3] else {
                return nil
            }

            var offset = 4
            func readUInt16() -> UInt16? {
                guard offset + 2 <= data.count else { return nil }
                var val: UInt16 = 0
                _ = withUnsafeMutableBytes(of: &val) { memcpy($0.baseAddress!, base.advanced(by: offset), 2) }
                offset += 2
                return UInt16(littleEndian: val)
            }
            func readUInt32() -> UInt32? {
                guard offset + 4 <= data.count else { return nil }
                var val: UInt32 = 0
                _ = withUnsafeMutableBytes(of: &val) { memcpy($0.baseAddress!, base.advanced(by: offset), 4) }
                offset += 4
                return UInt32(littleEndian: val)
            }
            func readInt64() -> Int64? {
                guard offset + 8 <= data.count else { return nil }
                var val: Int64 = 0
                _ = withUnsafeMutableBytes(of: &val) { memcpy($0.baseAddress!, base.advanced(by: offset), 8) }
                offset += 8
                return Int64(littleEndian: val)
            }

            guard let ver = readUInt32(), ver == cacheVersion,
                  let eCount = readUInt32(), Int(eCount) == expectedEntryCount,
                  let recCountRaw = readUInt32() else {
                return nil
            }
            let recCount = Int(recCountRaw)
            var result: [KanjiTemplate] = []
            result.reserveCapacity(recCount)

            for _ in 0..<recCount {
                guard let id = readInt64(),
                      let scRaw = readUInt16() else { return nil }
                let sc = Int(scRaw)
                guard sc > 0, sc <= 64 else { return nil }

                var dirVec = [Float](repeating: 0, count: directionalLength)
                for i in 0..<directionalLength {
                    guard let bits = readUInt32() else { return nil }
                    dirVec[i] = Float(bitPattern: bits)
                }

                var intVec = [Float](repeating: 0, count: intensityLength)
                for i in 0..<intensityLength {
                    guard let bits = readUInt32() else { return nil }
                    intVec[i] = Float(bitPattern: bits)
                }

                var strokes: [NormalizedStroke] = []
                strokes.reserveCapacity(sc)
                for _ in 0..<sc {
                    var pts: [CGPoint] = []
                    pts.reserveCapacity(defaultSampleCount)
                    for _ in 0..<defaultSampleCount {
                        guard let xBits = readUInt32(),
                              let yBits = readUInt32() else { return nil }
                        let x = CGFloat(Float(bitPattern: xBits))
                        let y = CGFloat(Float(bitPattern: yBits))
                        pts.append(CGPoint(x: x, y: y))
                    }
                    strokes.append(NormalizedStroke(points: pts))
                }

                guard let entry = entriesByID[id] else { return nil }
                result.append(KanjiTemplate(entry: entry, strokes: strokes, dirVector: dirVec, intensityVector: intVec))
            }
            return result
        }
    }
}
