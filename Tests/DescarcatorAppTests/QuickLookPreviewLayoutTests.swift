// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import DescarcatorCore
@testable import DescarcatorQuickLook
@testable import DescarcatorShared

/// Madde 123: Finder Hızlı Bakış önizlemesi (eklentinin gerçek görünümü) ekran dışında, Finder'ın varsayılan önizleme
/// boyutunda, dar bir pencerede, tam ekranda ve aradaki bir boyutta, açık ve koyu görünümde, üç dilde çizilir: zengin bir
/// özel torrent (uzun ve gizli karakterli adlar, 40 düzey derin bir yol, gizlenmiş 131 izleyici, web tohumları), 1 200
/// dosyalık bir ağaç (1 000 satır sınırı), tek dosyalı izleyicisiz bir torrent, Metalink 4 ve 3 ile okunamayan dosyalar. İçerik pencereden geniş olmamalı, çizim boş
/// olmamalı, arka plan görünüme uymalı. Her dil ve görünüm tek alt süreçte (reflexion episode 45); DESCARCATOR_SNAPSHOT_DIR
/// verilirse PNG'ler yazılır.
@Suite struct QuickLookPreviewLayoutTests {
    @Test(arguments: ["tr", "en", "ro"], [false, true])
    func previewsLayOutInEveryLanguageAndAppearance(language: String, dark: Bool) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String, dark = dark as Bool] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.runQuickLookPreviews(language: language, dark: dark) }
            exit(code)
        }
        NetworkLayoutTests.report(result)
    }

    /// Eklentinin denetleyicisi: dosyayı diskten okur, görünümü Hızlı Bakış penceresini kısıtlamadan yerleştirir; okunamayan
    /// dosyada da hata dönmez ("önizlenemiyor" görünümü).
    @MainActor @Test func controllerPresentsFilesFromDisk() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("QuickLookController-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let torrent = folder.appendingPathComponent("örnek.torrent")
        try makeTorrent(name: "örnek.iso", data: Data(count: 40_000)).write(to: torrent)
        let broken = folder.appendingPathComponent("bozuk.meta4")
        try Data("<metalink".utf8).write(to: broken)

        let controller = PreviewViewController()
        let table = StringTable(bundle: try #require(Bundle(url: packageRoot.appendingPathComponent("Resources"))))
        controller.strings = PreviewStrings(table: table, language: "ro")
        #expect(controller.view.frame.size == QuickLookPreviewView.preferredSize && controller.preferredContentSize == QuickLookPreviewView.preferredSize)
        for url in [torrent, broken, torrent] {
            try await controller.preparePreviewOfFile(at: url)
            let hosts = controller.view.subviews.compactMap { $0 as? NSHostingView<QuickLookPreviewView> }
            #expect(controller.view.subviews.count == 1 && hosts.count == 1)
            let host = try #require(hosts.first)
            #expect(host.sizingOptions.isEmpty)
            switch host.rootView.content {
            case .torrent(let preview): #expect(url == torrent && preview.name == "örnek.iso" && preview.totalSize == 40_000)
            case .failure(let failure): #expect(url == broken && failure == .damaged(.metalink))
            case .metalink: Issue.record("beklenmeyen içerik")
            }
            #expect(host.rootView.strings.language == "ro")
        }
        // Sistemin dili izlenir: desteklenmeyen bir dilde İngilizce.
        #expect(PreviewStrings(table: table, language: "tr").t(.qlTrackers) == "İzleyiciler")
        #expect(PreviewStrings(table: table, preferredLanguages: ["de-DE", "ro-RO"]).language == "ro")
        #expect(PreviewStrings(table: table, preferredLanguages: ["de-DE"]).language == "en")
    }
}

extension PreviewStrings {
    init(table: StringTable, preferredLanguages: [String]) {
        self.init(table: table, language: AppLanguage.system.resolvedCode(preferredLanguages: preferredLanguages))
    }
}

extension WindowLayoutHarness {
    /// Finder'ın önerilen boyutu, dar bir Hızlı Bakış penceresi, tam ekran ve aradaki bir boyut.
    static let quickLookSizes = [QuickLookPreviewView.preferredSize, CGSize(width: 420, height: 360), CGSize(width: 1920, height: 1080),
                                 CGSize(width: 1100, height: 760)]

