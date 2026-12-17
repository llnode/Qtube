#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Deterministic high-craft native vector renderer for Qtube's 6-series stacked-card icon suite
// (Zero 3D liquid glass, zero "Q" letter, 100% crisp CoreGraphics 2x-supersampled -> 512x512 RGBA PNG).

struct ColorStop {
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat
    let a: CGFloat
    init(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }
    var cg: CGColor {
        CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r/255.0, g/255.0, b/255.0, a])!
    }
    var ns: NSColor {
        NSColor(deviceRed: r/255.0, green: g/255.0, blue: b/255.0, alpha: a)
    }
}

enum IconShape {
    case pillow      // Group 01: Variant D — Classic organic YouTube pillow-curve stack
    case classic     // Group 02: Variant A — Crisp geometric top-left stack
    case tilted      // Group 03: Variant B — Dynamic -7.5 deg tilted fan stack
    case triple      // Group 04: Variant C — Symmetrical 3-layer vertical queue stack
    case satinGlow   // Group 05: Variant E — Qwitter-inspired soft ambient glow stack
}

struct IconPalette {
    let bgTop: ColorStop
    let bgBot: ColorStop
    let backTop: ColorStop
    let backBot: ColorStop
    let back2Top: ColorStop?
    let back2Bot: ColorStop?
    let frontTop: ColorStop
    let frontBot: ColorStop
    let playColor: ColorStop
    let shadowColor: ColorStop
    let auraColor: ColorStop?
    let bounceColor: ColorStop?
    let frontRimAlpha: CGFloat
    let transparentBg: Bool

    init(
        bgTop: ColorStop, bgBot: ColorStop,
        backTop: ColorStop, backBot: ColorStop,
        back2Top: ColorStop? = nil, back2Bot: ColorStop? = nil,
        frontTop: ColorStop, frontBot: ColorStop,
        playColor: ColorStop,
        shadowColor: ColorStop = ColorStop(0, 0, 0, 0.38),
        auraColor: ColorStop? = nil,
        bounceColor: ColorStop? = nil,
        frontRimAlpha: CGFloat = 0.0,
        transparentBg: Bool = false
    ) {
        self.bgTop = bgTop; self.bgBot = bgBot
        self.backTop = backTop; self.backBot = backBot
        self.back2Top = back2Top; self.back2Bot = back2Bot
        self.frontTop = frontTop; self.frontBot = frontBot
        self.playColor = playColor
        self.shadowColor = shadowColor
        self.auraColor = auraColor
        self.bounceColor = bounceColor
        self.frontRimAlpha = frontRimAlpha
        self.transparentBg = transparentBg
    }
}

struct IconSpec {
    let group: String
    let slot: String
    let zhName: String
    let badge: String
    let shape: IconShape
    let palette: IconPalette
}

func makeRoundedPlayTriangle(cx: CGFloat, cy: CGFloat, height: CGFloat, cornerRadius: CGFloat) -> CGPath {
    let width = height * 0.88
    let leftX = cx - width * 0.42
    let rightX = cx + width * 0.58
    let p1 = CGPoint(x: leftX, y: cy + height * 0.5)
    let p2 = CGPoint(x: rightX, y: cy)
    let p3 = CGPoint(x: leftX, y: cy - height * 0.5)

    let path = CGMutablePath()
    path.move(to: CGPoint(x: leftX, y: cy))
    path.addArc(tangent1End: p1, tangent2End: p2, radius: cornerRadius)
    path.addArc(tangent1End: p2, tangent2End: p3, radius: cornerRadius)
    path.addArc(tangent1End: p3, tangent2End: p1, radius: cornerRadius)
    path.closeSubpath()
    return path
}

// C-infinity smooth Lamé superellipse ("squircle pillow") matching YouTube's classic organic TV silhouette with zero tangent kinks.
func makeYouTubeScreen(rect: CGRect, exponent: CGFloat = 4.5) -> CGPath {
    let cx = rect.midX
    let cy = rect.midY
    let rx = rect.width * 0.515
    let ry = rect.height * 0.518
    let steps = 256
    let invN = 2.0 / exponent
    let path = CGMutablePath()
    for i in 0..<steps {
        let theta = (CGFloat(i) / CGFloat(steps)) * 2.0 * .pi
        let ct = cos(theta)
        let st = sin(theta)
        let x = cx + (ct >= 0 ? 1.0 : -1.0) * rx * pow(abs(ct), invN)
        let y = cy + (st >= 0 ? 1.0 : -1.0) * ry * pow(abs(st), invN)
        if i == 0 {
            path.move(to: CGPoint(x: x, y: y))
        } else {
            path.addLine(to: CGPoint(x: x, y: y))
        }
    }
    path.closeSubpath()
    return path
}

