// SPDX-License-Identifier: GPL-3.0-or-later
// Descarcator varsayılan uygulama olduğunda Finder'da .torrent ve Metalink (.metalink, .meta4) dosyalarının gösterdiği
// belge simgelerini çizer (Arhivar'ın make_document_icons.swift'inden uyarlandı). Kıvrık köşeli beyaz sayfanın ortasında
// uygulama simgesinin degradesiyle (gök mavisi → çivit → mor) dolu küçük bir kare ve onda beyaz bir çizim, altta aynı
// degradeli etiket: TORRENT (indirme okunun çevresinde eşler) ve METALINK (üç yansı sunucusundan tek bir indirme).
// Etiketler dosya biçiminin adıdır; çevrilmez.
//
// Kullanım: swift Scripts/make_document_icons.swift Resources/DocumentIcons [--preview önizleme.png]
import AppKit

// MARK: - Yardımcılar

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

func fill(_ ctx: CGContext, _ path: CGPath, _ color: CGColor) {
    ctx.addPath(path)
    ctx.setFillColor(color)
    ctx.fillPath()
}

func withShadow(_ ctx: CGContext, offset: CGFloat, blur: CGFloat, color: CGColor, _ body: () -> Void) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -offset), blur: blur, color: color)
    body()
    ctx.restoreGState()
}

/// Bir yolu sol üstten sağ alta, verilen renklerle (uygulama simgesindeki gibi) doldurur.
func fillDiagonal(_ ctx: CGContext, _ path: CGPath, _ colors: [CGColor], _ locations: [CGFloat]) {
    let box = path.boundingBox
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    ctx.drawLinearGradient(gradient(colors, locations), start: CGPoint(x: box.minX, y: box.maxY), end: CGPoint(x: box.maxX, y: box.minY), options: [])
    ctx.restoreGState()
}

/// Uygulama simgesindeki indirme oku (kalın gövde ve yuvarlatılmış uç), `tip` ucun konumu, `length` toplam boy.
func downloadArrow(_ ctx: CGContext, tip: CGPoint, length: CGFloat, color: CGColor) {
    let scale = length / 398 // make_icon.swift: gövde 690'dan uç 292'ye.
    ctx.saveGState()
    ctx.setLineCap(.round)
    ctx.setLineWidth(62 * scale)
    ctx.setStrokeColor(color)
    ctx.move(to: CGPoint(x: tip.x, y: tip.y + length))
    ctx.addLine(to: CGPoint(x: tip.x, y: tip.y + 128 * scale))
    ctx.strokePath()
    let head = CGMutablePath()
    head.move(to: tip)
    head.addLine(to: CGPoint(x: tip.x - 108 * scale, y: tip.y + 134 * scale))
    head.addQuadCurve(to: CGPoint(x: tip.x + 108 * scale, y: tip.y + 134 * scale), control: CGPoint(x: tip.x, y: tip.y + 116 * scale))
    head.closeSubpath()
    ctx.addPath(head)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(18 * scale)
    ctx.setFillColor(color)
    ctx.setStrokeColor(color)
    ctx.drawPath(using: .fillStroke)
    ctx.restoreGState()
}

// MARK: - Biçimler

struct Format {
    /// .icns dosyasının adı (Info.plist'teki CFBundleTypeIconFile).
    let name: String
    /// Sayfanın altındaki etiket (dosya biçiminin adı, çevrilmez).
    let label: String
    /// Karenin ve etiketin degradesi (uygulama simgesinin renklerinden).
    let colors: [UInt32]
    /// Sayfanın üstündeki ince parıltının rengi.
    let tint: UInt32
    let glyph: (CGContext, CGRect) -> Void
}

