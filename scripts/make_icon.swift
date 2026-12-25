// Cuts the JACA emblem out of icon.png and shapes it like a macOS icon.
// usage: swift scripts/make_icon.swift icon.png out.png x y size   (crop in source pixels, from the top left)
import AppKit

let a = CommandLine.arguments
let source = NSImage(contentsOfFile: a[1])!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
let crop = source.cropping(to: CGRect(x: Double(a[3])!, y: Double(a[4])!, width: Double(a[5])!, height: Double(a[5])!))!
let side = 1024
let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.interpolationQuality = .high
let body = CGRect(x: 100, y: 100, width: 824, height: 824)       // Apple's icon grid
let shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: CGColor(gray: 0, alpha: 0.35))
ctx.addPath(shape); ctx.setFillColor(CGColor(srgbRed: 0.06, green: 0.09, blue: 0.18, alpha: 1)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(shape); ctx.clip()
ctx.draw(crop, in: body)
// Darker rim, so that artwork cut by the edge reads as a vignette.
let rim = CGGradient(colorsSpace: ctx.colorSpace, colors: [CGColor(srgbRed: 0.04, green: 0.06, blue: 0.13, alpha: 0),
                     CGColor(srgbRed: 0.04, green: 0.06, blue: 0.13, alpha: 0.75)] as CFArray, locations: [0.72, 1])!
ctx.drawRadialGradient(rim, startCenter: CGPoint(x: 512, y: 512), startRadius: 0, endCenter: CGPoint(x: 512, y: 512), endRadius: 560, options: [])
ctx.restoreGState()
ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 5, dy: 5), cornerWidth: 181, cornerHeight: 181, transform: nil))
ctx.setStrokeColor(CGColor(srgbRed: 0.85, green: 0.68, blue: 0.36, alpha: 1)); ctx.setLineWidth(10); ctx.strokePath()
let png = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
try! png.write(to: URL(fileURLWithPath: a[2]))
