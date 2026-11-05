// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Grup 11 modelle ve paketteki gerçek motorlarla (geçici klasörler, testlerin kendi sunucuları, ağa çıkılmaz):
/// etiketler ve gruplar (madde 21), sıralama (madde 26), izleme klasörü (madde 19), torrent dosyaları (madde 27), bitiş
/// işleri (madde 24).
@Suite(.serialized, .enabled(if: allEnginesAvailable))
@MainActor
struct TransferListAppTests {
    static let payload = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })

    /// Etiketler: aria2 indirmesinin etiketi kayıtta, torrentinki Transmission'da durur; ikisi de yeniden açılışta kalır.
    /// Kenar çubuğundaki etiket listeyi süzer; grubun klasörü o etiketle eklenen aktarımlara verilir (klasör aria2'nin ve
    /// Transmission'ın kum havuzuna olağan izin akışıyla girer).
    @Test func labelsPersistAndGroupsChooseTheFolder() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        fixture.settings.showAddTorrentWindow = false
        try bindAppTransmissionToLoopback(fixture)
        await model.launch()
        let www = fixture.root.appendingPathComponent("www", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        try Self.payload.write(to: www.appendingPathComponent("etiketli.bin"))
        let (server, port) = try await fixture.serve(www)

        // Grubun klasörü kum havuzunun henüz bilmediği bir klasör: motorlar boşken izinle yeniden başlar.
        let films = fixture.root.appendingPathComponent("Filmler klasörü", isDirectory: true)
        try FileManager.default.createDirectory(at: films, withIntermediateDirectories: true)
        model.setDownloadFolder(films, forLabel: " Filmler ")
        #expect(fixture.settings.labelGroups == [LabelGroup(name: "Filmler", downloadFolder: films.standardizedFileURL.path)])
        model.sidebarSelection = .label("Filmler")
        model.beginAddLinks("http://127.0.0.1:\(port)/etiketli.bin")
        let request = try #require(model.addLinksRequest)
        #expect(request.label == "Filmler" && request.directory == films.standardizedFileURL)
        let link = try #require(LinkClassifier.classify(request.text))
        #expect(await model.add([link], directory: request.directory, labels: [try #require(request.label)]).isEmpty)
        let aria2 = try #require(model.transfers.first { $0.engine == .aria2 })
        #expect(await waitUntil(model) { model.transfer(aria2.id)?.status == .completed })
        #expect(try Data(contentsOf: films.appendingPathComponent("etiketli.bin")) == Self.payload)
        #expect(model.transfer(aria2.id)?.labels == ["Filmler"] && model.records[aria2.id]?.labels == ["Filmler"])

        // Torrent (bu etiket seçiliyken açılan .torrent): grubun klasörüne, etiketiyle eklenir.
        let torrentFile = fixture.root.appendingPathComponent("dizi.torrent")
        try makeTorrent(name: "dizi.bin", data: Self.payload).write(to: torrentFile)
        model.open([torrentFile])
        #expect(await waitUntil(model) { model.transfers.contains { $0.engine == .transmission } })
        let torrent = try #require(model.transfers.first { $0.engine == .transmission })
        #expect(await waitUntil(model) { model.transfer(torrent.id)?.directory?.standardizedFileURL == films.standardizedFileURL })
        #expect(model.transfer(torrent.id)?.labels == ["Filmler"])
        let daemonLabels = { () async -> [String] in
            ((try? await model.transmission.client?.torrents(fields: ["hashString", "labels"], hashes: [torrent.id.native]))?.first?["labels"]?
                .array ?? []).compactMap(\.string)
        }
        #expect(await daemonLabels() == ["Filmler"])

        // Etiket eklemek ve kaldırmak: torrentte Transmission'a, aria2'de kayda yazılır; kenar çubuğu süzer.
        #expect(await model.applyLabels([(torrent.id, ["Filmler", "Seriale"]), (aria2.id, ["Muzică"])]))
        #expect(await daemonLabels() == ["Filmler", "Seriale"])
        // Yazmadan önce başlamış bir yenileme eski etiketleri bir kez gösterebilir: sonraki yenileme beklenir.
        #expect(await waitUntil(model, timeout: 10) { model.allLabels == ["Filmler", "Muzică", "Seriale"] })
        #expect(model.count(forLabel: "Filmler") == 1 && model.count(forLabel: "Muzică") == 1)
        model.sidebarSelection = .label("Muzică")
        #expect(model.visibleTransfers.map(\.id) == [aria2.id])
        model.sidebarSelection = .label("Seriale")
        #expect(model.visibleTransfers.map(\.id) == [torrent.id])
        model.searchText = "yok"
        #expect(model.transferListEmptyState == .labelSearch(query: "yok", label: "Seriale"))
        model.searchText = ""
        model.setLabel("a,b", applied: true, on: [torrent.id])
        try await Task.sleep(for: .milliseconds(300))
        #expect(await daemonLabels() == ["Filmler", "Seriale"], "virgüllü etiket gönderilmez")

        // Yeniden açılış: aria2'nin etiketi transfers.json'dan, torrentinki Transmission'dan.
        await fixture.shutdown()
        await server.terminate(gracePeriod: 2)
        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        await reopened.model.launch()
        #expect(await waitUntil(reopened.model) {
            reopened.model.transfer(aria2.id)?.labels == ["Muzică"] && reopened.model.transfer(torrent.id)?.labels == ["Filmler", "Seriale"]
        })
        #expect(reopened.settings.labelGroups.map(\.name) == ["Filmler"])

        // Etiketi her yerden kaldırmak aktarımlara ve dosyalara dokunmaz.
        await reopened.model.removeLabelEverywhere("Filmler")
        #expect(reopened.model.transfer(torrent.id)?.labels == ["Seriale"])
        #expect(reopened.settings.labelGroups.isEmpty)
        #expect(FileManager.default.fileExists(atPath: films.appendingPathComponent("etiketli.bin").path))
        #expect(reopened.model.transfers.count == 2)
    }

    /// Sıralama (madde 26) gerçek indirmelerle: her anahtar gösterilen sırayı değiştirir, liste sırası (madde 18) ve sıra
    /// taşımaları ondan bağımsızdır, sürükleme yalnızca liste sırasında açıktır; seçim ve satır biçimi yeniden açılışta kalır.
    /// Bitmemiş torrentin parça çubuğu ikinci, küçük bir istekle gelir ve sık satırlarda istenmez.
    @Test func sortingAndPieceBarThroughTheModel() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        fixture.settings.startAddedTorrents = false
        try bindAppTransmissionToLoopback(fixture)
        await model.launch()
        let www = fixture.root.appendingPathComponent("www", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        let files = [("c-üç.bin", 50_000), ("a-bir.bin", 300_000), ("B-iki.bin", 150_000)]
        for (name, size) in files { try Data(repeating: 3, count: size).write(to: www.appendingPathComponent(name)) }
        let (server, port) = try await fixture.serve(www)
        defer { Task { await server.terminate(gracePeriod: 2) } }
        for (name, _) in files {
            let link = try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/\(name)"))
            #expect(await model.add([link], directory: fixture.downloads).isEmpty)
            // Eklenme zamanları ayrışsın (kayıt saniyenin altını da tutar).
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(await waitUntil(model) { model.transfers.count == 3 && model.transfers.allSatisfy { $0.status == .completed } })
        let names = { model.visibleTransfers.map(\.name) }
        #expect(names() == ["c-üç.bin", "a-bir.bin", "B-iki.bin"], "liste sırası eklenme sırasıdır")

        model.setSortKey(.name)
        #expect(fixture.settings.transferSort == TransferSort(key: .name, ascending: true))
        #expect(names() == ["a-bir.bin", "B-iki.bin", "c-üç.bin"])
        model.setSortAscending(false)
        #expect(names() == ["c-üç.bin", "B-iki.bin", "a-bir.bin"])
        model.setSortKey(.dateAdded)
        #expect(fixture.settings.transferSortAscending == false, "tarih anahtarı en yeniyi önce gösterir")
        #expect(names() == ["B-iki.bin", "a-bir.bin", "c-üç.bin"])

        // Ad sırasıyla gösterilirken "En Üste Taşı" liste sırasını değiştirir; gösterilen sıra adlara göre kalır.
        model.setSortKey(.name)
        let last = try #require(model.transfers.first { $0.name == "B-iki.bin" }).id
        #expect(model.canMove([last], .top))
        model.moveInQueue([last], .top)
        #expect(names() == ["a-bir.bin", "B-iki.bin", "c-üç.bin"])
        #expect(model.visibleTransfersInQueueOrder.map(\.name) == ["B-iki.bin", "c-üç.bin", "a-bir.bin"])
        // Başka bir sıralamada sürükleme hiçbir şeyi taşımaz.
        model.moveVisibleTransfers(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        #expect(model.visibleTransfersInQueueOrder.map(\.name) == ["B-iki.bin", "c-üç.bin", "a-bir.bin"])
        model.setSortKey(.queue)
        #expect(names() == ["B-iki.bin", "c-üç.bin", "a-bir.bin"])
        model.setSortKey(.name)

        // Parça çubuğu: verisi olmayan, duraklatılmış torrentin bütün parçaları eksik (yalnızca görünen ana pencerede, madde 459).
        model.isMainWindowVisible = true
        let torrentFile = fixture.root.appendingPathComponent("parca.torrent")
        try makeTorrent(name: "parca.bin", data: Self.payload).write(to: torrentFile)
        let failed = await model.add([try #require(LinkClassifier.classify(torrentFile.path))], directory: fixture.downloads)
        #expect(failed.isEmpty, "\(model.alert?.message ?? "")")
        // Yük altında torrent listeye bir sonraki yenilemede düşebilir (tam koşularda üç kez üst üste görülmedi).
        #expect(await waitUntil(model) { model.transfers.contains { $0.engine == .transmission } }, "\(model.alert?.message ?? "")")
        let torrentID = try #require(model.transfers.first { $0.engine == .transmission }).id
        #expect(await waitUntil(model) { model.transfer(torrentID)?.pieces?.pieceCount == 19 })
        #expect(model.transfer(torrentID)?.pieces?.have.allSatisfy { $0 == 0 } == true)
        #expect(model.transfers.filter { $0.engine == .aria2 }.allSatisfy { $0.pieces == nil })
        fixture.settings.compactRows = true
        // `refresh()` tek seferliktir: arka plandaki yenileme sürüyorsa hemen döner; sonraki yenileme beklenir.
        #expect(await waitUntil(model, timeout: 10) { model.transfer(torrentID)?.pieces == nil }, "sık satırlarda parça istenmez")

        // Yeniden açılış: sıralama ve satır biçimi ayarlarda kalır.
        await fixture.shutdown()
        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        #expect(reopened.settings.transferSort == TransferSort(key: .name, ascending: true))
        #expect(reopened.settings.compactRows && reopened.settings.showPieceBar)
    }

    static func torrentNames(_ model: AppModel) -> [String] { model.transfers.filter { $0.engine == .transmission }.map(\.name).sorted() }

    /// İzleme klasörü (madde 19) gerçek Transmission'la: hâlâ yazılan dosya bitene kadar eklenmez, okunamayan dosya bir kez
    /// söylenir, aynı torrentin kopyası yineleme olarak söylenir, açılışta klasörde duran dosyalar yeniden eklenmez,
    /// kapalıyken bekleyen dosya açılınca eklenir. "Çöp Sepeti'ne taşı" açıkken (madde 27) yalnızca eklenen dosya testin
    /// Çöp Sepeti'ne gider; okunamayan ve yinelenen dosyalar yerinde kalır, hiçbir dosya silinmez. Ekleme penceresi
    /// açıkken dosya pencereye gelir.
    @Test func watchFolderAddsFinishedTorrentFilesOnce() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        fixture.settings.showAddTorrentWindow = false
        fixture.settings.startAddedTorrents = false
        let trash = AppModelTests.FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = { try trash.move($0) }
        try bindAppTransmissionToLoopback(fixture)
        await model.launch()
        let folder = fixture.root.appendingPathComponent("izlenen", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Açılmadan önce klasörde duran dosya da eklenir.
        let first = makeTorrent(name: "önceden.bin", data: Self.payload)
        try first.write(to: folder.appendingPathComponent("önceden.torrent"))
        model.setWatchFolder(folder)
        #expect(!model.watchFolderUnavailable)
        #expect(await waitUntil(model) { Self.torrentNames(model) == ["önceden.bin"] })

        // Yavaş yazılan dosya: yazma sürerken (her 0,5 sn biraz daha) eklenmez ve "okunamadı" denmez.
        let slow = makeTorrent(name: "yavaş.bin", data: Data(Self.payload.reversed()))
        let slowFile = folder.appendingPathComponent("yavaş.torrent")
        let handle = try { () throws -> FileHandle in
            FileManager.default.createFile(atPath: slowFile.path, contents: nil)
            return try FileHandle(forWritingTo: slowFile)
        }()
        let chunk = (slow.count + 5) / 6
        for index in 0..<6 {
            try handle.write(contentsOf: slow[(index * chunk)..<min(slow.count, (index + 1) * chunk)])
            try await Task.sleep(for: .milliseconds(500))
            #expect(Self.torrentNames(model) == ["önceden.bin"], "yazılırken eklenmez")
        }
        try handle.close()
        #expect(model.toast?.message != fixture.settings.t(.toastWatchUnreadable, "yavaş.torrent"))
        await model.waitForWatchFolderAdds()
        #expect(await waitUntil(model) { Self.torrentNames(model) == ["yavaş.bin", "önceden.bin"].sorted() })

        // Okunamayan dosya: bir kez söylenir, eklenmez, yerinde kalır.
        try Data("bu bir torrent değil".utf8).write(to: folder.appendingPathComponent("bozuk.torrent"))
        #expect(await waitUntil(model) { model.shownToasts.contains(fixture.settings.t(.toastWatchUnreadable, "bozuk.torrent")) })
        // Aynı torrentin kopyası: yineleme.
        model.shownToasts.removeAll()
        try first.write(to: folder.appendingPathComponent("kopya.torrent"))
        #expect(await waitUntil(model) { model.shownToasts.contains(fixture.settings.t(.toastDuplicate, 1)) })
        await model.waitForWatchFolderAdds()
        #expect(Self.torrentNames(model).count == 2)

        // Çöp Sepeti seçeneği: yalnızca eklenen dosya taşınır.
        fixture.settings.trashAddedTorrentFiles = true
        let third = makeTorrent(name: "üçüncü.bin", data: Data(repeating: 9, count: 70_000))
        try third.write(to: folder.appendingPathComponent("üçüncü.torrent"))
        #expect(await waitUntil(model) { Self.torrentNames(model).contains("üçüncü.bin") })
        await model.waitForWatchFolderAdds()
        #expect(trash.items.map(\.lastPathComponent) == ["üçüncü.torrent"])
        let left = Set((try FileManager.default.contentsOfDirectory(atPath: folder.path)))
        #expect(left == ["önceden.torrent", "yavaş.torrent", "bozuk.torrent", "kopya.torrent"], "\(left)")
        let trashed = try #require(try FileManager.default.contentsOfDirectory(at: trash.folder, includingPropertiesForKeys: nil).first)
        #expect(try Data(contentsOf: trashed) == third, "Çöp Sepeti'nde, olduğu gibi")
        #expect(AppModelTests.posixPermissions(model.watchFolderStateFile) == 0o600)

        // Yeniden açılış: klasörde duran dosyalar yeniden eklenmez (yineleme bile denmez); kapalıyken konan dosya eklenir.
        await fixture.shutdown()
        let fourth = makeTorrent(name: "dördüncü.bin", data: Data(repeating: 4, count: 50_000))
        try fourth.write(to: folder.appendingPathComponent("dördüncü.torrent"))
        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        reopened.settings.trashAddedTorrentFiles = false
        try bindAppTransmissionToLoopback(reopened)
        await reopened.model.launch()
        #expect(await waitUntil(reopened.model) { Self.torrentNames(reopened.model).contains("dördüncü.bin") })
        await reopened.model.waitForWatchFolderAdds()
        try await Task.sleep(for: .seconds(3))
        await reopened.model.refresh()
        #expect(Self.torrentNames(reopened.model) == ["dördüncü.bin", "önceden.bin", "üçüncü.bin", "yavaş.bin"].sorted())
        #expect(reopened.model.toast?.message != reopened.settings.t(.toastDuplicate, 1))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("dördüncü.torrent").path), "seçenek kapalı: yerinde")

        // Ekleme penceresi açıkken dosya pencereye gelir.
        reopened.settings.showAddTorrentWindow = true
        try makeTorrent(name: "pencere.bin", data: Data(repeating: 5, count: 40_000)).write(to: folder.appendingPathComponent("pencere.torrent"))
        #expect(await waitUntil(reopened.model) { reopened.model.addTorrentRequest?.items.map(\.displayName) == ["pencere.bin"] })

        // Kapatılınca izleme durur.
        reopened.model.setWatchFolder(nil)
        #expect(reopened.model.watchFolderStream == nil && reopened.settings.watchFolderPath == nil)
    }

    /// Madde 443: açılışta izleme klasörü ana iş parçacığında okunmaz (ne listesi ne dosyası); açılıştan önce klasöre konan
    /// torrent yine bir kez eklenir ve sonraki taramalar (üst üste istenenler de) onu bir daha eklemez ya da yineleme demez.
    @Test func launchScansTheWatchFolderOffTheMainThread() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        fixture.settings.showAddTorrentWindow = false
        fixture.settings.startAddedTorrents = false
        try bindAppTransmissionToLoopback(fixture)
        let folder = fixture.root.appendingPathComponent("izlenen", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try makeTorrent(name: "açılış.bin", data: Self.payload).write(to: folder.appendingPathComponent("açılış.torrent"))
        fixture.settings.watchFolderPath = folder.path
        let scans = AppModelTests.ListerCalls()
        model.watchFolderScan = { folder in
            scans.record()
            return TorrentWatchScan.candidates(in: folder)
        }

        await model.launch()
        #expect(await waitUntil(model) { Self.torrentNames(model) == ["açılış.bin"] })
        await model.waitForWatchFolderAdds()
        model.scanWatchFolder()
        model.scanWatchFolder()
        model.scanWatchFolder()
        await model.waitForWatchFolderAdds()
        try await Task.sleep(for: .seconds(1))
        await model.waitForWatchFolderAdds()
        await model.refresh()
        #expect(Self.torrentNames(model) == ["açılış.bin"])
        #expect(model.toast?.message != fixture.settings.t(.toastDuplicate, 1))
        #expect(!model.watchFolderUnavailable && model.watchFolderStream != nil)
        let counts = scans.counts
        #expect(counts.all >= 3 && counts.onMain == 0, "\(counts)")
    }

    /// Torrent dosyası (madde 27): daemon'un sakladığı dosya kaydedilir (bayt bayt aynı); aynı adlı dosyanın üzerine
    /// yazılmaz (önce testin Çöp Sepeti'ne); paylaşım kopyası uygulamanın 0700 klasöründe torrentin adıyla. Açılan .torrent
    /// "Çöp Sepeti'ne taşı" açıkken taşınır, ama yalnızca eklendiyse: zaten listede olanın dosyası yerinde kalır.
    @Test func torrentFilesAreSavedSharedAndTrashedOnlyWhenAdded() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        fixture.settings.showAddTorrentWindow = false
        fixture.settings.startAddedTorrents = false
        fixture.settings.trashAddedTorrentFiles = true
        let trash = AppModelTests.FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = { try trash.move($0) }
        try bindAppTransmissionToLoopback(fixture)
        await model.launch()
        let torrent = makeTorrent(name: "kaydet.bin", data: Self.payload)
        let opened = fixture.root.appendingPathComponent("açılan.torrent")
        try torrent.write(to: opened)
        model.open([opened])
        #expect(await waitUntil(model) { model.transfers.contains { $0.engine == .transmission } })
        let transfer = try #require(model.transfers.first { $0.engine == .transmission })
        // Dosya, ekleme (adların denetimi dahil) bitince taşınır; aktarım listede ondan önce görünür (tam takımın yükünde
        // denetim sürerken bakılınca Çöp Sepeti boştu, 2026-10-30).
        #expect(await waitUntil(model) { trash.items.map(\.lastPathComponent) == ["açılan.torrent"] })
        // Zaten listede: dosyası yerinde kalır.
        let again = fixture.root.appendingPathComponent("yine.torrent")
        try torrent.write(to: again)
        model.shownToasts.removeAll()
        model.open([again])
        #expect(await waitUntil(model) { model.shownToasts.contains(fixture.settings.t(.toastDuplicate, 1)) })
        #expect(FileManager.default.fileExists(atPath: again.path) && trash.items.count == 1)

        #expect(model.canExportTorrentFile(transfer))
        #expect(model.suggestedTorrentFileName(transfer) == "kaydet.bin.torrent")
        let target = fixture.root.appendingPathComponent("kayıt/kaydet.bin.torrent")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(await model.saveTorrentFile(transfer.id, to: target))
        #expect(try Data(contentsOf: target) == torrent)
        // Kaydet paneli değiştirmeyi onayladı: eski dosya önce Çöp Sepeti'ne.
        try Data("eski".utf8).write(to: target)
        #expect(await model.saveTorrentFile(transfer.id, to: target))
        #expect(try Data(contentsOf: target) == torrent)
        #expect(trash.items.map(\.lastPathComponent) == ["açılan.torrent", "kaydet.bin.torrent"])
        let trashedOld = try FileManager.default.contentsOfDirectory(at: trash.folder, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasSuffix("kaydet.bin.torrent") }
        #expect(try trashedOld.map { try Data(contentsOf: $0) } == Data("eski".utf8))

        let shared = try #require(await model.exportTorrentFileForSharing(transfer.id))
        #expect(try shared.lastPathComponent == "kaydet.bin.torrent" && Data(contentsOf: shared) == torrent)
        #expect(shared.path.hasPrefix(model.torrentShareDirectory.path))
        #expect(AppModelTests.posixPermissions(shared.deletingLastPathComponent()) == 0o700 && AppModelTests.posixPermissions(shared) == 0o600)

        // Bilgisi olmayan bir aktarım (aria2) dosya vermez (`notificationSink` kullanılmaz).
        #expect(!model.canExportTorrentFile(Transfer(id: TransferID(engine: .aria2, native: "x"), name: "x", status: .completed)))
    }

    /// Bitiş işleri (madde 24), gerçek indirmelerle: kapalıyken hiçbir şey doğrulanmaz ve bildirim sessizdir. Açıkken eşten
    /// inen torrent parçalarıyla doğrulanır, yerel bağlantıdan (`alias`) inen dosya MD5 ile, özetsiz HTTP sunucusundan inen
    /// dosya yalnızca boyutla (ve öyle denir), aria2 indirmesi doğrulanamaz denir; bozulan kopya bozuk bulunur. Ses yalnızca
    /// bildirimle gelir (`notificationSink`; testte ses çalınmaz), gönderim bitince de.
    @Test func finishActionsVerifyHonestlyAndRingWithTheNotification() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        settings.notifyOnFinish = true
        var notifications: [AppNotification] = []
        model.notificationSink = { notifications.append($0) }
        #expect(!settings.verifyAfterDownload && !settings.finishSound, "ikisi de varsayılan olarak kapalı")
        try bindAppTransmissionToLoopback(fixture)
        await model.launch()
        let www = fixture.root.appendingPathComponent("www", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        // Sunucu klasörü listesini önbellekte tutar: bütün dosyalar sunucu başlamadan yazılır.
        for name in ["web.bin", "web2.bin", "http.bin"] { try Self.payload.write(to: www.appendingPathComponent(name)) }
        let (_, port) = try await fixture.serve(www)

        // Kapalı: aria2 indirmesi doğrulanmaz, bildirim sessiz.
        #expect(await model.add([try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/web.bin"))], directory: fixture.downloads).isEmpty)
        let first = try #require(model.transfers.first { $0.engine == .aria2 })
        #expect(await waitUntil(model) { model.transfer(first.id)?.status == .completed })
        #expect(model.records[first.id]?.verification == nil)
        #expect(notifications.last == AppNotification(title: settings.t(.notifyFinishedTitle), body: "web.bin",
                                                       userInfo: ["transfer": first.id.description], playsSound: false,
                                                       category: NotificationActions.finishedCategory))

        settings.verifyAfterDownload = true
        settings.finishSound = true
        // aria2: karşılaştırılacak özet yok.
        #expect(await model.add([try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/web2.bin"))], directory: fixture.downloads).isEmpty)
        let second = try #require(model.transfers.first { $0.engine == .aria2 && $0.id != first.id })
        #expect(await waitUntil(model) { model.transfer(second.id)?.status == .completed })
        #expect(model.transfer(second.id)?.verification == .unavailable)
        #expect(notifications.last?.playsSound == true && notifications.last?.title == settings.t(.notifyFinishedTitle))

        // Torrent: 127.0.0.1'deki gönderenden iner, sonra her parçası doğrulanır.
        let seeder = try await LocalSeeder(root: fixture.root)
        defer { await seeder.stop() }
        let torrent = makeTorrent(name: "eşten.bin", data: Self.payload)
        let hash = try TorrentNameAppTests.hash(of: torrent)
        try await seeder.seed(torrent, files: [("eşten.bin", Self.payload)])
        try seeder.introduce(hash, to: model)
        let torrentFile = fixture.root.appendingPathComponent("eşten.torrent")
        try torrent.write(to: torrentFile)
        _ = await model.add([try #require(LinkClassifier.classify(torrentFile.path))], directory: fixture.downloads)
        let torrentID = TransferID(engine: .transmission, native: hash)
        #expect(await waitUntil(model, timeout: 90) { model.transfer(torrentID)?.status == .seeding })
        await model.waitForVerifications()
        await model.refresh()
        #expect(model.transfer(torrentID)?.verification == .piecesMatched)
        #expect(model.records[torrentID]?.verificationAttempts == 1, "doğrulama bitişi yeniden doğrulatmaz")

        // rclone: yerel bağlantıdan (MD5) ve özetsiz bir HTTP sunucusundan (yalnızca boyut).
        let server = fixture.root.appendingPathComponent("server", isDirectory: true)
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        try Self.payload.write(to: server.appendingPathComponent("sunucu.bin"))
        // Önce HTTP bağlantısı: `alias`ın hedefi rclone'un kum havuzuna girer ve rclone (boşken) yeniden başlar.
        let setup = try #require(await model.rclone.client)
        try await setup.createRemote(name: "web", type: "http", parameters: ["url": "http://127.0.0.1:\(port)/"])
        try await setup.createRemote(name: "yerel", type: "alias", parameters: ["remote": server.path])
        await model.refreshRemotes()
        await model.reconcileSandboxGrants()
        #expect(await waitUntil(model) { model.engineStates[.rclone]?.isRunning == true && model.remotes.count == 2 })
        var results: [String: TransferVerification] = [:]
        for (remote, name) in [("yerel", "sunucu.bin"), ("web", "http.bin")] {
            model.sidebarSelection = .remote(remote)
            model.selectRemote(remote)
            #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.remote.name == remote && model.mainBrowser.browser?.entries.contains { $0.name == name } == true })
            let before = Set(model.transfers.map(\.id))
            model.download(try #require(model.mainBrowser.browser?.entries.filter { $0.name == name }))
            #expect(await waitUntil(model) { model.transfers.contains { !before.contains($0.id) && $0.status == .completed } })
            let id = try #require(model.transfers.first { !before.contains($0.id) }).id
            await model.waitForVerifications()
            results[remote] = model.records[id]?.verification
        }
        #expect(results["yerel"] == .checksumMatched("md5"), "\(results)")
        #expect(results["web"] == .sizesMatched, "\(results)")

        // Bozulan kopya: aynı denetim (rclone) farkı bulur.
        let copy = try #require(model.transfers.first { $0.engine == .rclone && $0.name == "sunucu.bin" })
        let local = try #require(copy.localPath)
        var damaged = Self.payload
        damaged[10] ^= 0xFF
        try damaged.write(to: local)
        let client = try #require(await model.rclone.client)
        #expect(try await client.verifyFile(sourceFs: "yerel:", path: "sunucu.bin", local: local) == .damagedFiles(1))

        // Gönderim bitince: oran sınırı 0 olan torrent durur, bildirim sesle gelir.
        model.sidebarSelection = .filter(.all)
        notifications.removeAll()
        try await model.transmission.client?.set([hash], ["seedRatioMode": 1, "seedRatioLimit": 0])
        #expect(await waitUntil(model, timeout: 30) { notifications.contains { $0.title == settings.t(.notifySeedingFinishedTitle) } })
        #expect(notifications.first { $0.title == settings.t(.notifySeedingFinishedTitle) }?.playsSound == true)
        // Ses ayarı kapalıyken bildirimler sessizdir.
        settings.finishSound = false
        model.notify(title: "x", body: "y", id: torrentID, sound: true)
        #expect(notifications.last?.playsSound == false)
    }
}