/// Eş sürüsü: indirme okunun çevresinde, halka hâlinde birbirine bağlı altı eş (BitTorrent).
func swarm(_ ctx: CGContext, _ tile: CGRect) {
    let side = tile.width
    let center = CGPoint(x: tile.midX, y: tile.midY)
    let radius = side * 0.33
    let peers = (0..<6).map { index -> CGPoint in
        let angle = CGFloat.pi / 2 + CGFloat(index) * CGFloat.pi / 3
        return CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
    }
    ctx.saveGState()
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.55))
    ctx.setLineWidth(side * 0.028)
    ctx.setLineCap(.round)
    for index in peers.indices {
        ctx.move(to: peers[index])
        ctx.addLine(to: peers[(index + 1) % peers.count])
    }
    ctx.strokePath()
    ctx.restoreGState()
    let dot = side * 0.12
    withShadow(ctx, offset: side * 0.01, blur: side * 0.03, color: rgb(0x1E1B4B, 0.3)) {
        for peer in peers {
            fill(ctx, CGPath(ellipseIn: CGRect(x: peer.x - dot / 2, y: peer.y - dot / 2, width: dot, height: dot), transform: nil), rgb(0xFFFFFF))
        }
    }
    // Ortadaki beyaz daire ve onda uygulamanın çivit oku: sürüden bu Mac'e inen dosya.
    let hub = side * 0.4
    withShadow(ctx, offset: side * 0.015, blur: side * 0.04, color: rgb(0x1E1B4B, 0.35)) {
        fill(ctx, CGPath(ellipseIn: CGRect(x: center.x - hub / 2, y: center.y - hub / 2, width: hub, height: hub), transform: nil), rgb(0xFFFFFF, 0.97))
    }
    downloadArrow(ctx, tip: CGPoint(x: center.x, y: center.y - hub * 0.3), length: hub * 0.6, color: rgb(0x312E81))
}

/// Yansılar: üstte üç sunucu, çizgileri tek noktada birleşir ve aşağıya tek bir indirme oku iner (Metalink).
func mirrors(_ ctx: CGContext, _ tile: CGRect) {
    let side = tile.width
    let serverWidth = side * 0.22, serverHeight = side * 0.13
    let top = tile.maxY - side * 0.12 - serverHeight
    let xs = [tile.midX - side * 0.28, tile.midX, tile.midX + side * 0.28]
    let join = CGPoint(x: tile.midX, y: tile.minY + side * 0.5)
    ctx.saveGState()
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.6))
    ctx.setLineWidth(side * 0.03)
    ctx.setLineCap(.round)
    for x in xs {
        ctx.move(to: CGPoint(x: x, y: top))
        ctx.addLine(to: join)
    }
    ctx.strokePath()
    ctx.restoreGState()
    withShadow(ctx, offset: side * 0.01, blur: side * 0.03, color: rgb(0x1E1B4B, 0.3)) {
        for x in xs {
            let server = CGRect(x: x - serverWidth / 2, y: top, width: serverWidth, height: serverHeight)
            fill(ctx, roundedRect(server, serverHeight * 0.3), rgb(0xFFFFFF))
        }
    }
    // Sunucuların yeşil ışıkları (uygulama simgesindeki sürücü gibi).
    for x in xs {
        let light = serverHeight * 0.32
        fill(ctx, CGPath(ellipseIn: CGRect(x: x + serverWidth * 0.22, y: top + (serverHeight - light) / 2, width: light, height: light), transform: nil), rgb(0x22C55E))
    }
    // Birleşme noktasından inen ok, beyaz bir dairenin üstünde.
    let hub = side * 0.36
    let hubRect = CGRect(x: tile.midX - hub / 2, y: tile.minY + side * 0.1, width: hub, height: hub)
    withShadow(ctx, offset: side * 0.015, blur: side * 0.04, color: rgb(0x1E1B4B, 0.35)) {
        fill(ctx, CGPath(ellipseIn: hubRect, transform: nil), rgb(0xFFFFFF, 0.97))
    }
    downloadArrow(ctx, tip: CGPoint(x: hubRect.midX, y: hubRect.midY - hub * 0.3), length: hub * 0.6, color: rgb(0x312E81))
}

let formats: [Format] = [
    Format(name: "torrent", label: "TORRENT", colors: [0x38BDF8, 0x6366F1], tint: 0x38BDF8) { swarm($0, $1) },
    Format(name: "metalink", label: "METALINK", colors: [0x6366F1, 0x9333EA], tint: 0x9333EA) { mirrors($0, $1) },
]

// MARK: - Sayfa

