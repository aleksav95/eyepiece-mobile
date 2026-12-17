// Draws the app icon from the tinkerglass mark (docs/images/mark.svg) as a 1024x1024 PNG.
//   swift tools/make-icon.swift App/Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png
// The geometry and colours are mark.svg's, in its 512 unit square; iOS rounds the corners itself,
// so the square stays square and opaque.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

let out = CommandLine.arguments.dropFirst().first ?? "icon-1024.png"
let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
// SVG coordinates: y down, 512 units across
ctx.translateBy(x: 0, y: CGFloat(size))
ctx.scaleBy(x: CGFloat(size) / 512, y: -CGFloat(size) / 512)

ctx.setFillColor(rgb(0x0c1416))
ctx.fill(CGRect(x: 0, y: 0, width: 512, height: 512))

let gradient = CGGradient(colorsSpace: space, colors: [rgb(0x5fd4c4), rgb(0x5ab4f0)] as CFArray, locations: [0, 1])!

// A ring stroked with the gradient running corner to corner across the circle's box (SVG's objectBoundingBox).
func ring(cx: CGFloat, alpha: CGFloat) {
    let r: CGFloat = 104, cy: CGFloat = 256
    ctx.saveGState()
    ctx.setAlpha(alpha)
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.addEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
    ctx.setLineWidth(40)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(gradient, start: CGPoint(x: cx - r, y: cy - r), end: CGPoint(x: cx + r, y: cy + r),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

ring(cx: 190, alpha: 1)
ctx.setFillColor(rgb(0x5fd4c4))
ctx.fillEllipse(in: CGRect(x: 190 - 38, y: 256 - 38, width: 76, height: 76))
ring(cx: 322, alpha: 0.45)

let image = ctx.makeImage()!
let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(out)") }
print("wrote \(out)")
