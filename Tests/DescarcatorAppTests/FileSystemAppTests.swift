// SPDX-License-Identifier: GPL-3.0-only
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
        let fixture = try await Fixture()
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
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let disk = try await AppTestDiskImage(in: fixture.root.appendingPathComponent("images", isDirectory: true), fileSystem: "ExFAT")
        defer { await disk.cleanUp() }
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
        await disk.cleanUp()
        #expect(!(await AppTestDiskImage.attachedTestImages()).contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }

    /// Madde 200: gerçek exFAT disk görüntüsü ve yerel gönderen. "a:b" torrentinin içindeki "c?.txt" ve "d:e/f*.txt" hazırlık
    /// klasöründe yeniden adlandırılır ve "a_b/c_.txt", "a_b/d_e/f_.txt" olarak iner; klasördeki aynı adlı "c_.txt"e
    /// dokunulmaz, diskte uygun olmayan adlı hiçbir öğe oluşmaz.
    @Test func namesInsideATorrentFolderLandPortableOnExfat() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let disk = try await AppTestDiskImage(in: fixture.root.appendingPathComponent("images", isDirectory: true), fileSystem: "ExFAT")
        defer { await disk.cleanUp() }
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
        #expect(model.shownToasts.last == fixture.settings.t(.toastDiskRenamedMany, 4), "üst klasör, iki dosya ve bir klasör")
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
        await disk.cleanUp()
        #expect(!(await AppTestDiskImage.attachedTestImages()).contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }

    /// Madde 201: sunucu adı `Content-Disposition` ile "c:d?.txt" olarak veriyor. exFAT diske eklemeden önce HEAD isteği
    /// gönderilir ve aria2 dosyayı `out` ile "c_d_.txt" olarak indirir.
    @Test func aContentDispositionNameLandsPortableOnExfat() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let disk = try await AppTestDiskImage(in: fixture.root.appendingPathComponent("images", isDirectory: true), fileSystem: "ExFAT")
        defer { await disk.cleanUp() }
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
        #expect(model.shownToasts.last == fixture.settings.t(.toastDiskRenamed, "c:d?.txt", "c_d_.txt"))
        #expect(await waitUntil(model, timeout: 40) { model.transfers.first?.status == .completed })
        let names = try FileManager.default.contentsOfDirectory(atPath: target.path).filter { !$0.hasPrefix("._") }.sorted()
        #expect(names == ["c_d_.txt"], "\(names)")
        #expect(try Data(contentsOf: target.appendingPathComponent("c_d_.txt")) == payload)
        await fixture.shutdown()
        await disk.cleanUp()
        #expect(!(await AppTestDiskImage.attachedTestImages()).contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }

    /// Madde 202: gerçek FAT32 disk görüntüsü ve doğrudan eklenen .torrent dosyaları (magnet ve izleme klasörü torrentleri dosya
    /// listesi gelince aynı denetimden geçer). Boyutlar yalnızca torrentin bilgisindedir (veri yok). Çok dosyalı torrentin
    /// 5 GiB'lık dosyası hazırlık klasöründeyken seçimden çıkarılır ve söylenir; tek dosyalık 5 GiB'lık torrent başlamaz:
    /// Transmission'dan kaldırılır, kaydı notuyla durdurulmuş kalır (yenilemeden sonra da), diske hiçbir şey yazılmaz.
    @Test func torrentsOver4GiBAreDeselectedOrStoppedOnFat32() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let disk = try await AppTestDiskImage(in: fixture.root.appendingPathComponent("images", isDirectory: true), megabytes: 40,
                                        fileSystem: "MS-DOS FAT32", prefix: "DescFAT")
        defer { await disk.cleanUp() }
        let model = fixture.model
        fixture.settings.trashAddedTorrentFiles = false
        var toasts: [String] = []
        model.toastObserver = { toasts.append($0.message) }
        await model.launch()
        let mount = try #require(disk.mountPoint)
        #expect(model.destinationFileSystem(of: mount) == .fat)
        let target = mount.appendingPathComponent("Torrentler", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let big: Int64 = 5 << 30
        let multi = fixture.root.appendingPathComponent("arsiv.torrent")
        try Self.torrent(name: "Arsiv", files: [("film.mkv", big), ("notlar.txt", 12)]).write(to: multi)
        let single = fixture.root.appendingPathComponent("tek.torrent")
        try Self.torrent(name: "tek.iso", files: [("tek.iso", big)]).write(to: single)

        #expect(await model.add([ClassifiedLink(text: multi.path, kind: .torrentFile, line: 1)], directory: target).isEmpty)
        #expect(toasts.last == fixture.settings.t(.toastTooLargeDeselected, "film.mkv"), "\(toasts)")
        let arsiv = try #require(model.transfers.first { $0.name == "Arsiv" })
        // Klasör izni için Transmission yeniden başlatılmış olabilir: istemci eklemeden sonra okunur.
        let client = try #require(await model.transmission.client)
        let torrent = try #require(try await client.torrents(fields: ["hashString", "files", "fileStats"], hashes: [arsiv.id.native]).first)
        #expect(TransmissionMapper.detail(from: torrent).files.map(\.isWanted) == [false, true])
        #expect(model.records[arsiv.id]?.nameCheck == nil && model.records[arsiv.id]?.directory == target.path)

        #expect(await model.add([ClassifiedLink(text: single.path, kind: .torrentFile, line: 1)], directory: target).isEmpty)
        #expect(toasts.last == fixture.settings.t(.toastTooLargeStopped, "tek.iso"), "\(toasts)")
        let tek = try #require(model.transfers.first { $0.name == "tek.iso" })
        #expect(tek.status == .stopped && tek.noteKey == .tooLargeForFat)
        let current = try #require(await model.transmission.client)
        #expect(try await current.torrents(fields: ["hashString"], hashes: [tek.id.native]).isEmpty, "Transmission'dan kaldırıldı")
        #expect(model.records[tek.id]?.nameCheck == nil)
        await model.refresh()
        #expect(model.transfer(tek.id)?.status == .stopped && model.transfer(tek.id)?.noteKey == .tooLargeForFat)
        let items = ((FileManager.default.enumerator(atPath: target.path)?.allObjects as? [String]) ?? [])
            .filter { !($0 as NSString).lastPathComponent.hasPrefix("._") }
        #expect(!items.contains("tek.iso") && !items.contains("Arsiv/film.mkv"), "\(items)")

        // Madde 421: kaldırmadan önce .torrent dosyası saklandı; Başka Klasöre İndir… torrenti FAT32 olmayan bir klasöre
        // yeniden ekler (bağlantı gerekmez), kayıt aynı bilgi özetiyle yerinde güncellenir ve saklanan dosya silinir.
        let kept = model.keptTorrentFile(tek.id)
        #expect(FileManager.default.fileExists(atPath: kept.path))
        #expect(model.canDownloadElsewhere(try #require(model.transfer(tek.id))))
        let other = try PrivateFiles.directory(fixture.root.appendingPathComponent("baska-klasor", isDirectory: true))
        #expect(await model.downloadElsewhere(tek.id, to: other))
        #expect(model.shownToasts.last == fixture.settings.t(.toastDownloadElsewhere, "tek.iso"), "\(model.shownToasts)")
        let readded = try #require(await model.transmission.client)
        #expect(try await readded.torrents(fields: ["hashString"], hashes: [tek.id.native]).count == 1)
        // Not: yeni klasör için klasör izni beklenebilir (`waitingForFolderAccess`); FAT32 notu kalmaz.
        let moved = try #require(model.records[tek.id])
        #expect(moved.note != .tooLargeForFat && moved.status != .stopped, "\(String(describing: moved.note)) \(moved.status)")
        #expect(moved.directory == other.path && moved.nameCheck == nil, "\(String(describing: moved.directory))")
        #expect(!FileManager.default.fileExists(atPath: kept.path))
        await fixture.shutdown()
        await disk.cleanUp()
        #expect(!(await AppTestDiskImage.attachedTestImages()).contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }

    /// Madde 202: sunucu 5 GiB bildiriyor (gövde yalnızca 256 KiB, bağlantı açık kalır). FAT32 diskteki klasöre eklenen bağlantı
    /// 4 GiB'a kadar yazmaz: boyut görülür görülmez aria2'den kaldırılır, yarım dosyası (ve varsa `.aria2` dosyası) Çöp
    /// Sepeti'ne (testin klasörüne) taşınır, kayıt notuyla hatalıdır ve klasörde hiçbir dosya kalmaz.
    @Test func aLinkOver4GiBStopsAtOnceOnFat32() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let disk = try await AppTestDiskImage(in: fixture.root.appendingPathComponent("images", isDirectory: true), megabytes: 40,
                                        fileSystem: "MS-DOS FAT32", prefix: "DescFAT")
        defer { await disk.cleanUp() }
        let model = fixture.model
        let trash = fixture.root.appendingPathComponent("trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        var trashed: [String] = []
        model.moveToTrash = { url in
            trashed.append(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent("\(trashed.count)-" + url.lastPathComponent))
        }
        var toasts: [String] = []
        model.toastObserver = { toasts.append($0.message) }
        await model.launch()
        let payload = Data((0..<262_144).map { UInt8(truncatingIfNeeded: $0 &* 11 &+ 5) })
        let server = try NamingHTTPServer(files: ["film.mkv": payload], redirects: [:], dispositions: [:])
        server.claimedLengths = ["film.mkv": 5 << 30]
        try await server.start()
        defer { server.stop() }
        let mount = try #require(disk.mountPoint)
        #expect(model.destinationFileSystem(of: mount) == .fat)
        let target = mount.appendingPathComponent("Indirilenler", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)

        let link = try #require(LinkClassifier.classify(server.url("files/film.mkv")))
        let started = Date()
        #expect(await model.add([link], directory: target).isEmpty)
        #expect(await waitUntil(model, timeout: 30) { model.transfers.first?.status == .failed })
        #expect(Date().timeIntervalSince(started) < 15)
        let transfer = try #require(model.transfers.first)
        #expect(transfer.noteKey == .tooLargeForFat && transfer.totalBytes == 5 << 30)
        #expect(model.records[transfer.id]?.status == .failed && model.records[transfer.id]?.note == .tooLargeForFat)
        #expect(toasts.last == fixture.settings.t(.toastTooLargeStopped, "film.mkv"), "\(toasts)")
        #expect(trashed.contains("film.mkv"), "\(trashed)")
        let left = try FileManager.default.contentsOfDirectory(atPath: target.path).filter { !$0.hasPrefix("._") }
        #expect(left.isEmpty, "\(left)")
        // aria2 indirmeyi artık tanımıyor; sonraki yenileme kaydı değiştirmez.
        let aria2 = try #require(await model.aria2.client)
        let statuses = try await aria2.statuses()
        #expect(!statuses.contains { $0["gid"]?.string == transfer.id.native })
        await model.refresh()
        #expect(model.transfer(transfer.id)?.status == .failed && model.transfer(transfer.id)?.noteKey == .tooLargeForFat)
        await fixture.shutdown()
        await disk.cleanUp()
        #expect(!(await AppTestDiskImage.attachedTestImages()).contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }

    /// Madde 115 ve 390: gerçek rclone, `alias` sunucusu ve FAT32 ile exFAT disk görüntüleri. İndirmeyi Önizle… dosya
    /// sayısını, boyutu ve Atlanan Dosyalar'ın dışarıda bıraktığını söyler; uyarının İndir düğmesi klasörü indirir ve
    /// içindeki adlar Windows'a uygun benzerleriyle yazılır (`q？dir/a：b＊c.txt`), dışlanan dosya inmez. Madde 502: aynı
    /// klasöre Sürdür ile birleştirme de benzer adları kullanır.
    @Test func aPreviewedServerFolderLandsWithLookAlikeNamesOnFatAndExfat() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let server = fixture.root.appendingPathComponent("sunucu", isDirectory: true)
        try FileManager.default.createDirectory(at: server.appendingPathComponent("k:1/q?dir"), withIntermediateDirectories: true)
        try Data(count: 300).write(to: server.appendingPathComponent("k:1/q?dir/a:b*c.txt"))
        try Data(count: 20).write(to: server.appendingPathComponent("k:1/ok.txt"))
        try Data(count: 5).write(to: server.appendingPathComponent("k:1/._ok.txt"))
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "sunucu", type: "alias", parameters: ["remote": server.path])
        await model.refreshRemotes()
        model.sidebarSelection = .remote("sunucu")
        model.selectRemote("sunucu")
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.entries.count == 1 })
        let folder = try #require(model.mainBrowser.browser?.entries.first)
        model.settings.transferExclusionsEnabled = true
        model.settings.transferExclusionPatterns = TransferExclusions.defaultPatterns
        for (index, fileSystem) in ["MS-DOS FAT32", "ExFAT"].enumerated() {
            let disk = try await AppTestDiskImage(in: fixture.root.appendingPathComponent("images", isDirectory: true), megabytes: 40,
                                                  fileSystem: fileSystem)
            let mount = try #require(disk.mountPoint)
            #expect(model.destinationFileSystem(of: mount).restrictsNames)
            model.settings.downloadDirectory = mount.appendingPathComponent("Indirilenler", isDirectory: true)
            await model.previewDownload(folder)?.value
            let alert = try #require(model.alert)
            #expect(alert.message.contains(model.settings.t(.folderPreviewFiles, 2, model.settings.bytes(320))), "\(alert.message)")
            #expect(alert.message.contains("._ok.txt"), "\(alert.message)")
            model.alert = nil
            alert.action?()
            #expect(await waitUntil(model, timeout: 60) { model.transfers.filter { $0.status == .completed }.count == 2 * index + 1 })
            let root = model.settings.downloadDirectory.appendingPathComponent("k-1", isDirectory: true)
            let names = (FileManager.default.subpaths(atPath: root.path) ?? []).filter { !($0 as NSString).lastPathComponent.hasPrefix("._") }
            #expect(Set(names) == ["ok.txt", "q？dir", "q？dir/a：b＊c.txt"], "\(fileSystem): \(names)")
            // Madde 502: aynı klasör yeniden indirilip Sürdür ile birleştirilince yalnızca sunucudaki yeni dosya benzer adıyla
            // gelir; önceki dosyalar düz adlarla ikinci kez yazılmaz.
            let added = server.appendingPathComponent("k:1/q?dir/n:e\(index).txt")
            try Data(count: 7).write(to: added)
            model.download([folder])
            model.resolveSameName(try #require(model.mainBrowser.sameNameRequest), choice: .resume)
            #expect(await waitUntil(model, timeout: 60) { model.transfers.filter { $0.status == .completed }.count == 2 * index + 2 })
            let merged = (FileManager.default.subpaths(atPath: root.path) ?? []).filter { !($0 as NSString).lastPathComponent.hasPrefix("._") }
            #expect(Set(merged) == ["ok.txt", "q？dir", "q？dir/a：b＊c.txt", "q？dir/n：e\(index).txt"], "\(fileSystem): \(merged)")
            try FileManager.default.removeItem(at: added)
            await disk.cleanUp()
            #expect(!(await AppTestDiskImage.attachedTestImages()).contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
        }
        await fixture.shutdown()
    }
}

