#!/usr/bin/env python3
"""
generate_app_icon.py
Generates a 1024x1024 Liquid Glass multiplatform AppIcon (`語` + vermilion accent)
and populates `Kotonou/Resources/Assets.xcassets/AppIcon.appiconset/`.
"""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
PROJECT_ROOT = SCRIPT_DIR.parent
ASSETS_DIR = PROJECT_ROOT / "Kotonou" / "Resources" / "Assets.xcassets"
ICONSET_DIR = ASSETS_DIR / "AppIcon.appiconset"

SWIFT_ICON_RENDERER = r"""
import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let outputPath = CommandLine.arguments[1]
let size = 1024
let width = CGFloat(size)
let height = CGFloat(size)

let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fatalError("Failed to create CGContext")
}

ctx.interpolationQuality = .high
ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)

// 1. Deep indigo-to-slate gradient backdrop
let bgColors = [
    CGColor(red: 0.11, green: 0.13, blue: 0.28, alpha: 1.0),
    CGColor(red: 0.15, green: 0.20, blue: 0.36, alpha: 1.0),
    CGColor(red: 0.08, green: 0.11, blue: 0.20, alpha: 1.0),
] as CFArray
if let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.52, 1.0]) {
    ctx.drawLinearGradient(
        bgGradient,
        start: CGPoint(x: 0, y: height),
        end: CGPoint(x: width, y: 0),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
}

// 2. Ambient cyan/indigo glow for Liquid Glass depth
let topGlowColors = [
    CGColor(red: 0.36, green: 0.54, blue: 0.98, alpha: 0.34),
    CGColor(red: 0.36, green: 0.54, blue: 0.98, alpha: 0.0),
] as CFArray
if let glow = CGGradient(colorsSpace: colorSpace, colors: topGlowColors, locations: [0.0, 1.0]) {
    ctx.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: width * 0.28, y: height * 0.78),
        startRadius: 20,
        endCenter: CGPoint(x: width * 0.28, y: height * 0.78),
        endRadius: width * 0.65,
        options: []
    )
}

// 3. Frosted Liquid Glass inner squircle card
let inset: CGFloat = 132
let cardRect = CGRect(x: inset, y: inset, width: width - inset * 2, height: height - inset * 2)
let cardRadius: CGFloat = 196
let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cardRadius, cornerHeight: cardRadius, transform: nil)

ctx.saveGState()
ctx.addPath(cardPath)
ctx.clip()

let glassColors = [
    CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.16),
    CGColor(red: 0.75, green: 0.85, blue: 1.0, alpha: 0.07),
] as CFArray
if let glassGrad = CGGradient(colorsSpace: colorSpace, colors: glassColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(
        glassGrad,
        start: CGPoint(x: cardRect.minX, y: cardRect.maxY),
        end: CGPoint(x: cardRect.maxX, y: cardRect.minY),
        options: []
    )
}
ctx.restoreGState()

// Specular top-leading glass rim highlight
ctx.saveGState()
ctx.addPath(cardPath)
ctx.setLineWidth(5.0)
ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.38))
ctx.strokePath()
ctx.restoreGState()

// 4. Vermilion accent seal dot (top-right inside glass card)
let dotDiameter: CGFloat = 68
let dotRect = CGRect(x: cardRect.maxX - 150, y: cardRect.maxY - 150, width: dotDiameter, height: dotDiameter)
ctx.saveGState()
ctx.setFillColor(CGColor(red: 0.90, green: 0.29, blue: 0.23, alpha: 0.95))
ctx.fillEllipse(in: dotRect)
ctx.setStrokeColor(CGColor(red: 1.0, green: 0.85, blue: 0.82, alpha: 0.55))
ctx.setLineWidth(2.5)
ctx.strokeEllipse(in: dotRect)
ctx.restoreGState()

// 5. Crisp Japanese glyph "語" centered inside the frosted card
let font = CTFontCreateWithName("HiraginoSans-W6" as CFString, 490, nil)
let attrs: [NSAttributedString.Key: Any] = [
    NSAttributedString.Key(kCTFontAttributeName as String): font,
    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0.97, green: 0.98, blue: 1.0, alpha: 0.96),
]
let attrStr = CFAttributedStringCreate(nil, "語" as CFString, attrs as CFDictionary)!
let line = CTLineCreateWithAttributedString(attrStr)
let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)

let textX = (width - bounds.width) / 2.0 - bounds.origin.x
let textY = (height - bounds.height) / 2.0 - bounds.origin.y
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 24, color: CGColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.35))
ctx.textPosition = CGPoint(x: textX, y: textY)
CTLineDraw(line, ctx)
ctx.restoreGState()

guard let cgImage = ctx.makeImage() else {
    fatalError("Failed to render CGImage")
}

let destURL = URL(fileURLWithPath: outputPath)
guard let dest = CGImageDestinationCreateWithURL(destURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
    fatalError("Failed to create CGImageDestination")
}
CGImageDestinationAddImage(dest, cgImage, nil)
if !CGImageDestinationFinalize(dest) {
    fatalError("Failed to write PNG")
}
"""


def main() -> int:
    ICONSET_DIR.mkdir(parents=True, exist_ok=True)
    master_png = ICONSET_DIR / "AppIcon.png"

    with tempfile.NamedTemporaryFile("w", suffix=".swift", delete=False, encoding="utf-8") as tmp:
        tmp.write(SWIFT_ICON_RENDERER)
        tmp_swift = Path(tmp.name)

    try:
        subprocess.run(
            ["swift", str(tmp_swift), str(master_png)],
            check=True,
        )
    finally:
        tmp_swift.unlink(missing_ok=True)

    # Generate macOS scaled icon variants from the 1024x1024 master PNG
    mac_slots = [
        ("16x16", "1x", 16, "icon_16x16.png"),
        ("16x16", "2x", 32, "icon_16x16@2x.png"),
        ("32x32", "1x", 32, "icon_32x32.png"),
        ("32x32", "2x", 64, "icon_32x32@2x.png"),
        ("128x128", "1x", 128, "icon_128x128.png"),
        ("128x128", "2x", 256, "icon_128x128@2x.png"),
        ("256x256", "1x", 256, "icon_256x256.png"),
        ("256x256", "2x", 512, "icon_256x256@2x.png"),
        ("512x512", "1x", 512, "icon_512x512.png"),
        ("512x512", "2x", 1024, "icon_512x512@2x.png"),
    ]

    images_json = [
        {
            "filename": "AppIcon.png",
            "idiom": "universal",
            "platform": "ios",
            "size": "1024x1024",
        }
    ]

    for size_str, scale_str, px, filename in mac_slots:
        out_path = ICONSET_DIR / filename
        subprocess.run(
            ["sips", "-z", str(px), str(px), str(master_png), "--out", str(out_path)],
            check=True,
            stdout=subprocess.DEVNULL,
        )
        images_json.append(
            {
                "filename": filename,
                "idiom": "mac",
                "scale": scale_str,
                "size": size_str,
            }
        )

    (ASSETS_DIR / "Contents.json").write_text(
        json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n",
        encoding="utf-8",
    )
    (ICONSET_DIR / "Contents.json").write_text(
        json.dumps(
            {
                "images": images_json,
                "info": {"author": "xcode", "version": 1},
            },
            indent=2,
        ) + "\n",
        encoding="utf-8",
    )

    print(f"Generated AppIcon set in {ICONSET_DIR} ({master_png.stat().st_size / 1024:.1f} KB master PNG)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
