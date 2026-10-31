// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 82: FAT32 ve exFAT hedefleri. 4 GiB sınırı sahte bağlama tablosuyla (gerçek 4 GiB veri yazılmaz), uygun ad
/// gerçek bir exFAT disk görüntüsünde ve gerçek aria2 ile sınanır.
@Suite(.serialized) @MainActor struct FileSystemAppTests {
    /// Bencode'lu torrent: dosyaların uzunlukları yalnızca sayıdır, veri yoktur (parça özetleri sıfır).
    static func torrent(name: String, files: [(path: String, length: Int64)], pieceLength: Int64 = 16 << 20) -> Data {
        let total = files.map(\.length).reduce(0, +)
        let pieces = Int((total + pieceLength - 1) / pieceLength)
        var info = Data()
        if files.count == 1 {
            info += Data("d6:lengthi\(files[0].length)e".utf8)
        } else {
            info += Data("d5:filesl".utf8)
            for file in files { info += Data("d6:lengthi\(file.length)e4:pathl\(file.path.utf8.count):\(file.path)ee".utf8) }
            info += Data("e".utf8)
        }
        info += Data("4:name\(name.utf8.count):\(name)12:piece lengthi\(pieceLength)e6:pieces\(pieces * 20):".utf8)
        info += Data(count: pieces * 20)
        info += Data("e".utf8)
        return Data("d4:info".utf8) + info + Data("e".utf8)
    }

    /// FAT32 klasörüne eklenen torrentte 4 GiB'tan büyük dosya seçilmemiş eklenir; tek dosyalık 5 GiB'lık torrent hiç
    /// eklenemez. Klasör APFS bir diske değişince sınır kalkar.
    @Test func filesOver4GiBAreLeftOutOnFat32() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let probe = FakeDiskProbe()
        let usb = "/Volumes/DescFAT-\(UUID().uuidString.prefix(6))"
        probe.attach(usb, name: "USB", uuid: "FAT-UUID", type: "msdos")
        model.diskProbe = probe
        let fat = URL(fileURLWithPath: usb + "/Filmler", isDirectory: true)
        let big: Int64 = 5 << 30
        let multi = fixture.root.appendingPathComponent("arsiv.torrent")
        try Self.torrent(name: "Arsiv", files: [("film.mkv", big), ("notlar.txt", 12)]).write(to: multi)
        let single = fixture.root.appendingPathComponent("tek.torrent")
        try Self.torrent(name: "tek.iso", files: [("tek.iso", big)]).write(to: single)