/// macOS belge simgesi: kıvrık köşeli beyaz sayfa, ortada degradeli kare ve çizimi, altta degradeli etiket.
/// 32 piksel ve altında etiket okunmaz; yalnızca kare büyütülerek gösterilir.
func drawDocument(_ format: Format, in ctx: CGContext, pixelSize: Int) {
    let compact = pixelSize <= 32
    let page = CGRect(x: 184, y: 56, width: 656, height: 912)
    let fold: CGFloat = 190
    let radius: CGFloat = 44
    let colors = format.colors.map { rgb($0) }

    // Kıvrık köşeli sayfa yolu (sağ üst köşe kesik).
    let outline = CGMutablePath()
    outline.move(to: CGPoint(x: page.minX + radius, y: page.minY))
    outline.addLine(to: CGPoint(x: page.maxX - radius, y: page.minY))
    outline.addArc(tangent1End: CGPoint(x: page.maxX, y: page.minY), tangent2End: CGPoint(x: page.maxX, y: page.minY + radius), radius: radius)
    outline.addLine(to: CGPoint(x: page.maxX, y: page.maxY - fold))
    outline.addLine(to: CGPoint(x: page.maxX - fold, y: page.maxY))
    outline.addLine(to: CGPoint(x: page.minX + radius, y: page.maxY))
    outline.addArc(tangent1End: CGPoint(x: page.minX, y: page.maxY), tangent2End: CGPoint(x: page.minX, y: page.maxY - radius), radius: radius)
    outline.addLine(to: CGPoint(x: page.minX, y: page.minY + radius))
    outline.addArc(tangent1End: CGPoint(x: page.minX, y: page.minY), tangent2End: CGPoint(x: page.minX + radius, y: page.minY), radius: radius)
    outline.closeSubpath()

    withShadow(ctx, offset: 10, blur: 24, color: rgb(0x000000, 0.28)) {
        fill(ctx, outline, rgb(0xFFFFFF))
    }
    ctx.saveGState()
    ctx.addPath(outline)
    ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0xFFFFFF), rgb(0xF1F5F9)], [0, 1]), start: CGPoint(x: page.midX, y: page.maxY), end: CGPoint(x: page.midX, y: page.minY), options: [])
    // Sayfanın üstünde biçimin renginde ince bir parıltı.
    ctx.drawLinearGradient(gradient([rgb(format.tint, 0.14), rgb(format.tint, 0)], [0, 1]), start: CGPoint(x: page.midX, y: page.maxY), end: CGPoint(x: page.midX, y: page.midY), options: [])
    ctx.restoreGState()
    ctx.addPath(outline)
    ctx.setStrokeColor(rgb(0x0F172A, 0.14))
    ctx.setLineWidth(4)
    ctx.strokePath()

    // Kıvrık köşe
    let corner = CGMutablePath()
    corner.move(to: CGPoint(x: page.maxX - fold, y: page.maxY))
    corner.addLine(to: CGPoint(x: page.maxX - fold, y: page.maxY - fold + 36))
    corner.addArc(tangent1End: CGPoint(x: page.maxX - fold, y: page.maxY - fold), tangent2End: CGPoint(x: page.maxX - fold + 36, y: page.maxY - fold), radius: 36)
    corner.addLine(to: CGPoint(x: page.maxX, y: page.maxY - fold))
    corner.closeSubpath()
    withShadow(ctx, offset: 6, blur: 14, color: rgb(0x000000, 0.2)) {
        ctx.saveGState()
        ctx.addPath(corner)
        ctx.clip()
        ctx.drawLinearGradient(gradient([rgb(0xE2E8F0), rgb(0xFFFFFF)], [0, 1]), start: CGPoint(x: page.maxX, y: page.maxY), end: CGPoint(x: page.maxX - fold, y: page.maxY - fold), options: [])
        ctx.restoreGState()
    }
    ctx.addPath(corner)
    ctx.setStrokeColor(rgb(0x0F172A, 0.12))
    ctx.setLineWidth(4)
    ctx.strokePath()

    // Uygulama simgesi gibi degradeli kare ve cam parlaması; çizim onun içinde.
    let side: CGFloat = compact ? 500 : 400
    let tile = CGRect(x: page.midX - side / 2, y: compact ? page.minY + 170 : page.minY + 318, width: side, height: side)
    let tilePath = roundedRect(tile, side * 0.225)
    withShadow(ctx, offset: 8, blur: 20, color: rgb(0x312E81, 0.35)) {
        fill(ctx, tilePath, colors.last!)
    }
    fillDiagonal(ctx, tilePath, colors, [0, 1])
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.3), rgb(0xFFFFFF, 0)], [0, 1]), start: CGPoint(x: tile.midX, y: tile.maxY), end: CGPoint(x: tile.midX, y: tile.midY), options: [])
    ctx.restoreGState()
    format.glyph(ctx, tile)

    // Etiket
    guard !compact else { return }
    let pill = CGRect(x: page.minX + 96, y: page.minY + 96, width: page.width - 192, height: 168)
    withShadow(ctx, offset: 6, blur: 14, color: rgb(0x312E81, 0.3)) {
        fill(ctx, roundedRect(pill, 52), colors.last!)
    }
    fillDiagonal(ctx, roundedRect(pill, 52), colors, [0, 1])
    // Uzun etiketler (METALINK) şeride sığacak kadar küçültülür.
    func makeText(_ size: CGFloat) -> (NSAttributedString, NSFont) {
        let base = NSFont.systemFont(ofSize: size, weight: .heavy)
        let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
        return (NSAttributedString(string: format.label, attributes: [.font: font, .foregroundColor: NSColor.white, .kern: size * 0.03]), font)
    }
    var (text, font) = makeText(112)
    var bounds = text.boundingRect(with: CGSize(width: 2000, height: 400), options: [.usesLineFragmentOrigin])
    let room = pill.width - 72
    if bounds.width > room {
        (text, font) = makeText(112 * room / bounds.width)
        bounds = text.boundingRect(with: CGSize(width: 2000, height: 400), options: [.usesLineFragmentOrigin])
    }
    let previous = NSGraphicsContext.current
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    text.draw(at: CGPoint(x: pill.midX - bounds.width / 2, y: pill.midY - bounds.height / 2 - font.descender * 0.35))
    NSGraphicsContext.current = previous
}