    static func quickLookSamples() -> [(name: String, content: QuickLookPreview.Content, fileName: String)] {
        let long = "Çok uzun bir torrent adı — Ünlü Şarkılar Koleksiyonu (1970–2026) [FLAC 24-bit] " + String(repeating: "gerçekten uzun ", count: 8)
        // Uzun, gizli karakterli ve 40 düzey derin adlar; 1 000 satır sınırını yalnızca ağaç örneği doldurur (düzen testleri
        // paket çalışmasında öbür testlerle aynı anda koşar, gereksiz yük bırakmasın).
        func files(_ count: Int, in folder: String) -> [TorrentMetainfo.File] {
            (0..<count).map { index in
                TorrentMetainfo.File(path: "\(folder)/Disc \(index / 500)/\(index % 7 == 0 ? long : "piesa") \(index)\(index == 3 ? "\u{202E}kcap.app" : "").flac",
                                     length: Int64(index) * 7_340_032)
            } + [TorrentMetainfo.File(path: "\(folder)/" + (1...40).map { "d\($0)" }.joined(separator: "/") + "/derin.txt", length: 12)]
        }
        let passkey = "0123456789abcdef0123456789abcdef"
        let rich = TorrentMetainfo(
            name: long + "\u{202E}", files: files(60, in: long), infoHash: "0123456789abcdef0123456789abcdef01234567", isPrivate: true, pieceLength: 16_777_216,
            pieceCount: 2_190_000, createdAt: Date(timeIntervalSince1970: 1_792_900_000), createdBy: "qBittorrent v5.1.2 (" + String(repeating: "x", count: 300) + ")",
            comment: "Birinci satır: " + String(repeating: "çok uzun yorum ", count: 40) + "\nİkinci satır\n\tsekmeli üçüncü satır",
            trackers: [(0..<130).map { "https://tracker\($0).example-private-tracker-with-a-long-name.org:2053/announce/\(passkey)" },
                       ["udp://tracker.opentrackr.org:1337/announce"]],
            webSeeds: ["https://mirror.example.org/pub/really/long/path/" + String(repeating: "x", count: 400), "http://seed.example.net/s"])
        let plain = TorrentMetainfo(name: "ubuntu-26.04-desktop-amd64.iso", files: [.init(path: "ubuntu-26.04-desktop-amd64.iso", length: 6_114_656_256)],
                                    infoHash: "fedcba9876543210fedcba9876543210fedcba98", pieceLength: 262_144, pieceCount: 23_326)
        // Dosya ağacı ilk ekranda görünsün diye az bilgili: derin ve uzun adlı klasörler, gizli karakterli bir ad.
        let tree = TorrentMetainfo(name: "Albüm", files: files(1_200, in: "Albüm"),
                                   trackers: [["udp://tracker.opentrackr.org:1337/announce", "https://t.example.org/a/\(passkey)/announce"]])
        let metalink4 = """
        <metalink xmlns="urn:ietf:params:xml:ns:metalink"><published>2026-10-29T12:23:23Z</published>
        <origin dynamic="true">https://dl.example.org/meta/0123456789abcdef/ubuntu.meta4?token=s3cr3t</origin><generator>MirrorBrain/2.9.2</generator>
        \((0..<30).map { index in
            "<file name=\"dizin/\(long) \(index).iso\"><size>\(index * 1_000_000_007)</size><hash type=\"sha-256\">x</hash><hash type=\"md5\">y</hash>"
                + "<pieces length=\"262144\" type=\"sha-1\"><hash>z</hash></pieces>"
                + (0..<25).map { "<url>https://mirror\($0).a-very-long-mirror-host-name.example.org/pub/\(index).iso</url>" }.joined() + "</file>"
        }.joined())
        <file name="boyutsuz.txt"><url>ftp://ftp.example.org/x</url></file></metalink>
        """
        let metalink3 = """
        <metalink version="3.0" xmlns="http://www.metalinker.org/" origin="http://example.org/film.metalink" pubdate="Sun, 15 May 2009 12:23:23 GMT"
        generator="Metalink Editor 2.0"><publisher><name>Örnek Yayıncı</name></publisher><files><file name="film.mkv"><size>9000</size>
        <verification><hash type="sha1">y</hash></verification><resources><url type="http">http://us.example.org/film.mkv</url></resources></file></files></metalink>
        """
        func metalink(_ xml: String, _ name: String) -> QuickLookPreview.Content {
            QuickLookPreview.content(of: Data(xml.utf8), kind: .metalink, fileName: name)
        }
        return [
            ("torrent-rich", .torrent(TorrentPreview(rich)), "x.torrent"),
            ("torrent-plain", .torrent(TorrentPreview(plain)), "ubuntu.torrent"),
            ("torrent-tree", .torrent(TorrentPreview(tree)), "albüm.torrent"),
            ("metalink4", metalink(metalink4, "Çok uzun bir Metalink dosyasının adı " + String(repeating: "ve devamı ", count: 12) + ".meta4"), "m.meta4"),
            ("metalink3", metalink(metalink3, "film.metalink"), "film.metalink"),
            ("too-large", .failure(.tooLarge), "büyük.torrent"),
            ("damaged", .failure(.damaged(.torrent)), String(repeating: "bozuk ", count: 60) + "\u{202E}.torrent"),
            ("unreadable", .failure(.unreadable), "okunamayan.meta4"),
        ]
    }

