import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                        bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func rgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGColor {
    CGColor(srgbRed: red, green: green, blue: blue, alpha: 1)
}
func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
    CGPoint(x: x, y: y)
}
context.setFillColor(rgb(0.047, 0.047, 0.055))
context.fill(CGRect(x: 0, y: 0, width: size, height: size))
let backdrop = CGGradient(colorsSpace: space,
                          colors: [rgb(0.12, 0.12, 0.143), rgb(0.047, 0.047, 0.055)] as CFArray,
                          locations: [0, 1])!
context.drawRadialGradient(backdrop, startCenter: point(481, 507), startRadius: 220,
                           endCenter: point(481, 507), endRadius: 695,
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

let letter = CGMutablePath()
letter.move(to: point(454, 921.6))
letter.addCurve(to: point(708, 858), control1: point(554, 921.6), control2: point(642, 902))
letter.addCurve(to: point(739, 858), control1: point(721, 849), control2: point(729, 850))
letter.addCurve(to: point(937, 755), control1: point(836, 928), control2: point(937, 880))
letter.addCurve(to: point(919, 232), control1: point(937, 573), control2: point(918, 389))
letter.addCurve(to: point(790, 102.4), control1: point(919, 142), control2: point(877, 102.4))
letter.addCurve(to: point(658, 211), control1: point(711, 102.4), control2: point(657, 143))
letter.addCurve(to: point(654, 240), control1: point(658, 225), control2: point(661, 244))
letter.addCurve(to: point(443, 205), control1: point(592, 211), control2: point(517, 205))
letter.addCurve(to: point(87, 541), control1: point(234, 205), control2: point(92, 333))
letter.addCurve(to: point(454, 921.6), control1: point(81, 765), control2: point(243, 921.6))
letter.closeSubpath()

letter.move(to: point(502, 651))
letter.addCurve(to: point(635, 563), control1: point(573, 657), control2: point(631, 624))
letter.addCurve(to: point(511, 449), control1: point(639, 497), control2: point(583, 452))
letter.addCurve(to: point(385, 545), control1: point(438, 446), control2: point(387, 480))
letter.addCurve(to: point(502, 651), control1: point(382, 606), control2: point(431, 644))
letter.closeSubpath()

context.saveGState()
context.setShadow(offset: CGSize(width: 21, height: -23), blur: 40,
                  color: CGColor(srgbRed: 0, green: 0, blue: 0.015, alpha: 0.86))
context.setFillColor(rgb(0.12, 0.12, 0.143))
context.addPath(letter)
context.fillPath(using: .evenOdd)
context.restoreGState()

context.saveGState()
context.addPath(letter)
context.clip(using: .evenOdd)
let colors = [rgb(1, 0.994, 0.984), rgb(0.976, 0.975, 0.988), rgb(0.836, 0.855, 0.929)]
let tone = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 0.50, 1])!
context.drawLinearGradient(tone, start: point(263, 878), end: point(786, 118),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

let shade = CGMutablePath()
shade.move(to: point(54, 397))
shade.addCurve(to: point(563, 273), control1: point(191, 256), control2: point(335, 202))
shade.addCurve(to: point(949, 464), control1: point(753, 333), control2: point(831, 443))
shade.addLine(to: point(982, 67))
shade.addLine(to: point(54, 67))
shade.closeSubpath()
context.setFillColor(CGColor(srgbRed: 0.23, green: 0.31, blue: 0.59, alpha: 0.075))
context.addPath(shade)
context.fillPath()
let shadowColor = CGColor(srgbRed: 0.26, green: 0.31, blue: 0.53, alpha: 0.31)
let shadowFade = CGColor(srgbRed: 0.26, green: 0.31, blue: 0.53, alpha: 0)
let edgeShadow = CGGradient(colorsSpace: space, colors: [shadowColor, shadowFade] as CFArray,
                            locations: [0, 1])!
context.drawLinearGradient(edgeShadow, start: point(771, 122), end: point(660, 361),
                           options: .drawsBeforeStartLocation)
context.restoreGState()

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(destination, context.makeImage()!, nil)
precondition(CGImageDestinationFinalize(destination))
