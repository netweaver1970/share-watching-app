// SPDX-License-Identifier: Apache-2.0
// Draws the app icon (1024×1024, no transparency, as the App Store wants):
//   swift scripts/make-icon.swift ShareWatching/Assets.xcassets/AppIcon.appiconset/icon-1024.png
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let out = CommandLine.arguments.dropFirst().first ?? "icon-1024.png"
let size = 1024
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let s = CGFloat(size)

// Background: deep teal to blue.
let colors = [CGColor(red: 0.05, green: 0.32, blue: 0.42, alpha: 1), CGColor(red: 0.07, green: 0.16, blue: 0.33, alpha: 1)]
let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])

// Faint grid lines.
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.08))
ctx.setLineWidth(6)
for i in 1...4 {
    let y = s * CGFloat(i) / 5
    ctx.move(to: CGPoint(x: 120, y: y)); ctx.addLine(to: CGPoint(x: s - 120, y: y))
}
ctx.strokePath()

// A price line that dips and climbs, with a dot on today's price.
let pts: [CGPoint] = [(0.12, 0.38), (0.26, 0.47), (0.38, 0.36), (0.52, 0.52), (0.64, 0.46), (0.78, 0.66), (0.88, 0.72)]
    .map { CGPoint(x: $0.0 * s, y: $0.1 * s) }
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.setLineWidth(44)
ctx.setStrokeColor(CGColor(red: 0.45, green: 0.93, blue: 0.78, alpha: 1))
ctx.addLines(between: pts)
ctx.strokePath()
let last = pts.last!
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
ctx.fillEllipse(in: CGRect(x: last.x - 52, y: last.y - 52, width: 104, height: 104))

let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(out)") }
print("wrote \(out)")