        model.beginAddTorrents([ClassifiedLink(text: multi.path, kind: .torrentFile, line: 1),
                                ClassifiedLink(text: single.path, kind: .torrentFile, line: 2)], folder: fat)
        var item = try #require(model.currentPendingTorrent)
        #expect(item.fileSizeLimit == DestinationFileSystem.fatMaxFileSize)
        #expect(item.tooLargeFiles == [0] && item.effectiveWanted == [false, true] && item.canAdd)
        #expect(item.selectedSize == 12)
        model.skipCurrentPendingTorrent()
        item = try #require(model.currentPendingTorrent)
        #expect(item.tooLargeFiles == [0] && !item.canAdd, "tek dosyalık torrent eklenemez")
        // Başka bir diskteki klasör seçilince sınır kalkar.
        model.updateCurrentPendingTorrent { $0.destination = fixture.root }
        item = try #require(model.currentPendingTorrent)
        #expect(item.fileSizeLimit == nil && item.tooLargeFiles.isEmpty && item.canAdd)
        model.cancelAddTorrents()
        #expect(model.destinationFileSystem(of: fat) == .fat && model.destinationFileSystem(of: fixture.root) == .other)
    }

    /// Gerçek exFAT disk görüntüsü: adı ":" içeren bağlantı aria2 ile uygun, boş bir adla ("a_b 2.txt") iner; aynı adlı var
    /// olan dosyaya dokunulmaz ve diskte ":" içeren hiçbir öğe oluşmaz.
    @Test func aColonNameLandsWithASafeFreeNameOnExfat() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let disk = try AppTestDiskImage(in: fixture.root.appendingPathComponent("images", isDirectory: true), fileSystem: "ExFAT")
        defer { disk.cleanUp() }
        let model = fixture.model
        await model.launch()
        let www = fixture.root.appendingPathComponent("www", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        let payload = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 13) })
        try payload.write(to: www.appendingPathComponent("a:b.txt"))
        let (server, port) = try await fixture.serve(www)
        defer { Task { await server.terminate(gracePeriod: 2) } }
        let mount = try #require(disk.mountPoint)
        #expect(model.destinationFileSystem(of: mount) == .exfat)
        let target = mount.appendingPathComponent("Indirilenler", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let existing = target.appendingPathComponent("a_b.txt")
        try Data("var olan".utf8).write(to: existing)

        let link = try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/a%3Ab.txt"))
        #expect(await model.add([link], directory: target).isEmpty)
        #expect(await waitUntil(model, timeout: 40) { model.transfers.first?.status == .completed })
        let names = try FileManager.default.contentsOfDirectory(atPath: target.path).filter { !$0.hasPrefix("._") }.sorted()
        #expect(names == ["a_b 2.txt", "a_b.txt"], "\(names)")
        #expect(try Data(contentsOf: target.appendingPathComponent("a_b 2.txt")) == payload)
        #expect(try Data(contentsOf: existing) == Data("var olan".utf8))
        #expect(model.transfers.first?.localPath?.lastPathComponent == "a_b 2.txt")
        await fixture.shutdown()
        disk.cleanUp()
        #expect(!AppTestDiskImage.attachedTestImages().contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }

    /// Madde 200: gerçek exFAT disk görüntüsü ve yerel gönderen. "a:b" torrentinin içindeki "c?.txt" ve "d:e/f*.txt" hazırlık
    /// klasöründe yeniden adlandırılır ve "a_b/c_.txt", "a_b/d_e/f_.txt" olarak iner; klasördeki aynı adlı "c_.txt"e
    /// dokunulmaz, diskte uygun olmayan adlı hiçbir öğe oluşmaz.
    @Test func namesInsideATorrentFolderLandPortableOnExfat() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let disk = try AppTestDiskImage(in: fixture.root.appendingPathComponent("images", isDirectory: true), fileSystem: "ExFAT")
        defer { disk.cleanUp() }
        let model = fixture.model
        try bindAppTransmissionToLoopback(fixture)
        await model.launch()
        let seeder = try await LocalSeeder(root: fixture.root)
        defer { await seeder.stop() }
        let first = Data((0..<294_912).map { UInt8(truncatingIfNeeded: $0 &* 29 &+ 1) })
        let second = Data((0..<40_000).map { UInt8(truncatingIfNeeded: $0 &* 5 &+ 3) })
        let (torrent, hash) = makeMultiFileTorrent(name: "a:b", files: [("c?.txt", first), ("d:e/f*.txt", second)])
        try await seeder.seed(torrent, files: [("a:b/c?.txt", first), ("a:b/d:e/f*.txt", second)])
        let mount = try #require(disk.mountPoint)
        let target = mount.appendingPathComponent("Torrentler", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let existing = target.appendingPathComponent("c_.txt")
        try Data("var olan".utf8).write(to: existing)
        let file = fixture.root.appendingPathComponent("ab.torrent")
        try torrent.write(to: file)
        try seeder.introduce(hash, to: model)

        #expect(await model.add([ClassifiedLink(text: file.path, kind: .torrentFile, line: 1)], directory: target).isEmpty)
        #expect(model.toast?.message == fixture.settings.t(.toastDiskRenamedMany, 4), "üst klasör, iki dosya ve bir klasör")
        let id = TransferID(engine: .transmission, native: hash)
        #expect(await waitUntil(model, timeout: 60) { model.transfer(id)?.status == .seeding })
        let folder = target.appendingPathComponent("a_b", isDirectory: true)
        #expect(try Data(contentsOf: folder.appendingPathComponent("c_.txt")) == first)
        #expect(try Data(contentsOf: folder.appendingPathComponent("d_e/f_.txt")) == second)
        let items = ((FileManager.default.enumerator(atPath: target.path)?.allObjects as? [String]) ?? [])
            .filter { !($0 as NSString).lastPathComponent.hasPrefix("._") }.sorted()
        #expect(items == ["a_b", "a_b/c_.txt", "a_b/d_e", "a_b/d_e/f_.txt", "c_.txt"], "\(items)")
        #expect(try Data(contentsOf: existing) == Data("var olan".utf8))
        await fixture.shutdown()
        disk.cleanUp()
        #expect(!AppTestDiskImage.attachedTestImages().contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }

    /// Madde 201: sunucu adı `Content-Disposition` ile "c:d?.txt" olarak veriyor. exFAT diske eklemeden önce HEAD isteği
    /// gönderilir ve aria2 dosyayı `out` ile "c_d_.txt" olarak indirir.
    @Test func aContentDispositionNameLandsPortableOnExfat() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let disk = try AppTestDiskImage(in: fixture.root.appendingPathComponent("images", isDirectory: true), fileSystem: "ExFAT")
        defer { disk.cleanUp() }
        let model = fixture.model
        await model.launch()
        let payload = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) })
        let server = try NamingHTTPServer(files: ["c:d?.txt": payload], redirects: [:], dispositions: ["7": "c:d?.txt"])
        try await server.start()
        defer { server.stop() }
        let mount = try #require(disk.mountPoint)
        let target = mount.appendingPathComponent("Indirilenler", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)

        let link = try #require(LinkClassifier.classify(server.url("dl?id=7")))
        #expect(await model.add([link], directory: target).isEmpty)
        #expect(model.toast?.message == fixture.settings.t(.toastDiskRenamed, "c:d?.txt", "c_d_.txt"))
        #expect(await waitUntil(model, timeout: 40) { model.transfers.first?.status == .completed })
        let names = try FileManager.default.contentsOfDirectory(atPath: target.path).filter { !$0.hasPrefix("._") }.sorted()
        #expect(names == ["c_d_.txt"], "\(names)")
        #expect(try Data(contentsOf: target.appendingPathComponent("c_d_.txt")) == payload)
        await fixture.shutdown()
        disk.cleanUp()
        #expect(!AppTestDiskImage.attachedTestImages().contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }
}

