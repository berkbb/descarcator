// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Torrent oluşturma (madde 5) uygulama modeliyle: paketteki gerçek transmission-create kendi kum havuzunda çalışır, dosya
/// kaydedilir (aynı adlı eski dosya testin Çöp Sepeti'ne gider), istenirse torrent öğenin klasörüyle doğrulanıp gönderilir.
/// Ağ kullanılmaz: izleyici 127.0.0.1'de kapalı bir kapıdır, DHT, PEX ve LPD kapalıdır.
@Suite(.serialized, .enabled(if: allEnginesAvailable && EngineSandbox.isAvailable
    && FileManager.default.isExecutableFile(atPath: packageRoot.appendingPathComponent("Vendor/transmission/transmission-create").path)))
@MainActor
struct CreateTorrentAppTests {
    static let first = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 5) })
    static let second = Data(String(repeating: "şarkı sözü yok ", count: 2_000).utf8)

    /// Klasörden torrent: kaydedilir, eski dosya Çöp Sepeti'ne gider, Transmission klasöre izinle yeniden başlar, veri
    /// doğrulanır ve torrent gönderilir; kullanıcının dosyaları karantinaya alınmaz ve hazırlık klasörü boş kalır.
    @Test func createdTorrentIsSavedAndSeededAfterVerification() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let trash = AppModelTests.FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = { try trash.move($0) }
        await model.launch()
        #expect(model.torrentCreatorTool != nil)

        let source = fixture.root.appendingPathComponent("paylaşım/Albüm", isDirectory: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("alt"), withIntermediateDirectories: true)
        try Self.first.write(to: source.appendingPathComponent("1.bin"))
        try Self.second.write(to: source.appendingPathComponent("alt/2.txt"))
        let output = fixture.root.appendingPathComponent("çıktı", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let target = output.appendingPathComponent("Albüm.torrent")
        try Data("eski".utf8).write(to: target)

        model.beginCreateTorrent(source: source)
        model.updateCreateTorrent {
            $0.trackersText = "http://127.0.0.1:9/announce?passkey=GIZLI\n\n"
            $0.comment = "Deneme"
            $0.isPrivate = true
            $0.pieceSizeKiB = 32
            $0.seed = true
        }
        #expect(model.createTorrentRequest?.canCreate == true)
        #expect(await model.createTorrent(saveTo: target))
        #expect(model.createTorrentRequest == nil && model.alert == nil, "\(model.alert?.message ?? "")")
        #expect(trash.items.map { $0.lastPathComponent } == ["Albüm.torrent"], "eski dosya Çöp Sepeti'ne gider")

        let data = try Data(contentsOf: target)
        let info = try TorrentMetainfo.parse(data)
        #expect(info.name == "Albüm" && info.isPrivate)
        #expect(Set(info.files.map(\.path)) == ["Albüm/1.bin", "Albüm/alt/2.txt"])
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("passkey=GIZLI") && text.contains("Deneme") && !text.contains("placeholder"))

        let id = TransferID(engine: .transmission, native: try #require(info.infoHash))
        #expect(await waitUntil(model, timeout: 60) { model.transfer(id)?.status == .seeding })
        #expect(model.records[id]?.directory == source.deletingLastPathComponent().path)
        #expect(model.records[id]?.quarantined == false)
        #expect(getxattr(source.appendingPathComponent("1.bin").path, "com.apple.quarantine", nil, 0, 0, 0) < 0)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: model.torrentCreationDirectory.path)) == [])
        // Transmission'ın kum havuzu yalnızca öğenin klasörünü kazandı.
        let sandbox = try #require(model.activeSandboxes[.transmission])
        #expect(sandbox.allowsWriting(into: source.deletingLastPathComponent()))
        #expect(!sandbox.allowsWriting(into: output))
    }

    /// Oluşturmadan sonra değişen veri hiç eklenmez. Değişiklik denetimi atlanırsa (dosya Transmission'ın doğrulamasından
    /// hemen önce değişti): doğrulama eksik çıkar, torrent hiç başlamadan listeden kaldırılır ve Transmission'ın ".part"
    /// eklediği dosya adına ve içeriğine geri döner. Özel torrent izleyicisiz oluşturulamaz.
    @Test func changedDataIsNeverSeeded() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()

        let source = fixture.downloads.appendingPathComponent("değişen.bin")
        try Self.first.write(to: source)
        model.beginCreateTorrent(source: source)
        model.updateCreateTorrent { $0.isPrivate = true }
        #expect(model.createTorrentRequest?.needsTracker == true && model.createTorrentRequest?.canCreate == false)
        model.updateCreateTorrent { $0.isPrivate = false }
        let target = fixture.root.appendingPathComponent("değişen.torrent")
        let snapshot = SourceSnapshot.take(source)
        #expect(await model.createTorrent(saveTo: target))
        let data = try Data(contentsOf: target)
        let id = TransferID(engine: .transmission, native: try #require(try TorrentMetainfo.parse(data).infoHash))

        var changed = Self.first
        changed[100_000] ^= 0xFF
        try changed.write(to: source)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: source.path)
        await model.seedCreatedTorrent(data, source: source, unchangedSince: snapshot)
        #expect(model.alert?.message == fixture.settings.t(.createTorrentSeedChanged))
        #expect(model.records[id] == nil && model.transfer(id) == nil, "eklenmez")
        model.alert = nil

        await model.seedCreatedTorrent(data, source: source, unchangedSince: nil, checksChanges: false)
        #expect(await waitUntil(model, timeout: 60) { model.alert?.title == fixture.settings.t(.createTorrentSeedIncompleteTitle) })
        #expect(model.alert?.message == fixture.settings.t(.createTorrentSeedIncomplete))
        #expect(await waitUntil(model) { model.transfer(id) == nil && model.records[id] == nil })
        let client = try #require(await model.transmission.client)
        #expect(try await client.torrents(fields: ["hashString"], hashes: [id.native]).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.downloads.path) == ["değişen.bin"])
        #expect(try Data(contentsOf: source) == changed, "dosyaya dokunulmaz")
    }

    /// Araç bulunamazsa (özel Transmission yolunun yanında yok, paket eksik) pencere açık kalır ve bunu söyler.
    @Test func missingToolIsReported() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let lonely = fixture.root.appendingPathComponent("tek/transmission-daemon")
        try FileManager.default.createDirectory(at: lonely.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: try #require(vendoredEngine(.transmission)), to: lonely)
        fixture.settings.setCustomEnginePath(lonely.path, for: .transmission)
        guard model.torrentCreatorTool == nil else { return } // Uygulama paketinden çalışılıyorsa paketteki bulunur.
        model.beginCreateTorrent(source: fixture.downloads)
        #expect(await !model.createTorrent(saveTo: fixture.root.appendingPathComponent("x.torrent")))
        #expect(model.alert?.message == fixture.settings.t(.createTorrentToolMissing))
        #expect(model.createTorrentRequest != nil)
    }

    /// Madde 92: kaynak klasördeki FIFO'lar (biri alt klasörde) oluşturmayı bekletmez ve torrente girmez; sonuç kaç özel
    /// dosyanın atlandığını söyler. Kaynağın kendisi bir FIFO ise baştan reddedilir. Madde 90: Transmission'ın kum
    /// havuzu açıkken kişisel bir dosyanın ikinci adını taşıyan klasörden torrent oluşturulmaz.
    @Test func specialFilesAreSkippedAndPersonalLinksRefused() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let home = fixture.root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        try Data("GIZLI".utf8).write(to: home.appendingPathComponent(".ssh/id_test"))
        model.sandboxHome = home
        await model.launch()
        let source = fixture.root.appendingPathComponent("Kanallar", isDirectory: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("alt"), withIntermediateDirectories: true)
        try Self.first.write(to: source.appendingPathComponent("1.bin"))
        #expect(mkfifo(source.appendingPathComponent("kanal").path, 0o600) == 0)
        #expect(mkfifo(source.appendingPathComponent("alt/kanal2").path, 0o600) == 0)
        let target = fixture.root.appendingPathComponent("Kanallar.torrent")

        model.beginCreateTorrent(source: source)
        let started = Date()
        #expect(await model.createTorrent(saveTo: target))
        #expect(Date().timeIntervalSince(started) < 30)
        #expect(model.alert == nil, "\(model.alert?.message ?? "")")
        #expect(model.shownToasts.last == fixture.settings.t(.createTorrentDoneSkipped, "Kanallar.torrent", 2))
        #expect(try TorrentMetainfo.parse(Data(contentsOf: target)).files.map(\.path) == ["Kanallar/1.bin"])

        model.beginCreateTorrent(source: source.appendingPathComponent("kanal"))
        #expect(await !model.createTorrent(saveTo: fixture.root.appendingPathComponent("kanal.torrent")))
        #expect(model.alert?.message == fixture.settings.t(.createTorrentSpecialSource, "kanal"))
        model.alert = nil
        model.cancelCreateTorrent()

        try FileManager.default.linkItem(at: home.appendingPathComponent(".ssh/id_test"), to: source.appendingPathComponent("alt/kopya"))
        // Madde 360: klasördeki kişisel dosyanın ikinci adı reddedilmez, dışarıda bırakılır (bağlantı ağacıyla).
        model.beginCreateTorrent(source: source)
        let second = fixture.root.appendingPathComponent("Kanallar 2.torrent")
        #expect(await model.createTorrent(saveTo: second), "\(model.alert?.message ?? "")")
        #expect(model.alert == nil, "\(model.alert?.message ?? "")")
        #expect(try TorrentMetainfo.parse(Data(contentsOf: second)).files.map(\.path) == ["Kanallar/1.bin"])
        // Test FIFO'ları geçici klasörde kalır, fixture onları siler.
        try FileManager.default.removeItem(at: source)
    }
}
