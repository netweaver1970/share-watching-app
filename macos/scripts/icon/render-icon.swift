// SPDX-License-Identifier: Apache-2.0
// Draws the app icon designs with Core Graphics (no stock artwork).
// Usage: swift scripts/icon/render-icon.swift <design: eye|lens|owl> <out.png> [mac|ios]
//   mac: Big Sur style rounded square with margin and shadow (1024×1024 canvas)
//   ios: full-bleed square (the system rounds the corners)
import AppKit
import CoreGraphics

let args = CommandLine.arguments
let design = args.count > 1 ? args[1] : "eye"
let out = URL(fileURLWithPath: args.count > 2 ? args[2] : "icon.png")
let mac = (args.count > 3 ? args[3] : "mac") == "mac"
let S: CGFloat = 1024

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)

// The tile: on macOS 824 pt with a soft shadow, as Apple's template; on iOS the whole square.
let tile = mac ? CGRect(x: 100, y: 100, width: 824, height: 824) : CGRect(x: 0, y: 0, width: S, height: S)
let tilePath = mac ? CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil) : CGPath(rect: tile, transform: nil)
if mac {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: rgb(0x000000, 0.35))
    ctx.addPath(tilePath); ctx.setFillColor(rgb(0x0B1D33)); ctx.fillPath()
    ctx.restoreGState()
}
ctx.saveGState()
ctx.addPath(tilePath); ctx.clip()
let bg = CGGradient(colorsSpace: cs, colors: [rgb(0x0E2A47), rgb(0x0A1626)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: tile.midX, y: tile.maxY), end: CGPoint(x: tile.midX, y: tile.minY), options: [])

// Coordinates within the tile: u in 0…1 across, v in 0…1 up.
func p(_ u: CGFloat, _ v: CGFloat) -> CGPoint { CGPoint(x: tile.minX + u * tile.width, y: tile.minY + v * tile.height) }
let w = tile.width

func candle(_ u: CGFloat, low: CGFloat, open: CGFloat, close: CGFloat, high: CGFloat, width: CGFloat, up: Bool) {
    let c = up ? rgb(0x34D399) : rgb(0xF87171)
    ctx.setStrokeColor(c); ctx.setFillColor(c)
    ctx.setLineWidth(width * 0.18); ctx.setLineCap(.round)
    ctx.move(to: p(u, low)); ctx.addLine(to: p(u, high)); ctx.strokePath()
    let body = CGRect(x: p(u, 0).x - width / 2, y: p(0, min(open, close)).y, width: width, height: abs(close - open) * tile.height)
    ctx.addPath(CGPath(roundedRect: body, cornerWidth: width * 0.18, cornerHeight: width * 0.18, transform: nil)); ctx.fillPath()
}

