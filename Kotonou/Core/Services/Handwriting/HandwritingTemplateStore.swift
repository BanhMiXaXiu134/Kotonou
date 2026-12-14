import Accelerate
import CoreGraphics
import Foundation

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

public struct StrokeVector: Sendable {
    public let startX: Float
    public let startY: Float
    public let midX: Float
    public let midY: Float
    public let endX: Float
    public let endY: Float
    public let normalizedLength: Float
    public let unitDX: Float
    public let unitDY: Float
    public let curvature: Float

    public init(
        startX: Float,
        startY: Float,
        midX: Float,
        midY: Float,
        endX: Float,
        endY: Float,
        normalizedLength: Float,
        unitDX: Float,
        unitDY: Float,
        curvature: Float
    ) {
        self.startX = startX
        self.startY = startY
        self.midX = midX
        self.midY = midY
        self.endX = endX
        self.endY = endY
        self.normalizedLength = normalizedLength
        self.unitDX = unitDX
        self.unitDY = unitDY
        self.curvature = curvature
    }

    public init(polyline: [CGPoint]) {
        guard let first = polyline.first, let last = polyline.last else {
            self.init(startX: 0, startY: 0, midX: 0, midY: 0, endX: 0, endY: 0, normalizedLength: 0, unitDX: 0, unitDY: 0, curvature: 0)
            return
        }
        var arcLen: Double = 0
        if polyline.count >= 2 {
            for i in 0..<(polyline.count - 1) {
                arcLen += hypot(Double(polyline[i + 1].x - polyline[i].x), Double(polyline[i + 1].y - polyline[i].y))
            }
        }

        let midPoint: CGPoint
        if polyline.count == 1 || arcLen < 1e-5 {
            midPoint = first
        } else {
            let target = arcLen * 0.5
            var walked = 0.0
            var resolved = polyline[polyline.count / 2]
            for i in 0..<(polyline.count - 1) {
                let a = polyline[i]
                let b = polyline[i + 1]
                let seg = hypot(Double(b.x - a.x), Double(b.y - a.y))
                if walked + seg >= target, seg > 1e-6 {
                    let t = CGFloat((target - walked) / seg)
                    resolved = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                    break
                }
                walked += seg
            }
            midPoint = resolved
        }

        let dx = Double(last.x - first.x)
        let dy = Double(last.y - first.y)
        let chord = hypot(dx, dy)
        let udx = chord > 1e-5 ? Float(dx / chord) : 0
        let udy = chord > 1e-5 ? Float(dy / chord) : 0

        let signedCurv: Float
        if chord > 0.02 {
            let cross = Double(midPoint.x - first.x) * dy - Double(midPoint.y - first.y) * dx
            signedCurv = Float(max(-1.0, min(1.0, (cross / chord) / chord * 2.0)))
        } else {
            signedCurv = 0
        }

        self.init(
            startX: Float(first.x),
            startY: Float(first.y),
            midX: Float(midPoint.x),
            midY: Float(midPoint.y),
            endX: Float(last.x),
            endY: Float(last.y),
            normalizedLength: Float(min(2.0, arcLen)),
            unitDX: udx,
            unitDY: udy,
            curvature: signedCurv
        )
    }
}

public struct KanjiTemplate: Sendable {
    public let entry: KanjiEntry
    public let strokeCount: Int
    public let trajectories: [HandwritingPreprocessor.StrokeTrajectory]
    public let coarseSigned: [Float]      // 512
    public let coarseUnsigned: [Float]    // 256
    public let fineQuantized: [UInt8]     // 2,048
    public let intensityVector: [Float]   // 576
    public let intensitySqNorm: Float
    public let centerRatio: Float
    public let quadrantDensity: (Float, Float, Float, Float)
    public let isJoyo: Bool
    public let isKana: Bool
    public let isSmallKana: Bool
    public let frequencyBonus: Double