func fillGradientPath(_ cg: CGContext, path: CGPath, top: ColorStop, bot: ColorStop, start: CGPoint, end: CGPoint) {
    cg.saveGState()
    cg.addPath(path)
    cg.clip()
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [top.cg, bot.cg] as CFArray, locations: nil)!
    cg.drawLinearGradient(grad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    cg.restoreGState()
}

func drawCardIcon(cg: CGContext, S: CGFloat, shape: IconShape, pal: IconPalette, scaleMul: CGFloat = 1.0) {
    if !pal.transparentBg {
        let bgPath = CGPath(rect: CGRect(x: 0, y: 0, width: S, height: S), transform: nil)
        fillGradientPath(cg, path: bgPath, top: pal.bgTop, bot: pal.bgBot,
                         start: CGPoint(x: 0, y: S), end: CGPoint(x: S, y: 0))
    }

    if let aura = pal.auraColor {
        cg.saveGState()
        let clear = ColorStop(aura.r, aura.g, aura.b, 0.0)
        let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [aura.cg, clear.cg] as CFArray, locations: [0.0, 1.0])!
        cg.drawRadialGradient(grad,
                              startCenter: CGPoint(x: S * 0.52, y: S * 0.47), startRadius: S * 0.08 * scaleMul,
                              endCenter: CGPoint(x: S * 0.52, y: S * 0.47), endRadius: S * 0.47 * scaleMul, options: [])
        cg.restoreGState()
    }

    switch shape {
    case .pillow, .classic, .satinGlow:
        let isPillow = (shape == .pillow)
        let cardW = S * (isPillow ? 0.64 : 0.635) * scaleMul
        let cardH = S * (isPillow ? 0.45 : 0.455) * scaleMul
        let cr = S * (shape == .satinGlow ? 0.082 : 0.080) * scaleMul
        let shiftX = S * (shape == .satinGlow ? 0.064 : 0.062) * scaleMul
        let shiftY = S * (shape == .satinGlow ? 0.066 : 0.064) * scaleMul

        let backRect = CGRect(x: (S - cardW) / 2 - shiftX * 0.52, y: (S - cardH) / 2 + shiftY * 0.52, width: cardW, height: cardH)
        let backPath = isPillow
            ? makeYouTubeScreen(rect: backRect)
            : CGPath(roundedRect: backRect, cornerWidth: cr, cornerHeight: cr, transform: nil)

        fillGradientPath(cg, path: backPath, top: pal.backTop, bot: pal.backBot,
                         start: CGPoint(x: backRect.minX, y: backRect.maxY),
                         end: CGPoint(x: backRect.maxX, y: backRect.minY))

        if let bounce = pal.bounceColor {
            cg.saveGState()
            cg.addPath(backPath)
            cg.clip()
            let clear = ColorStop(bounce.r, bounce.g, bounce.b, 0.0)
            let bGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [bounce.cg, clear.cg] as CFArray, locations: [0.0, 1.0])!
            cg.drawRadialGradient(bGrad,
                                  startCenter: CGPoint(x: S * 0.53, y: S * 0.48), startRadius: S * 0.06 * scaleMul,
                                  endCenter: CGPoint(x: S * 0.53, y: S * 0.48), endRadius: S * 0.40 * scaleMul, options: [])
            cg.restoreGState()
        }

        let frontRect = CGRect(x: (S - cardW) / 2 + shiftX * 0.48, y: (S - cardH) / 2 - shiftY * 0.48, width: cardW, height: cardH)
        let frontPath = isPillow
            ? makeYouTubeScreen(rect: frontRect)
            : CGPath(roundedRect: frontRect, cornerWidth: cr, cornerHeight: cr, transform: nil)

        cg.saveGState()
        cg.setShadow(offset: CGSize(width: -S * 0.014 * scaleMul, height: S * 0.016 * scaleMul),
                     blur: S * (shape == .satinGlow ? 0.038 : 0.032) * scaleMul, color: pal.shadowColor.cg)
        cg.addPath(frontPath)
        cg.setFillColor(pal.frontTop.cg)
        cg.fillPath()
        cg.restoreGState()

        fillGradientPath(cg, path: frontPath, top: pal.frontTop, bot: pal.frontBot,
                         start: CGPoint(x: frontRect.minX, y: frontRect.maxY),
                         end: CGPoint(x: frontRect.maxX, y: frontRect.minY))

        if pal.frontRimAlpha > 0 {
            cg.saveGState()
            cg.addPath(frontPath)
            cg.clip()
            cg.setStrokeColor(ColorStop(255, 255, 255, pal.frontRimAlpha).cg)
            cg.setLineWidth(S * 0.004 * scaleMul)
            cg.addPath(frontPath)
            cg.strokePath()
            cg.restoreGState()
        }

        let tri = makeRoundedPlayTriangle(cx: frontRect.midX, cy: frontRect.midY, height: cardH * 0.46, cornerRadius: S * 0.025 * scaleMul)
        cg.saveGState()
        if shape == .satinGlow {
            cg.setShadow(offset: CGSize(width: 0, height: -S * 0.005 * scaleMul), blur: S * 0.014 * scaleMul, color: ColorStop(0, 0, 0, 0.28).cg)
        }
        cg.setFillColor(pal.playColor.cg)
        cg.addPath(tri)
        cg.fillPath()
        cg.restoreGState()

    case .tilted:
        let cardW = S * 0.645 * scaleMul
        let cardH = S * 0.46 * scaleMul
        let cr = S * 0.082 * scaleMul

        cg.saveGState()
        cg.translateBy(x: S * 0.485, y: S * 0.545)
        cg.rotate(by: -7.5 * .pi / 180.0)
        let backRect = CGRect(x: -cardW * 0.49, y: -cardH * 0.49, width: cardW * 0.98, height: cardH * 0.98)
        let backPath = CGPath(roundedRect: backRect, cornerWidth: cr, cornerHeight: cr, transform: nil)
        fillGradientPath(cg, path: backPath, top: pal.backTop, bot: pal.backBot,
                         start: CGPoint(x: backRect.minX, y: backRect.maxY),
                         end: CGPoint(x: backRect.maxX, y: backRect.minY))
        cg.restoreGState()

        let frontRect = CGRect(x: (S - cardW) / 2 + S * 0.012 * scaleMul, y: (S - cardH) / 2 - S * 0.036 * scaleMul, width: cardW, height: cardH)
        let frontPath = CGPath(roundedRect: frontRect, cornerWidth: cr, cornerHeight: cr, transform: nil)

        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: S * 0.016 * scaleMul), blur: S * 0.034 * scaleMul, color: pal.shadowColor.cg)
        cg.addPath(frontPath)
        cg.setFillColor(pal.frontTop.cg)
        cg.fillPath()
        cg.restoreGState()

        fillGradientPath(cg, path: frontPath, top: pal.frontTop, bot: pal.frontBot,
                         start: CGPoint(x: frontRect.minX, y: frontRect.maxY),
                         end: CGPoint(x: frontRect.maxX, y: frontRect.minY))

        let tri = makeRoundedPlayTriangle(cx: frontRect.midX, cy: frontRect.midY, height: cardH * 0.46, cornerRadius: S * 0.025 * scaleMul)
        cg.setFillColor(pal.playColor.cg)
        cg.addPath(tri)
        cg.fillPath()

    case .triple:
        let frontW = S * 0.70 * scaleMul
        let frontH = S * 0.485 * scaleMul
        let frontY = S * (0.5 - 0.295 * scaleMul)
        let cr = S * 0.086 * scaleMul

        let b2Top = pal.back2Top ?? ColorStop(155, 162, 176)
        let b2Bot = pal.back2Bot ?? ColorStop(112, 118, 132)

        let w3 = frontW * 0.72
        let h3 = frontH * 0.70
        let r3 = CGRect(x: (S - w3) / 2, y: frontY + frontH - h3 + S * 0.112 * scaleMul, width: w3, height: h3)
        let p3 = CGPath(roundedRect: r3, cornerWidth: cr * 0.78, cornerHeight: cr * 0.78, transform: nil)
        fillGradientPath(cg, path: p3, top: b2Top, bot: b2Bot,
                         start: CGPoint(x: r3.midX, y: r3.maxY), end: CGPoint(x: r3.midX, y: r3.minY))

        let w2 = frontW * 0.86
        let h2 = frontH * 0.84
        let r2 = CGRect(x: (S - w2) / 2, y: frontY + frontH - h2 + S * 0.056 * scaleMul, width: w2, height: h2)
        let p2 = CGPath(roundedRect: r2, cornerWidth: cr * 0.88, cornerHeight: cr * 0.88, transform: nil)
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: S * 0.012 * scaleMul), blur: S * 0.024 * scaleMul, color: ColorStop(0, 0, 0, 0.36).cg)
        cg.addPath(p2)
        cg.setFillColor(pal.backTop.cg)
        cg.fillPath()
        cg.restoreGState()
        fillGradientPath(cg, path: p2, top: pal.backTop, bot: pal.backBot,
                         start: CGPoint(x: r2.midX, y: r2.maxY), end: CGPoint(x: r2.midX, y: r2.minY))

        let r1 = CGRect(x: (S - frontW) / 2, y: frontY, width: frontW, height: frontH)
        let p1 = CGPath(roundedRect: r1, cornerWidth: cr, cornerHeight: cr, transform: nil)
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: S * 0.016 * scaleMul), blur: S * 0.032 * scaleMul, color: pal.shadowColor.cg)
        cg.addPath(p1)
        cg.setFillColor(pal.frontTop.cg)
        cg.fillPath()
        cg.restoreGState()
        fillGradientPath(cg, path: p1, top: pal.frontTop, bot: pal.frontBot,
                         start: CGPoint(x: r1.minX, y: r1.maxY), end: CGPoint(x: r1.maxX, y: r1.minY))

        let tri = makeRoundedPlayTriangle(cx: r1.midX, cy: r1.midY, height: frontH * 0.46, cornerRadius: S * 0.026 * scaleMul)
        cg.setFillColor(pal.playColor.cg)
        cg.addPath(tri)
        cg.fillPath()
    }
}

