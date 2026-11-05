// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Verisi Çöp Sepeti'ne taşınan gönderen torrent (madde 448), gerçek Transmission ile. Disk sahte bir bağlama noktasıdır
/// (geçici klasör, `FakeDiskProbe`); Çöp Sepeti onun `.Trashes/<uid>` klasörüdür ve veri oraya uygulamanın Çöp Sepeti
/// geçidiyle taşınır: kullanıcının Çöp Sepeti'ne, Finder'a ve bildirimlere dokunulmaz.
@Suite(.serialized, .enabled(if: allEnginesAvailable)) @MainActor struct TrashedDataAppTests {
    @MainActor final class Revealed { var urls: [URL] = [] }

    @Test func aSeedingTorrentWhoseDataIsInTheTrashStopsAndAMissingOneStillFails() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let probe = FakeDiskProbe()
        let disk = fixture.root.appendingPathComponent("FakeUSB", isDirectory: true)
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: true)
        probe.attach(disk.path, name: "Fake USB", uuid: "FAKE-USB-UUID")
        let model = fixture.model
        model.diskProbe = probe
        fixture.settings.notifyOnFinish = true
        let notifications = NotificationBox()
        model.notificationSink = { notifications.items.append($0) }
        let trash = disk.appendingPathComponent(".Trashes/\(getuid())", isDirectory: true)
        // Finder gibi: Çöp Sepeti'nde aynı adlı öğe varsa "ad 2.uzantı" (madde 481).
        model.moveToTrash = { url in
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            var target = trash.appendingPathComponent(url.lastPathComponent)
            if FileManager.default.fileExists(atPath: target.path) {
                target = trash.appendingPathComponent(url.deletingPathExtension().lastPathComponent + " 2." + url.pathExtension)
            }
            try FileManager.default.moveItem(at: url, to: target)
        }
        let revealed = Revealed()
        model.revealInFinder = { revealed.urls.append($0) }
        await model.launch()

        // İki gönderen torrent: birinin verisi Çöp Sepeti'ne, öbürününki Çöp Sepeti olmayan bir klasöre gider.
        let seed = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 13) })
        let gone = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) })
        for (name, data) in [("seed.bin", seed), ("gone.bin", gone)] {
            try data.write(to: disk.appendingPathComponent(name))
            let torrent = fixture.root.appendingPathComponent(name + ".torrent")
            try makeTorrent(name: name, data: data).write(to: torrent)
            try await addSeeding(model, torrent, directory: disk)
        }
        #expect(await waitUntil(model) { model.transfers.count == 2 && model.transfers.allSatisfy { $0.status == .seeding } })
        let trashedID = try #require(model.transfers.first { $0.name == "seed.bin" }?.id)
        let goneID = try #require(model.transfers.first { $0.name == "gone.bin" }?.id)
        notifications.items.removeAll()
        // Bitişte en üstteki öğenin inode'u kaydedilir (madde 480).
        var info = stat()
        #expect(lstat(disk.appendingPathComponent("seed.bin").path, &info) == 0)
        #expect(await waitUntil(model) { model.records[trashedID]?.topItemInode == UInt64(info.st_ino) })

        // Çöp Sepeti'nde aynı ad ve boyutta başka bir dosya var: taşınan veri "seed 2.bin" olur, inode onu seçer.
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try seed.write(to: trash.appendingPathComponent("seed.bin"))
        try model.moveToTrash(disk.appendingPathComponent("seed.bin"))
        let trashed = trash.appendingPathComponent("seed 2.bin")
        #expect(FileManager.default.fileExists(atPath: trashed.path))
        let elsewhere = fixture.root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: disk.appendingPathComponent("gone.bin"), to: elsewhere.appendingPathComponent("gone.bin"))
        model.verify(trashedID)
        model.verify(goneID)

        #expect(await waitUntil(model) { model.transfer(trashedID)?.status == .stopped && model.transfer(goneID)?.status == .failed })
        let stopped = try #require(model.transfer(trashedID))
        #expect(stopped.noteKey == .dataInTrash)
        #expect(model.records[trashedID]?.trashedName == "seed 2.bin")
        #expect(stopped.errorMessage == nil)
        #expect(model.records[trashedID]?.diskWait == nil)
        // Veri ne yerinde ne Çöp Sepeti'nde: eskisi gibi hata ve tek "Aktarım başarısız" bildirimi.
        #expect(TrashedData.isMissingData(transmissionMessage: model.transfer(goneID)?.errorMessage))
        let failedTitle = fixture.settings.t(.notifyFailedTitle)
        #expect(notifications.items.filter { $0.title == failedTitle }.map { $0.userInfo[NotificationActions.transferKey] }
                == [goneID.description])
        // Transmission onu artık tutmaz (verisi silinmeden kaldırıldı).
        let client = try #require(await model.transmission.client)
        #expect(try await client.torrents(fields: ["hashString"], hashes: [trashedID.native]).isEmpty)

        // Çöp Sepeti'nde Göster: öğe Finder'da (geçit) seçili gösterilir.
        model.revealInTrash(trashedID)
        #expect(revealed.urls == [trashed])

        // Listeden Kaldır yalnızca kaydı kaldırır: Çöp Sepeti'ndeki veri olduğu gibi kalır, hiçbir şey geri taşınmaz.
        model.requestRemoveFromList([trashedID])
        #expect(await waitUntil(model) { model.records[trashedID] == nil })
        #expect(try Data(contentsOf: trashed) == seed)
        #expect(!FileManager.default.fileExists(atPath: disk.appendingPathComponent("seed.bin").path))
        #expect(!notifications.items.contains { $0.title == failedTitle && $0.userInfo[NotificationActions.transferKey] == trashedID.description })
    }
}