    public init(
        entry: KanjiEntry,
        trajectories: [HandwritingPreprocessor.StrokeTrajectory],
        coarseSigned: [Float],
        coarseUnsigned: [Float],
        fineQuantized: [UInt8],
        intensityVector: [Float]
    ) {
        self.entry = entry
        self.strokeCount = trajectories.count
        self.trajectories = trajectories
        self.coarseSigned = coarseSigned
        self.coarseUnsigned = coarseUnsigned
        self.fineQuantized = fineQuantized
        self.intensityVector = intensityVector

        var sqSum: Float = 0
        intensityVector.withUnsafeBufferPointer { buf in
            if let ptr = buf.baseAddress {
                vDSP_dotpr(ptr, 1, ptr, 1, &sqSum, vDSP_Length(intensityVector.count))
            }
        }
        self.intensitySqNorm = max(sqSum, 1e-4)
        self.centerRatio = HandwritingPreprocessor.computeCenterRatio(intensityVector)
        self.quadrantDensity = HandwritingPreprocessor.computeQuadrantDensity(intensityVector)
        self.isKana = entry.isKanaLiteral
        self.isSmallKana = HandwritingTemplateStore.smallKanaSet.contains(entry.literal)
        self.isJoyo = entry.grade.map { (1...6).contains($0) || $0 == 8 } ?? false
        let freqRank = min(Double(entry.frequencyRank ?? 4500), 4500.0)
        self.frequencyBonus = (1.0 - freqRank / 4500.0) * 0.015
    }

    public init?(entry: KanjiEntry) {
        guard !entry.strokePaths.isEmpty,
              HandwritingTemplateStore.isValidRecognitionLiteral(entry.literal) else {
            return nil
        }

        let rawPolylines = entry.strokePaths
            .map { SVGPathParser.sampleRawPolyline($0) }
            .filter { !$0.isEmpty }
        guard rawPolylines.count == entry.strokePaths.count else {
            return nil
        }

        let normPolys = HandwritingPreprocessor.normalizePolylines(rawPolylines)
        guard !normPolys.isEmpty else { return nil }

        let trajectories = HandwritingPreprocessor.extractStrokeTrajectories(from: normPolys)
        let (coarseS, coarseU) = HandwritingPreprocessor.buildDirectionalPair(
            normPolys,
            dim: HandwritingPreprocessor.coarseDimension,
            sigma: 1.0
        )
        let (fineS, _) = HandwritingPreprocessor.buildDirectionalPair(
            normPolys,
            dim: HandwritingPreprocessor.fineDimension,
            sigma: 0.85
        )
        let fineQ = HandwritingPreprocessor.quantizeToUInt8(fineS)
        let intVec = HandwritingPreprocessor.buildIntensityVector(normPolys)

        self.init(
            entry: entry,
            trajectories: trajectories,
            coarseSigned: coarseS,
            coarseUnsigned: coarseU,
            fineQuantized: fineQ,
            intensityVector: intVec
        )
    }
}

/// Manages `templates_v14.bin` LZFSE-compressed quantized storage (`< 12 MB` on disk) and purges legacy `templates_v*.bin` caches.
public enum HandwritingTemplateStore {
    public static let cacheVersion: UInt32 = 14
    private static let cacheMagic: [UInt8] = [0x4B, 0x56, 0x48, 0x57] // "KVHW"
    private static let cacheFilename = "templates_v14.bin"

    public static let smallKanaSet: Set<String> = Set([
        "ぁ", "ぃ", "ぅ", "ぇ", "ぉ", "っ", "ゃ", "ゅ", "ょ", "ゎ",
        "ァ", "ィ", "ゥ", "ェ", "ォ", "ッ", "ャ", "ュ", "ョ", "ヮ",
        "ヵ", "ヶ", "ゕ", "ゖ"
    ])