func renderIconPng(outSize: Int, path: String, shape: IconShape, pal: IconPalette, scaleMul: CGFloat = 1.0) {
    // 2x supersampling -> downscale with high-quality Lanczos/bicubic interpolation
    let hiSize = outSize * 2
    let hiRep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: hiSize, pixelsHigh: hiSize,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    let hiCtx = NSGraphicsContext(bitmapImageRep: hiRep)!
    hiCtx.imageInterpolation = .high
    NSGraphicsContext.current = hiCtx
    let cg = hiCtx.cgContext
    cg.setShouldAntialias(true)
    cg.setAllowsAntialiasing(true)
    drawCardIcon(cg: cg, S: CGFloat(hiSize), shape: shape, pal: pal, scaleMul: scaleMul)
    NSGraphicsContext.restoreGraphicsState()

    let outRep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: outSize, pixelsHigh: outSize,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    let outCtx = NSGraphicsContext(bitmapImageRep: outRep)!
    outCtx.imageInterpolation = .high
    NSGraphicsContext.current = outCtx
    let hiImg = NSImage(size: NSSize(width: hiSize, height: hiSize))
    hiImg.addRepresentation(hiRep)
    hiImg.draw(in: NSRect(x: 0, y: 0, width: outSize, height: outSize),
               from: NSRect(x: 0, y: 0, width: hiSize, height: hiSize),
               operation: .copy, fraction: 1.0)
    NSGraphicsContext.restoreGraphicsState()

    let data = outRep.representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: path))
}

