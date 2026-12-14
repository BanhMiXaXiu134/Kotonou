#!/usr/bin/env swift
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let rootDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconSetDir = rootDir.appendingPathComponent("KotoVN/Resources/Assets.xcassets/AppIcon.appiconset", isDirectory: true)

func makeContext(size: Int) -> CGContext {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: cs,
        bitmapInfo: bitmapInfo.rawValue
    )!
    ctx.interpolationQuality = .high
    return ctx
}

func rgba(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r, g, b, alpha])!
}

func drawSakuraPetal(in ctx: CGContext, center: CGPoint, scale: CGFloat, angleDeg: CGFloat, alpha: CGFloat) {
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: angleDeg * .pi / 180.0)
    ctx.scaleBy(x: scale, y: scale)

    let path = CGMutablePath()
    path.move(to: CGPoint(x: 0, y: -16))
    path.addCurve(to: CGPoint(x: 13, y: 8), control1: CGPoint(x: 13, y: -9), control2: CGPoint(x: 16, y: 1))
    path.addLine(to: CGPoint(x: 4, y: 14))
    path.addLine(to: CGPoint(x: 0, y: 9))
    path.addLine(to: CGPoint(x: -4, y: 14))
    path.addLine(to: CGPoint(x: -13, y: 8))
    path.addCurve(to: CGPoint(x: 0, y: -16), control1: CGPoint(x: -16, y: 1), control2: CGPoint(x: -13, y: -9))
    path.closeSubpath()

    ctx.addPath(path)
    ctx.setFillColor(rgba(0xFFD6E5, alpha: alpha))
    ctx.fillPath()

    ctx.addPath(path)
    ctx.setStrokeColor(rgba(0xFFF5F9, alpha: min(1.0, alpha + 0.25)))
    ctx.setLineWidth(1.5)
    ctx.strokePath()
    ctx.restoreGState()
}

