// Draws the ScannerDeck app icon and writes an .iconset folder.
// Usage: swift scripts/make-icon.swift <output.iconset>
import AppKit

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "ScannerDeck.iconset")
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func linear(_ ctx: CGContext, _ colors: [CGColor], from: CGPoint, to: CGPoint) {
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [])
}

/// Draws the icon on a 1024×1024 canvas (origin bottom-left).
func draw(_ ctx: CGContext) {
    // Background squircle on Apple's icon grid (824pt body, 100pt margin).
    let bg = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bgPath = CGPath(roundedRect: bg, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x000000, 0.35))
    ctx.addPath(bgPath); ctx.setFillColor(color(0x0B1A33)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(bgPath); ctx.clip()
    linear(ctx, [color(0x1B4F8C), color(0x0A1830)], from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))
    // Soft glow behind the radio.
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: [color(0x39D0FF, 0.35), color(0x39D0FF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 600, y: 700), startRadius: 0,
                           endCenter: CGPoint(x: 600, y: 700), endRadius: 420, options: [])
    ctx.restoreGState()

    // Radio waves from the antenna tip.
    let tip = CGPoint(x: 600, y: 790)
    ctx.setLineCap(.round)
    for (i, r) in [70.0, 125.0, 180.0].enumerated() {
        let alpha = 0.95 - Double(i) * 0.25
        ctx.setStrokeColor(color(0x5CE1FF, alpha))
        ctx.setLineWidth(30)
        for (start, end) in [(-0.55, 0.55), (Double.pi - 0.55, Double.pi + 0.55)] {
            ctx.addArc(center: tip, radius: r, startAngle: start, endAngle: end, clockwise: false)
            ctx.strokePath()
        }
    }

    // Antenna.
    ctx.setStrokeColor(color(0x2A2F36)); ctx.setLineWidth(46)
    ctx.move(to: CGPoint(x: 600, y: 600)); ctx.addLine(to: CGPoint(x: 600, y: 772)); ctx.strokePath()
    ctx.setFillColor(color(0x5CE1FF))
    ctx.fillEllipse(in: CGRect(x: tip.x - 30, y: tip.y - 30, width: 60, height: 60))

    // Radio body.
    let body = CGRect(x: 330, y: 180, width: 364, height: 470)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: 64, cornerHeight: 64, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: color(0x000000, 0.5))
    ctx.addPath(bodyPath); ctx.setFillColor(color(0x30363F)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(bodyPath); ctx.clip()
    linear(ctx, [color(0x4A525D), color(0x23282F)], from: CGPoint(x: 0, y: body.maxY), to: CGPoint(x: 0, y: body.minY))
    ctx.restoreGState()
    ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 3, dy: 3), cornerWidth: 61, cornerHeight: 61, transform: nil))
    ctx.setStrokeColor(color(0xFFFFFF, 0.12)); ctx.setLineWidth(6); ctx.strokePath()

    // LCD.
    let lcd = CGRect(x: body.minX + 44, y: body.maxY - 220, width: body.width - 88, height: 176)
    let lcdPath = CGPath(roundedRect: lcd, cornerWidth: 26, cornerHeight: 26, transform: nil)
    ctx.saveGState()
    ctx.addPath(lcdPath); ctx.clip()
    linear(ctx, [color(0x7CF2D8), color(0x2BB59A)], from: CGPoint(x: 0, y: lcd.maxY), to: CGPoint(x: 0, y: lcd.minY))
    ctx.restoreGState()
    // Signal bars on the LCD.
    ctx.setFillColor(color(0x0B3B33, 0.85))
    for i in 0 ..< 5 {
        let h = 26.0 + Double(i) * 22
        ctx.fill(CGRect(x: lcd.minX + 30 + Double(i) * 34, y: lcd.minY + 30, width: 22, height: h))
    }
    // Text lines on the LCD.
    ctx.fill(CGRect(x: lcd.minX + 210, y: lcd.minY + 108, width: 46, height: 18))
    ctx.fill(CGRect(x: lcd.minX + 210, y: lcd.minY + 70, width: 46, height: 18))
    ctx.fill(CGRect(x: lcd.minX + 210, y: lcd.minY + 32, width: 46, height: 18))

    // Keypad: 3×2 rounded keys.
    let keyW = 76.0, keyH = 50.0, gapX = 26.0, gapY = 26.0
    let gridW = keyW * 3 + gapX * 2
    let startX = body.midX - gridW / 2
    for row in 0 ..< 2 {
        for col in 0 ..< 3 {
            let r = CGRect(x: startX + Double(col) * (keyW + gapX), y: body.minY + 56 + Double(row) * (keyH + gapY), width: keyW, height: keyH)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 16, cornerHeight: 16, transform: nil))
            ctx.setFillColor(row == 1 && col == 1 ? color(0x39C2FF) : color(0x5A636F))
            ctx.fillPath()
        }
    }
}

let sizes: [(Int, String)] = [
    (16, "16x16"), (32, "16x16@2x"), (32, "32x32"), (64, "32x32@2x"), (128, "128x128"),
    (256, "128x128@2x"), (256, "256x256"), (512, "256x256@2x"), (512, "512x512"), (1024, "512x512@2x"),
]

for (px, name) in sizes {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    draw(ctx)
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try rep.representation(using: .png, properties: [:])!.write(to: outDir.appendingPathComponent("icon_\(name).png"))
}
print("Wrote \(outDir.path)")
