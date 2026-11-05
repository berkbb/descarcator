// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Uygulamanın Transmission'ını 127.0.0.1'e bağlar (gönderenle yalnızca loopback'te konuşsun); `launch`'tan önce.
@MainActor
func bindAppTransmissionToLoopback(_ fixture: Fixture) throws {
    let config = fixture.model.transmission.configDirectory
    try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
    let settings: JSONValue = ["bind-address-ipv4": "127.0.0.1", "bind-address-ipv6": "::1"]
    try settings.data().write(to: config.appendingPathComponent("settings.json"))
}

/// Testin kendi gönderen daemon'u (kum havuzsuz, geçici klasörlerde, yalnızca 127.0.0.1; izleyici, DHT, PEX, LPD yok).
@MainActor
final class LocalSeeder {
    let service: TransmissionService
    let client: TransmissionClient
    let peerPort: Int
    let downloads: URL

    /// - Parameter uploadLimit: Gönderme sınırı (bayt/sn; 0 sınırsız): çıkış testleri torrenti etkin tutar.
    init(root: URL, uploadLimit: Int64 = 0) async throws {
        let config = root.appendingPathComponent("seeder/config", isDirectory: true)
        downloads = root.appendingPathComponent("seeder/downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let bind: JSONValue = ["bind-address-ipv4": "127.0.0.1", "bind-address-ipv6": "::1"]
        try bind.data().write(to: config.appendingPathComponent("settings.json"))
        peerPort = Int(try #require(LoopbackPort.free()))
        service = TransmissionService(configDirectory: config)
        var settings = TransmissionConfiguration.Settings(peerPort: peerPort, portForwarding: false, dht: false, pex: false, lpd: false)
        settings.uploadLimit = uploadLimit
        _ = try await service.start(executable: try #require(vendoredEngine(.transmission)), downloadDirectory: downloads,
                                    settings: settings, sandbox: nil, onExit: { _ in })
        client = try #require(await service.client)
    }

    /// Verisi gönderenin klasöründe olan torrenti gönderir.
    func seed(_ torrent: Data, files: [(path: String, data: Data)]) async throws {
        for file in files {
            let url = downloads.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.data.write(to: url)
        }
        let added = try await client.add(metainfo: torrent, directory: downloads)
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if let torrent = try await client.torrents(fields: ["hashString", "status"], hashes: [added.hash]).first,
               torrent["status"]?.int == 6 { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        Issue.record("gönderen başlamadı")
    }

    /// Uygulamanın daemon'una gönderenin adresini verir (torrent eklenmeden önce; Transmission `.resume` dosyasını okur).
    @MainActor
    func introduce(_ hash: String, to model: AppModel) throws {
        let folder = model.transmission.configDirectory.appendingPathComponent("resume", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let address = Data([127, 0, 0, 1, UInt8(peerPort >> 8), UInt8(peerPort & 0xFF)])
        var resume = Data("d6:peers2ld".utf8)
        resume += Data("5:flagsi0e".utf8)
        resume += Data("14:socket_address6:".utf8) + address
        resume += Data("eee".utf8)
        try resume.write(to: folder.appendingPathComponent("\(hash).resume"))
    }

    func stop() async { await service.stop() }
}

/// Reflexion episode 46: eklenen torrentin adı hedef klasörde başka bir öğe tarafından kullanılıyorsa o öğeye hiçbir zaman
/// sessizce dokunulmaz. Paketteki gerçek transmission-daemon, geçici klasörler, ağ yok (gönderen 127.0.0.1'de, torrentler
/// izleyicisiz, DHT/PEX/LPD kapalı).
@Suite(.serialized, .enabled(if: allEnginesAvailable))
@MainActor
struct TorrentNameAppTests {
    /// 18 × 16 KiB: parça sınırında biter (çok dosyalı torrentte sonraki dosyayla parça paylaşmaz).
    static let payload = Data((0..<294_912).map { UInt8(truncatingIfNeeded: $0 &* 29 &+ 1) })
    static let other = Data((0..<294_912).map { UInt8(truncatingIfNeeded: $0 &* 11 &+ 7) })
    static let second = Data((0..<40_000).map { UInt8(truncatingIfNeeded: $0 &* 5 &+ 3) })

    static func names(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    static func hash(of torrent: Data) throws -> String { try #require(try TorrentMetainfo.parse(torrent).infoHash) }

    static func daemonHashes(_ model: AppModel) async -> [String] {
        ((try? await model.transmission.client?.torrents(fields: ["hashString"])) ?? []).compactMap { $0["hashString"]?.string }
    }

    /// Ekleme penceresi: aynı adlı (aynı boyutlu, başka içerikli) dosya varken Vazgeç, Atla ve onaysız "yerine koy" hiçbir şey
    /// eklemez; "ikisini de tut" (varsayılan) torrenti "film 2.bin" olarak indirir. Kullanıcının dosyası adını ve içeriğini korur.
    @Test func keepBothSkipAndCancelLeaveTheSameNamedFileUntouched() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        try bindAppTransmissionToLoopback(fixture)
        await model.launch()
        let seeder = try await LocalSeeder(root: fixture.root)
        defer { await seeder.stop() }
        let torrent = makeTorrent(name: "film.bin", data: Self.payload)
        let hash = try Self.hash(of: torrent)
        try await seeder.seed(torrent, files: [("film.bin", Self.payload)])
        let mine = fixture.downloads.appendingPathComponent("film.bin")
        try Self.other.write(to: mine)
        let file = fixture.root.appendingPathComponent("film.torrent")
        try torrent.write(to: file)
        let untouched = { (try? Data(contentsOf: mine)) == Self.other && Self.names(fixture.downloads) == ["film.bin"] }

        // Vazgeç: pencere çakışmayı ve "ikisini de tut"un vereceği adı gösterir.
        model.open([file])
        let item = try #require(model.currentPendingTorrent)
        #expect(item.conflict == TorrentNameConflict(name: "film.bin", isFile: true, existingFiles: 1, totalFiles: 1))
        #expect(item.keptBothName == "film 2.bin" && item.nameChoice == .keepBoth)
        #expect(item.nameChoices == TorrentNameChoice.allCases)
        model.cancelAddTorrents()
        try await Task.sleep(for: .seconds(1))
        await model.refresh()
        #expect(model.transfers.isEmpty && untouched())
        #expect(await Self.daemonHashes(model).isEmpty)

        // Atla: eklenmez, söylenir.
        model.open([file])
        model.updateCurrentPendingTorrent { $0.nameChoice = .skip }
        await model.addCurrentPendingTorrent()
        #expect(model.addTorrentRequest == nil)
        #expect(model.shownToasts.last == fixture.settings.t(.toastSkipped, 1))
        #expect(await Self.daemonHashes(model).isEmpty && model.transfers.isEmpty && untouched())

        // Yerine koy ikinci onay olmadan yapılmaz.
        model.open([file])
        model.updateCurrentPendingTorrent { $0.nameChoice = .replace }
        await model.addCurrentPendingTorrent()
        #expect(model.currentPendingTorrent != nil)
        #expect(await Self.daemonHashes(model).isEmpty && untouched())

        // İkisini de tut: torrent "film 2.bin" olarak iner, kullanıcının dosyası bayt bayt aynı kalır.
        model.updateCurrentPendingTorrent { $0.nameChoice = .keepBoth }
        try seeder.introduce(hash, to: model)
        await model.addCurrentPendingTorrent()
        #expect(model.addTorrentRequest == nil && model.alert == nil, "\(model.alert?.message ?? "")")
        #expect(model.shownToasts.last == fixture.settings.t(.toastTorrentKeptBoth, "film.bin", "film 2.bin"))
        let id = TransferID(engine: .transmission, native: hash)
        #expect(model.records[id]?.nameCheck == nil && model.records[id]?.directory == fixture.downloads.path)
        #expect(await waitUntil(model, timeout: 60) { model.transfer(id)?.status == .seeding })
        #expect(model.transfer(id)?.name == "film 2.bin")
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("film 2.bin")) == Self.payload)
        #expect(try Data(contentsOf: mine) == Self.other, "kullanıcının dosyası bayt bayt aynı")
        #expect(Self.names(fixture.downloads) == ["film 2.bin", "film.bin"])
        // Eşlerden inen veri karantinaya alınır; hazırlık klasörü boş kalır.
        #expect(await waitUntil(model, timeout: 5) { DownloadQuarantine.value(of: fixture.downloads.appendingPathComponent("film 2.bin")) != nil })
        #expect(Self.names(model.torrentStagingDirectory).isEmpty)
    }

    /// Yerine koy (ikinci onaydan sonra): var olan dosya önce (testin) Çöp Sepeti'ne taşınır, sonra torrent kendi adıyla iner.
    @Test func replaceMovesTheOldItemToTheTrashFirst() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let trash = AppModelTests.FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = { try trash.move($0) }
        try bindAppTransmissionToLoopback(fixture)
        await model.launch()
        let seeder = try await LocalSeeder(root: fixture.root)
        defer { await seeder.stop() }
        let torrent = makeTorrent(name: "film.bin", data: Self.payload)
        let hash = try Self.hash(of: torrent)
        try await seeder.seed(torrent, files: [("film.bin", Self.payload)])
        try Self.other.write(to: fixture.downloads.appendingPathComponent("film.bin"))
        let file = fixture.root.appendingPathComponent("film.torrent")
        try torrent.write(to: file)

        model.open([file])
        model.updateCurrentPendingTorrent { $0.nameChoice = .replace }
        try seeder.introduce(hash, to: model)
        await model.addCurrentPendingTorrent(replaceConfirmed: true)
        #expect(model.addTorrentRequest == nil && model.alert == nil, "\(model.alert?.message ?? "")")
        #expect(trash.items.map(\.lastPathComponent) == ["film.bin"])
        let trashed = try #require(Self.names(trash.folder).first)
        #expect(try Data(contentsOf: trash.folder.appendingPathComponent(trashed)) == Self.other, "eski dosya Çöp Sepeti'nde, olduğu gibi")
        let id = TransferID(engine: .transmission, native: hash)
        #expect(await waitUntil(model, timeout: 60) { model.transfer(id)?.status == .seeding })
        #expect(model.transfer(id)?.name == "film.bin")
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("film.bin")) == Self.payload)
    }

