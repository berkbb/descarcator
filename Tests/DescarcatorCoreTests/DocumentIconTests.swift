// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import Testing

/// Finder belge simgeleri (Scripts/make_document_icons.swift çizer): Info.plist'teki belge türleri ile
/// Resources/DocumentIcons altındaki simgeler tutarlı olmalı. Paketteki kopyaları Scripts/verify_bundle.sh denetler.
@Suite struct DocumentIconTests {
    private static let iconFolder = packageRoot.appendingPathComponent("Resources/DocumentIcons", isDirectory: true)

    private func infoPlist() throws -> [String: Any] {
        let data = try Data(contentsOf: packageRoot.appendingPathComponent("Support/Info.plist"))
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    private func icon(_ name: String) throws -> NSImage {
        try #require(NSImage(contentsOf: Self.iconFolder.appendingPathComponent("\(name).icns")), "\(name).icns")
    }

    /// Simgenin verilen piksel boyutundaki görüntüsü (RGBA, öncesinde çizilmeden: dosyadaki PNG olduğu gibi).
    private func bitmap(_ image: NSImage, pixels: Int) throws -> NSBitmapImageRep {
        let rep = try #require(image.representations.compactMap { $0 as? NSBitmapImageRep }.first { $0.pixelsWide == pixels && $0.pixelsHigh == pixels }, "\(pixels) px")
        return rep
    }

    /// Her belge türü kendi simgesini adlandırır ve dosyası vardır; Descarcator kendini varsayılan yapmaz.
    @Test func everyDocumentTypeHasItsIcon() throws {
        let types = try #require(try infoPlist()["CFBundleDocumentTypes"] as? [[String: Any]])
        let icons = Dictionary(uniqueKeysWithValues: try types.map { type in
            (try #require((type["LSItemContentTypes"] as? [String])?.first), try #require(type["CFBundleTypeIconFile"] as? String))
        })
        #expect(icons == ["org.bittorrent.torrent": "torrent", "org.metalinker.metalink": "metalink"])
        for type in types {
            #expect(type["LSHandlerRank"] as? String == "Alternate", "simgeler kullanıcı Descarcator'ı varsayılan yaptığında görünür")
        }
        for name in icons.values {
            #expect(FileManager.default.fileExists(atPath: Self.iconFolder.appendingPathComponent("\(name).icns").path), "\(name).icns")
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.iconFolder.path).filter { $0.hasSuffix(".icns") }
        #expect(Set(files) == Set(icons.values.map { "\($0).icns" }), "pakete kullanılmayan simge kopyalanmaz")
        // Metalink'in iki uzantısı (.metalink, .meta4) aynı türdedir; ikisi de aynı simgeyi alır.
        let imported = try #require(try infoPlist()["UTImportedTypeDeclarations"] as? [[String: Any]])
        let metalink = try #require(imported.first { $0["UTTypeIdentifier"] as? String == "org.metalinker.metalink" })
        let tags = try #require(metalink["UTTypeTagSpecification"] as? [String: Any])
        #expect(tags["public.filename-extension"] as? [String] == ["metalink", "meta4"])
    }

    /// Her simgede 16'dan 1024 piksele (512@2x) bütün görüntüler bulunur.
    @Test(arguments: ["torrent", "metalink"])
    func iconHasEveryRepresentation(name: String) throws {
        let image = try icon(name)
        let pixels = Set(image.representations.map(\.pixelsWide))
        #expect(pixels.isSuperset(of: [16, 32, 64, 128, 256, 512, 1024]), "\(name): \(pixels.sorted())")
        for rep in image.representations { #expect(rep.pixelsWide == rep.pixelsHigh) }
    }

    /// Simgeler boş değildir: sayfa saydam zeminin üstündedir, ortasında degradeli kare, altında etiket vardır.
    @Test(arguments: ["torrent", "metalink"], [1024, 512, 32, 16])
    func iconIsNotBlank(name: String, pixels: Int) throws {
        let rep = try bitmap(try icon(name), pixels: pixels)
        let corner = try #require(rep.colorAt(x: 0, y: 0))
        #expect(corner.alphaComponent < 0.05, "köşe saydam")
        let middle = try #require(rep.colorAt(x: pixels / 2, y: pixels / 2)?.usingColorSpace(.sRGB))
        #expect(middle.alphaComponent > 0.95)
        var opaque = 0, colored = 0, white = 0
        let step = max(1, pixels / 64)
        for y in stride(from: 0, to: pixels, by: step) {
            for x in stride(from: 0, to: pixels, by: step) {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.9 else { continue }
                opaque += 1
                if color.blueComponent - color.redComponent > 0.2 { colored += 1 }
                if color.redComponent > 0.9 && color.greenComponent > 0.9 && color.blueComponent > 0.9 { white += 1 }
            }
        }
        let samples = (pixels / step) * (pixels / step)
        #expect(Double(opaque) / Double(samples) > 0.35, "\(name) \(pixels) px: sayfa")
        #expect(Double(colored) / Double(opaque) > 0.2, "\(name) \(pixels) px: degradeli kare ve etiket")
        #expect(Double(white) / Double(opaque) > 0.2, "\(name) \(pixels) px: beyaz sayfa")
    }

    /// İki simge birbirinden ayrılır: farklı renk ve çizim (BitTorrent mavi-çivit, Metalink çivit-mor).
    @Test func iconsDiffer() throws {
        let torrent = try bitmap(try icon("torrent"), pixels: 512)
        let metalink = try bitmap(try icon("metalink"), pixels: 512)
        #expect(torrent.representation(using: .png, properties: [:]) != metalink.representation(using: .png, properties: [:]))
        var different = 0, opaque = 0
        for y in stride(from: 0, to: 512, by: 8) {
            for x in stride(from: 0, to: 512, by: 8) {
                guard let a = torrent.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), let b = metalink.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      a.alphaComponent > 0.9 else { continue }
                opaque += 1
                let distance = abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent)
                if distance > 0.25 { different += 1 }
            }
        }
        #expect(Double(different) / Double(opaque) > 0.1, "simgeler birbirine fazla benziyor")
        // Karenin sol üst rengi: BitTorrent gök mavisi (kırmızısı düşük), Metalink çivit (kırmızısı yüksek).
        let torrentTile = try #require(torrent.colorAt(x: 180, y: 200)?.usingColorSpace(.sRGB))
        let metalinkTile = try #require(metalink.colorAt(x: 180, y: 200)?.usingColorSpace(.sRGB))
        #expect(metalinkTile.redComponent - torrentTile.redComponent > 0.1)
    }

    /// Paket boyutu: iki simge birlikte 2 MB'ı geçmez (Arhivar'da biçim başına simgeler ~10 MB tutuyordu).
    @Test func iconsStaySmall() throws {
        var total = 0
        for name in ["torrent", "metalink"] {
            let attributes = try FileManager.default.attributesOfItem(atPath: Self.iconFolder.appendingPathComponent("\(name).icns").path)
            total += try #require(attributes[.size] as? Int)
        }
        #expect(total < 2_000_000, "\(total) bayt")
    }
}
