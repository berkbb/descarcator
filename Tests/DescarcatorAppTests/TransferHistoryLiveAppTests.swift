// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

extension AppModelTests {
    /// Madde 72, gerçek aria2 ve Transmission ile (yerel sunucu, yerel gönderen, geçici klasörler): bir bağlantı ve bir
    /// torrent indirmesi doğru boyutla birer "bitti" kaydı bırakır; gönderimi durdurup yeniden başlatmak, yenilemeler ve
    /// yeniden açılış yeni kayıt yazmaz; geçmiş yeniden açılışta okunur; dosya 0600'dür ve sunucunun yalnızca adını taşır.
    @Test func realDownloadsLeaveExactlyOneHistoryEntryAcrossARelaunch() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        try bindAppTransmissionToLoopback(fixture)
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true && model.engineStates[.transmission]?.isRunning == true)

        // aria2: yerel sunucudan, sorgulu bir bağlantıyla.
        let www = fixture.root.appendingPathComponent("www", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        let payload = Self.pseudoRandom(count: 1_200_000, seed: 721)
        try payload.write(to: www.appendingPathComponent("arsiv.bin"))
        let (server, port) = try await fixture.serve(www)
        let link = try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/arsiv.bin?token=s3cr3t-value"))
        #expect(await model.add([link], directory: fixture.downloads).isEmpty)
        let linkID = try #require(model.transfers.first { $0.name == "arsiv.bin" }?.id)
        #expect(await waitUntil(model, timeout: 60) { model.transfer(linkID)?.status == .completed })

        // Torrent: yerel gönderenden; indirme kısmı bitince bir kayıt.
        let seeder = try await LocalSeeder(root: fixture.root)
        defer { await seeder.stop() }
        let film = Self.pseudoRandom(count: 600_000, seed: 722)
        let torrent = makeTorrent(name: "film.mkv", data: film)
        let hash = try TorrentNameAppTests.hash(of: torrent)
        try await seeder.seed(torrent, files: [("film.mkv", film)])
        try seeder.introduce(hash, to: model)
        let torrentFile = fixture.root.appendingPathComponent("film.torrent")
        try torrent.write(to: torrentFile)
        #expect(await model.add([try #require(LinkClassifier.classify(torrentFile.path))], directory: fixture.downloads).isEmpty)
        let torrentID = TransferID(engine: .transmission, native: hash)
        #expect(await waitUntil(model, timeout: 60) { model.transfer(torrentID)?.status == .seeding })

        // Gönderimi durdurmak ve yeniden başlatmak yeni kayıt değildir.
        model.requestStop([torrentID])
        #expect(await waitUntil(model, timeout: 20) { model.transfer(torrentID)?.status == .completed })
        model.resume([torrentID])
        #expect(await waitUntil(model, timeout: 20) { model.transfer(torrentID)?.status == .seeding })
        for _ in 0..<3 { await model.refresh() }

        func check(_ history: [TransferHistoryEntry], _ label: String) {
            let links = history.filter { $0.transferID == linkID.description }
            let torrents = history.filter { $0.transferID == torrentID.description }
            #expect(history.count == 2 && links.count == 1 && torrents.count == 1, "\(label): \(history.map(\.name))")
            #expect(links.first?.result == .completed && links.first?.size == Int64(payload.count) && links.first?.kind == .link, "\(label)")
            #expect(links.first?.host == "127.0.0.1", "\(label): yalnızca ana makine")
            #expect(links.first?.path.map { URL(fileURLWithPath: $0).standardizedFileURL } == fixture.downloads.appendingPathComponent("arsiv.bin").standardizedFileURL)
            #expect(torrents.first?.result == .completed && torrents.first?.size == Int64(film.count) && torrents.first?.kind == .torrent, "\(label)")
            #expect(torrents.first?.host == nil && torrents.first?.name == "film.mkv", "\(label)")
            #expect(history.allSatisfy { $0.duration >= 0 && $0.endedAt >= $0.startedAt }, "\(label)")
        }
        check(model.transferHistory, "ilk açılış")

        // Yeniden açılış: kayıtlar dosyadan okunur, yenilemeler yeni kayıt yazmaz.
        await fixture.shutdown()
        await server.terminate(gracePeriod: 2)
        let file = fixture.root.appendingPathComponent("support/history.json")
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!text.contains("s3cr3t") && !text.contains("token") && !text.contains("announce"), "sorgu ve izleyiciler saklanmaz")
        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        await reopened.model.launch()
        #expect(await waitUntil(reopened.model, timeout: 30) {
            reopened.model.transfer(torrentID)?.status.isDone == true && reopened.model.transfer(linkID)?.status == .completed
        })
        for _ in 0..<3 { await reopened.model.refresh() }
        check(reopened.model.transferHistory, "yeniden açılış")
        #expect(!reopened.model.appLog.entries.contains { $0.message.contains("history") && $0.message.contains("/") })
    }
}
