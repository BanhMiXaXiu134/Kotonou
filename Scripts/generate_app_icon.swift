#!/usr/bin/env swift
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let rootDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconSetDir = rootDir.appendingPathComponent("Kotonou/Resources/Assets.xcassets/AppIcon.appiconset", isDirectory: true)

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

/// Flat geometric Nintendo / Atlus studio emblem:
/// Deep Ink Obsidian (#111319) ground, bold Cinnabar Vermilion (#E60012) architectural slice + corner notch,
/// crisp Warm Ivory (#FAF7F0) sculpted 「言」, and sharp inverted geometric 「能」 Hanko chop.
func drawMasterIcon(size: Int = 1024) -> CGImage {
    let ctx = makeContext(size: size)
    let s = CGFloat(size)

    // 1. Solid Deep Ink Obsidian (#111319) ground — zero gradients or muddy shadows
    ctx.setFillColor(rgba(0x111319))
    ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))

    // 2. Asymmetric architectural Cinnabar Vermilion (#E60012) graphic left blade & top-right geometric cut
    ctx.setFillColor(rgba(0xE60012))
    let leftBlade = CGRect(x: s * 0.0, y: s * 0.0, width: s * 0.095, height: s)
    ctx.fill(leftBlade)

    // Top-right geometric notch wedge (Atlus-inspired razor angular silhouette)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: s * 0.72, y: s))
    ctx.addLine(to: CGPoint(x: s, y: s))
    ctx.addLine(to: CGPoint(x: s, y: s * 0.76))
    ctx.addLine(to: CGPoint(x: s * 0.87, y: s * 0.76))
    ctx.closePath()
    ctx.fillPath()

    // 3. Monumental Sculpted 「言」 in flat Warm Ivory (#FAF7F0)
    let minchoFont = CTFontCreateWithName("HiraMinProN-W6" as CFString, s * 0.56, nil)
    let actualFontName = CTFontCopyPostScriptName(minchoFont) as String
    precondition(actualFontName.contains("HiraMinProN"), "Font fallback detected: \(actualFontName)")

    var uniChar: UniChar = 0x8A00 // 言
    var glyph: CGGlyph = 0
    CTFontGetGlyphsForCharacters(minchoFont, &uniChar, &glyph, 1)
    if let rawGlyphPath = CTFontCreatePathForGlyph(minchoFont, glyph, nil) {
        let bbox = rawGlyphPath.boundingBoxOfPath
        let targetCenter = CGPoint(x: s * 0.47, y: s * 0.53)
        var translate = CGAffineTransform(
            translationX: targetCenter.x - bbox.midX,
            y: targetCenter.y - bbox.midY
        )
        if let centeredPath = rawGlyphPath.copy(using: &translate) {
            ctx.addPath(centeredPath)
            ctx.setFillColor(rgba(0xFAF7F0))
            ctx.fillPath()
        }
    }

    // 4. Sharp Inverted Geometric 「能」 Hanko Chop in lower-right
    ctx.saveGState()
    let sealCenter = CGPoint(x: s * 0.775, y: s * 0.225)
    let sealSize = s * 0.245
    ctx.translateBy(x: sealCenter.x, y: sealCenter.y)
    ctx.rotate(by: -3.5 * .pi / 180.0)

    // Crisp flat Ink Obsidian backing halo so seal pops cleanly off 「言」 strokes
    let haloRect = CGRect(x: -sealSize / 2 - s * 0.016, y: -sealSize / 2 - s * 0.016, width: sealSize + s * 0.032, height: sealSize + s * 0.032)
    let haloPath = CGPath(roundedRect: haloRect, cornerWidth: sealSize * 0.16, cornerHeight: sealSize * 0.16, transform: nil)
    ctx.addPath(haloPath)
    ctx.setFillColor(rgba(0x111319))
    ctx.fillPath()

    let sealRect = CGRect(x: -sealSize / 2, y: -sealSize / 2, width: sealSize, height: sealSize)
    let sealPath = CGPath(roundedRect: sealRect, cornerWidth: sealSize * 0.14, cornerHeight: sealSize * 0.14, transform: nil)
    ctx.addPath(sealPath)
    ctx.setFillColor(rgba(0xE60012))
    ctx.fillPath()

    // Crisp inner Warm Ivory frame
    let innerRect = sealRect.insetBy(dx: sealSize * 0.085, dy: sealSize * 0.085)
    let innerPath = CGPath(roundedRect: innerRect, cornerWidth: sealSize * 0.08, cornerHeight: sealSize * 0.08, transform: nil)
    ctx.addPath(innerPath)
    ctx.setStrokeColor(rgba(0xFAF7F0))
    ctx.setLineWidth(sealSize * 0.048)
    ctx.strokePath()

    // Inverted Warm Ivory 「能」 glyph centered inside Hanko chop
    let sealFont = CTFontCreateWithName("HiraMinProN-W6" as CFString, sealSize * 0.56, nil)
    var nouChar: UniChar = 0x80FD // 能
    var nouGlyph: CGGlyph = 0
    CTFontGetGlyphsForCharacters(sealFont, &nouChar, &nouGlyph, 1)
    if let rawNouPath = CTFontCreatePathForGlyph(sealFont, nouGlyph, nil) {
        let nBox = rawNouPath.boundingBoxOfPath
        var nouTransform = CGAffineTransform(translationX: -nBox.midX, y: -nBox.midY)
        if let centeredNou = rawNouPath.copy(using: &nouTransform) {
            ctx.addPath(centeredNou)
            ctx.setFillColor(rgba(0xFAF7F0))
            ctx.fillPath()
        }
    }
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
print("[ok] Generated \(slots.count) Nintendo/Atlus Kotonou AppIcon assets into \(iconSetDir.path)")