// Shared core palettes
let BLK = ColorStop(0, 0, 0)
let WHT1 = ColorStop(255, 255, 255)
let WHT2 = ColorStop(235, 239, 247)
let RED1 = ColorStop(255, 34, 64)
let RED2 = ColorStop(220, 0, 38)

func darkClassicPal() -> IconPalette {
    IconPalette(bgTop: BLK, bgBot: BLK, backTop: WHT1, backBot: WHT2,
                back2Top: ColorStop(154, 161, 175), back2Bot: ColorStop(110, 117, 130),
                frontTop: RED1, frontBot: RED2, playColor: WHT1)
}
func fullCrimsonPal() -> IconPalette {
    IconPalette(bgTop: ColorStop(255, 34, 64), bgBot: ColorStop(210, 0, 36),
                backTop: ColorStop(255, 212, 220, 0.72), backBot: ColorStop(255, 194, 206, 0.58),
                back2Top: ColorStop(255, 214, 222, 0.44), back2Bot: ColorStop(255, 192, 204, 0.34),
                frontTop: WHT1, frontBot: ColorStop(244, 246, 250),
                playColor: ColorStop(234, 6, 42), shadowColor: ColorStop(110, 0, 18, 0.32))
}
func obsidianSilverPal() -> IconPalette {
    IconPalette(bgTop: BLK, bgBot: BLK,
                backTop: ColorStop(130, 136, 150), backBot: ColorStop(84, 90, 102),
                back2Top: ColorStop(86, 92, 104), back2Bot: ColorStop(56, 60, 70),
                frontTop: WHT1, frontBot: ColorStop(234, 238, 246),
                playColor: ColorStop(14, 15, 20), shadowColor: ColorStop(0, 0, 0, 0.45))
}
func glacierCobaltPal() -> IconPalette {
    IconPalette(bgTop: BLK, bgBot: BLK, backTop: WHT1, backBot: ColorStop(228, 238, 252),
                back2Top: ColorStop(132, 154, 186), back2Bot: ColorStop(92, 114, 146),
                frontTop: ColorStop(36, 138, 255), frontBot: ColorStop(10, 82, 224), playColor: WHT1)
}
func sunsetCoralPal() -> IconPalette {
    IconPalette(bgTop: BLK, bgBot: BLK, backTop: ColorStop(255, 251, 245), backBot: ColorStop(248, 234, 222),
                back2Top: ColorStop(186, 148, 132), back2Bot: ColorStop(138, 104, 92),
                frontTop: ColorStop(255, 118, 48), frontBot: ColorStop(255, 28, 86), playColor: WHT1)
}
func emeraldMintPal() -> IconPalette {
    IconPalette(bgTop: BLK, bgBot: BLK, backTop: ColorStop(244, 255, 251), backBot: ColorStop(222, 245, 238),
                back2Top: ColorStop(122, 166, 154), back2Bot: ColorStop(82, 124, 112),
                frontTop: ColorStop(22, 220, 148), frontBot: ColorStop(2, 154, 124), playColor: WHT1)
}