// MARK: - Düzen

/// Madde 391 ve 2026-11-07: ad sorusu yalnızca HEAD gönderir. HEAD adı verince ad bulunur; reddedilen (405) ya da adsız HEAD'den
/// sonra GET gönderilmez (tek kullanımlık bağlantı olağan durumda bir kez alınır; GET'in adı yeniden başlatma ya da bitince
/// yeniden adlandırma ile uygun olur). Yalnızca 127.0.0.1.
@Suite struct ServerFileNameLoopbackTests {
    @Test func z802ANameOnlyTheGetResponseGivesCostsNoSecondRequest() async throws {
        let payload = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) })
        for (refusesHead, namesOnlyOnGet) in [(false, false), (true, false), (false, true)] {
            let server = try NamingHTTPServer(files: ["c:d?.txt": payload], redirects: [:], dispositions: ["7": "c:d?.txt"])
            server.refusesHead = refusesHead
            server.namesOnlyOnGet = namesOnlyOnGet
            try await server.start()
            defer { server.stop() }
            let link = server.url("dl?id=7")
            let expected: [String: String] = refusesHead || namesOnlyOnGet ? [:] : [link: "c:d?.txt"]
            #expect(await ServerFileName.names(for: [link], proxy: nil) == expected, "HEAD 405: \(refusesHead)")
            #expect(server.requestCount == 1, "HEAD 405: \(refusesHead), adsız HEAD: \(namesOnlyOnGet)")
        }
        // Adı hiç vermeyen sunucu: sözlükte yok (aria2 adı kendisi seçer).
        let server = try NamingHTTPServer(files: ["plain.bin": payload], redirects: [:], dispositions: [:])
        try await server.start()
        defer { server.stop() }
        #expect(await ServerFileName.names(for: [server.url("files/plain.bin")], proxy: nil).isEmpty)
    }
}

/// Bağlantı Ekle sayfasının FAT32 notu (madde 82) her dilde 600 noktaya sığar ve en küçük ekranda (560 nk) sayfa ekrandan
/// yüksek olmaz. Her dil tek alt süreçte.
@Suite struct FileSystemLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func addLinksSheetWithTheFat32NoteFits(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runFatNoteSheet(language: language) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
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
