import CoreGraphics
import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

@Suite("CameraOCR Selection & Coordinate Mapping Tests")
struct CameraOCRSelectionTests {
    @Test("Filters noise and non-Japanese fragments when requireJapanese is true")
    func japaneseFiltering() {
        let raw = [
            OCRTextObservation(id: 0, text: "日本語", boundingBox: CGRect(x: 0.1, y: 0.8, width: 0.3, height: 0.1), tokens: ["日本語"]),
            OCRTextObservation(id: 1, text: "!!!", boundingBox: CGRect(x: 0.1, y: 0.6, width: 0.2, height: 0.1), tokens: []),
            OCRTextObservation(id: 2, text: "Menu", boundingBox: CGRect(x: 0.1, y: 0.4, width: 0.2, height: 0.1), tokens: ["Menu"]),
            OCRTextObservation(id: 3, text: "食べる", boundingBox: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1), tokens: ["食べる"])
        ]
        let jpOnly = OCRService.filterJapaneseBlocks(raw, requireJapanese: true)
        #expect(jpOnly.map(\.text) == ["日本語", "食べる"])

        let permissive = OCRService.filterJapaneseBlocks(raw, requireJapanese: false)
        #expect(permissive.map(\.text) == ["日本語", "Menu", "食べる"])
    }

    @Test("Sorts observations in reading order and assembles multi-block selection")
    func readingOrderAndMultiBlockAssembly() {
        let raw = [
            OCRTextObservation(id: 1, text: "です。", boundingBox: CGRect(x: 0.5, y: 0.4, width: 0.3, height: 0.08), tokens: []),
            OCRTextObservation(id: 2, text: "東京", boundingBox: CGRect(x: 0.1, y: 0.8, width: 0.3, height: 0.08), tokens: []),
            OCRTextObservation(id: 3, text: "駅", boundingBox: CGRect(x: 0.45, y: 0.8, width: 0.15, height: 0.08), tokens: []),
            OCRTextObservation(id: 4, text: "今日は", boundingBox: CGRect(x: 0.1, y: 0.4, width: 0.3, height: 0.08), tokens: [])
        ]
        let sorted = OCRService.sortInReadingOrder(raw)
        #expect(sorted.map(\.text) == ["東京", "駅", "今日は", "です。"])

        let assembled = OCRService.assembleSelectedText(from: raw, selectedIDs: [4, 2, 1])
        #expect(assembled == "東京\n今日は\nです。")
        #expect(OCRService.assembleSelectedText(from: raw, selectedIDs: []).isEmpty)
    }

    @Test("Maps Vision normalized bottom-left boxes into aspectFit and aspectFill view rects")
    func visionBoxMapping() {
        let box = CGRect(x: 0.0, y: 0.5, width: 0.5, height: 0.5) // top-left quadrant in Vision space
        let imageSize = CGSize(width: 1000, height: 1000)
        let containerSize = CGSize(width: 400, height: 800)

        let fitRect = OCRService.mapVisionBoxToViewRect(box, imageSize: imageSize, containerSize: containerSize, contentMode: .aspectFit)
        #expect(abs(fitRect.minX - 0) < 0.5)
        #expect(abs(fitRect.minY - 200) < 0.5)
        #expect(abs(fitRect.width - 200) < 0.5)
        #expect(abs(fitRect.height - 200) < 0.5)

        let fillRect = OCRService.mapVisionBoxToViewRect(box, imageSize: imageSize, containerSize: containerSize, contentMode: .aspectFill)
        #expect(abs(fillRect.minX - (-200)) < 0.5)
        #expect(abs(fillRect.minY - 0) < 0.5)
        #expect(abs(fillRect.width - 400) < 0.5)
        #expect(abs(fillRect.height - 400) < 0.5)
    }
}