// Group 05 (Satin Glow — Qwitter sibling glow) palettes
func glowCrimsonPal() -> IconPalette {
    IconPalette(bgTop: BLK, bgBot: BLK, backTop: ColorStop(254, 254, 255), backBot: ColorStop(226, 232, 242),
                frontTop: ColorStop(255, 42, 74), frontBot: ColorStop(212, 0, 36), playColor: WHT1,
                shadowColor: ColorStop(45, 0, 12, 0.58),
                auraColor: ColorStop(255, 24, 58, 0.32), bounceColor: ColorStop(255, 20, 56, 0.36), frontRimAlpha: 0.24)
}
func glowCobaltPal() -> IconPalette {
    IconPalette(bgTop: BLK, bgBot: BLK, backTop: ColorStop(252, 254, 255), backBot: ColorStop(222, 234, 248),
                frontTop: ColorStop(42, 142, 255), frontBot: ColorStop(8, 76, 220), playColor: WHT1,
                shadowColor: ColorStop(0, 18, 56, 0.58),
                auraColor: ColorStop(26, 124, 255, 0.34), bounceColor: ColorStop(24, 116, 255, 0.38), frontRimAlpha: 0.24)
}
func glowAmberPal() -> IconPalette {
    IconPalette(bgTop: BLK, bgBot: BLK, backTop: ColorStop(255, 252, 246), backBot: ColorStop(242, 230, 212),
                frontTop: ColorStop(255, 166, 46), frontBot: ColorStop(242, 66, 44), playColor: WHT1,
                shadowColor: ColorStop(54, 18, 0, 0.56),
                auraColor: ColorStop(255, 134, 38, 0.30), bounceColor: ColorStop(255, 118, 36, 0.36), frontRimAlpha: 0.24)
}
func glowVioletPal() -> IconPalette {
    IconPalette(bgTop: BLK, bgBot: BLK, backTop: ColorStop(252, 250, 255), backBot: ColorStop(232, 224, 248),
                frontTop: ColorStop(144, 86, 255), frontBot: ColorStop(198, 42, 232), playColor: WHT1,
                shadowColor: ColorStop(34, 4, 56, 0.58),
                auraColor: ColorStop(158, 72, 255, 0.32), bounceColor: ColorStop(168, 66, 255, 0.38), frontRimAlpha: 0.24)
}
func glowEmeraldPal() -> IconPalette {
    IconPalette(bgTop: BLK, bgBot: BLK, backTop: ColorStop(246, 255, 252), backBot: ColorStop(220, 242, 236),
                frontTop: ColorStop(24, 224, 154), frontBot: ColorStop(0, 152, 128), playColor: WHT1,
                shadowColor: ColorStop(0, 42, 30, 0.56),
                auraColor: ColorStop(16, 212, 146, 0.30), bounceColor: ColorStop(12, 206, 142, 0.36), frontRimAlpha: 0.24)
}
func glowPearlPal() -> IconPalette {
    IconPalette(bgTop: BLK, bgBot: BLK, backTop: ColorStop(132, 138, 152), backBot: ColorStop(78, 84, 96),
                frontTop: ColorStop(255, 255, 255), frontBot: ColorStop(224, 230, 240), playColor: ColorStop(16, 18, 24),
                shadowColor: ColorStop(0, 0, 0, 0.60),
                auraColor: ColorStop(220, 230, 250, 0.26), bounceColor: ColorStop(255, 255, 255, 0.22), frontRimAlpha: 0.32)
}

// Group 06 (Light Minimalist Snow-White Series) palettes
let LBG1 = ColorStop(255, 255, 255)
let LBG2 = ColorStop(244, 246, 250)
let CHAR1 = ColorStop(46, 50, 62)
let CHAR2 = ColorStop(20, 22, 28)

func lightCrimsonPal() -> IconPalette {
    IconPalette(bgTop: LBG1, bgBot: LBG2, backTop: CHAR1, backBot: CHAR2,
                back2Top: ColorStop(164, 170, 184), back2Bot: ColorStop(126, 132, 146),
                frontTop: RED1, frontBot: RED2, playColor: WHT1, shadowColor: ColorStop(0, 0, 0, 0.24))
}
func lightCobaltPal() -> IconPalette {
    IconPalette(bgTop: LBG1, bgBot: LBG2, backTop: ColorStop(40, 52, 74), backBot: ColorStop(20, 28, 44),
                frontTop: ColorStop(34, 134, 255), frontBot: ColorStop(10, 82, 224), playColor: WHT1,
                shadowColor: ColorStop(0, 18, 48, 0.24))
}
func lightInkPal() -> IconPalette {
    IconPalette(bgTop: LBG1, bgBot: LBG2, backTop: ColorStop(196, 202, 214), backBot: ColorStop(160, 166, 180),
                frontTop: ColorStop(34, 37, 46), frontBot: ColorStop(12, 13, 18), playColor: WHT1,
                shadowColor: ColorStop(0, 0, 0, 0.22))
}