// MARK: - Çıktı

func png(_ format: Format, size: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    )!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    let ctx = context.cgContext
    ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    drawDocument(format, in: ctx, pixelSize: size)
    context.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

let arguments = Array(CommandLine.arguments.dropFirst())
let outputDirectory = URL(fileURLWithPath: arguments.first ?? "DocumentIcons", isDirectory: true)
let previewPath = arguments.firstIndex(of: "--preview").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
let fileManager = FileManager.default
try fileManager.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

// Yalnızca iki simge olduğu için 1024 piksel (512@2x) da eklenir: Finder'ın Galeri ve büyük simge görünümlerinde ve
// Retina'daki Quick Look'ta keskin kalır (Arhivar'ın altı simgesinde dosya boyutu için çıkarılmıştı).
let variants: [(Int, String)] = [
    (16, "16x16"), (32, "16x16@2x"), (32, "32x32"), (64, "32x32@2x"),
    (128, "128x128"), (256, "128x128@2x"), (256, "256x256"), (512, "256x256@2x"),
    (512, "512x512"), (1024, "512x512@2x"),
]

for format in formats {
    let iconset = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("Descarcator-\(format.name)-\(UUID().uuidString).iconset", isDirectory: true)
    try fileManager.createDirectory(at: iconset, withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(at: iconset) }
    for (size, name) in variants {
        try png(format, size: size).write(to: iconset.appendingPathComponent("icon_\(name).png"))
    }
    let output = outputDirectory.appendingPathComponent("\(format.name).icns")
    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
    try iconutil.run()
    iconutil.waitUntilExit()
    guard iconutil.terminationStatus == 0 else {
        FileHandle.standardError.write("iconutil başarısız oldu: \(format.name)\n".data(using: .utf8)!)
        exit(1)
    }
    print("Belge simgesi oluşturuldu: \(output.path)")
}

// İsteğe bağlı önizleme: her simge 256, 128, 32 ve 16 piksel boyutunda, yan yana (küçükler gerçek boyutlarından büyütülür).
if let previewPath {
    let cell = 280
    let sizes = [256, 128, 32, 16]
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: cell * sizes.count, pixelsHigh: cell * formats.count, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    let ctx = context.cgContext
    ctx.setFillColor(rgb(0xE5E7EB))
    ctx.fill(CGRect(x: 0, y: 0, width: cell * sizes.count, height: cell * formats.count))
    for (row, format) in formats.enumerated() {
        for (column, size) in sizes.enumerated() {
            let image = NSImage(data: png(format, size: size))!
            let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
            ctx.interpolationQuality = size < 64 ? .none : .high
            let shown = size < 64 ? size * (size == 16 ? 8 : 4) : 256
            let origin = (cell - shown) / 2
            ctx.draw(cg, in: CGRect(x: column * cell + origin, y: (formats.count - 1 - row) * cell + origin, width: shown, height: shown))
        }
    }
    context.flushGraphics()
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: previewPath))
    print("Önizleme: \(previewPath)")
}