    public static var cacheDirectoryURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Kotonou_Handwriting", isDirectory: true)
    }

    public static var diskCacheURL: URL? {
        cacheDirectoryURL?.appendingPathComponent(cacheFilename)
    }

    public static func currentCacheByteSize() -> Int64 {
        guard let url = diskCacheURL,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64 else {
            return 0
        }
        return size
    }

    public static func purgeLegacyCaches() {
        guard let dir = cacheDirectoryURL,
              let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return
        }
        for url in items {
            let name = url.lastPathComponent
            if name.hasPrefix("templates_v") && name.hasSuffix(".bin") && name != cacheFilename {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    public static func isValidKanjiLiteral(_ literal: String) -> Bool {
        guard literal.count == 1, let scalar = literal.unicodeScalars.first else { return false }
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0xF900...0xFAFF).contains(v)
    }

    public static func isValidKanaLiteral(_ literal: String) -> Bool {
        guard literal.count == 1, let scalar = literal.unicodeScalars.first else { return false }
        let v = scalar.value
        return (0x3041...0x3096).contains(v) || (0x30A1...0x30FA).contains(v)
    }

    public static func isValidRecognitionLiteral(_ literal: String) -> Bool {
        isValidKanjiLiteral(literal) || isValidKanaLiteral(literal)
    }

    public static func buildOrLoadTemplates(kanjiEntries: [KanjiEntry], kanaEntries: [KanjiEntry]) -> [KanjiTemplate] {
        purgeLegacyCaches()

        let validKanji = kanjiEntries.filter { !$0.strokePaths.isEmpty && isValidKanjiLiteral($0.literal) }
        let validKana = kanaEntries.filter { !$0.strokePaths.isEmpty && isValidKanaLiteral($0.literal) }
        let allValid = validKanji + validKana
        let byID = Dictionary(uniqueKeysWithValues: allValid.map { ($0.id, $0) })

        if let cacheURL = diskCacheURL,
           let fileData = try? Data(contentsOf: cacheURL),
           let restored = decodeBinaryCache(fileData: fileData, expectedEntryCount: allValid.count, entriesByID: byID) {
            return restored
        }

        var built: [KanjiTemplate] = []
        built.reserveCapacity(allValid.count)
        for entry in allValid {
            if let tmpl = KanjiTemplate(entry: entry) {
                built.append(tmpl)
            }
        }

        if let cacheURL = diskCacheURL, let dir = cacheDirectoryURL {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let encoded = encodeBinaryCache(templates: built, entryCount: allValid.count) {
                try? encoded.write(to: cacheURL, options: .atomic)
            }
        }

        return built
    }

    private static func appendBinaryValue<T>(_ value: T, to data: inout Data) {
        var copy = value
        withUnsafeBytes(of: &copy) { ptr in
            data.append(contentsOf: ptr)
        }
    }

    private static func encodeBinaryCache(templates: [KanjiTemplate], entryCount: Int) -> Data? {
        let coarseLen = HandwritingPreprocessor.coarseLength
        let fineLen = HandwritingPreprocessor.fineLength
        let intLen = HandwritingPreprocessor.intensityLength

        let trajBytesPerStroke = HandwritingPreprocessor.StrokeTrajectory.pointCount * 2
        var payload = Data()
        let perTemplateApprox = 10 + coarseLen + fineLen + intLen + 8 * trajBytesPerStroke
        payload.reserveCapacity(8 + templates.count * perTemplateApprox)

        appendBinaryValue(UInt32(entryCount).littleEndian, to: &payload)
        appendBinaryValue(UInt32(templates.count).littleEndian, to: &payload)

        for tmpl in templates {
            appendBinaryValue(tmpl.entry.id.littleEndian, to: &payload)
            appendBinaryValue(UInt16(tmpl.strokeCount).littleEndian, to: &payload)

            payload.append(contentsOf: HandwritingPreprocessor.quantizeToUInt8(tmpl.coarseSigned))
            payload.append(contentsOf: tmpl.fineQuantized)
            let intU8 = tmpl.intensityVector.map { UInt8(max(0, min(255, ($0 * 255.0).rounded()))) }
            payload.append(contentsOf: intU8)

            for traj in tmpl.trajectories {
                traj.quantizedXYSlice.withUnsafeBytes { ptr in
                    payload.append(contentsOf: ptr)
                }
            }
        }

        guard let compressed = try? (payload as NSData).compressed(using: .lzfse) as Data else {
            return nil
        }

        var output = Data()
        output.reserveCapacity(8 + compressed.count)
        output.append(contentsOf: cacheMagic)
        appendBinaryValue(cacheVersion.littleEndian, to: &output)
        output.append(compressed)
        return output
    }

    private static func decodeBinaryCache(
        fileData: Data,
        expectedEntryCount: Int,
        entriesByID: [Int64: KanjiEntry]
    ) -> [KanjiTemplate]? {
        guard fileData.count >= 12 else { return nil }
        guard fileData[0] == cacheMagic[0],
              fileData[1] == cacheMagic[1],
              fileData[2] == cacheMagic[2],
              fileData[3] == cacheMagic[3] else {
            return nil
        }
        var verRaw: UInt32 = 0
        _ = withUnsafeMutableBytes(of: &verRaw) { dst in
            fileData.copyBytes(to: dst, from: 4..<8)
        }
        guard UInt32(littleEndian: verRaw) == cacheVersion else { return nil }

        let compressedSlice = fileData.subdata(in: 8..<fileData.count)
        guard let data = try? (compressedSlice as NSData).decompressed(using: .lzfse) as Data else {
            return nil
        }

        let coarseLen = HandwritingPreprocessor.coarseLength
        let coarseULen = HandwritingPreprocessor.coarseUnsignedLength
        let fineLen = HandwritingPreprocessor.fineLength
        let intLen = HandwritingPreprocessor.intensityLength

        return data.withUnsafeBytes { rawBuf -> [KanjiTemplate]? in
            guard let base = rawBuf.baseAddress else { return nil }
            let bytes = rawBuf.bindMemory(to: UInt8.self)
            var offset = 0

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

            guard let eCount = readUInt32(), Int(eCount) == expectedEntryCount,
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

                guard offset + coarseLen <= data.count else { return nil }
                let coarseSlice = Array(UnsafeBufferPointer(start: bytes.baseAddress!.advanced(by: offset), count: coarseLen))
                offset += coarseLen
                var coarseSigned = [Float](repeating: 0, count: coarseLen)
                var coarseUnsigned = [Float](repeating: 0, count: coarseULen)
                HandwritingPreprocessor.unpackAndNormalizeDirectional(
                    coarseSlice,
                    signedOut: &coarseSigned,
                    unsignedOut: &coarseUnsigned,
                    dim: HandwritingPreprocessor.coarseDimension
                )

                guard offset + fineLen <= data.count else { return nil }
                let fineQuantized = Array(UnsafeBufferPointer(start: bytes.baseAddress!.advanced(by: offset), count: fineLen))
                offset += fineLen

                guard offset + intLen <= data.count else { return nil }
                var intensityVec = [Float](repeating: 0, count: intLen)
                let intStart = bytes.baseAddress!.advanced(by: offset)
                vDSP_vfltu8(intStart, 1, &intensityVec, 1, vDSP_Length(intLen))
                var inv255: Float = 1.0 / 255.0
                vDSP_vsmul(intensityVec, 1, &inv255, &intensityVec, 1, vDSP_Length(intLen))
                offset += intLen

                let trajXYLen = HandwritingPreprocessor.StrokeTrajectory.pointCount * 2
                var trajectories: [HandwritingPreprocessor.StrokeTrajectory] = []
                trajectories.reserveCapacity(sc)
                for _ in 0..<sc {
                    guard offset + trajXYLen <= data.count else { return nil }
                    let rawPtr = rawBuf.baseAddress!.advanced(by: offset).assumingMemoryBound(to: Int8.self)
                    let qxy = Array(UnsafeBufferPointer(start: rawPtr, count: trajXYLen))
                    offset += trajXYLen
                    trajectories.append(HandwritingPreprocessor.StrokeTrajectory(quantizedXY: qxy))
                }

                guard let entry = entriesByID[id] else { return nil }
                result.append(KanjiTemplate(
                    entry: entry,
                    trajectories: trajectories,
                    coarseSigned: coarseSigned,
                    coarseUnsigned: coarseUnsigned,
                    fineQuantized: fineQuantized,
                    intensityVector: intensityVec
                ))
            }
            return result
        }
    }
}
