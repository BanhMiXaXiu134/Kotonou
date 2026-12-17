import Accelerate
import CoreGraphics
import CoreText
import Foundation
import Vision

/// Scores normalized user strokes against Kanji + Kana templates using Vision OCR,
/// Accelerate multi-scale directional & intensity grids, and 16-point resampled trajectory matching.
public enum HandwritingScorer {
    public static func sanitizeVisionString(_ raw: String, includeKana: Bool) -> String {
        var result = ""
        result.reserveCapacity(raw.count)
        for ch in raw {
            let s = String(ch)
            if includeKana {
                if HandwritingTemplateStore.isValidRecognitionLiteral(s) {
                    result.append(ch)
                } else if (ch == "ー" || ch == "々") && !result.isEmpty {
                    result.append(ch)
                }
            } else if HandwritingTemplateStore.isValidKanjiLiteral(s) {
                result.append(ch)
            }
        }
        return result
    }

    public static func scoreSingleCharacter(
        normalizedPolylines: [[CGPoint]],
        templates: [KanjiTemplate],
        indicesByStrokeCount: [Int: [Int]],
        templatesByLiteral: [String: KanjiTemplate],
        includeKana: Bool,
        limit: Int,
        strictStrokeCount: Bool
    ) -> [KanjiEntry] {
        let userCount = normalizedPolylines.count
        guard userCount > 0, !templates.isEmpty else { return [] }

        let userTrajectories = HandwritingPreprocessor.extractStrokeTrajectories(from: normalizedPolylines)
        let (userCoarseS, userCoarseU) = HandwritingPreprocessor.buildDirectionalPair(
            normalizedPolylines,
            dim: HandwritingPreprocessor.coarseDimension,
            sigma: 1.0
        )
        let (userFineS, userFineU) = HandwritingPreprocessor.buildDirectionalPair(
            normalizedPolylines,
            dim: HandwritingPreprocessor.fineDimension,
            sigma: 0.85
        )
        let userInt = HandwritingPreprocessor.buildIntensityVector(normalizedPolylines)

        var userIntSqNorm: Float = 0
        userInt.withUnsafeBufferPointer { buf in
            if let ptr = buf.baseAddress {
                vDSP_dotpr(ptr, 1, ptr, 1, &userIntSqNorm, vDSP_Length(HandwritingPreprocessor.intensityLength))
            }
        }
        let uIntNorm = max(userIntSqNorm, 1e-4)
        let userCenterRatio = HandwritingPreprocessor.computeCenterRatio(userInt)
        let userQuad = HandwritingPreprocessor.computeQuadrantDensity(userInt)

        var rrfScores: [String: Double] = [:]
        rrfScores.reserveCapacity(192)
        let kRRF = 12.0

        // Signal 1: Apple Vision OCR (`420×256` bracketed 「X」)
        let visionLiterals = recognizeSingleWithVision(
            normalizedPolylines: normalizedPolylines,
            includeKana: includeKana
        )
        for (rank, lit) in visionLiterals.enumerated() {
            guard let tmpl = templatesByLiteral[lit] else { continue }
            let visionStrokeDiff = abs(tmpl.strokeCount - userCount)
            if strictStrokeCount && visionStrokeDiff > 1 { continue }
            let visionWeight: Double
            if includeKana && tmpl.isKana && userCount <= 4 {
                // Printed-font Vision frequently misreads curved handwritten Kana; keep as a gentle supporting signal.
                visionWeight = 0.55
            } else if visionStrokeDiff == 0 || userCount <= 2 {
                visionWeight = 1.75
            } else {
                visionWeight = 1.15
            }
            rrfScores[lit, default: 0.0] += visionWeight / (kRRF + Double(rank + 1))
        }

        // Signal 2A + 3: Coarse screen
        var coarseCandidates: [(index: Int, coarseScore: Double)] = []
        coarseCandidates.reserveCapacity(templates.count)

        userCoarseS.withUnsafeBufferPointer { uCSBuf in
            userCoarseU.withUnsafeBufferPointer { uCUBuf in
                userInt.withUnsafeBufferPointer { uIntBuf in
                    guard let uCS = uCSBuf.baseAddress,
                          let uCU = uCUBuf.baseAddress,
                          let uInt = uIntBuf.baseAddress else { return }

                    for idx in 0..<templates.count {
                        let tmpl = templates[idx]
                        let strokeDiff = abs(tmpl.strokeCount - userCount)
                        if strictStrokeCount && strokeDiff > 1 { continue }

                        var csDot: Float = 0
                        tmpl.coarseSigned.withUnsafeBufferPointer { buf in
                            if let p = buf.baseAddress {
                                vDSP_dotpr(uCS, 1, p, 1, &csDot, vDSP_Length(HandwritingPreprocessor.coarseLength))
                            }
                        }

                        var cuDot: Float = 0
                        tmpl.coarseUnsigned.withUnsafeBufferPointer { buf in
                            if let p = buf.baseAddress {
                                vDSP_dotpr(uCU, 1, p, 1, &cuDot, vDSP_Length(HandwritingPreprocessor.coarseUnsignedLength))
                            }
                        }

                        var intDot: Float = 0
                        tmpl.intensityVector.withUnsafeBufferPointer { buf in
                            if let p = buf.baseAddress {
                                vDSP_dotpr(uInt, 1, p, 1, &intDot, vDSP_Length(HandwritingPreprocessor.intensityLength))
                            }
                        }

                        let dirBlend = 0.75 * Double(max(0, csDot)) + 0.25 * Double(max(0, cuDot))
                        let intDenom = max(uIntNorm + tmpl.intensitySqNorm - intDot, 1e-4)
                        let intTanimoto = Double(max(0, intDot / intDenom))

                        let quadDiff = Double(
                            abs(userQuad.0 - tmpl.quadrantDensity.0)
                            + abs(userQuad.1 - tmpl.quadrantDensity.1)
                            + abs(userQuad.2 - tmpl.quadrantDensity.2)
                            + abs(userQuad.3 - tmpl.quadrantDensity.3)
                        ) * 0.22
                        let centerPenalty = Double(abs(userCenterRatio - tmpl.centerRatio)) * 0.28
                        let softStrokePenalty = strictStrokeCount
                            ? Double(strokeDiff) * 0.08
                            : 0.030 * Double(strokeDiff) / Double(max(userCount, 3))

                        let commonBoost: Double
                        if tmpl.isSmallKana {
                            commonBoost = -0.18
                        } else {
                            commonBoost = ((tmpl.isJoyo || tmpl.isKana) ? 0.075 : 0.0) + tmpl.frequencyBonus * 0.65
                        }
                        let combined = 0.54 * dirBlend + 0.46 * intTanimoto - quadDiff - centerPenalty - softStrokePenalty
                        coarseCandidates.append((idx, combined + commonBoost))
                    }
                }
            }
        }
        coarseCandidates.sort { $0.coarseScore > $1.coarseScore }

        var shortlistIndices: [Int] = coarseCandidates.prefix(160).map(\.index)
        var inShortlist = Set(shortlistIndices)
        if !visionLiterals.isEmpty {
            let visionSet = Set(visionLiterals)
            for (idx, tmpl) in templates.enumerated() where visionSet.contains(tmpl.entry.literal) {
                if strictStrokeCount && abs(tmpl.strokeCount - userCount) > 1 { continue }
                if inShortlist.insert(idx).inserted {
                    shortlistIndices.append(idx)
                }
            }
        }

        // Signal 2B: Fine 16×16×8 check
        var fineBuffer = [Float](repeating: 0, count: HandwritingPreprocessor.fineLength)
        var fineUnsignedBuffer = [Float](repeating: 0, count: HandwritingPreprocessor.fineUnsignedLength)
        var fineRanked: [(index: Int, adjScore: Double, sortScore: Double)] = []
        fineRanked.reserveCapacity(shortlistIndices.count)

        userFineS.withUnsafeBufferPointer { uFSBuf in
            userFineU.withUnsafeBufferPointer { uFUBuf in
                userInt.withUnsafeBufferPointer { uIntBuf in
                    guard let uFS = uFSBuf.baseAddress,
                          let uFU = uFUBuf.baseAddress,
                          let uInt = uIntBuf.baseAddress else { return }

                    for idx in shortlistIndices {
                        let tmpl = templates[idx]
                        HandwritingPreprocessor.unpackAndNormalizeDirectional(
                            tmpl.fineQuantized,
                            signedOut: &fineBuffer,
                            unsignedOut: &fineUnsignedBuffer,
                            dim: HandwritingPreprocessor.fineDimension
                        )

                        var fsDot: Float = 0
                        fineBuffer.withUnsafeBufferPointer { buf in
                            if let p = buf.baseAddress {
                                vDSP_dotpr(uFS, 1, p, 1, &fsDot, vDSP_Length(HandwritingPreprocessor.fineLength))
                            }
                        }

                        var fuDot: Float = 0
                        fineUnsignedBuffer.withUnsafeBufferPointer { buf in
                            if let p = buf.baseAddress {
                                vDSP_dotpr(uFU, 1, p, 1, &fuDot, vDSP_Length(HandwritingPreprocessor.fineUnsignedLength))
                            }
                        }

                        var intDot: Float = 0
                        tmpl.intensityVector.withUnsafeBufferPointer { buf in
                            if let p = buf.baseAddress {
                                vDSP_dotpr(uInt, 1, p, 1, &intDot, vDSP_Length(HandwritingPreprocessor.intensityLength))
                            }
                        }

                        let fineDir = 0.75 * Double(max(0, fsDot)) + 0.25 * Double(max(0, fuDot))
                        let intDenom = max(uIntNorm + tmpl.intensitySqNorm - intDot, 1e-4)
                        let intTanimoto = Double(max(0, intDot / intDenom))

                        let quadDiff = Double(
                            abs(userQuad.0 - tmpl.quadrantDensity.0)
                            + abs(userQuad.1 - tmpl.quadrantDensity.1)
                            + abs(userQuad.2 - tmpl.quadrantDensity.2)
                            + abs(userQuad.3 - tmpl.quadrantDensity.3)
                        ) * 0.32
                        let centerPenalty = Double(abs(userCenterRatio - tmpl.centerRatio)) * 0.32
                        let strokeDiff = abs(tmpl.strokeCount - userCount)
                        let softStrokePenalty = strictStrokeCount
                            ? Double(strokeDiff) * 0.12
                            : 0.036 * Double(strokeDiff) / Double(max(userCount, 3))

                        let adj = max(0.0, 0.56 * fineDir + 0.44 * intTanimoto - quadDiff - centerPenalty - softStrokePenalty)
                        let boost: Double
                        if tmpl.isSmallKana {
                            boost = -0.18
                        } else {
                            boost = ((tmpl.isJoyo || tmpl.isKana) ? 0.075 : 0.0) + tmpl.frequencyBonus * 0.65
                        }
                        fineRanked.append((idx, adj, adj + boost))
                    }
                }
            }
        }
        fineRanked.sort { $0.sortScore > $1.sortScore }

        for (rank, item) in fineRanked.prefix(80).enumerated() {
            let tmpl = templates[item.index]
            let lit = tmpl.entry.literal
            let strokeDiff = abs(tmpl.strokeCount - userCount)
            let extremeMismatchFactor = (strokeDiff > max(2, userCount)) ? 0.40 : 1.0
            let fineMultiplier = ((tmpl.isKana && userCount <= 4) ? 0.85 : 1.0) * extremeMismatchFactor
            rrfScores[lit, default: 0.0] += (1.35 / (kRRF + Double(rank + 1)) + item.adjScore * 0.26) * fineMultiplier
        }

        // Signal 4: 16-Point Resampled Trajectory Scoring (Order-Aware Bonus + Hungarian Fallback)
        var geomPoolIndices = Set(fineRanked.prefix(160).map(\.index))
        let maxDiffForGeom = strictStrokeCount ? 1 : (userCount <= 6 ? 1 : 2)

        if includeKana {
            for (idx, tmpl) in templates.enumerated() where tmpl.isKana && abs(tmpl.strokeCount - userCount) <= 1 {
                geomPoolIndices.insert(idx)
            }
        }

        for c in max(1, userCount - maxDiffForGeom)...(userCount + maxDiffForGeom) {
            if let bucketIndices = indicesByStrokeCount[c], geomPoolIndices.count < 260 {
                for idx in bucketIndices where templates[idx].isJoyo || templates[idx].isKana {
                    geomPoolIndices.insert(idx)
                    if geomPoolIndices.count >= 260 { break }
                }
            }
        }

        var trajRanked: [(literal: String, cost: Double, rawCost: Double, diff: Int, isKana: Bool)] = []
        trajRanked.reserveCapacity(geomPoolIndices.count)

        for idx in geomPoolIndices {
            let tmpl = templates[idx]
            let diff = abs(tmpl.strokeCount - userCount)
            if strictStrokeCount && diff > 1 { continue }
            let rawCost = characterTrajectoryCost(user: userTrajectories, template: tmpl.trajectories)
            let diffPenalty = strictStrokeCount ? Double(diff) * 0.16 : Double(diff) * 0.085
            trajRanked.append((tmpl.entry.literal, rawCost + diffPenalty, rawCost, diff, tmpl.isKana))
        }
        trajRanked.sort { $0.cost < $1.cost }

        for (rank, item) in trajRanked.prefix(80).enumerated() {
            if includeKana && item.isKana {
                let quality = max(0.0, min(1.0, (0.68 - item.rawCost) / 0.45))
                guard quality > 0.0 else { continue }
                let exactBonus = (item.diff == 0) ? (strictStrokeCount ? 0.15 : 0.13) : (item.diff == 1 ? 0.015 : 0.0)
                rrfScores[item.literal, default: 0.0] += (2.45 / (10.0 + Double(rank + 1)) + exactBonus) * quality
            } else {
                let quality = max(0.0, min(1.0, (0.58 - item.rawCost) / 0.40))
                guard quality > 0.0 else { continue }
                let exactBonus = (item.diff == 0) ? (strictStrokeCount ? 0.13 : (userCount >= 3 ? 0.125 : 0.085)) : (item.diff == 1 ? 0.012 : 0.0)
                rrfScores[item.literal, default: 0.0] += (1.45 / (kRRF + Double(rank + 1)) + exactBonus) * quality
            }
        }

        // Signal 5: Hollow closed-box beginner match for 1-stroke 口 / ロ
        if !strictStrokeCount,
           userCount == 1,
           let poly = normalizedPolylines.first,
           poly.count >= 4,
           let first = poly.first,
           let last = poly.last,
           hypot(first.x - last.x, first.y - last.y) < 0.22,
           userCenterRatio < 0.32,
           min(min(userQuad.0, userQuad.1), min(userQuad.2, userQuad.3)) > 0.14 {
            if templatesByLiteral["口"] != nil {
                rrfScores["口", default: 0.0] += 0.22
            }
            if includeKana, templatesByLiteral["ロ"] != nil {
                rrfScores["ロ", default: 0.0] += 0.14
            }
        }

        var finalScored: [(score: Double, entry: KanjiEntry)] = []
        finalScored.reserveCapacity(rrfScores.count)

        for (lit, baseScore) in rrfScores {
            guard let tmpl = templatesByLiteral[lit] else { continue }
            let joyoBonus: Double
            if tmpl.isSmallKana {
                joyoBonus = -0.28
            } else if tmpl.isJoyo || tmpl.isKana {
                joyoBonus = 0.11
            } else {
                joyoBonus = 0.0
            }
            finalScored.append((baseScore + joyoBonus + tmpl.frequencyBonus * 0.65, tmpl.entry))
        }

        return finalScored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.entry.literal < rhs.entry.literal
            }
            .prefix(limit)
            .map(\.entry)
    }

    // MARK: - Apple Vision OCR (Single & Multi-Character)

    public static func recognizeSingleWithVision(
        normalizedPolylines: [[CGPoint]],
        includeKana: Bool
    ) -> [String] {
        autoreleasepool {
            let width = 420
            let height = 256
            let margin: CGFloat = 56.0
            let drawSpan = CGFloat(height) - margin * 2.0
            let originX = (CGFloat(width) - drawSpan) * 0.5

            guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(
                    data: nil,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return []
            }

            ctx.setFillColor(CGColor(colorSpace: cs, components: [1, 1, 1, 1])!)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

            let bracketFont = CTFontCreateWithName("HiraginoSans-W5" as CFString, drawSpan * 0.85, nil)
            let bracketAttrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): bracketFont,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(colorSpace: cs, components: [0, 0, 0, 1])!
            ]
            for (txt, xPos) in [("「", originX - drawSpan * 0.78), ("」", originX + drawSpan * 0.92)] {
                let attrStr = CFAttributedStringCreate(nil, txt as CFString, bracketAttrs as CFDictionary)!
                let line = CTLineCreateWithAttributedString(attrStr)
                ctx.textPosition = CGPoint(x: xPos, y: margin + drawSpan * 0.14)
                CTLineDraw(line, ctx)
            }

            ctx.setStrokeColor(CGColor(colorSpace: cs, components: [0, 0, 0, 1])!)
            ctx.setLineWidth(10.0)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            for poly in normalizedPolylines where !poly.isEmpty {
                let pts = poly.map { p in
                    CGPoint(x: originX + p.x * drawSpan, y: CGFloat(height) - (margin + p.y * drawSpan))
                }
                ctx.beginPath()
                ctx.move(to: pts[0])
                for pt in pts.dropFirst() { ctx.addLine(to: pt) }
                ctx.strokePath()
            }

            guard let cgImage = ctx.makeImage() else { return [] }

            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["ja-JP"]
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.minimumTextHeight = 0.0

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
            let kanjiToKatakanaLookalike: [String: String] = [
                "口": "ロ", "工": "エ", "二": "ニ",
                "力": "カ", "夕": "タ", "卜": "ト", "八": "ハ"
            ]

            var seen = Set<String>()
            var literals: [String] = []
            guard let observations = request.results else { return [] }
            for obs in observations {
                for candidate in obs.topCandidates(10) {
                    for ch in candidate.string {
                        if ch == "「" || ch == "」" || ch.isWhitespace || ch.isPunctuation { continue }
                        let raw = String(ch)
                        if includeKana {
                            let base = (raw == "□" || raw == "■") ? "口" : raw
                            if HandwritingTemplateStore.isValidRecognitionLiteral(base), seen.insert(base).inserted {
                                literals.append(base)
                            }
                            if let paired = katakanaToKanjiLookalike[base] ?? kanjiToKatakanaLookalike[base],
                               HandwritingTemplateStore.isValidRecognitionLiteral(paired),
                               seen.insert(paired).inserted {
                                literals.append(paired)
                            }
                        } else {
                            let mapped = katakanaToKanjiLookalike[raw] ?? raw
                            if HandwritingTemplateStore.isValidKanjiLiteral(mapped), seen.insert(mapped).inserted {
                                literals.append(mapped)
                            }
                        }
                    }
                }
            }
            return literals
        }
    }

    public static func recognizeSequenceWithVision(rawStrokes: [[CGPoint]]) -> [String] {
        autoreleasepool {
            let nonEmpty = rawStrokes.filter { !$0.isEmpty }
            guard !nonEmpty.isEmpty else { return [] }

            var minX = CGFloat.greatestFiniteMagnitude, maxX = -CGFloat.greatestFiniteMagnitude
            var minY = CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
            for s in nonEmpty {
                for p in s {
                    minX = min(minX, p.x); maxX = max(maxX, p.x)
                    minY = min(minY, p.y); maxY = max(maxY, p.y)
                }
            }

            let rawW = max(maxX - minX, 1.0)
            let rawH = max(maxY - minY, 1.0)
            let aspect = rawW / rawH

            let height = 256
            let margin: CGFloat = 46.0
            let drawH = CGFloat(height) - margin * 2.0
            let drawW = min(840.0, max(drawH, drawH * aspect))
            let width = Int((drawW + margin * 2.0).rounded())

            guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(
                    data: nil,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return []
            }

            ctx.setFillColor(CGColor(colorSpace: cs, components: [1, 1, 1, 1])!)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

            ctx.setStrokeColor(CGColor(colorSpace: cs, components: [0, 0, 0, 1])!)
            ctx.setLineWidth(9.5)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            for stroke in nonEmpty {
                ctx.beginPath()
                for (i, p) in stroke.enumerated() {
                    let nx = margin + ((p.x - minX) / rawW) * drawW
                    let ny = CGFloat(height) - (margin + ((p.y - minY) / rawH) * drawH)
                    if i == 0 { ctx.move(to: CGPoint(x: nx, y: ny)) }
                    else { ctx.addLine(to: CGPoint(x: nx, y: ny)) }
                }
                ctx.strokePath()
            }

            guard let cgImage = ctx.makeImage() else { return [] }

            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["ja-JP"]
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.minimumTextHeight = 0.0

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                return []
            }

            var seen = Set<String>()
            var strings: [String] = []
            for obs in request.results ?? [] {
                for cand in obs.topCandidates(8) {
                    let filtered = sanitizeVisionString(cand.string, includeKana: true)
                    if !filtered.isEmpty, seen.insert(filtered).inserted {
                        strings.append(filtered)
                    }
                }
            }
            return strings
        }
    }

    // MARK: - 16-Point Trajectory Distance & Order-Aware Matching

    public static func characterTrajectoryCost(
        user: [HandwritingPreprocessor.StrokeTrajectory],
        template: [HandwritingPreprocessor.StrokeTrajectory]
    ) -> Double {
        let uCount = user.count
        let tCount = template.count
        guard uCount > 0, tCount > 0 else { return 999.0 }

        var matrix = Array(repeating: Array(repeating: 0.0, count: tCount), count: uCount)
        for i in 0..<uCount {
            for j in 0..<tCount {
                matrix[i][j] = strokeTrajectoryCost(user: user[i], template: template[j])
            }
        }

        let minCount = min(uCount, tCount)
        let maxCount = max(uCount, tCount)
        let unmatchedCount = abs(uCount - tCount)
        let matchedSum: Double
        if maxCount <= 18 {
            matchedSum = hungarianMinCost(matrix: matrix)
        } else {
            matchedSum = bestOrderedMeanCost(matrix: matrix, uCount: uCount, tCount: tCount) * Double(minCount)
        }
        let hungarianCost = matchedSum / Double(max(1, minCount)) + 0.12 * Double(unmatchedCount) / Double(maxCount)

        if uCount == tCount {
            var orderedSum = 0.0
            for i in 0..<uCount {
                orderedSum += matrix[i][i]
            }
            let orderedStrokeCost = orderedSum / Double(uCount)

            var jumpCost = 0.0
            if uCount >= 2 {
                let inv127 = 1.0 / 127.0
                let n = HandwritingPreprocessor.StrokeTrajectory.pointCount
                var jumpSum = 0.0
                for i in 0..<(uCount - 1) {
                    let uCurr = user[i].data
                    let uNext = user[i + 1].data
                    let tCurr = template[i].data
                    let tNext = template[i + 1].data

                    let uJdx = Double(Int(uNext[0]) - Int(uCurr[n - 1])) * inv127
                    let uJdy = Double(Int(uNext[n]) - Int(uCurr[n * 2 - 1])) * inv127
                    let tJdx = Double(Int(tNext[0]) - Int(tCurr[n - 1])) * inv127
                    let tJdy = Double(Int(tNext[n]) - Int(tCurr[n * 2 - 1])) * inv127
                    jumpSum += hypot(uJdx - tJdx, uJdy - tJdy)
                }
                jumpCost = jumpSum / Double(uCount - 1)
            }

            let orderedTotal = 0.80 * orderedStrokeCost + 0.20 * jumpCost
            return min(hungarianCost + 0.03, 0.35 * hungarianCost + 0.65 * orderedTotal) + aspectPenalty(user: user, template: template)
        } else {
            return hungarianCost + 0.04 * Double(unmatchedCount) + aspectPenalty(user: user, template: template)
        }
    }

    private static func aspectPenalty(
        user: [HandwritingPreprocessor.StrokeTrajectory],
        template: [HandwritingPreprocessor.StrokeTrajectory]
    ) -> Double {
        let uAspect = trajectoryAspectRatio(user)
        let tAspect = trajectoryAspectRatio(template)
        let ratio = max(0.05, uAspect) / max(0.05, tAspect)
        return min(0.12, abs(log(ratio)) * 0.055)
    }

    private static func trajectoryAspectRatio(_ trajectories: [HandwritingPreprocessor.StrokeTrajectory]) -> Double {
        var minX = 1.0, maxX = 0.0, minY = 1.0, maxY = 0.0
        var hasPoint = false
        for traj in trajectories {
            for k in 0..<HandwritingPreprocessor.StrokeTrajectory.pointCount {
                let pt = traj.point(at: k)
                minX = min(minX, pt.x)
                maxX = max(maxX, pt.x)
                minY = min(minY, pt.y)
                maxY = max(maxY, pt.y)
                hasPoint = true
            }
        }
        guard hasPoint else { return 1.0 }
        return max(0.08, maxX - minX) / max(0.08, maxY - minY)
    }

    public static func strokeTrajectoryCost(
        user u: HandwritingPreprocessor.StrokeTrajectory,
        template t: HandwritingPreprocessor.StrokeTrajectory
    ) -> Double {
        let n = HandwritingPreprocessor.StrokeTrajectory.pointCount
        let inv127 = 1.0 / 127.0
        let ud = u.data
        let td = t.data

        var exactPosSum = 0.0
        var bandedPosSum = 0.0
        var tangentSum = 0.0

        for k in 0..<n {
            let ux = Double(ud[k]) * inv127
            let uy = Double(ud[n + k]) * inv127
            let tx = Double(td[k]) * inv127
            let ty = Double(td[n + k]) * inv127

            let dExact = hypot(ux - tx, uy - ty)
            exactPosSum += dExact

            var dBand = dExact
            if k > 0 {
                let bdx = ux - Double(td[k - 1]) * inv127
                let bdy = uy - Double(td[n + k - 1]) * inv127
                dBand = min(dBand, hypot(bdx, bdy))
            }
            if k + 1 < n {
                let fdx = ux - Double(td[k + 1]) * inv127
                let fdy = uy - Double(td[n + k + 1]) * inv127
                dBand = min(dBand, hypot(fdx, fdy))
            }
            bandedPosSum += dBand

            let udx = Double(ud[n * 2 + k]) * inv127
            let udy = Double(ud[n * 3 + k]) * inv127
            let tdx = Double(td[n * 2 + k]) * inv127
            let tdy = Double(td[n * 3 + k]) * inv127
            let dot = max(-1.0, min(1.0, udx * tdx + udy * tdy))
            tangentSum += 0.5 * (1.0 - dot)
        }

        let invN = 1.0 / Double(n)
        let posCost = 0.65 * (exactPosSum * invN) + 0.35 * (bandedPosSum * invN)
        let tangentCost = tangentSum * invN

        let dStart = hypot(Double(Int(ud[0]) - Int(td[0])) * inv127, Double(Int(ud[n]) - Int(td[n])) * inv127)
        let dEnd = hypot(Double(Int(ud[n - 1]) - Int(td[n - 1])) * inv127, Double(Int(ud[n * 2 - 1]) - Int(td[n * 2 - 1])) * inv127)
        let anchorCost = 0.5 * (dStart + dEnd)

        return 0.50 * posCost + 0.32 * tangentCost + 0.18 * anchorCost
    }

    private static func bestOrderedMeanCost(matrix: [[Double]], uCount: Int, tCount: Int) -> Double {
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
                        sum += matrix[i][(i < skip) ? i : (i + 1)]
                    }
                    best = min(best, sum / Double(uCount))
                }
                return best
            } else {
                var best = Double.greatestFiniteMagnitude
                for skip in 0..<uCount {
                    var sum = 0.0
                    for j in 0..<tCount {
                        sum += matrix[(j < skip) ? j : (j + 1)][j]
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

        var u = [Double](repeating: 0, count: n + 1)
        var v = [Double](repeating: 0, count: m + 1)
        var p = [Int](repeating: 0, count: m + 1)
        var way = [Int](repeating: 0, count: m + 1)

        for i in 1...n {
            p[0] = i
            var j0 = 0
            var minv = [Double](repeating: Double.greatestFiniteMagnitude, count: m + 1)
            var used = [Bool](repeating: false, count: m + 1)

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
}