// MARK: - Düzen

/// Bağlantı Ekle sayfasının FAT32 notu (madde 82) her dilde 600 noktaya sığar ve en küçük ekranda (560 nk) sayfa ekrandan
/// yüksek olmaz. Her dil tek alt süreçte.
@Suite struct FileSystemLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func addLinksSheetWithTheFat32NoteFits(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.runFatNoteSheet(language: language) }
            exit(code)
        }
        NetworkLayoutTests.report(result)
    }
}

extension WindowLayoutHarness {
    /// - Returns: 0 başarı; 3 sayfa açılmadı; 4 sayfa ekrandan yüksek; 6 içerik 600 noktadan geniş; 42 klasör FAT32 sayılmadı
    ///   ya da notun metni yok.
    static func runFatNoteSheet(language: String) -> Int32 {
        withLogModel(language: language) { model, settings in
            let probe = FakeDiskProbe()
            let usb = "/Volumes/DescFAT-\(UUID().uuidString.prefix(6))"
            probe.attach(usb, name: "USB", uuid: "FAT-UUID", type: "msdos")
            model.diskProbe = probe
            let folder = URL(fileURLWithPath: usb + "/A very long folder name for downloads that keeps going on and on", isDirectory: true)
            guard model.destinationFileSystem(of: folder) == .fat, !settings.t(.addLinksFatNote).contains("addLinks") else { return 42 }
            let links = (0..<30).map { "https://downloads.example-mirror-with-a-very-long-host-name.org/releases/2026/10/\($0)/build-\($0).dmg" }
            let request = { AddLinksRequest(text: links.joined(separator: "\n"), directory: folder, followsRules: false) }
            let measuring = NSHostingController(rootView: AddLinksSheet(request: request(), fixedWidth: false).environment(model).environment(settings))
            let natural = measuring.sizeThatFits(in: CGSize(width: AddLinksSheet.width, height: 10_000))
            guard natural.width <= AddLinksSheet.width + 0.5 else {
                FileHandle.standardError.write(Data("\(language) fat note: content wants \(Int(natural.width)) pt\n".utf8))
                return 6
            }
            for screenHeight in [560, 760] {
                let code = presentAddLinksSheet(request(), model: model, settings: settings, screenHeight: CGFloat(screenHeight),
                                                name: "\(language)-addlinks-fat-\(screenHeight)")
                if code != 0 { return code }
            }
            return 0
        }
    }
}