let specs: [IconSpec] = [
    // Group 01: Pillow Stack (Variant D — Default Signature Shape)
    IconSpec(group: "01", slot: "01", zhName: "经典黑红", badge: "招牌", shape: .pillow, palette: darkClassicPal()),
    IconSpec(group: "01", slot: "02", zhName: "满版绯红", badge: "满版", shape: .pillow, palette: fullCrimsonPal()),
    IconSpec(group: "01", slot: "03", zhName: "曜石银白", badge: "极简", shape: .pillow, palette: obsidianSilverPal()),
    IconSpec(group: "01", slot: "04", zhName: "冰川钴蓝", badge: "单色", shape: .pillow, palette: glacierCobaltPal()),
    IconSpec(group: "01", slot: "05", zhName: "落日珊瑚", badge: "双色", shape: .pillow, palette: sunsetCoralPal()),
    IconSpec(group: "01", slot: "06", zhName: "翡翠青碧", badge: "双色", shape: .pillow, palette: emeraldMintPal()),

    // Group 02: Classic Top-Left Stack (Variant A)
    IconSpec(group: "02", slot: "01", zhName: "经典黑红", badge: "招牌", shape: .classic, palette: darkClassicPal()),
    IconSpec(group: "02", slot: "02", zhName: "满版绯红", badge: "满版", shape: .classic, palette: fullCrimsonPal()),
    IconSpec(group: "02", slot: "03", zhName: "曜石银白", badge: "极简", shape: .classic, palette: obsidianSilverPal()),
    IconSpec(group: "02", slot: "04", zhName: "冰川钴蓝", badge: "单色", shape: .classic, palette: glacierCobaltPal()),
    IconSpec(group: "02", slot: "05", zhName: "落日珊瑚", badge: "双色", shape: .classic, palette: sunsetCoralPal()),
    IconSpec(group: "02", slot: "06", zhName: "翡翠青碧", badge: "双色", shape: .classic, palette: emeraldMintPal()),

    // Group 03: Tilted Fan Deck (Variant B)
    IconSpec(group: "03", slot: "01", zhName: "经典黑红", badge: "招牌", shape: .tilted, palette: darkClassicPal()),
    IconSpec(group: "03", slot: "02", zhName: "满版绯红", badge: "满版", shape: .tilted, palette: fullCrimsonPal()),
    IconSpec(group: "03", slot: "03", zhName: "曜石银白", badge: "极简", shape: .tilted, palette: obsidianSilverPal()),
    IconSpec(group: "03", slot: "04", zhName: "冰川钴蓝", badge: "单色", shape: .tilted, palette: glacierCobaltPal()),
    IconSpec(group: "03", slot: "05", zhName: "落日珊瑚", badge: "双色", shape: .tilted, palette: sunsetCoralPal()),
    IconSpec(group: "03", slot: "06", zhName: "翡翠青碧", badge: "双色", shape: .tilted, palette: emeraldMintPal()),

    // Group 04: Triple Queue Stack (Variant C)
    IconSpec(group: "04", slot: "01", zhName: "经典黑红", badge: "招牌", shape: .triple, palette: darkClassicPal()),
    IconSpec(group: "04", slot: "02", zhName: "满版绯红", badge: "满版", shape: .triple, palette: fullCrimsonPal()),
    IconSpec(group: "04", slot: "03", zhName: "曜石银白", badge: "极简", shape: .triple, palette: obsidianSilverPal()),
    IconSpec(group: "04", slot: "04", zhName: "冰川钴蓝", badge: "单色", shape: .triple, palette: glacierCobaltPal()),
    IconSpec(group: "04", slot: "05", zhName: "落日珊瑚", badge: "双色", shape: .triple, palette: sunsetCoralPal()),
    IconSpec(group: "04", slot: "06", zhName: "翡翠青碧", badge: "双色", shape: .triple, palette: emeraldMintPal()),

    // Group 05: Satin Soft-Glow Stack (Variant E — Qwitter-style soft rim glow)
    IconSpec(group: "05", slot: "01", zhName: "绯红微光", badge: "微光", shape: .satinGlow, palette: glowCrimsonPal()),
    IconSpec(group: "05", slot: "02", zhName: "钴蓝微光", badge: "微光", shape: .satinGlow, palette: glowCobaltPal()),
    IconSpec(group: "05", slot: "03", zhName: "琥珀流光", badge: "微光", shape: .satinGlow, palette: glowAmberPal()),
    IconSpec(group: "05", slot: "04", zhName: "紫罗极光", badge: "微光", shape: .satinGlow, palette: glowVioletPal()),
    IconSpec(group: "05", slot: "05", zhName: "翡翠星辉", badge: "微光", shape: .satinGlow, palette: glowEmeraldPal()),
    IconSpec(group: "05", slot: "06", zhName: "珍珠曜石", badge: "微光", shape: .satinGlow, palette: glowPearlPal()),

    // Group 06: Minimalist Snow-White Light Series (Variant F)
    IconSpec(group: "06", slot: "01", zhName: "纯白炭红", badge: "浅色", shape: .classic, palette: lightCrimsonPal()),
    IconSpec(group: "06", slot: "02", zhName: "纯白柔弧", badge: "浅色", shape: .pillow, palette: lightCrimsonPal()),
    IconSpec(group: "06", slot: "03", zhName: "纯白轻倾", badge: "浅色", shape: .tilted, palette: lightCrimsonPal()),
    IconSpec(group: "06", slot: "04", zhName: "纯白三栈", badge: "浅色", shape: .triple, palette: lightCrimsonPal()),
    IconSpec(group: "06", slot: "05", zhName: "纯白钴蓝", badge: "浅色", shape: .pillow, palette: lightCobaltPal()),
    IconSpec(group: "06", slot: "06", zhName: "纯白极简黑", badge: "极简", shape: .pillow, palette: lightInkPal()),
]

