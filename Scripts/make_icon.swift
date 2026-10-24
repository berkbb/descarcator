// SPDX-License-Identifier: GPL-3.0-or-later
// Descarcator uygulama simgesini (AppIcon.icns) çizer: Arhivar ve Copiator ile aynı aile (macOS ızgarası, üç renkli
// degrade, cam parlaması, beyaz nesneler ve çivit vurgu). Bulut (uzak sunucu) ile ışıklı sürücü (bu Mac) arasında
// aşağı inen bir ok.
// Kullanım: swift Scripts/make_icon.swift Resources/AppIcon.icns [--preview önizleme.png]
import AppKit

let arguments = Array(CommandLine.arguments.dropFirst())
let outputPath = arguments.first ?? "AppIcon.icns"
let previewPath = arguments.firstIndex(of: "--preview").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

func roundedRect(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: locations)!
}

/// Yumuşak bir bulut: üç daire ve yuvarlatılmış bir taban.
func cloudPath(in rect: CGRect) -> CGPath {
    let path = CGMutablePath()
    let baseHeight = rect.height * 0.46
    path.addPath(roundedRect(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: baseHeight), baseHeight / 2))
    path.addEllipse(in: CGRect(x: rect.minX + rect.width * 0.10, y: rect.minY + rect.height * 0.10,
                               width: rect.width * 0.38, height: rect.height * 0.62))
    path.addEllipse(in: CGRect(x: rect.minX + rect.width * 0.30, y: rect.minY + rect.height * 0.18,
                               width: rect.width * 0.48, height: rect.height * 0.82))
    path.addEllipse(in: CGRect(x: rect.minX + rect.width * 0.58, y: rect.minY + rect.height * 0.08,
                               width: rect.width * 0.32, height: rect.height * 0.52))
    return path
}

/// 1024×1024 koordinat sisteminde çizer (orijin sol altta).
func drawIcon(in ctx: CGContext) {
    // macOS simge ızgarası: 824 pt gövde, 100 pt kenar boşluğu.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = roundedRect(body, 186)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: rgb(0x000000, 0.35))
    ctx.addPath(squircle)
    ctx.setFillColor(rgb(0x4338CA))
    ctx.fillPath()
    ctx.restoreGState()

    // Arka plan: gök mavisi → çivit → mor
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    ctx.drawLinearGradient(
        gradient([rgb(0x38BDF8), rgb(0x6366F1), rgb(0x9333EA)], [0, 0.55, 1]),
        start: CGPoint(x: 170, y: 924), end: CGPoint(x: 854, y: 100), options: []
    )
    // Cam parlaması
    ctx.drawLinearGradient(
        gradient([rgb(0xFFFFFF, 0.36), rgb(0xFFFFFF, 0)], [0, 1]),
        start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 560), options: []
    )
    ctx.restoreGState()

    // Bulut (uzak sunucu): Copiator'daki arka disk gibi yarı saydam beyaz.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 20, color: rgb(0x1E1B4B, 0.25))
    ctx.addPath(cloudPath(in: CGRect(x: 262, y: 560, width: 500, height: 250)))
    ctx.setFillColor(rgb(0xFFFFFF, 0.58))
    ctx.fillPath()
    ctx.restoreGState()

    // Sürücü (bu Mac): opak beyaz, alt şerit ve yeşil ışık (Copiator'daki ön disk).
    let drive = CGRect(x: 236, y: 200, width: 552, height: 220)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgb(0x1E1B4B, 0.35))
    ctx.addPath(roundedRect(drive, 48))
    ctx.setFillColor(rgb(0xFFFFFF, 0.97))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(roundedRect(CGRect(x: drive.minX + 46, y: drive.minY + 40, width: drive.width - 92, height: 18), 9))
    ctx.setFillColor(rgb(0x94A3B8, 0.45))
    ctx.fillPath()
    ctx.addEllipse(in: CGRect(x: drive.maxX - 92, y: drive.minY + 76, width: 30, height: 30))
    ctx.setFillColor(rgb(0x22C55E))
    ctx.fillPath()

    // İndirme oku: buluttan sürücüye inen kalın çivit gövde ve uç.
    let arrowColor = rgb(0x312E81)
    ctx.saveGState()
    ctx.setLineCap(.round)
    ctx.setLineWidth(62)
    ctx.setStrokeColor(arrowColor)
    ctx.move(to: CGPoint(x: 512, y: 690))
    ctx.addLine(to: CGPoint(x: 512, y: 420))
    ctx.strokePath()
    let tip = CGPoint(x: 512, y: 292)
    let head = CGMutablePath()
    head.move(to: tip)
    head.addLine(to: CGPoint(x: 512 - 108, y: 426))
    head.addQuadCurve(to: CGPoint(x: 512 + 108, y: 426), control: CGPoint(x: 512, y: 408))
    head.closeSubpath()
    ctx.addPath(head)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(18)
    ctx.setFillColor(arrowColor)
    ctx.drawPath(using: .fillStroke)
    ctx.restoreGState()
}

func png(size: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    )!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    let ctx = context.cgContext
    ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    drawIcon(in: ctx)
    context.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

let fileManager = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("Descarcator-\(UUID().uuidString).iconset", isDirectory: true)
try fileManager.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? fileManager.removeItem(at: iconset) }

let variants: [(Int, String)] = [
    (16, "16x16"), (32, "16x16@2x"), (32, "32x32"), (64, "32x32@2x"),
    (128, "128x128"), (256, "128x128@2x"), (256, "256x256"), (512, "256x256@2x"),
    (512, "512x512"), (1024, "512x512@2x"),
]
for (size, name) in variants {
    try png(size: size).write(to: iconset.appendingPathComponent("icon_\(name).png"))
}

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", outputPath]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else {
    FileHandle.standardError.write("iconutil başarısız oldu\n".data(using: .utf8)!)
    exit(1)
}
if let previewPath {
    try png(size: 512).write(to: URL(fileURLWithPath: previewPath))
}
print("Simge oluşturuldu: \(outputPath)")
