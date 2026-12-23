// Draws the app icon. Usage: swift Tools/make-icon.swift out.png
import AppKit

let side = 1024
let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func gray(_ v: CGFloat) -> CGColor { CGColor(srgbRed: v, green: v, blue: v * 1.02, alpha: 1) }
func disc(_ r: CGFloat, _ c: CGColor) {
    ctx.setFillColor(c)
    ctx.fillEllipse(in: CGRect(x: 512 - r, y: 512 - r, width: 2 * r, height: 2 * r))
}
ctx.setFillColor(gray(0.125)); ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
disc(400, gray(0.06)); disc(340, gray(0.17)); disc(262, CGColor(srgbRed: 0, green: 0.478, blue: 1, alpha: 1))
// The arrow: photos come down off the camera.
ctx.setStrokeColor(.white); ctx.setLineWidth(56); ctx.setLineCap(.round); ctx.setLineJoin(.round)
ctx.move(to: CGPoint(x: 512, y: 652)); ctx.addLine(to: CGPoint(x: 512, y: 384))
ctx.move(to: CGPoint(x: 396, y: 492)); ctx.addLine(to: CGPoint(x: 512, y: 376)); ctx.addLine(to: CGPoint(x: 628, y: 492))
ctx.strokePath()
let png = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
try! png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