func drawMasterIcon(size: Int = 1024) -> CGImage {
    let ctx = makeContext(size: size)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let s = CGFloat(size)

    // 1. Shinkai Dusk Diagonal Twilight Gradient (#10194A -> #284BC2 -> #D9468F)
    let skyColors = [rgba(0x10194A), rgba(0x284BC2), rgba(0x8842B8), rgba(0xD9468F)] as CFArray
    let skyLocs: [CGFloat] = [0.0, 0.45, 0.78, 1.0]
    let skyGrad = CGGradient(colorsSpace: cs, colors: skyColors, locations: skyLocs)!
    ctx.drawLinearGradient(
        skyGrad,
        start: CGPoint(x: s * 0.10, y: s * 0.96),
        end: CGPoint(x: s * 0.92, y: s * 0.04),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )

    // Warm Golden Rim Horizon Glow (#F59E0B) at lower-right/bottom
    let glowColors = [rgba(0xF59E0B, alpha: 0.44), rgba(0xF59E0B, alpha: 0.0)] as CFArray
    let glowGrad = CGGradient(colorsSpace: cs, colors: glowColors, locations: [0.0, 1.0])!
    ctx.drawRadialGradient(
        glowGrad,
        startCenter: CGPoint(x: s * 0.72, y: s * 0.14),
        startRadius: 0,
        endCenter: CGPoint(x: s * 0.72, y: s * 0.14),
        endRadius: s * 0.56,
        options: [.drawsBeforeStartLocation]
    )

    // Top-left atmospheric twilight bloom
    let skyBloomColors = [rgba(0x7BA7FF, alpha: 0.24), rgba(0x7BA7FF, alpha: 0.0)] as CFArray
    let skyBloomGrad = CGGradient(colorsSpace: cs, colors: skyBloomColors, locations: [0.0, 1.0])!
    ctx.drawRadialGradient(
        skyBloomGrad,
        startCenter: CGPoint(x: s * 0.25, y: s * 0.82),
        startRadius: 0,
        endCenter: CGPoint(x: s * 0.25, y: s * 0.82),
        endRadius: s * 0.55,
        options: [.drawsBeforeStartLocation]
    )

    // 2. Faint Golden Seigaiha Wave Motif at Bottom Edge
    ctx.saveGState()
    let waveStep = s * 0.14
    for row in 0..<3 {
        let cy = CGFloat(row) * waveStep * 0.48 + s * 0.02
        let xShift: CGFloat = (row % 2 == 0) ? 0 : waveStep * 0.5
        for col in -1..<9 {
            let cx = CGFloat(col) * waveStep + xShift
            for ring in 1...3 {
                let r = (waveStep * 0.52) * CGFloat(ring) / 3.0
                ctx.setStrokeColor(rgba(0xFFE5A3, alpha: 0.12 - CGFloat(row) * 0.025))
                ctx.setLineWidth(s * 0.0028)
                ctx.addArc(center: CGPoint(x: cx, y: cy), radius: r, startAngle: 0, endAngle: .pi, clockwise: false)
                ctx.strokePath()
            }
        }
    }
    ctx.restoreGState()

    // 3. Four Drifting Stylized Sakura Petals
    drawSakuraPetal(in: ctx, center: CGPoint(x: s * 0.19, y: s * 0.81), scale: s / 540.0, angleDeg: -24, alpha: 0.85)
    drawSakuraPetal(in: ctx, center: CGPoint(x: s * 0.81, y: s * 0.77), scale: s / 640.0, angleDeg: 35, alpha: 0.72)
    drawSakuraPetal(in: ctx, center: CGPoint(x: s * 0.16, y: s * 0.28), scale: s / 680.0, angleDeg: 48, alpha: 0.65)
    drawSakuraPetal(in: ctx, center: CGPoint(x: s * 0.84, y: s * 0.46), scale: s / 760.0, angleDeg: -38, alpha: 0.58)

    // 4. Centerpiece Brush Glyph 「言」 (HiraMinProN-W6, verified authentic Japanese font)
    let font = CTFontCreateWithName("HiraMinProN-W6" as CFString, s * 0.54, nil)
    let actualFontName = CTFontCopyPostScriptName(font) as String
    precondition(actualFontName.contains("HiraMinProN"), "Font fallback detected: \(actualFontName)")

    var uniChar: UniChar = 0x8A00 // 言
    var glyph: CGGlyph = 0
    CTFontGetGlyphsForCharacters(font, &uniChar, &glyph, 1)
    if let rawGlyphPath = CTFontCreatePathForGlyph(font, glyph, nil) {
        let bbox = rawGlyphPath.boundingBoxOfPath
        let targetCenter = CGPoint(x: s * 0.45, y: s * 0.54)
        var translate = CGAffineTransform(
            translationX: targetCenter.x - bbox.midX,
            y: targetCenter.y - bbox.midY
        )
        if let centeredPath = rawGlyphPath.copy(using: &translate) {
            // Soft floating drop shadow
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.018), blur: s * 0.045, color: rgba(0x060922, alpha: 0.55))
            ctx.addPath(centeredPath)
            ctx.setFillColor(rgba(0xFFFBF2))
            ctx.fillPath()
            ctx.restoreGState()

            // Crisp luminous cel rim highlight along top-left
            ctx.saveGState()
            ctx.addPath(centeredPath)
            ctx.setStrokeColor(rgba(0xFFFFFF, alpha: 0.55))
            ctx.setLineWidth(s * 0.004)
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    // 5. Tilted (-6 deg) Torii Vermilion Hanko Seal ("VN") in Lower-Right
    ctx.saveGState()
    let sealCenter = CGPoint(x: s * 0.77, y: s * 0.22)
    let sealSize = s * 0.215
    ctx.translateBy(x: sealCenter.x, y: sealCenter.y)
    ctx.rotate(by: -6.0 * .pi / 180.0)

    let sealRect = CGRect(x: -sealSize / 2, y: -sealSize / 2, width: sealSize, height: sealSize)
    let sealPath = CGPath(roundedRect: sealRect, cornerWidth: sealSize * 0.16, cornerHeight: sealSize * 0.16, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.025, color: rgba(0x060922, alpha: 0.45))
    ctx.addPath(sealPath)
    ctx.setFillColor(rgba(0xE03126))
    ctx.fillPath()
    ctx.restoreGState()

    // Crisp inner ivory seal border
    let innerRect = sealRect.insetBy(dx: sealSize * 0.075, dy: sealSize * 0.075)
    let innerPath = CGPath(roundedRect: innerRect, cornerWidth: sealSize * 0.10, cornerHeight: sealSize * 0.10, transform: nil)
    ctx.addPath(innerPath)
    ctx.setStrokeColor(rgba(0xFFFBF2, alpha: 0.90))
    ctx.setLineWidth(sealSize * 0.042)
    ctx.strokePath()

    // "VN" ivory stamp typography
    let vnFont = CTFontCreateWithName("AvenirNext-Heavy" as CFString, sealSize * 0.43, nil)
    let attrs: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): vnFont,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): rgba(0xFFFBF2)
    ]
    let attrStr = CFAttributedStringCreate(nil, "VN" as CFString, attrs as CFDictionary)!
    let line = CTLineCreateWithAttributedString(attrStr)
    let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    ctx.textPosition = CGPoint(x: -bounds.midX, y: -bounds.midY - bounds.minY * 0.12)
    CTLineDraw(line, ctx)
    ctx.restoreGState()

    return ctx.makeImage()!
}

func savePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "AppIconGen", code: 1)
    }
    CGImageDestinationAddImage(dest, image, nil)
    if !CGImageDestinationFinalize(dest) {
        throw NSError(domain: "AppIconGen", code: 2)
    }
}

func resize(_ master: CGImage, pixelSize: Int) -> CGImage {
    if pixelSize == master.width { return master }
    let ctx = makeContext(size: pixelSize)
    ctx.draw(master, in: CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
    return ctx.makeImage()!
}

let master = drawMasterIcon(size: 1024)
let slots: [(String, Int)] = [
    ("AppIcon.png", 1024),
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (filename, px) in slots {
    let outURL = iconSetDir.appendingPathComponent(filename)
    try savePNG(resize(master, pixelSize: px), to: outURL)
}
print("[ok] Generated \(slots.count) AppIcon assets into \(iconSetDir.path)")