    /// - Returns: 0 başarı; 2 dil tabloları yok; 40 içerik pencereden geniş; 41 çizim alınamadı; 42 arka plan görünüme uymuyor;
    ///   43 neredeyse hiçbir şey çizilmedi; 44 düzen çok uzun sürdü; 45 örnek beklenen türde değil; 46 ölçüm fazla geniş bir
    ///   satırı göremiyor (denetim boşa çalışırdı).
    static func runQuickLookPreviews(language: String, dark: Bool) -> Int32 {
        _ = NSApplication.shared
        guard let bundle = Bundle(url: packageRoot.appendingPathComponent("Resources")) else { return 2 }
        let strings = PreviewStrings(table: StringTable(bundle: bundle), language: language)
        let samples = quickLookSamples()
        guard samples.filter({ if case .metalink = $0.content { true } else { false } }).count == 2 else { return 45 }
        // Ölçümün kendisi sınanır: görünümle aynı biçimde ölçülen, bilerek fazla geniş bir satır yakalanmalı.
        let tooWide = VStack(alignment: .leading, spacing: QuickLookPreviewView.rowSpacing) {
            Text(strings.t(.qlFiles))
            HStack { Text(strings.t(.qlMore, 3)); Color.clear.frame(width: 600, height: 1) }
        }.padding(.horizontal, QuickLookPreviewView.horizontalPadding)
        guard NSHostingController(rootView: tooWide).sizeThatFits(in: CGSize(width: 420, height: 10_000)).width > 420 else { return 46 }
        for sample in samples {
            let view = QuickLookPreviewView(content: sample.content, fileName: sample.fileName, strings: strings)
            // Sütun en çok `maxColumnWidth` genişliğindedir: 1100 ve 1920 noktada aynı genişlik bir kez ölçülür.
            var measuredWidths = Set<CGFloat>()
            for size in quickLookSizes {
                let started = Date()
                let name = "\(language)-quicklook-\(sample.name)-\(dark ? "dark" : "light")-\(Int(size.width))x\(Int(size.height))"
                let measures = measuredWidths.insert(min(size.width, QuickLookPreviewView.maxColumnWidth)).inserted
                let code = renderQuickLook(view, size: size, dark: dark, name: name, measuresWidth: measures)
                if code != 0 { return code }
                if Date().timeIntervalSince(started) > 8 {
                    FileHandle.standardError.write(Data("\(name): layout took \(Int(Date().timeIntervalSince(started))) s\n".utf8))
                    return 44
                }
            }
        }
        return 0
    }

    static func renderQuickLook(_ view: QuickLookPreviewView, size: CGSize, dark: Bool, name: String, measuresWidth: Bool = true) -> Int32 {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        // Genişlik: bölümler kaydırma alanı ve çerçeveler olmadan, sütunun gerçekten aldığı genişlikle ölçülür.
        if measuresWidth {
            let measuring = NSHostingController(rootView: view.measuredContent.environment(\.locale, view.strings.locale))
            measuring.view.appearance = appearance
            let width = min(size.width, QuickLookPreviewView.maxColumnWidth)
            let wanted = measuring.sizeThatFits(in: CGSize(width: width, height: 200_000))
            guard wanted.width <= width + 0.5 else {
                FileHandle.standardError.write(Data("\(name): content wants \(Int(wanted.width)) pt of \(Int(width))\n".utf8))
                return 40
            }
        }
        // Eklentideki gibi: NSHostingView, Hızlı Bakış penceresini kısıtlamadan verilen boyutu doldurur.
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = OffscreenWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFrontRegardless()
        defer { window.close() }
        for _ in 0..<3 {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        guard abs(host.frame.width - size.width) < 1, abs(host.frame.height - size.height) < 1,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                         bitsPerPixel: 32), let pixels = rep.bitmapData else {
            FileHandle.standardError.write(Data("\(name): host \(host.frame.size) for \(size)\n".utf8))
            return 41
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        if let directory = ProcessInfo.processInfo.environment["DESCARCATOR_SNAPSHOT_DIR"] {
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
        // Parlaklıklar (her üç pikselden biri): en sık görülen değer arka plandır; ondan belirgin biçimde ayrılanlar içeriktir.
        var histogram = [Int](repeating: 0, count: 33)
        var luminances: [Double] = []
        for y in stride(from: 0, to: rep.pixelsHigh, by: 3) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 3) {
                let offset = y * rep.bytesPerRow + x * 4
                let lum = (0.2126 * Double(pixels[offset]) + 0.7152 * Double(pixels[offset + 1]) + 0.0722 * Double(pixels[offset + 2])) / 255
                luminances.append(lum)
                histogram[Int((lum * 32).rounded())] += 1
            }
        }
        let background = Double(histogram.indices.max { histogram[$0] < histogram[$1] } ?? 0) / 32
        guard dark ? background < 0.3 : background > 0.85 else {
            FileHandle.standardError.write(Data("\(name): background luminance \(background)\n".utf8))
            return 42
        }
        let content = luminances.filter { abs($0 - background) > 0.25 }.count
        guard content >= max(30, luminances.count / 2_000) else {
            FileHandle.standardError.write(Data("\(name): only \(content) of \(luminances.count) samples drawn\n".utf8))
            return 43
        }
        return 0
    }
}