let root = "/Users/steve/Documents/ChatGPT/YouTube-HarmonyOS"
let appMediaBase = "\(root)/AppScope/resources/base/media"
let appMediaDark = "\(root)/AppScope/resources/dark/media"
let entryMediaBase = "\(root)/entry/src/main/resources/base/media"
let entryMediaDark = "\(root)/entry/src/main/resources/dark/media"
let assetsLogoDir = "\(root)/assets/logo"

try FileManager.default.createDirectory(atPath: appMediaBase, withIntermediateDirectories: true)
try FileManager.default.createDirectory(atPath: appMediaDark, withIntermediateDirectories: true)
try FileManager.default.createDirectory(atPath: entryMediaBase, withIntermediateDirectories: true)
try FileManager.default.createDirectory(atPath: entryMediaDark, withIntermediateDirectories: true)
try FileManager.default.createDirectory(atPath: assetsLogoDir, withIntermediateDirectories: true)

// Remove ALL old liquid-glass app_icon_*.png files first
if let existing = try? FileManager.default.contentsOfDirectory(atPath: appMediaBase) {
    for fn in existing where fn.hasPrefix("app_icon_") && fn.hasSuffix(".png") {
        try? FileManager.default.removeItem(atPath: "\(appMediaBase)/\(fn)")
    }
}

// 1. Default App Logo (base + dark): Variant D Dark (Pillow Stack · Classic Dark Crimson)
let defaultPal = darkClassicPal()
renderIconPng(outSize: 512, path: "\(appMediaBase)/qtube_icon.png", shape: .pillow, pal: defaultPal)
renderIconPng(outSize: 512, path: "\(appMediaDark)/qtube_icon.png", shape: .pillow, pal: defaultPal)

// 2. Transparent Splash Icons (light splash uses charcoal back card for crisp contrast on white; dark splash uses white back card)
let lightSplashPal = IconPalette(
    bgTop: ColorStop(0, 0, 0, 0), bgBot: ColorStop(0, 0, 0, 0),
    backTop: CHAR1, backBot: CHAR2,
    frontTop: RED1, frontBot: RED2, playColor: WHT1,
    shadowColor: ColorStop(0, 0, 0, 0.24), transparentBg: true
)
let darkSplashPal = IconPalette(
    bgTop: ColorStop(0, 0, 0, 0), bgBot: ColorStop(0, 0, 0, 0),
    backTop: WHT1, backBot: WHT2,
    frontTop: RED1, frontBot: RED2, playColor: WHT1,
    shadowColor: ColorStop(0, 0, 0, 0.42), transparentBg: true
)
renderIconPng(outSize: 512, path: "\(entryMediaBase)/start_window_icon.png", shape: .pillow, pal: lightSplashPal, scaleMul: 1.15)
renderIconPng(outSize: 512, path: "\(entryMediaDark)/start_window_icon.png", shape: .pillow, pal: darkSplashPal, scaleMul: 1.15)

// 3. All 36 alternate icons (6 groups x 6 colorways)
for spec in specs {
    let fn = "\(appMediaBase)/app_icon_\(spec.group)_\(spec.slot).png"
    renderIconPng(outSize: 512, path: fn, shape: spec.shape, pal: spec.palette)
}

// 4. Clean old liquid-glass preview files in assets/logo and render new 6x6 master wall
if let oldLogos = try? FileManager.default.contentsOfDirectory(atPath: assetsLogoDir) {
    for fn in oldLogos {
        try? FileManager.default.removeItem(atPath: "\(assetsLogoDir)/\(fn)")
    }
}

let groupMeta: [(String, String)] = [
    ("01", "系列 01 · 柔弧枕屏叠卡（变种 D · 默认招牌）"),
    ("02", "系列 02 · 经典左上叠卡（变种 A）"),
    ("03", "系列 03 · 轻倾扇形叠卡（变种 B）"),
    ("04", "系列 04 · 顶部三层播放栈（变种 C）"),
    ("05", "系列 05 · 柔光微质感叠卡（变种 E · Qwitter 同源微光）"),
    ("06", "系列 06 · 极简浅底叠卡（变种 F · 浅色系）")
]

