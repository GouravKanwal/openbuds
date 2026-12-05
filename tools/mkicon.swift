import Foundation
import AppKit

// Turns the realme Link launcher foreground into a crisp menu-bar template image:
// thresholds the soft drop shadow out of the alpha channel, crops to the glyph,
// and emits solid-white pixels whose alpha defines the shape.

guard CommandLine.arguments.count >= 3 else {
    print("usage: mkicon <input.png> <output.png> [pointSize]")
    exit(1)
}
let inPath = CommandLine.arguments[1]
let outPath = CommandLine.arguments[2]
let pointSize = CommandLine.arguments.count > 3 ? Int(CommandLine.arguments[3])! : 36

guard let src = NSImage(contentsOfFile: inPath),
      let srcCG = src.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    print("cannot load \(inPath)"); exit(1)
}

let w = srcCG.width, h = srcCG.height
var pixels = [UInt8](repeating: 0, count: w * h * 4)
guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8,
                          bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    print("no context"); exit(1)
}
ctx.draw(srcCG, in: CGRect(x: 0, y: 0, width: w, height: h))

// Threshold: the glyph is near-opaque, the shadow is faint.
let cutoff: UInt8 = 140
var minX = w, minY = h, maxX = 0, maxY = 0
for y in 0..<h {
    for x in 0..<w {
        let i = (y * w + x) * 4
        if pixels[i + 3] >= cutoff {
            pixels[i] = 255; pixels[i + 1] = 255; pixels[i + 2] = 255; pixels[i + 3] = 255
            if x < minX { minX = x }; if x > maxX { maxX = x }
            if y < minY { minY = y }; if y > maxY { maxY = y }
        } else {
            pixels[i] = 0; pixels[i + 1] = 0; pixels[i + 2] = 0; pixels[i + 3] = 0
        }
    }
}
guard maxX > minX else { print("nothing above threshold"); exit(1) }

guard let thresholded = ctx.makeImage() else { print("no image"); exit(1) }
let cropRect = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
guard let cropped = thresholded.cropping(to: cropRect) else { print("crop failed"); exit(1) }
print("glyph bounds \(Int(cropRect.width))x\(Int(cropRect.height)) from \(w)x\(h)")

// Render at 2x with a little breathing room so it optically matches other menu bar icons.
let px = pointSize * 2
guard let outCtx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8,
                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    print("no out context"); exit(1)
}
outCtx.interpolationQuality = .high

let scale = min(CGFloat(px) / cropRect.width, CGFloat(px) / cropRect.height) * 0.92
let dw = cropRect.width * scale, dh = cropRect.height * scale
outCtx.draw(cropped, in: CGRect(x: (CGFloat(px) - dw) / 2, y: (CGFloat(px) - dh) / 2,
                                width: dw, height: dh))

guard let outImage = outCtx.makeImage() else { print("no output"); exit(1) }
let rep = NSBitmapImageRep(cgImage: outImage)
rep.size = NSSize(width: pointSize, height: pointSize)
guard let data = rep.representation(using: .png, properties: [:]) else { print("no png"); exit(1) }
try data.write(to: URL(fileURLWithPath: outPath))
print("wrote \(outPath) at \(px)x\(px) (\(pointSize)pt @2x)")