switch design {
case "eye":
    // An eye watching the market: the almond outline, and in the iris three candles going up.
    let eye = CGMutablePath()
    eye.move(to: p(0.12, 0.5))
    eye.addQuadCurve(to: p(0.88, 0.5), control: p(0.5, 0.92))
    eye.addQuadCurve(to: p(0.12, 0.5), control: p(0.5, 0.08))
    ctx.addPath(eye); ctx.setFillColor(rgb(0xF4F7FB)); ctx.fillPath()
    let iris = CGRect(x: p(0.5, 0).x - w * 0.19, y: p(0, 0.5).y - w * 0.19, width: w * 0.38, height: w * 0.38)
    let ig = CGGradient(colorsSpace: cs, colors: [rgb(0x1E6FD9), rgb(0x0B3B7A)] as CFArray, locations: [0, 1])!
    ctx.saveGState(); ctx.addEllipse(in: iris); ctx.clip()
    ctx.drawRadialGradient(ig, startCenter: p(0.45, 0.56), startRadius: 0, endCenter: p(0.5, 0.5), endRadius: w * 0.19, options: [])
    ctx.restoreGState()
    candle(0.43, low: 0.40, open: 0.44, close: 0.50, high: 0.53, width: w * 0.045, up: true)
    candle(0.50, low: 0.45, open: 0.53, close: 0.48, high: 0.56, width: w * 0.045, up: false)
    candle(0.57, low: 0.47, open: 0.50, close: 0.59, high: 0.62, width: w * 0.045, up: true)
    ctx.addEllipse(in: CGRect(x: p(0.40, 0).x, y: p(0, 0.60).y, width: w * 0.05, height: w * 0.05))
    ctx.setFillColor(rgb(0xFFFFFF, 0.85)); ctx.fillPath()
case "lens":
    // A price line running through a lens: what you watch, enlarged.
    let line = [(0.06, 0.30), (0.22, 0.36), (0.34, 0.31), (0.48, 0.47), (0.60, 0.42), (0.74, 0.62), (0.94, 0.72)]
    ctx.setLineWidth(w * 0.035); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.setStrokeColor(rgb(0x34D399, 0.55))
    ctx.move(to: p(line[0].0, line[0].1)); for (u, v) in line.dropFirst() { ctx.addLine(to: p(u, v)) }; ctx.strokePath()
    let lens = CGRect(x: p(0.56, 0).x - w * 0.24, y: p(0, 0.54).y - w * 0.24, width: w * 0.48, height: w * 0.48)
    ctx.saveGState(); ctx.addEllipse(in: lens); ctx.clip()
    ctx.setFillColor(rgb(0x123A63)); ctx.fill(lens)
    ctx.translateBy(x: p(0.56, 0.54).x, y: p(0.56, 0.54).y); ctx.scaleBy(x: 1.5, y: 1.5); ctx.translateBy(x: -p(0.56, 0.54).x, y: -p(0.56, 0.54).y)
    ctx.setLineWidth(w * 0.03); ctx.setStrokeColor(rgb(0x34D399))
    ctx.move(to: p(line[0].0, line[0].1)); for (u, v) in line.dropFirst() { ctx.addLine(to: p(u, v)) }; ctx.strokePath()
    ctx.restoreGState()
    ctx.setLineWidth(w * 0.045); ctx.setStrokeColor(rgb(0xE8EEF6)); ctx.strokeEllipse(in: lens)
    ctx.setLineWidth(w * 0.07); ctx.setLineCap(.round)
    ctx.move(to: p(0.39, 0.37)); ctx.addLine(to: p(0.24, 0.20)); ctx.strokePath()
case "owl":
    // A watchful owl whose eyes are allocation rings: patient, long-term investing.
    ctx.setFillColor(rgb(0xC9A227))
    let head = CGMutablePath()
    // Round body with two small feather tufts (not cat ears), a lighter face disc and folded wings.
    head.move(to: p(0.24, 0.76)); head.addQuadCurve(to: p(0.40, 0.72), control: p(0.30, 0.70))
    head.addQuadCurve(to: p(0.60, 0.72), control: p(0.50, 0.76))
    head.addQuadCurve(to: p(0.76, 0.76), control: p(0.70, 0.70))
    head.addQuadCurve(to: p(0.74, 0.14), control: p(0.94, 0.40))
    head.addQuadCurve(to: p(0.26, 0.14), control: p(0.50, 0.06))
    head.addQuadCurve(to: p(0.24, 0.76), control: p(0.06, 0.40))
    ctx.addPath(head); ctx.fillPath()
    // Face disc and belly feathers.
    ctx.setFillColor(rgb(0xE6C35C)); ctx.fillEllipse(in: CGRect(x: p(0.20, 0).x, y: p(0, 0.34).y, width: w * 0.60, height: w * 0.36))
    ctx.setStrokeColor(rgb(0xA8861A)); ctx.setLineWidth(w * 0.012); ctx.setLineCap(.round)
    for (u, v) in [(0.42, 0.24), (0.50, 0.21), (0.58, 0.24), (0.46, 0.17), (0.54, 0.17)] as [(CGFloat, CGFloat)] {
        ctx.addArc(center: p(u, v), radius: w * 0.03, startAngle: .pi * 1.15, endAngle: .pi * 1.85, clockwise: false); ctx.strokePath()
    }
    for cu in [0.36, 0.64] as [CGFloat] {
        let c = p(cu, 0.52), r = w * 0.13
        ctx.setFillColor(rgb(0xF4F7FB)); ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        let parts: [(CGFloat, UInt32)] = [(0.55, 0x1E6FD9), (0.25, 0x34D399), (0.20, 0xF59E0B)]
        var a: CGFloat = .pi / 2
        ctx.setLineWidth(r * 0.38); ctx.setLineCap(.butt)
        for (f, col) in parts {
            ctx.setStrokeColor(rgb(col)); ctx.addArc(center: c, radius: r * 0.62, startAngle: a, endAngle: a - f * 2 * .pi, clockwise: true); ctx.strokePath()
            a -= f * 2 * .pi
        }
        ctx.setFillColor(rgb(0x0A1626)); ctx.fillEllipse(in: CGRect(x: c.x - r * 0.3, y: c.y - r * 0.3, width: r * 0.6, height: r * 0.6))
    }
    let beak = CGMutablePath()
    beak.move(to: p(0.46, 0.40)); beak.addLine(to: p(0.54, 0.40)); beak.addLine(to: p(0.50, 0.31)); beak.closeSubpath()
    ctx.addPath(beak); ctx.setFillColor(rgb(0x0A1626)); ctx.fillPath()
default: fatalError("unknown design \(design)")
}
ctx.restoreGState()

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: out)
print("wrote \(out.path)")