let wallW = 1600
let wallH = 1920
let wallRep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: wallW, pixelsHigh: wallH,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
)!
NSGraphicsContext.saveGraphicsState()
let wCtx = NSGraphicsContext(bitmapImageRep: wallRep)!
wCtx.imageInterpolation = .high
NSGraphicsContext.current = wCtx

ColorStop(14, 15, 19).ns.setFill()
NSRect(x: 0, y: 0, width: wallW, height: wallH).fill()

func yTop(_ top: CGFloat, _ h: CGFloat = 0) -> CGFloat { CGFloat(wallH) - top - h }

func drawWText(_ s: String, x: CGFloat, top: CGFloat, sz: CGFloat, w: NSFont.Weight = .regular, col: NSColor, boxW: CGFloat? = nil, center: Bool = false) {
    let para = NSMutableParagraphStyle()
    para.alignment = center ? .center : .left
    let attr: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: sz, weight: w), .foregroundColor: col, .paragraphStyle: para]
    let ns = NSAttributedString(string: s, attributes: attr)
    let m = ns.size()
    ns.draw(in: NSRect(x: x, y: yTop(top, m.height + 4), width: boxW ?? (m.width + 8), height: m.height + 4))
}

drawWText("Qtube 全新叠卡 Logo 全家福（6 大造型系列 × 6 配色 = 36 枚）", x: 56, top: 38, sz: 34, w: .bold, col: ColorStop(246, 247, 252).ns)
drawWText("默认主图标：系列 01 · 柔弧枕屏叠卡（经典黑红） · 去除 3D 液态玻璃与 Q 字母 · 512×512 高精度原生矢量 PNG", x: 56, top: 88, sz: 18, w: .regular, col: ColorStop(158, 165, 180).ns)

let rowH: CGFloat = 276
let startY: CGFloat = 148
for (gi, gm) in groupMeta.enumerated() {
    let gy = startY + CGFloat(gi) * (rowH + 14)
    let boxRect = NSRect(x: 56, y: yTop(gy, rowH), width: CGFloat(wallW - 112), height: rowH)
    let bp = NSBezierPath(roundedRect: boxRect, xRadius: 24, yRadius: 24)
    ColorStop(23, 25, 31).ns.setFill(); bp.fill()
    ColorStop(255, 255, 255, 0.08).ns.setStroke(); bp.lineWidth = 1.2; bp.stroke()

    drawWText(gm.1, x: 84, top: gy + 18, sz: 20, w: .bold, col: ColorStop(236, 239, 246).ns)

    let groupSpecs = specs.filter { $0.group == gm.0 }
    let iconSize: CGFloat = 152
    let innerW = CGFloat(wallW - 112 - 56)
    let colStep = innerW / 6.0
    for (si, sp) in groupSpecs.enumerated() {
        let ix = 84 + CGFloat(si) * colStep + (colStep - iconSize) / 2
        let iy = gy + 60
        let imgPath = "\(appMediaBase)/app_icon_\(sp.group)_\(sp.slot).png"
        if let img = NSImage(contentsOfFile: imgPath) {
            let ir = NSRect(x: ix, y: yTop(iy, iconSize), width: iconSize, height: iconSize)
            let clip = NSBezierPath(roundedRect: ir, xRadius: iconSize * 0.225, yRadius: iconSize * 0.225)
            NSGraphicsContext.saveGraphicsState()
            clip.addClip()
            img.draw(in: ir, from: .zero, operation: .sourceOver, fraction: 1.0)
            NSGraphicsContext.restoreGraphicsState()
            ColorStop(255, 255, 255, 0.16).ns.setStroke(); clip.lineWidth = 1.2; clip.stroke()
        }
        drawWText(sp.zhName, x: ix - 16, top: iy + iconSize + 10, sz: 16, w: .semibold, col: ColorStop(230, 234, 242).ns, boxW: iconSize + 32, center: true)
        drawWText(sp.badge, x: ix - 16, top: iy + iconSize + 34, sz: 13, w: .regular, col: ColorStop(142, 150, 166).ns, boxW: iconSize + 32, center: true)
    }
}

NSGraphicsContext.restoreGraphicsState()
let wallData = wallRep.representation(using: .png, properties: [:])!
try! wallData.write(to: URL(fileURLWithPath: "\(assetsLogoDir)/qtube-logo-36-all-variants-wall.png"))
try! wallData.write(to: URL(fileURLWithPath: "/Users/steve/.gemini/antigravity/brain/d04ef6dd-e01c-4d80-af52-38b71738eebe/qtube_new_36_icons_wall.png"))

print("GENERATED_OK: 2 default + 2 splash + \(specs.count) alternates + 36-icon master wall")
