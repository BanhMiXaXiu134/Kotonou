import Accelerate
import CoreGraphics
import CoreText
import Foundation
import Vision

/// Two-stage coarse-to-fine handwriting scorer targeting `< 25ms` end-to-end recognition on device.
/// - Stage 1 (Coarse Filter): stroke-count bucket pruning + precomputed aspect ratio delta + 4-point
///   coarse stroke signature L2 + fast Accelerate coarse directional/intensity dot products -> top 48 finalists.
/// - Stage 2 (Fine Matcher): 16-point trajectory L2 + tangent cosine + start/end anchors + Hungarian
///   bipartite stroke-order-tolerant fallback + fine 16×16×8 directional matching on finalists only.
/// Zero blocking Vision OCR calls run on the hot recognition path.
public enum HandwritingScorer {
    public static let stageOneFinalistLimit = 48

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
        templates: [PreparedKanjiTemplate],
        indicesByStrokeCount: [Int: [Int]],
        templatesByLiteral: [String: PreparedKanjiTemplate],
        includeKana: Bool,
        limit: Int,
        strictStrokeCount: Bool
    ) -> [KanjiEntry] {
        let userCount = normalizedPolylines.count
        guard userCount > 0, !templates.isEmpty, !Task.isCancelled else { return [] }

        let userTrajectories = HandwritingPreprocessor.extractStrokeTrajectories(from: normalizedPolylines)
        let userCoarseSigs = userTrajectories.map { HandwritingPreprocessor.CoarseStrokeSignature(trajectory: $0) }
        let userAspectRatio = HandwritingPreprocessor.computeAspectRatio(from: userTrajectories)

        let (userCoarseS, userCoarseU) = HandwritingPreprocessor.buildDirectionalPair(
            normalizedPolylines,
            dim: HandwritingPreprocessor.coarseDimension,
            sigma: 1.0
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

        guard !Task.isCancelled else { return [] }

        // MARK: Stage 1A — Ultra-Fast vDSP Bucket Screen (no signature matching on ~3,500 templates)

        let baseTolerance = strictStrokeCount ? 1 : (userCount <= 6 ? 1 : 2)
        let minStroke = max(1, userCount - baseTolerance)
        let maxStroke = userCount + baseTolerance
        // Beginner merged-stroke reachability (e.g. 1-stroke 口 [3], 2-stroke 日 [4])
        let extraBeginnerMax = (!strictStrokeCount && userCount <= 3) ? (userCount + 2) : maxStroke

        var exactStage1A: [(index: Int, baseScore: Double)] = []
        var otherStage1A: [(index: Int, baseScore: Double)] = []
        exactStage1A.reserveCapacity(128)
        otherStage1A.reserveCapacity(256)

        var checked = 0
        var didCancel = false

        userCoarseS.withUnsafeBufferPointer { uCSBuf in
            userCoarseU.withUnsafeBufferPointer { uCUBuf in
                userInt.withUnsafeBufferPointer { uIntBuf in
                    guard let uCS = uCSBuf.baseAddress,
                          let uCU = uCUBuf.baseAddress,
                          let uInt = uIntBuf.baseAddress else { return }

                    for sc in minStroke...extraBeginnerMax {
                        guard let bucket = indicesByStrokeCount[sc] else { continue }
                        let isExtraBeginnerBucket = sc > maxStroke
                        let strokeDiff = abs(sc - userCount)

                        for idx in bucket {
                            checked &+= 1
                            if (checked & 31) == 0 && Task.isCancelled {
                                didCancel = true
                                return
                            }

                            let tmpl = templates[idx]
                            if isExtraBeginnerBucket && !(tmpl.isJoyo || tmpl.isKana) {
                                continue
                            }

                            let ratio = max(0.05, userAspectRatio) / max(0.05, tmpl.aspectRatio)
                            let aspectPen = min(0.18, abs(log(ratio)) * 0.08)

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
                            let centerPen = Double(abs(userCenterRatio - tmpl.centerRatio)) * 0.24
                            let strokePen = strictStrokeCount
                                ? Double(strokeDiff) * 0.08
                                : 0.032 * Double(strokeDiff) / Double(max(userCount, 3))

                            let commonBoost: Double
                            if tmpl.isSmallKana {
                                commonBoost = -0.18
                            } else {
                                commonBoost = ((tmpl.isJoyo || tmpl.isKana) ? 0.08 : 0.0) + tmpl.frequencyBonus * 0.75
                            }

                            let baseScore = 0.42 * dirBlend
                                + 0.34 * intTanimoto
                                - aspectPen
                                - quadDiff
                                - centerPen
                                - strokePen
                                + commonBoost

                            if strokeDiff == 0 {
                                exactStage1A.append((idx, baseScore))
                            } else {
                                otherStage1A.append((idx, baseScore))
                            }
                        }
                    }
                }
            }
        }

        if didCancel || Task.isCancelled { return [] }

        exactStage1A.sort { $0.baseScore > $1.baseScore }
        otherStage1A.sort { $0.baseScore > $1.baseScore }

        // MARK: Stage 1B — 4-Point Coarse Signature Refinement (<= 128 -> top 48 finalists)

        var exactCandidates: [(index: Int, coarseScore: Double)] = []
        var otherCandidates: [(index: Int, coarseScore: Double)] = []
        let exactLimit = min(exactStage1A.count, 128)
        let otherLimit = min(otherStage1A.count, 96)
        exactCandidates.reserveCapacity(exactLimit)
        otherCandidates.reserveCapacity(otherLimit)

        for i in 0..<exactLimit {
            if (i & 15) == 0 && Task.isCancelled { return [] }
            let item = exactStage1A[i]
            let sigDist = coarseSignatureDistance(user: userCoarseSigs, template: templates[item.index].coarseSignatures)
            exactCandidates.append((item.index, item.baseScore - 0.55 * sigDist))
        }
        for i in 0..<otherLimit {
            if (i & 15) == 0 && Task.isCancelled { return [] }
            let item = otherStage1A[i]
            let sigDist = coarseSignatureDistance(user: userCoarseSigs, template: templates[item.index].coarseSignatures)
            otherCandidates.append((item.index, item.baseScore - 0.55 * sigDist))
        }

        exactCandidates.sort { $0.coarseScore > $1.coarseScore }
        otherCandidates.sort { $0.coarseScore > $1.coarseScore }

        // Build finalist set capped at 48 (retaining exact-stroke-count leaders + overall coarse leaders)
        var finalistIndices: [Int] = []
        finalistIndices.reserveCapacity(stageOneFinalistLimit)
        var seen = Set<Int>()
        seen.reserveCapacity(stageOneFinalistLimit + 4)

        let exactReserve = min(exactCandidates.count, 32)
        for i in 0..<exactReserve {
            let idx = exactCandidates[i].index
            if seen.insert(idx).inserted {
                finalistIndices.append(idx)
            }
        }

        var mergedRemainder = Array(exactCandidates.dropFirst(exactReserve).prefix(stageOneFinalistLimit))
        mergedRemainder.append(contentsOf: otherCandidates.prefix(stageOneFinalistLimit))
        mergedRemainder.sort { $0.coarseScore > $1.coarseScore }

        for item in mergedRemainder {
            if finalistIndices.count >= stageOneFinalistLimit { break }
            if seen.insert(item.index).inserted {
                finalistIndices.append(item.index)
            }
        }

        // Hollow closed-box beginner check for 1-stroke 口 / ロ
        let isHollowBox = !strictStrokeCount
            && userCount == 1
            && (normalizedPolylines.first.map { poly -> Bool in
                guard poly.count >= 4, let first = poly.first, let last = poly.last else { return false }
                return hypot(first.x - last.x, first.y - last.y) < 0.22
                    && userCenterRatio < 0.32
                    && min(min(userQuad.0, userQuad.1), min(userQuad.2, userQuad.3)) > 0.14
            } ?? false)

        guard !finalistIndices.isEmpty || isHollowBox else { return [] }

        // MARK: Stage 2A — Fine 16×16×8 Directional + Intensity on all <= 48 Finalists

        let (userFineS, userFineU) = HandwritingPreprocessor.buildDirectionalPair(
            normalizedPolylines,
            dim: HandwritingPreprocessor.fineDimension,
            sigma: 0.85
        )

        var fineBuffer = [Float](repeating: 0, count: HandwritingPreprocessor.fineLength)
        var fineUnsignedBuffer = [Float](repeating: 0, count: HandwritingPreprocessor.fineUnsignedLength)

        struct FineCandidate {
            let index: Int
            let literal: String
            let fineAdj: Double
            let fineSort: Double
            let strokeDiff: Int
            let isKana: Bool
        }

        var fineCandidates: [FineCandidate] = []
        fineCandidates.reserveCapacity(finalistIndices.count)

        userFineS.withUnsafeBufferPointer { uFSBuf in
            userFineU.withUnsafeBufferPointer { uFUBuf in
                userInt.withUnsafeBufferPointer { uIntBuf in
                    guard let uFS = uFSBuf.baseAddress,
                          let uFU = uFUBuf.baseAddress,
                          let uInt = uIntBuf.baseAddress else { return }

                    for idx in finalistIndices {
                        if Task.isCancelled {
                            didCancel = true
                            return
                        }
                        let tmpl = templates[idx]
                        let strokeDiff = abs(tmpl.strokeCount - userCount)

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
                        ) * 0.30
                        let centerPen = Double(abs(userCenterRatio - tmpl.centerRatio)) * 0.30
                        let softStrokePen = strictStrokeCount
                            ? Double(strokeDiff) * 0.12
                            : 0.036 * Double(strokeDiff) / Double(max(userCount, 3))

                        let fineAdj = max(0.0, 0.56 * fineDir + 0.44 * intTanimoto - quadDiff - centerPen - softStrokePen)
                        let boost: Double = tmpl.isSmallKana
                            ? -0.18
                            : (((tmpl.isJoyo || tmpl.isKana) ? 0.075 : 0.0) + tmpl.frequencyBonus * 0.65)

                        fineCandidates.append(FineCandidate(
                            index: idx,
                            literal: tmpl.entry.literal,
                            fineAdj: fineAdj,
                            fineSort: fineAdj + boost,
                            strokeDiff: strokeDiff,
                            isKana: tmpl.isKana
                        ))
                    }
                }
            }
        }

        if didCancel || Task.isCancelled { return [] }

        var rrfScores: [String: Double] = [:]
        rrfScores.reserveCapacity(fineCandidates.count + 2)
        let kRRF = 12.0

        let byFine = fineCandidates.sorted { $0.fineSort > $1.fineSort }
        for (rank, item) in byFine.enumerated() {
            let fineMultiplier = (item.isKana && userCount <= 4) ? 0.88 : 1.0
            rrfScores[item.literal, default: 0.0] += (1.40 / (kRRF + Double(rank + 1)) + item.fineAdj * 0.34) * fineMultiplier
        }

        // MARK: Stage 2B — Full 16-Point Trajectory + Full Hungarian on Top 24 Finalists

        let trajLimit = byFine.count
        var trajRanked: [(literal: String, trajCost: Double, trajRawCost: Double, strokeDiff: Int, isKana: Bool)] = []
        trajRanked.reserveCapacity(trajLimit)

        for i in 0..<trajLimit {
            if Task.isCancelled { return [] }
            let item = byFine[i]
            let tmpl = templates[item.index]
            let rawTraj = characterTrajectoryCost(
                user: userTrajectories,
                template: tmpl.trajectories,
                userAspect: userAspectRatio,
                templateAspect: tmpl.aspectRatio,
                userSigs: userCoarseSigs,
                templateSigs: tmpl.coarseSignatures
            )
            let diffPen = strictStrokeCount ? Double(item.strokeDiff) * 0.16 : Double(item.strokeDiff) * 0.085
            trajRanked.append((item.literal, rawTraj + diffPen, rawTraj, item.strokeDiff, item.isKana))
        }

        let byTraj = trajRanked.sorted { $0.trajCost < $1.trajCost }
        for (rank, item) in byTraj.enumerated() {
            if includeKana && item.isKana {
                let quality = max(0.0, min(1.0, (0.72 - item.trajRawCost) / 0.45))
                guard quality > 0.0 else { continue }
                let exactBonus = (item.strokeDiff == 0) ? (strictStrokeCount ? 0.16 : 0.14) : (item.strokeDiff == 1 ? 0.02 : 0.0)
                rrfScores[item.literal, default: 0.0] += (2.55 / (10.0 + Double(rank + 1)) + exactBonus) * quality
            } else {
                let quality = max(0.0, min(1.0, (0.64 - item.trajRawCost) / 0.42))
                guard quality > 0.0 else { continue }
                let exactBonus = (item.strokeDiff == 0) ? (strictStrokeCount ? 0.14 : (userCount >= 3 ? 0.13 : 0.09)) : (item.strokeDiff == 1 ? 0.015 : 0.0)
                rrfScores[item.literal, default: 0.0] += (1.65 / (kRRF + Double(rank + 1)) + exactBonus) * quality
            }
        }

        if isHollowBox {
            if templatesByLiteral["口"] != nil {
                rrfScores["口", default: 0.0] += 0.30
            }
            if includeKana, templatesByLiteral["ロ"] != nil {
                rrfScores["ロ", default: 0.0] += 0.20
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

    // MARK: - Stage 1 Fast 4-Point Coarse Signature Distance

    @inline(__always)
    private static func coarseSignatureDistance(
        user: [HandwritingPreprocessor.CoarseStrokeSignature],
        template: [HandwritingPreprocessor.CoarseStrokeSignature]
    ) -> Double {
        let uCount = user.count
        let tCount = template.count
        guard uCount > 0, tCount > 0 else { return 1.0 }

        if uCount == tCount {
            var orderedSum: Float = 0
            for i in 0..<uCount {
                orderedSum += user[i].distance(to: template[i])
            }
            let orderedMean = Double(orderedSum) / Double(uCount)
            if orderedMean < 0.14 || uCount == 1 {
                return orderedMean
            }
            let greedyMean = greedySignatureDistance(shorter: user, longer: template)
            return min(orderedMean, greedyMean + 0.03)
        }

        if uCount < tCount {
            return greedySignatureDistance(shorter: user, longer: template)
        } else {
            return greedySignatureDistance(shorter: template, longer: user)
        }
    }

    @inline(__always)
    private static func greedySignatureDistance(
        shorter: [HandwritingPreprocessor.CoarseStrokeSignature],
        longer: [HandwritingPreprocessor.CoarseStrokeSignature]
    ) -> Double {
        var total: Float = 0
        for s in shorter {
            var bestSq = Float.greatestFiniteMagnitude
            for l in longer {
                let dSq = s.squaredDistance(to: l)
                if dSq < bestSq { bestSq = dSq }
            }
            total += sqrtf(bestSq * 0.25)
        }
        return Double(total) / Double(shorter.count)
    }

    // MARK: - 16-Point Trajectory Distance & Order-Aware Matching (Stage 2)

    public static func characterTrajectoryCost(
        user: [HandwritingPreprocessor.StrokeTrajectory],
        template: [HandwritingPreprocessor.StrokeTrajectory],
        userAspect: Double? = nil,
        templateAspect: Double? = nil,
        userSigs: [HandwritingPreprocessor.CoarseStrokeSignature]? = nil,
        templateSigs: [HandwritingPreprocessor.CoarseStrokeSignature]? = nil
    ) -> Double {
        let uCount = user.count
        let tCount = template.count
        guard uCount > 0, tCount > 0 else { return 999.0 }

        let uA = userAspect ?? HandwritingPreprocessor.computeAspectRatio(from: user)
        let tA = templateAspect ?? HandwritingPreprocessor.computeAspectRatio(from: template)
        let ratio = max(0.05, uA) / max(0.05, tA)
        let aPenalty = min(0.12, abs(log(ratio)) * 0.055)

        let hasSigs = (userSigs?.count == uCount && templateSigs?.count == tCount)

        // Matching stroke count: cache diagonal once and blend exact ordered + Hungarian cost
        if uCount == tCount {
            var diag = [Double](repeating: 0.0, count: uCount)
            var orderedSum = 0.0
            for i in 0..<uCount {
                let d = strokeTrajectoryCost(user: user[i], template: template[i])
                diag[i] = d
                orderedSum += d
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
                    jumpSum += sqrt((uJdx - tJdx) * (uJdx - tJdx) + (uJdy - tJdy) * (uJdy - tJdy))
                }
                jumpCost = jumpSum / Double(uCount - 1)
            }

            let orderedTotal = 0.80 * orderedStrokeCost + 0.20 * jumpCost

            var matrix = Array(repeating: Array(repeating: 0.0, count: tCount), count: uCount)
            if hasSigs, let uSigs = userSigs, let tSigs = templateSigs {
                for i in 0..<uCount {
                    for j in 0..<tCount {
                        if i == j {
                            matrix[i][j] = diag[i]
                        } else {
                            let sq = uSigs[i].squaredDistance(to: tSigs[j])
                            if sq > 1.0 {
                                matrix[i][j] = Double(sqrtf(sq * 0.25)) + 0.22
                            } else {
                                matrix[i][j] = strokeTrajectoryCost(user: user[i], template: template[j])
                            }
                        }
                    }
                }
            } else {
                for i in 0..<uCount {
                    for j in 0..<tCount {
                        matrix[i][j] = (i == j) ? diag[i] : strokeTrajectoryCost(user: user[i], template: template[j])
                    }
                }
            }
            let matchedSum = (uCount <= 18)
                ? hungarianMinCost(matrix: matrix)
                : bestOrderedMeanCost(matrix: matrix, uCount: uCount, tCount: tCount) * Double(uCount)
            let hungarianCost = matchedSum / Double(max(1, uCount))
            return min(hungarianCost + 0.03, 0.35 * hungarianCost + 0.65 * orderedTotal) + aPenalty
        }

        // Different stroke count: run full bipartite matching with lossless off-diagonal pruning
        var matrix = Array(repeating: Array(repeating: 0.0, count: tCount), count: uCount)
        if hasSigs, let uSigs = userSigs, let tSigs = templateSigs {
            for i in 0..<uCount {
                for j in 0..<tCount {
                    let sq = uSigs[i].squaredDistance(to: tSigs[j])
                    if sq > 1.0 {
                        matrix[i][j] = Double(sqrtf(sq * 0.25)) + 0.22
                    } else {
                        matrix[i][j] = strokeTrajectoryCost(user: user[i], template: template[j])
                    }
                }
            }
        } else {
            for i in 0..<uCount {
                for j in 0..<tCount {
                    matrix[i][j] = strokeTrajectoryCost(user: user[i], template: template[j])
                }
            }
        }
        let minCount = min(uCount, tCount)
        let maxCount = max(uCount, tCount)
        let unmatchedCount = abs(uCount - tCount)
        let matchedSum = (maxCount <= 18)
            ? hungarianMinCost(matrix: matrix)
            : bestOrderedMeanCost(matrix: matrix, uCount: uCount, tCount: tCount) * Double(minCount)
        let hungarianCost = matchedSum / Double(max(1, minCount)) + 0.12 * Double(unmatchedCount) / Double(maxCount)
        return hungarianCost + 0.04 * Double(unmatchedCount) + aPenalty
    }

    public static func strokeTrajectoryCost(
        user u: HandwritingPreprocessor.StrokeTrajectory,
        template t: HandwritingPreprocessor.StrokeTrajectory
    ) -> Double {
        let n = HandwritingPreprocessor.StrokeTrajectory.pointCount
        let inv127: Float = 1.0 / 127.0

        return u.data.withUnsafeBufferPointer { uBuf in
            t.data.withUnsafeBufferPointer { tBuf in
                guard let ud = uBuf.baseAddress, let td = tBuf.baseAddress else { return 1.0 }

                var exactPosSum: Float = 0
                var bandedPosSum: Float = 0
                var tangentSum: Float = 0

                for k in 0..<n {
                    let ux = Float(ud[k]) * inv127
                    let uy = Float(ud[n + k]) * inv127
                    let tx = Float(td[k]) * inv127
                    let ty = Float(td[n + k]) * inv127

                    let ex = ux - tx
                    let ey = uy - ty
                    let dExactSq = ex * ex + ey * ey
                    exactPosSum += sqrtf(dExactSq)

                    var dBandSq = dExactSq
                    if k > 0 {
                        let bdx = ux - Float(td[k - 1]) * inv127
                        let bdy = uy - Float(td[n + k - 1]) * inv127
                        let bSq = bdx * bdx + bdy * bdy
                        if bSq < dBandSq { dBandSq = bSq }
                    }
                    if k + 1 < n {
                        let fdx = ux - Float(td[k + 1]) * inv127
                        let fdy = uy - Float(td[n + k + 1]) * inv127
                        let fSq = fdx * fdx + fdy * fdy
                        if fSq < dBandSq { dBandSq = fSq }
                    }
                    bandedPosSum += sqrtf(dBandSq)

                    let udx = Float(ud[n * 2 + k]) * inv127
                    let udy = Float(ud[n * 3 + k]) * inv127
                    let tdx = Float(td[n * 2 + k]) * inv127
                    let tdy = Float(td[n * 3 + k]) * inv127
                    let dot = max(-1.0, min(1.0, udx * tdx + udy * tdy))
                    tangentSum += 0.5 * (1.0 - dot)
                }

                let invN: Float = 1.0 / Float(n)
                let posCost = 0.65 * (exactPosSum * invN) + 0.35 * (bandedPosSum * invN)
                let tangentCost = tangentSum * invN

                let sx = Float(Int(ud[0]) - Int(td[0])) * inv127
                let sy = Float(Int(ud[n]) - Int(td[n])) * inv127
                let ex = Float(Int(ud[n - 1]) - Int(td[n - 1])) * inv127
                let ey = Float(Int(ud[n * 2 - 1]) - Int(td[n * 2 - 1])) * inv127
                let anchorCost = 0.5 * (sqrtf(sx * sx + sy * sy) + sqrtf(ex * ex + ey * ey))

                return Double(0.50 * posCost + 0.32 * tangentCost + 0.18 * anchorCost)
            }
        }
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