    /// Çok dosyalı torrentin klasörü kısmen var (bir dosyası ve kullanıcının başka bir dosyası): pencere kaç dosyanın orada
    /// olduğunu söyler. "İkisini de tut" "albüm 2"ye indirir, klasöre dokunmaz; torrent kaldırılıp "var olan veriyi kullan"
    /// ile yeniden eklenince var olan dosya doğrulanır, yalnızca eksik dosya iner ve torrent gönderir.
    @Test func multiFileFolderThatPartlyExists() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        try bindAppTransmissionToLoopback(fixture)
        await model.launch()
        let seeder = try await LocalSeeder(root: fixture.root)
        defer { await seeder.stop() }
        let (torrent, hash) = makeMultiFileTorrent(name: "albüm", files: [("1.bin", Self.payload), ("alt/2.bin", Self.second)])
        try await seeder.seed(torrent, files: [("albüm/1.bin", Self.payload), ("albüm/alt/2.bin", Self.second)])
        let album = fixture.downloads.appendingPathComponent("albüm", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        try Self.payload.write(to: album.appendingPathComponent("1.bin"))
        let notes = Data("kullanıcının notu".utf8)
        try notes.write(to: album.appendingPathComponent("notlar.txt"))
        let dated = try FileManager.default.attributesOfItem(atPath: album.appendingPathComponent("1.bin").path)[.modificationDate] as? Date
        let file = fixture.root.appendingPathComponent("albüm.torrent")
        try torrent.write(to: file)
        let id = TransferID(engine: .transmission, native: hash)

        model.open([file])
        #expect(model.currentPendingTorrent?.conflict == TorrentNameConflict(name: "albüm", isFile: false, existingFiles: 1, totalFiles: 2))
        #expect(model.currentPendingTorrent?.keptBothName == "albüm 2")
        try seeder.introduce(hash, to: model)
        await model.addCurrentPendingTorrent()
        #expect(await waitUntil(model, timeout: 60) { model.transfer(id)?.status == .seeding })
        #expect(model.transfer(id)?.name == "albüm 2")
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("albüm 2/alt/2.bin")) == Self.second)
        #expect(Self.names(album) == ["1.bin", "notlar.txt"], "var olan klasöre hiçbir şey eklenmez")
        #expect(try Data(contentsOf: album.appendingPathComponent("notlar.txt")) == notes)
        #expect(try FileManager.default.attributesOfItem(atPath: album.appendingPathComponent("1.bin").path)[.modificationDate] as? Date == dated)

        model.requestRemove([id], trashData: false)
        #expect(await waitUntil(model) { model.transfers.isEmpty })
        #expect(await Self.daemonHashes(model).isEmpty)

        model.open([file])
        model.updateCurrentPendingTorrent { $0.nameChoice = .useExisting }
        try seeder.introduce(hash, to: model)
        await model.addCurrentPendingTorrent()
        #expect(await waitUntil(model, timeout: 60) { model.transfer(id)?.status == .seeding })
        #expect(model.transfer(id)?.name == "albüm")
        #expect(try Data(contentsOf: album.appendingPathComponent("alt/2.bin")) == Self.second)
        #expect(try Data(contentsOf: album.appendingPathComponent("1.bin")) == Self.payload)
        #expect(try Data(contentsOf: album.appendingPathComponent("notlar.txt")) == notes)
    }

    /// Pencere kapalıyken (Finder, sürükle bırak) ve Bağlantı Ekle'de (.torrent dosyası ve adresi) ad kullanılıyorsa
    /// "ikisini de tut" uygulanır ve söylenir. Bilgisini bekleyen magnet hazırlık klasöründe durur: listede hedef klasör
    /// görünür, kaldırılınca hazırlık klasörü de gider.
    @Test func directAddAndAddLinksKeepBothAndSaySo() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        // Balon 3 sn sonra kalkar: bekleme uzun sürse de kaçmasın diye gösterilen her balon kaydedilir (madde 157).
        var toasts: [String] = []
        model.toastObserver = { toasts.append($0.message) }
        fixture.settings.showAddTorrentWindow = false
        await model.launch()
        let data = (0..<3).map { index in Data((0..<50_000).map { UInt8(truncatingIfNeeded: $0 &* (index + 3)) }) }
        let mine = (0..<3).map { index in Data((0..<50_000).map { UInt8(truncatingIfNeeded: $0 &* (index + 17) &+ 1) }) }
        let www = fixture.root.appendingPathComponent("www", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        var files: [URL] = []
        for (index, name) in ["a.bin", "b.bin", "c.bin"].enumerated() {
            try mine[index].write(to: fixture.downloads.appendingPathComponent(name))
            let file = www.appendingPathComponent("\(name).torrent")
            try makeTorrent(name: name, data: data[index]).write(to: file)
            files.append(file)
        }
        let unchanged = {
            (0..<3).allSatisfy { (try? Data(contentsOf: fixture.downloads.appendingPathComponent(["a.bin", "b.bin", "c.bin"][$0]))) == mine[$0] }
        }

        // Finder'dan açılan .torrent, pencere kapalı: doğrudan eklenir.
        model.open([files[0]])
        #expect(await waitUntil(model) { model.transfers.contains { $0.name == "a 2.bin" } })
        #expect(model.addTorrentRequest == nil)
        // Balon ad denetimi bitince gelir: aktarım listede "a 2.bin" olarak ondan önce görünebilir.
        let keptBoth = fixture.settings.t(.toastTorrentKeptBoth, "a.bin", "a 2.bin")
        #expect(await waitUntil(model) { toasts.contains(keptBoth) }, "\(toasts)")

        // Bağlantı Ekle: yerel .torrent dosyası ve 127.0.0.1'deki .torrent adresi (daemon indirir).
        let (_, port) = try await fixture.serve(www)
        let links = [try #require(LinkClassifier.classify(files[1].path)),
                     try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/c.bin.torrent"))]
        #expect(links.map(\.kind) == [.torrentFile, .torrentURL])
        #expect(await model.add(links, directory: fixture.downloads).isEmpty)
        let keptBothMany = fixture.settings.t(.toastTorrentKeptBothMany, 2)
        #expect(await waitUntil(model) { toasts.contains(keptBothMany) }, "\(toasts)")
        #expect(Set(model.transfers.map(\.name)) == ["a 2.bin", "b 2.bin", "c 2.bin"])
        #expect(model.records.values.allSatisfy { $0.nameCheck == nil && $0.directory == fixture.downloads.path })
        try await Task.sleep(for: .seconds(1))
        #expect(unchanged() && Self.names(fixture.downloads) == ["a.bin", "b.bin", "c.bin"])

        // Eşi olmayan magnet: bilgisi gelene kadar hazırlık klasöründe bekler.
        let magnet = "magnet:?xt=urn:btih:00112233445566778899aabbccddeeff00112233&dn=a.bin"
        #expect(await model.add([try #require(LinkClassifier.classify(magnet))], directory: fixture.downloads).isEmpty)
        let waiting = TransferID(engine: .transmission, native: "00112233445566778899aabbccddeeff00112233")
        #expect(await waitUntil(model) { model.transfer(waiting)?.status == .fetchingMetadata })
        let staging = try #require(model.records[waiting]?.nameCheck?.staging)
        #expect(staging.hasPrefix(model.torrentStagingDirectory.path))
        #expect(model.transfer(waiting)?.directory?.path == fixture.downloads.path && model.transfer(waiting)?.localPath == nil)
        #expect(model.records[waiting]?.directory == fixture.downloads.path)
        // "Kaldır ve Verileri Çöp Sepeti'ne Taşı": torrentin hedefte henüz öğesi yok, kullanıcının a.bin'ine dokunulmaz.
        model.requestRemove([waiting], trashData: true)
        let confirm = try #require(model.alert?.action)
        confirm()
        #expect(await waitUntil(model) { model.transfer(waiting) == nil })
        #expect(!FileManager.default.fileExists(atPath: staging))
        #expect(unchanged())
    }

    /// Magnet: bilgisi gelene kadar hazırlık klasöründe iner; bilgi gelince durdurulur ve adları denetlenir. "İkisini de
    /// tut" (varsayılan) yeni adla indirir, "atla" torrenti kaldırır, "var olan veriyi kullan" diskteki doğru veriyi gönderir.
    /// Kullanıcının dosyalarına hiçbir aşamada dokunulmaz.
    @Test func magnetsAreCheckedWhenTheirFileListArrives() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        try bindAppTransmissionToLoopback(fixture)
        await model.launch()
        let seeder = try await LocalSeeder(root: fixture.root)
        defer { await seeder.stop() }
        var hashes: [String: String] = [:]
        for name in ["film.bin", "klip.bin", "aynı.bin"] {
            let content = name == "aynı.bin" ? Self.second : Self.payload + Data(name.utf8)
            let torrent = makeTorrent(name: name, data: content)
            hashes[name] = try Self.hash(of: torrent)
            try await seeder.seed(torrent, files: [(name, content)])
        }
        try Self.other.write(to: fixture.downloads.appendingPathComponent("film.bin"))
        try Self.other.write(to: fixture.downloads.appendingPathComponent("klip.bin"))
        try Self.second.write(to: fixture.downloads.appendingPathComponent("aynı.bin"))
        func magnet(_ name: String) throws -> URL {
            try #require(URL(string: "magnet:?xt=urn:btih:\(hashes[name]!)&dn=\(name.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)"))
        }
        func id(_ name: String) -> TransferID { TransferID(engine: .transmission, native: hashes[name]!) }
        let unchanged = {
            (try? Data(contentsOf: fixture.downloads.appendingPathComponent("film.bin"))) == Self.other
                && (try? Data(contentsOf: fixture.downloads.appendingPathComponent("klip.bin"))) == Self.other
                && (try? Data(contentsOf: fixture.downloads.appendingPathComponent("aynı.bin"))) == Self.second
        }

        // İkisini de tut (varsayılan).
        try seeder.introduce(hashes["film.bin"]!, to: model)
        model.open([try magnet("film.bin")])
        #expect(model.currentPendingTorrent?.nameChoices == [.keepBoth, .skip, .useExisting])
        await model.addCurrentPendingTorrent()
        #expect(model.records[id("film.bin")] != nil)
        #expect(await waitUntil(model, timeout: 60) {
            model.transfer(id("film.bin"))?.name == "film 2.bin" && model.shownToasts.contains(fixture.settings.t(.toastTorrentKeptBoth, "film.bin", "film 2.bin"))
        })
        #expect(await waitUntil(model, timeout: 60) { model.transfer(id("film.bin"))?.status == .seeding })
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("film 2.bin")) == Self.payload + Data("film.bin".utf8))
        #expect(unchanged())

        // Atla: bilgi gelince torrent kaldırılır.
        try seeder.introduce(hashes["klip.bin"]!, to: model)
        model.open([try magnet("klip.bin")])
        model.updateCurrentPendingTorrent { $0.nameChoice = .skip }
        await model.addCurrentPendingTorrent()
        #expect(await waitUntil(model, timeout: 60) {
            model.records[id("klip.bin")] == nil && model.shownToasts.contains(fixture.settings.t(.toastTorrentNameSkipped, "klip.bin"))
        })
        #expect(await !Self.daemonHashes(model).contains(hashes["klip.bin"]!))

        // Var olan veriyi kullan: diskteki veri bu torrentin; doğrulanır ve gönderilir.
        try seeder.introduce(hashes["aynı.bin"]!, to: model)
        model.open([try magnet("aynı.bin")])
        model.updateCurrentPendingTorrent { $0.nameChoice = .useExisting }
        await model.addCurrentPendingTorrent()
        #expect(await waitUntil(model, timeout: 60) { model.transfer(id("aynı.bin"))?.status == .seeding })
        #expect(model.transfer(id("aynı.bin"))?.name == "aynı.bin")
        #expect(unchanged())
        #expect(Self.names(fixture.downloads) == ["aynı.bin", "film 2.bin", "film.bin", "klip.bin"])
        #expect(await waitUntil(model, timeout: 5) { Self.names(model.torrentStagingDirectory).isEmpty })
    }
}
