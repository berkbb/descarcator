// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 99, gerçek rclone ve madde 67'nin sahte bağlama tablosuyla: yerel klasörü çıkarılabilen bir "diskte" (sınamanın
/// kendi klasörü, `FakeDiskProbe`'ta bağlı) olan eşitleme çifti. Gerçek bir diske ya da birime dokunulmaz.
extension AppModelTests {
    /// Sınamanın diski: geçici klasörde bir klasör, sahte bağlama tablosunda UUID'siyle takılı.
    @MainActor
    private static func syncDisk(_ fixture: Fixture, _ probe: FakeDiskProbe, uuid: String) throws -> URL {
        let disk = fixture.root.appendingPathComponent("DescSync-USB", isDirectory: true)
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: true)
        probe.attach(disk.path, name: "Sync USB", uuid: uuid)
        fixture.model.diskProbe = probe
        return disk
    }

    /// Sunucudan Mac'e eşitlenen çift, sayfadan kurulur ve ilk çalışması biter (disk takılı).
    @MainActor
    private static func downloadPair(_ model: AppModel, local: URL) async throws -> UUID {
        model.beginSyncPair(remote: "yerel", path: "site")
        model.updateSyncDraft {
            $0.localPath = local.path
            $0.mode = .download
        }
        _ = try #require(await compare(model))
        model.saveSyncDraft(runNow: true)
        let id = try #require(model.syncPairs.first?.id)
        #expect(await waitUntil(model, timeout: 60) { syncRun(model)?.status == .completed }, "\(syncRun(model)?.errorMessage ?? "")")
        return id
    }

    @MainActor
    private static func syncRunCount(_ model: AppModel) -> Int { model.records.values.filter { $0.rclone?.sync != nil }.count }

    /// Disk yokken başlatılan çalışma hata vermez, "Disk bekleniyor" olur ve diske dokunmaz; kaldırılınca bekleme biter.
    /// Aynı disk (UUID) başka bir bağlama noktasında takılınca çift oraya taşınır ve çalışma biter (baytlar denetlenir).
    @Test func aSyncRunWaitsForItsDiskAndFinishesWhenItIsBackUnderAnotherPath() async throws {
        let fixture = try Fixture(appLog: AppLog(directory: nil))
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let probe = FakeDiskProbe()
        let disk = try Self.syncDisk(fixture, probe, uuid: "DESCSYNC-UUID-1")
        fixture.settings.notifyOnFinish = true
        let box = NotificationBox()
        model.notificationSink = { box.items.append($0) }
        await model.launch()
        let server = try await Self.localServer(fixture, files: ["site/a.txt": "ilk"])
        let local = disk.appendingPathComponent("Site", isDirectory: true)
        let id = try await Self.downloadPair(model, local: local)
        #expect(model.syncPair(id)?.volume?.uuid == "DESCSYNC-UUID-1", "the disk is stored with the pair")
        #expect(Self.text(local.appendingPathComponent("a.txt")) == "ilk")

        probe.eject(disk.path)
        let payload = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        try payload.write(to: server.appendingPathComponent("site/b.bin"))
        model.syncNow(id)
        #expect(await waitUntil(model, timeout: 15) { Self.syncRunCount(model) == 2 && Self.syncRun(model)?.status == .waitingForDisk })
        let first = try #require(Self.syncRun(model))
        #expect(first.diskWait?.reason == .diskMissing && first.diskWait?.volume.uuid == "DESCSYNC-UUID-1" && first.rclone?.jobID == nil)
        #expect(model.transfer(first.id)?.status == .waitingForDisk)
        #expect(!model.canDownloadElsewhere(try #require(model.transfer(first.id))), "a sync run stays with its pair's folder")
        let waitTitle = fixture.settings.t(.diskWaitMissing, "Sync USB")
        #expect(model.syncStatusText(try #require(model.syncPair(id))) == waitTitle)
        #expect(await waitUntil(model, timeout: 10) { box.items.contains { $0.title == waitTitle } })
        for _ in 0..<3 { await model.refresh() }
        #expect(model.records[first.id]?.status == .waitingForDisk && model.syncPair(id)?.lastError == nil)
        #expect(!FileManager.default.fileExists(atPath: local.appendingPathComponent("b.bin").path), "nothing is written while waiting")
        // ✕ ends the wait; the pair can run again, and that run waits too.
        model.requestRemove([first.id], trashData: false)
        #expect(await waitUntil(model, timeout: 10) { model.records[first.id] == nil && model.activeSyncRun(id) == nil })
        model.syncNow(id)
        #expect(await waitUntil(model, timeout: 15) { Self.syncRun(model).map { $0.id != first.id && $0.status == .waitingForDisk } == true })
        let second = try #require(Self.syncRun(model))
        model.syncNow(id)
        for _ in 0..<2 { await model.refresh() }
        #expect(Self.syncRunCount(model) == 2, "never two runs of one pair")

        // The same disk comes back under another mount path ("DescSync-USB 1").
        let moved = fixture.root.appendingPathComponent("DescSync-USB 1", isDirectory: true)
        try FileManager.default.moveItem(at: disk, to: moved)
        probe.attach(moved.path, name: "Sync USB", uuid: "DESCSYNC-UUID-1")
        #expect(await waitUntil(model, timeout: 60) { model.records[second.id]?.status == .completed },
                "\(String(describing: model.records[second.id]?.status)) \(model.records[second.id]?.errorMessage ?? "")")
        let movedLocal = moved.appendingPathComponent("Site", isDirectory: true)
        #expect(DiskVolumes.kernelPath(model.syncPair(id)?.localPath ?? "") == DiskVolumes.kernelPath(movedLocal.path))
        #expect(try Data(contentsOf: movedLocal.appendingPathComponent("b.bin")) == payload)
        #expect(!FileManager.default.fileExists(atPath: disk.path), "no folder is created at the old mount point")
        #expect(box.items.contains { $0.title == fixture.settings.t(.notifyDiskResumedTitle, "Sync USB") })
        #expect(await waitUntil(model, timeout: 10) { DownloadQuarantine.value(of: movedLocal.appendingPathComponent("b.bin")) != nil })
    }

    /// Madde 210: iki yönlü çalışmanın diski yarıda gider (uygulama rclone işini durdurur, gerçek bir disk kalıbında
    /// ölçüldüğü gibi) ve geri gelir. rclone v1.75.2 aynı çalışmayı sürdüremez ("cannot find prior Path1 or Path2
    /// listings"): çalışma kendiliğinden `--resync` yapmadan açıklayıcı bir hatayla biter, çift karşılaştırma bekler.
    /// Hiçbir dosya silinmez ya da üzerine yazılmaz; kullanıcının karşılaştırması ve onayıyla iki taraf eşitlenir.
    @Test func aTwoWayRunWhoseDiskLeavesHalfWayAsksForACompareAndLosesNothing() async throws {
        let fixture = try Self.shortFixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let probe = FakeDiskProbe()
        let disk = try Self.syncDisk(fixture, probe, uuid: "DESCSYNC-UUID-210")
        await model.launch()
        let server = try await Self.localServer(fixture, files: [:])
        let site = server.appendingPathComponent("site", isDirectory: true)
        let local = disk.appendingPathComponent("Site", isDirectory: true)
        try Self.write("yerel a", to: local.appendingPathComponent("a.txt"))
        try Self.write("yalnız yerel", to: local.appendingPathComponent("keep-local.txt"))
        try Self.write("yalnız sunucu", to: site.appendingPathComponent("keep-remote.txt"))
        model.beginSyncPair(remote: "yerel", path: "site")
        model.updateSyncDraft {
            $0.localPath = local.path
            $0.mode = .twoWay
        }
        _ = try #require(await Self.compare(model))
        model.saveSyncDraft(runNow: true)
        let id = try #require(model.syncPairs.first?.id)
        #expect(await waitUntil(model, timeout: 60) { Self.syncRun(model)?.status == .completed }, "\(Self.syncRun(model)?.errorMessage ?? "")")
        #expect(model.syncPair(id)?.isReady == true && model.syncPair(id)?.volume?.uuid == "DESCSYNC-UUID-210")

        // Her yönde 12 × 512 KiB (rclone'un kovası boştayken 4 MiB'ı hızlı geçirir) ve yerelde değişen bir dosya.
        func payload(_ index: Int, _ salt: Int) -> Data { Data((0..<524_288).map { UInt8(truncatingIfNeeded: $0 &* (2 * index + 3) &+ salt) }) }
        var expected: [String: Data] = ["a.txt": Data("yerel a, değişti".utf8), "keep-local.txt": Data("yalnız yerel".utf8),
                                        "keep-remote.txt": Data("yalnız sunucu".utf8)]
        for index in 0..<12 {
            expected["up-\(index).bin"] = payload(index, 1)
            expected["down-\(index).bin"] = payload(index, 2)
            try payload(index, 1).write(to: local.appendingPathComponent("up-\(index).bin"))
            try payload(index, 2).write(to: site.appendingPathComponent("down-\(index).bin"))
        }
        try Self.write("yerel a, değişti", to: local.appendingPathComponent("a.txt"))
        fixture.settings.downloadLimitKB = 300
        fixture.settings.uploadLimitKB = 300
        model.applyEngineSettings()
        model.syncNow(id)
        #expect(await waitUntil(model, timeout: 30) {
            Self.syncRunCount(model) == 2 && Self.syncRun(model).map { $0.rclone?.jobID != nil && $0.completedBytes > 0 } == true
        })
        let run = try #require(Self.syncRun(model))
        #expect(run.status.isActive, "the run is still moving data when its disk leaves")

        probe.eject(disk.path)
        #expect(await waitUntil(model, timeout: 15) { model.records[run.id]?.status == .waitingForDisk })
        #expect(model.records[run.id]?.rclone?.jobID == nil && model.records[run.id]?.rclone?.sync?.interruptedByDisk == true)
        #expect(model.syncStatusText(try #require(model.syncPair(id))) == fixture.settings.t(.diskWaitMissing, "Sync USB"))
        fixture.settings.downloadLimitKB = 0
        fixture.settings.uploadLimitKB = 0
        model.applyEngineSettings()

        probe.attach(disk.path, name: "Sync USB", uuid: "DESCSYNC-UUID-210")
        #expect(await waitUntil(model, timeout: 60) { model.records[run.id]?.status.isFinished == true })
        let message = fixture.settings.t(.syncErrorDiskInterrupted)
        #expect(model.records[run.id]?.status == .failed && model.records[run.id]?.errorMessage == message,
                "\(String(describing: model.records[run.id]?.status)) \(model.records[run.id]?.errorMessage ?? "")")
        let pair = try #require(model.syncPair(id))
        #expect(pair.lastError == message && !pair.isReady && pair.needsBaseline, "the pair waits for the user's Compare")
        for _ in 0..<3 { await model.refresh() }
        #expect(Self.syncRunCount(model) == 2, "no --resync runs by itself")
        let workFiles = (try? FileManager.default.contentsOfDirectory(atPath: model.syncWorkDirectory.path)) ?? []
        #expect(!workFiles.contains { $0.hasSuffix(".lck") }, "bisync leaves no lock behind: \(workFiles)")
        // Hiçbir dosya silinmedi ya da üzerine yazılmadı: her taraf kendi dosyalarını tutar, gelenler kaynağıyla aynıdır.
        for side in [local, site] {
            for name in Self.files(side) where !name.hasPrefix(FolderSync.backupFolderName) && name != FolderSync.markerName {
                #expect(!name.hasSuffix(".partial"), "\(name) is a leftover")
                if name == "a.txt", side == site { continue }
                #expect(try Data(contentsOf: side.appendingPathComponent(name)) == expected[name], "\(side.lastPathComponent)/\(name)")
            }
        }
        for name in expected.keys where name.hasPrefix("up-") || name == "keep-local.txt" || name == "a.txt" {
            #expect(FileManager.default.fileExists(atPath: local.appendingPathComponent(name).path), "local \(name)")
        }
        for name in expected.keys where name.hasPrefix("down-") || name == "keep-remote.txt" {
            #expect(FileManager.default.fileExists(atPath: site.appendingPathComponent(name).path), "server \(name)")
        }
        #expect([Data("yerel a".utf8), expected["a.txt"]].contains(try Data(contentsOf: site.appendingPathComponent("a.txt"))))

        // Kullanıcının karşılaştırması (yeni taban çizgisi, hiçbir şey kaldırılmaz) ve onayı: iki taraf eşitlenir.
        model.beginEditSyncPair(id)
        let plan = try #require(await Self.compare(model))
        #expect(plan.count(.removeLocal) == 0 && plan.count(.removeRemote) == 0)
        model.saveSyncDraft(runNow: true)
        #expect(await waitUntil(model, timeout: 60) { Self.syncRunCount(model) == 3 && Self.syncRun(model)?.status == .completed },
                "\(Self.syncRun(model)?.errorMessage ?? "")")
        #expect(model.syncPair(id)?.isReady == true && model.syncPair(id)?.lastError == nil)
        for side in [local, site] {
            for (name, data) in expected { #expect(try Data(contentsOf: side.appendingPathComponent(name)) == data, "\(side.lastPathComponent)/\(name)") }
        }
        let backups = site.appendingPathComponent(FolderSync.backupFolderName)
        let replaced = Self.files(backups).filter { $0.hasSuffix("/a.txt") }
        #expect(replaced.count == 1 && Self.text(backups.appendingPathComponent(replaced.first ?? "")) == "yerel a", "the server's old a.txt is kept")
    }

    /// "Bu disk takılınca eşitle": açılışta zaten takılı olan disk çalışma başlatmaz; disk çıkarılıp yeniden takılınca
    /// çift bir kez çalışır (sunucudaki yeni dosya gelir), sonraki yenilemelerde yeniden çalışmaz.
    @Test func theRunOnConnectOptionSyncsAPairOnceWhenItsDiskIsConnected() async throws {
        let fixture = try Fixture(appLog: AppLog(directory: nil))
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let probe = FakeDiskProbe()
        let disk = try Self.syncDisk(fixture, probe, uuid: "DESCSYNC-UUID-2")
        await model.launch()
        let server = try await Self.localServer(fixture, files: ["site/a.txt": "ilk"])
        let local = disk.appendingPathComponent("Site", isDirectory: true)
        let id = try await Self.downloadPair(model, local: local)

        model.beginEditSyncPair(id)
        #expect(model.syncPairRequest?.draft.runWhenDiskConnected == false, "off by default")
        model.updateSyncDraft { $0.runWhenDiskConnected = true }
        model.saveSyncDraft(runNow: false)
        #expect(model.syncPair(id)?.runWhenDiskConnected == true && model.syncPair(id)?.isReady == true)
        for _ in 0..<3 { await model.refresh() }
        #expect(Self.syncRunCount(model) == 1, "a disk that is already connected starts nothing")

        probe.eject(disk.path)
        for _ in 0..<2 { await model.refresh() }
        #expect(Self.syncRunCount(model) == 1)
        let payload = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 11) })
        try payload.write(to: server.appendingPathComponent("site/c.bin"))
        probe.attach(disk.path, name: "Sync USB", uuid: "DESCSYNC-UUID-2")
        #expect(await waitUntil(model, timeout: 60) { Self.syncRunCount(model) == 2 && Self.syncRun(model)?.status == .completed })
        #expect(try Data(contentsOf: local.appendingPathComponent("c.bin")) == payload)
        for _ in 0..<3 { await model.refresh() }
        #expect(Self.syncRunCount(model) == 2, "one run per connection")
    }
}
