// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Testlerin birimleri (madde 67): bağlama tablosu, UUID'ler ve boş alan sınamanın elindedir. Başlangıç diski ("/") her
/// zaman takılıdır; "diskler" yalnızca yollardır ya da sınamanın kendi klasörleridir, gerçek bir birime dokunulmaz.
final class FakeDiskProbe: DiskProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [MountEntry]
    private var identities: [String: (uuid: String?, name: String?)]
    private var capacities: [String: DiskCapacity]
    /// Birimlerin bütün diski ve çıkarılabilirliği (madde 80); başlangıç diskininki yoktur (hiç çıkarılmaz).
    private var ejectInfos: [String: VolumeEjectInfo] = [:]
    /// Diskin takılma anı (madde 211).
    private var appearances: [String: Date] = [:]

    init(startupFree: Int64 = 500_000_000_000) {
        entries = [MountEntry(path: "/", source: "/dev/disk3s1s1", type: "apfs", owner: 0)]
        identities = ["/": ("STARTUP-UUID", "Macintosh HD")]
        capacities = ["/": DiskCapacity(available: startupFree, total: 1_000_000_000_000)]
    }

    func attach(_ path: String, name: String, uuid: String, free: Int64 = 50_000_000_000, total: Int64 = 100_000_000_000,
                type: String = "apfs", wholeDisk: String = "disk9", ejectable: Bool = true, physicalDisk: String? = nil,
                appeared: Date? = nil) {
        lock.withLock {
            entries.removeAll { $0.path == path }
            entries.append(MountEntry(path: path, source: "/dev/\(wholeDisk)s1", type: type, owner: getuid()))
            identities[path] = (uuid, name)
            capacities[path] = DiskCapacity(available: free, total: total)
            ejectInfos[path] = VolumeEjectInfo(wholeDisk: wholeDisk, isEjectable: ejectable, physicalDisk: physicalDisk)
            appearances[path] = appeared
        }
    }

    func eject(_ path: String) { lock.withLock { entries.removeAll { $0.path == path } } }

    func setFree(_ path: String, _ bytes: Int64) {
        lock.withLock { capacities[path] = DiskCapacity(available: bytes, total: capacities[path]?.total ?? 100_000_000_000) }
    }

    func mounts() -> [MountEntry] { lock.withLock { entries } }
    func identity(ofVolumeAt mountPath: String) -> (uuid: String?, name: String?) { lock.withLock { identities[mountPath] ?? (nil, nil) } }
    func capacity(ofVolumeAt mountPath: String) -> DiskCapacity? { lock.withLock { capacities[mountPath] } }
    func ejectInfo(ofVolumeAt mountPath: String) -> VolumeEjectInfo? { lock.withLock { ejectInfos[mountPath] } }
    func appearanceTime(ofVolumeAt mountPath: String) -> Date? { lock.withLock { appearances[mountPath] } }
}

/// Gönderilen bildirimler.
@MainActor final class NotificationBox {
    var items: [AppNotification] = []
}

/// Diski bekleyen aktarımların modeldeki akışı (motor gerekmez: kayıtlar ve motorların durumları sınamada verilir).
@Suite @MainActor struct DiskWaitModelTests {
    static let disk = "/Volumes/DescFakeUSB-\(UUID().uuidString.prefix(6))"

    struct Setup {
        let model: AppModel
        let settings: AppSettings
        let probe: FakeDiskProbe
        let notifications: NotificationBox
        let cleanUp: () -> Void
    }

    private func makeModel(language: AppLanguage = .en) throws -> Setup {
        let store = try TestDefaults("DescarcatorDisk")
        let defaults = store.defaults
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = language
        settings.notifyOnFinish = true
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        let probe = FakeDiskProbe()
        probe.attach(Self.disk, name: "USB Fake", uuid: "USB-UUID-1")
        model.diskProbe = probe
        let box = NotificationBox()
        model.notificationSink = { box.items.append($0) }
        return Setup(model: model, settings: settings, probe: probe, notifications: box, cleanUp: {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        })
    }

    private func record(_ engine: EngineKind, _ native: String, _ status: TransferStatus, folder: String = disk + "/İndirilenler",
                        total: Int64? = 1000, completed: Int64 = 400, order: Double) -> TransferRecord {
        var record = TransferRecord(id: TransferID(engine: engine, native: native), name: "\(native).bin", status: status,
                                    source: engine == .aria2 ? "http://127.0.0.1:9/\(native).bin" : nil, directory: folder,
                                    totalBytes: total, completedBytes: completed, queueOrder: order)
        if engine == .rclone {
            record.rclone = RcloneSpec(srcFs: "sunucu:", srcRemote: "\(native).bin", dstFs: folder, dstRemote: "\(native).bin", isDirectory: false)
        }
        return record
    }

    private func live(_ record: TransferRecord, _ status: TransferStatus, problem: DiskProblem? = nil) -> Transfer {
        Transfer(id: record.id, name: record.name, status: status, totalBytes: record.totalBytes,
                 completedBytes: status == .failed ? 0 : record.completedBytes,
                 directory: record.directory.map { URL(fileURLWithPath: $0, isDirectory: true) },
                 errorMessage: status == .failed ? "Write disk cache flush failure index=0" : nil, diskProblem: problem)
    }

    private func check(_ model: AppModel, _ live: [Transfer]) async {
        let map = Dictionary(uniqueKeysWithValues: live.map { ($0.id, $0) })
        model.refreshDiskMounts()
        await model.checkDisks(live: map)
        model.rebuildTransfers(live: map)
    }

    @Test func ejectedDiskMakesItsTransfersWaitOnceAndResumeWhenItIsBack() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        let aria2 = record(.aria2, "a1", .downloading, order: 0)
        let seeding = record(.transmission, "h1", .seeding, total: 1000, completed: 1000, order: 1)
        let rclone = record(.rclone, "r1", .downloading, order: 2)
        let elsewhere = record(.aria2, "a2", .downloading, folder: "/Users/test/Downloads", order: 3)
        var upload = record(.rclone, "u1", .uploading, folder: Self.disk + "/Kaynak", order: 4)
        upload.direction = .upload
        for item in [aria2, seeding, rclone, elsewhere, upload] { model.records[item.id] = item }
        let engines = [live(aria2, .downloading), live(seeding, .seeding), live(elsewhere, .downloading)]
        await check(model, engines)
        #expect(model.transfers.allSatisfy { $0.status != .waitingForDisk })
        // Disk ilk görüldüğünde UUID'siyle kayda yazılır (diskteki indirmeler ve kaynağı diskte olan yükleme, madde 67).
        #expect(model.records[aria2.id]?.volume == DiskVolume(mountPath: Self.disk, name: "USB Fake", uuid: "USB-UUID-1"))
        #expect(model.records[upload.id]?.volume == model.records[aria2.id]?.volume)
        #expect(model.records[elsewhere.id]?.volume == nil)

        setup.probe.eject(Self.disk)
        await check(model, engines)
        let waiting = Set([aria2.id, seeding.id, rclone.id, upload.id])
        #expect(Set(model.transfers.filter { $0.status == .waitingForDisk }.map(\.id)) == waiting)
        #expect(model.transfer(elsewhere.id)?.status == .downloading)
        for id in waiting {
            #expect(model.transfer(id)?.diskWait?.reason == .diskMissing)
            #expect(model.transfer(id).map { setup.settings.diskWait($0.diskWait!) } == "Waiting for disk “USB Fake”")
            #expect(model.transfer(id)?.downloadSpeed == 0)
        }
        #expect(model.count(for: .waitingForDisk) == 4 && model.count(for: .downloading) == 1)
        #expect(model.sidebarFilters.last == .waitingForDisk)
        #expect(AppModel.rowActions(for: try #require(model.transfer(aria2.id))) == TransferRowActions(toggle: .pause, stop: nil, removeAsks: true))
        // Bekleyen yükleme başka klasöre indirilmez.
        #expect(model.canDownloadElsewhere(try #require(model.transfer(rclone.id))))
        #expect(!model.canDownloadElsewhere(try #require(model.transfer(upload.id))))
        // Birim ve neden başına tek bildirim.
        #expect(setup.notifications.items.map(\.title) == ["Waiting for disk “USB Fake”"])
        #expect(setup.notifications.items.first?.body == "Transfers: 4")
        // Günlük: özet birimin adını ve yolları taşımaz, ayrıntı taşır.
        let entries = model.appLog.entries.filter { $0.message.hasPrefix("Transfer waiting for its disk") }
        #expect(entries.count == 4)
        #expect(entries.allSatisfy { !$0.message.contains("USB Fake") && !$0.message.contains("/Volumes") })
        #expect(entries.allSatisfy { $0.detail?.contains("volume: USB Fake") == true })

        // Beklerken yenilemeler bildirimi yinelemez; adı aynı başka bir disk o disk değildir.
        let stopped = [live(aria2, .paused), live(seeding, .completed), live(elsewhere, .downloading)]
        await check(model, stopped)
        setup.probe.attach(Self.disk, name: "USB Fake", uuid: "OTHER-UUID")
        await check(model, stopped)
        #expect(model.count(for: .waitingForDisk) == 4)
        #expect(setup.notifications.items.count == 1)

        // Disk geri geldi: aria2 sıraya, torrent doğrulamaya, rclone indirmesi ve yükleme sıraya; tek "sürüyor" bildirimi.
        setup.probe.attach(Self.disk, name: "USB Fake", uuid: "USB-UUID-1")
        await check(model, stopped)
        #expect(model.records[aria2.id]?.status == .queued && model.records[aria2.id]?.diskWait == nil)
        #expect(model.records[seeding.id]?.status == .checking)
        #expect(model.records[rclone.id]?.status == .queued)
        #expect(model.records[upload.id]?.status == .queued && model.records[upload.id]?.diskWait == nil)
        #expect(setup.notifications.items.map(\.title) == ["Waiting for disk “USB Fake”", "Transfers continue on “USB Fake”"])
        // Toplu disk bildirimleri düğmesizdir (madde 68): tek bir aktarımın öğesi ya da yeniden denemesi yok.
        #expect(setup.notifications.items.allSatisfy { $0.category == nil })
        #expect(model.sidebarFilters == TransferFilter.alwaysShown)
        #expect(model.appLog.entries.filter { $0.message.hasPrefix("Transfer resumed after waiting") }.count == 4)
    }

    /// Madde 67, yükleme kaynağı (sınamanın klasörü disk gibi): kaynağının diskinde yer olmasa da yükleme beklemez; disk
    /// gidince bekler, disk (UUID'siyle) gelince aynı dosya sıraya girer, diski yokken değişen dosya sürmez ve nedeni
    /// satırda ve bildirimde söylenir. Yeniden Dene işi yeni izle başlatır.
    @Test func z603AnUploadWaitsForItsSourceDiskAndResumesOnlyWithTheSameFile() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        let disk = FileManager.default.temporaryDirectory.appendingPathComponent("z603-usb-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: disk) }
        setup.probe.attach(disk.path, name: "z603 USB", uuid: "Z603-UUID", free: 1)
        func z603Upload(_ name: String, order: Double) throws -> TransferRecord {
            let file = disk.appendingPathComponent(name)
            try Data(repeating: 7, count: 1000).write(to: file)
            let remote = RemoteConnection(name: "sunucu", type: "alias")
            var record = TransferRecord(id: TransferID(engine: .rclone, native: name), name: name, status: .uploading, direction: .upload,
                                        source: file.path, directory: disk.path, localPath: file.path, totalBytes: 1000,
                                        completedBytes: 300, rclone: RcloneSpec.upload(file, isDirectory: false, to: remote, folder: ""),
                                        queueOrder: order)
            record.sawIncomplete = true
            model.records[record.id] = record
            model.stampUploadSource(record.id)
            return record
        }
        let same = try z603Upload("ayni.bin", order: 0)
        let changed = try z603Upload("degisen.bin", order: 1)
        #expect(model.records[same.id]?.uploadSource?.size == 1000)

        // Kaynağın diskinde yer yok: yükleme diske yazmaz, beklemez.
        await check(model, [])
        #expect(model.transfers.allSatisfy { $0.status == .uploading })
        #expect(model.records[same.id]?.volume?.uuid == "Z603-UUID")

        setup.probe.eject(disk.path)
        await check(model, [])
        #expect(model.transfers.allSatisfy { $0.status == .waitingForDisk && $0.diskWait?.reason == .diskMissing })
        #expect(model.transfer(same.id).map { setup.settings.diskWait($0.diskWait!) } == "Waiting for disk “z603 USB”")

        // Disk yokken (sınamada klasör yerinde) dosyalardan biri değişir; disk aynı UUID'yle geri gelir.
        try Data(repeating: 8, count: 1200).write(to: disk.appendingPathComponent("degisen.bin"))
        setup.probe.attach(disk.path, name: "z603 USB", uuid: "Z603-UUID", free: 1)
        await check(model, [])
        #expect(model.records[same.id]?.status == .queued && model.records[same.id]?.diskWait == nil)
        let failed = try #require(model.transfer(changed.id))
        #expect(failed.status == .failed && failed.noteKey == .uploadSourceChanged && failed.diskWait == nil && AppModel.canResume(failed))
        #expect(setup.settings.note(.uploadSourceChanged).hasPrefix("The source file changed while its disk was away"))
        #expect(setup.notifications.items.contains { $0.body == "degisen.bin\n" + setup.settings.note(.uploadSourceChanged) },
                "\(setup.notifications.items.map(\.body))")
        #expect(setup.notifications.items.contains { $0.title == "Transfers continue on “z603 USB”" && $0.body == "ayni.bin" })
        #expect(model.appLog.entries.contains { $0.message.hasPrefix("An upload waiting for its source disk did not resume") })
    }

    /// Madde 67, klasör yüklemesi (sınamanın klasörü disk gibi): iş başlarken gönderilen ağacın izi yazılır (dosya sayısı,
    /// toplam boyut, en yeni değişiklik zamanı). Disk yokken yalnızca Finder'ın `.DS_Store`'u yazılan klasör sürer; dosyası
    /// eklenen klasör ve izlenen bağının gösterdiği dosyası değişen klasör sürmez, nedeni söylenir. İzi olmayan eski kayıt sürer.
    @Test func z704FolderUploadsWaitingForTheirDiskResumeOnlyWithTheSameTree() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        let disk = FileManager.default.temporaryDirectory.appendingPathComponent("z704-usb-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: disk) }
        setup.probe.attach(disk.path, name: "z704 USB", uuid: "Z704-UUID", free: 1)
        let outside = disk.appendingPathComponent("dis", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data(repeating: 3, count: 50).write(to: outside.appendingPathComponent("hedef.bin"))
        func z704Folder(_ name: String, order: Double, links: SymlinkMode, stamped: Bool = true) async throws -> TransferRecord {
            let folder = disk.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("alt"), withIntermediateDirectories: true)
            try Data(repeating: 7, count: 1000).write(to: folder.appendingPathComponent("a.bin"))
            try Data(repeating: 9, count: 500).write(to: folder.appendingPathComponent("alt/b.bin"))
            try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("bag.bin").path, withDestinationPath: "../dis/hedef.bin")
            var spec = RcloneSpec.upload(folder, isDirectory: true, to: RemoteConnection(name: "sunucu", type: "alias"), folder: "")
            spec.symlinks = links
            var record = TransferRecord(id: TransferID(engine: .rclone, native: name), name: name, status: .uploading, direction: .upload,
                                        source: folder.path, directory: disk.path, localPath: folder.path, totalBytes: 1500,
                                        completedBytes: 300, rclone: spec, queueOrder: order)
            record.sawIncomplete = true
            model.records[record.id] = record
            if stamped { await model.stampUploadFolder(record.id) }
            return record
        }
        let finder = try await z704Folder("finder", order: 0, links: .skip)
        let added = try await z704Folder("eklenen", order: 1, links: .skip)
        let followed = try await z704Folder("izlenen", order: 2, links: .follow)
        let old = try await z704Folder("eski", order: 3, links: .skip, stamped: false)
        #expect(model.records[finder.id]?.uploadSource == UploadSourceStamp(size: 1500, modified: model.records[finder.id]?.uploadSource?.modified ?? 0, files: 2))
        #expect(model.records[followed.id]?.uploadSource?.files == 3 && model.records[followed.id]?.uploadSource?.size == 1550)
        #expect(model.records[old.id]?.uploadSource == nil)

        await check(model, [])
        #expect(model.transfers.allSatisfy { $0.status == .uploading })
        setup.probe.eject(disk.path)
        await check(model, [])
        #expect(model.transfers.allSatisfy { $0.status == .waitingForDisk && $0.diskWait?.reason == .diskMissing })

        // Disk yokken (sınamada klasör yerinde): Finder `.DS_Store` yazar, bir klasöre dosya eklenir, bağın gösterdiği dosya
        // aynı boyutla yeniden yazılır (daha yeni zamanla), eski kayıttaki dosya da değişir.
        try Data("finder".utf8).write(to: disk.appendingPathComponent("finder/.DS_Store"))
        try Data().write(to: disk.appendingPathComponent("eklenen/alt/yeni.txt"))
        try Data(repeating: 4, count: 50).write(to: outside.appendingPathComponent("hedef.bin"))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: outside.appendingPathComponent("hedef.bin").path)
        try Data(repeating: 1, count: 10).write(to: disk.appendingPathComponent("eski/a.bin"))
        setup.probe.attach(disk.path, name: "z704 USB", uuid: "Z704-UUID", free: 1)
        await check(model, [])
        for id in [finder.id, old.id] {
            #expect(model.records[id]?.status == .queued && model.records[id]?.diskWait == nil, "\(id.native)")
        }
        for id in [added.id, followed.id] {
            let failed = try #require(model.transfer(id))
            #expect(failed.status == .failed && failed.noteKey == .uploadSourceChanged && failed.diskWait == nil && AppModel.canResume(failed),
                    "\(id.native) \(failed.status)")
            #expect(model.records[id]?.uploadSource == nil)
        }
    }

    /// Madde 73: diski "USB 1" olarak geri gelen rclone indirmesi: aynı adla eski yerde takılı başka disk kullanılmaz; aynı
    /// UUID görülünce kayıt, iş tanımının yerel klasörü ve birim yeni yola taşınır ve indirme sıraya girer.
    @Test func aServerDownloadFollowsItsDiskToAnotherMountPath() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        let rclone = record(.rclone, "r1", .downloading, order: 0)
        model.records[rclone.id] = rclone
        await check(model, [])
        setup.probe.eject(Self.disk)
        await check(model, [])
        #expect(model.records[rclone.id]?.status == .waitingForDisk)
        setup.probe.attach(Self.disk, name: "USB Fake", uuid: "OTHER-UUID")
        for _ in 0..<2 { await check(model, []) }
        #expect(model.records[rclone.id]?.status == .waitingForDisk, "another disk named like it is not used")
        #expect(model.records[rclone.id]?.rclone?.dstFs == Self.disk + "/İndirilenler")

        let moved = Self.disk + " 1"
        setup.probe.attach(moved, name: "USB Fake", uuid: "USB-UUID-1")
        await check(model, [])
        let record = try #require(model.records[rclone.id])
        #expect(record.status == .queued && record.diskWait == nil, "\(record.status)")
        #expect(record.directory == moved + "/İndirilenler" && record.rclone?.dstFs == moved + "/İndirilenler")
        #expect(record.volume == DiskVolume(mountPath: moved, name: "USB Fake", uuid: "USB-UUID-1"))
        #expect(setup.notifications.items.map(\.title) == ["Waiting for disk “USB Fake”", "Transfers continue on “USB Fake”"])
        let follow = model.appLog.entries.filter { $0.message.hasPrefix("Transfer waiting for its disk: the disk is connected under another") }
        #expect(follow.count == 1 && follow.allSatisfy { !$0.message.contains("/Volumes") && $0.detail?.contains(moved) == true })
    }

    @Test func fullDiskMakesDownloadsWaitAndResumeInListOrderAsRoomAppears() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        // 100 GB'lık diskte pay 1 GiB; 1,5 GB boş: 200 MB kalan sığar, 1 GB ve 600 MB kalanlar sığmaz.
        setup.probe.setFree(Self.disk, 1_500_000_000)
        let fits = record(.aria2, "a1", .downloading, total: 3_000_000_000, completed: 2_800_000_000, order: 0)
        let big = record(.aria2, "a2", .downloading, total: 3_000_000_000, completed: 2_000_000_000, order: 1)
        let queued = record(.rclone, "r1", .queued, total: 600_000_000, completed: 0, order: 2)
        for item in [fits, big, queued] { model.records[item.id] = item }
        await check(model, [live(fits, .downloading), live(big, .downloading)])
        #expect(model.transfer(fits.id)?.status == .downloading)
        #expect(model.transfer(big.id)?.status == .waitingForDisk && model.transfer(queued.id)?.status == .waitingForDisk)
        let wait = try #require(model.transfer(big.id)?.diskWait)
        #expect(wait.reason == .notEnoughSpace && wait.needed == 1_000_000_000 && wait.available == 1_500_000_000)
        #expect(setup.settings.diskWait(wait) == "Waiting for free space (needs 1 GB, 1.5 GB free)")
        #expect(setup.notifications.items.map(\.title) == ["Not enough free space on “USB Fake”"])

        // 2,5 GB boş (yer 1,43 GB): önce listede üstteki 1 GB'lık indirme sürer, 600 MB'lık rclone bekler.
        setup.probe.setFree(Self.disk, 2_500_000_000)
        await check(model, [live(fits, .downloading), live(big, .paused)])
        #expect(model.records[big.id]?.status == .queued)
        #expect(model.records[queued.id]?.status == .waitingForDisk)
        #expect(model.records[queued.id]?.diskWait?.available == 2_500_000_000)
        setup.probe.setFree(Self.disk, 5_000_000_000)
        await check(model, [live(fits, .downloading), live(big, .downloading)])
        #expect(model.records[queued.id]?.status == .queued)
        // Startup disk: yer beklemesi başlangıç diskinin adıyla.
        setup.probe.setFree("/", 100_000_000)
        let home = record(.aria2, "a3", .downloading, folder: "/Users/test/Downloads", total: nil, completed: 5, order: 3)
        model.records[home.id] = home
        await check(model, [live(home, .downloading)])
        let homeWait = try #require(model.transfer(home.id)?.diskWait)
        #expect(homeWait.reason == .notEnoughSpace && homeWait.volume.name == "Macintosh HD" && homeWait.needed == nil)
        #expect(setup.settings.diskWait(homeWait) == "Waiting for free space on “Macintosh HD” (100 MB free)")
    }

    @Test func failuresOnAMissingOrFullDiskBecomeWaitsInsteadOfFailures() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        let gone = record(.aria2, "a1", .downloading, order: 0)
        let full = record(.transmission, "h1", .downloading, folder: "/Users/test/Torrentler", order: 1)
        let broken = record(.aria2, "a2", .downloading, folder: "/Users/test/Downloads", order: 2)
        for item in [gone, full, broken] { model.records[item.id] = item }
        await check(model, [live(gone, .downloading), live(full, .downloading), live(broken, .downloading)])
        setup.probe.eject(Self.disk)
        model.refreshDiskMounts()
        var engineReport = [gone.id: live(gone, .failed, problem: .writeFailed), full.id: live(full, .failed, problem: .noSpace)]
        var failure = live(broken, .failed)
        failure.errorMessage = "Resource not found"
        engineReport[broken.id] = failure
        model.merge(live: engineReport, liveEngines: [.aria2, .transmission])
        #expect(model.records[gone.id]?.status == .waitingForDisk && model.records[gone.id]?.diskWait?.reason == .diskMissing)
        #expect(model.records[gone.id]?.completedBytes == 400, "aria2'nin hatada bildirdiği 0 ilerlemeyi silmez")
        #expect(model.records[gone.id]?.errorMessage == nil)
        // Transmission yer kalmadığını söyledi: yer beklenir (başlangıç diskinde yer olsa da motorun dediği geçerlidir).
        #expect(model.records[full.id]?.status == .waitingForDisk && model.records[full.id]?.diskWait?.reason == .notEnoughSpace)
        #expect(model.records[broken.id]?.status == .failed)
        #expect(setup.notifications.items.map(\.title) == ["Transfer failed"])
        // Gerçek hata Yeniden Dene düğmesiyle gelir (madde 68); bildirim yalnızca kimliği taşır.
        #expect(setup.notifications.items.first?.category == NotificationActions.failedCategory)
        #expect(setup.notifications.items.first?.userInfo == ["transfer": broken.id.description])
        #expect(model.transfer(gone.id)?.status == .waitingForDisk && model.transfer(gone.id)?.errorMessage == nil)
        // Bildirim yenilemenin sonunda, disk başına tek.
        await check(model, Array(engineReport.values))
        #expect(setup.notifications.items.map(\.title).contains("Waiting for disk “USB Fake”"))
    }

    @Test func pausingOrRemovingAWaitingTransferEndsTheWait() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        let first = record(.aria2, "a1", .downloading, order: 0)
        let second = record(.rclone, "r1", .downloading, order: 1)
        for item in [first, second] { model.records[item.id] = item }
        setup.probe.eject(Self.disk)
        await check(model, [live(first, .downloading)])
        #expect(model.count(for: .waitingForDisk) == 2)

        // Duraklatılan kendiliğinden sürmez; motorun disk hatası "hatalı" göstermez.
        model.pause([first.id])
        #expect(await until { model.records[first.id]?.status == .paused })
        #expect(model.records[first.id]?.note == .pausedWhileWaitingForDisk)
        setup.probe.attach(Self.disk, name: "USB Fake", uuid: "USB-UUID-1")
        model.refreshDiskMounts()
        model.merge(live: [first.id: live(first, .failed, problem: .writeFailed)], liveEngines: [.aria2])
        #expect(!setup.notifications.items.map(\.title).contains("Transfer failed"), "duraklatılan aktarımın disk hatası bildirilmez")
        await check(model, [live(first, .failed, problem: .writeFailed)])
        #expect(model.transfer(first.id)?.status == .paused, "\(String(describing: model.records[first.id]))")
        #expect(model.transfer(first.id)?.noteKey == .pausedWhileWaitingForDisk)
        #expect(model.records[second.id]?.status == .queued)

        // Disk yokken sürdürülen yeniden bekler (motor başlatılmaz).
        setup.probe.eject(Self.disk)
        await model.resumeTransfers([first.id])
        #expect(model.records[first.id]?.status == .waitingForDisk)

        // Bekleyen kaldırılır.
        model.requestRemoveFromList([first.id])
        #expect(model.alert != nil, "bitmemiş aktarım önce sorulur")
        model.alert?.action?()
        #expect(await until { model.records[first.id] == nil })
    }

    @Test func aDiskAboutToBeEjectedMakesTransfersWaitAtOnce() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        var now = Date(timeIntervalSince1970: 1_900_000_000)
        model.clock = { now }
        let item = record(.aria2, "a1", .downloading, order: 0)
        model.records[item.id] = item
        await check(model, [live(item, .downloading)])
        // Finder diski çıkarmak üzere: disk hâlâ takılıyken aktarım duraklatılır (dosyaları kapanır, çıkarma başarılı olur).
        model.volumeWillUnmount(Self.disk)
        await check(model, [live(item, .downloading)])
        #expect(model.records[item.id]?.status == .waitingForDisk)
        // Çıkarma olmadı (disk meşguldü): bekleme süresi dolunca aktarım sürer.
        now += 30
        await check(model, [live(item, .paused)])
        #expect(model.records[item.id]?.status == .waitingForDisk)
        now += AppModel.ejectGrace
        await check(model, [live(item, .paused)])
        #expect(model.records[item.id]?.status == .queued)
        // Disk çıkarıldı bildirimi: işaret kalkar, disk tablodan çıkmıştır.
        model.volumeWillUnmount(Self.disk)
        setup.probe.eject(Self.disk)
        model.volumeDidChange(Self.disk)
        #expect(model.ejectingVolumes.isEmpty)
        await check(model, [live(item, .downloading)])
        #expect(model.records[item.id]?.status == .waitingForDisk)
    }

    @Test func notificationsAreNotRepeatedWhenADiskComesAndGoes() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        var now = Date(timeIntervalSince1970: 1_900_000_000)
        model.clock = { now }
        let item = record(.aria2, "a1", .downloading, order: 0)
        model.records[item.id] = item
        let titles = { setup.notifications.items.map(\.title) }
        await check(model, [live(item, .downloading)])
        setup.probe.eject(Self.disk)
        await check(model, [live(item, .downloading)])
        setup.probe.attach(Self.disk, name: "USB Fake", uuid: "USB-UUID-1")
        await check(model, [live(item, .paused)])
        #expect(titles() == ["Waiting for disk “USB Fake”", "Transfers continue on “USB Fake”"])
        // Hemen yeniden çıkarıldı ve takıldı (gevşek kablo): bildirim yinelenmez.
        now += 5
        setup.probe.eject(Self.disk)
        await check(model, [live(item, .downloading)])
        setup.probe.attach(Self.disk, name: "USB Fake", uuid: "USB-UUID-1")
        await check(model, [live(item, .paused)])
        #expect(titles().count == 2)
        // Bir süre sonra yeni bir bekleme yine bildirilir; bildirimler kapalıyken hiçbiri.
        now += AppModel.diskNotificationQuietPeriod + 1
        setup.probe.eject(Self.disk)
        await check(model, [live(item, .downloading)])
        #expect(titles().count == 3)
        setup.settings.notifyOnFinish = false
        setup.probe.attach(Self.disk, name: "USB Fake", uuid: "USB-UUID-1")
        await check(model, [live(item, .paused)])
        #expect(titles().count == 3)
    }

    /// "Başka Klasöre İndir…": diski gelmeyecek bekleyen rclone indirmesi seçilen klasörde baştan sürer; seçilen klasörün
    /// diski de takılı değilse kabul edilmez.
    @Test func aWaitingDownloadMovesToAnotherFolder() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        let item = record(.rclone, "r1", .downloading, order: 0)
        model.records[item.id] = item
        await check(model, [])
        setup.probe.eject(Self.disk)
        await check(model, [])
        let transfer = try #require(model.transfer(item.id))
        #expect(transfer.status == .waitingForDisk && model.canDownloadElsewhere(transfer))
        #expect(await model.downloadElsewhere(item.id, to: URL(fileURLWithPath: Self.disk + "/Başka", isDirectory: true)) == false)
        #expect(model.alert?.message == setup.settings.t(.downloadElsewhereMissingMessage))
        model.alert = nil
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DescElsewhere-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(await model.downloadElsewhere(item.id, to: folder))
        let moved = try #require(model.records[item.id])
        #expect(moved.status == .queued && moved.diskWait == nil && moved.volume == nil && moved.completedBytes == 0)
        #expect(moved.directory == folder.path && moved.rclone?.dstFs == folder.path && moved.rclone?.dstRemote == "r1.bin")
        #expect(model.shownToasts.last == "“r1.bin” now downloads to the new folder")
    }

    @Test func waitsAreSavedAndShownInEveryLanguage() async throws {
        for language in [AppLanguage.tr, .en, .ro] {
            let setup = try makeModel(language: language)
            defer { setup.cleanUp() }
            let model = setup.model
            let item = record(.aria2, "a1", .downloading, order: 0)
            model.records[item.id] = item
            await check(model, [live(item, .downloading)])
            setup.probe.eject(Self.disk)
            await check(model, [live(item, .downloading)])
            model.saveRecords(force: true)
            guard case .loaded(let saved) = TransferRecordStore(url: model.supportDirectory.appendingPathComponent("transfers.json")).load()
            else { Issue.record("kayıt okunamadı"); continue }
            #expect(saved.first?.status == .waitingForDisk && saved.first?.diskWait?.reason == .diskMissing)
            #expect(saved.first?.diskWait?.notified == true && saved.first?.volume?.name == "USB Fake")
            let text = setup.settings.diskWait(try #require(saved.first?.diskWait))
            #expect(text.contains("USB Fake"), "\(language): \(text)")
            #expect(text != setup.settings.t(.diskWaitMissing), "\(language)")
            model.sidebarSelection = .filter(.waitingForDisk)
            #expect(model.transferListEmptyState == nil)
            model.records = [:]
            model.rebuildTransfers()
            #expect(model.transferListEmptyState == .filter(.waitingForDisk))
            #expect(model.sidebarFilters.contains(.waitingForDisk), "seçili süzgeç boşken de gösterilir")
        }
    }

    /// Madde 137: motor yer bildiren bir birimde (kota, silinebilir APFS alanı, kendi sınırı olan bir ağ birimi) "yer yok"
    /// der. Eski kural bekleyeni her yenilemede sürdürüyordu, motor da hemen yine "yer yok" diyordu (eski kodda bu sınamanın
    /// ilk bölümü 60 yenilemede 60 bekleme ve 60 sürme saydı). Şimdi boş alan artmadıkça bekler, artınca bir kez sürer, yine
    /// "yer yok" denirse notla hata verir; gerçekten dolu bir disk (madde 67) yer açılınca bir kez sürer.
    @Test func aNoSpaceErrorOnADiskThatReportsRoomDoesNotLoop() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        var now = Date(timeIntervalSince1970: 1_900_000_000)
        model.clock = { now }
        let count = { (prefix: String) in model.appLog.entries.filter { $0.message.hasPrefix(prefix) }.count }
        let waits = { count("Transfer waiting for its disk") }
        let resumes = { count("Transfer resumed after waiting") }
        /// Saniyede bir yenileme: motorun bildirdiği durumlar birleştirilir, sonra diskler denetlenir.
        func refresh(_ engine: [Transfer], seconds: Int) async {
            let map = Dictionary(uniqueKeysWithValues: engine.map { ($0.id, $0) })
            for _ in 0..<seconds {
                now += 1
                model.refreshDiskMounts()
                model.merge(live: map, liveEngines: [.aria2])
                await check(model, engine)
            }
        }
        // 100 GB'lık sahte diskte 50 GB boş (pay 1 GiB); kalan 2 GB. Motor yine de "yer yok" der.
        let quota = record(.aria2, "a1", .downloading, total: 3_000_000_000, completed: 1_000_000_000, order: 0)
        model.records[quota.id] = quota
        await check(model, [live(quota, .downloading)])
        let failing = live(quota, .failed, problem: .noSpace)
        await refresh([failing], seconds: 60)
        #expect(waits() == 1 && resumes() == 0, "60 sn'de \(waits()) bekleme, \(resumes()) sürme")
        let wait = try #require(model.records[quota.id]?.diskWait)
        #expect(wait.reason == .notEnoughSpace && wait.freeAtFailure == 50_000_000_000)
        // Madde 270: satır, ipucu ve Ayrıntılar beklenen artışı ve diskin yazmayı reddettiğini söyler ("gereken 2 GB, boş 50 GB"
        // değil).
        let settings = setup.settings
        #expect(wait.freeToResume == 52_000_000_000 && wait.growthStillNeeded == 2_000_000_000)
        #expect(settings.diskWait(wait) == settings.t(.diskWaitSpaceGrowth, settings.bytes(2_000_000_000), settings.bytes(50_000_000_000)))
        #expect(settings.diskWaitHelp(wait) == settings.t(.diskWaitSpaceRefusedHelp, settings.bytes(50_000_000_000), settings.bytes(52_000_000_000)))
        setup.probe.setFree(Self.disk, 51_000_000_000)
        await refresh([failing], seconds: 1)
        #expect(model.records[quota.id]?.diskWait?.growthStillNeeded == 1_000_000_000, "the row follows the free space")

        // Boş alan kalan boyut kadar arttı: bir kez sürer; motor hemen yine "yer yok" der: notla hata, döngü yok.
        setup.probe.setFree(Self.disk, 52_100_000_000)
        await refresh([failing], seconds: 60)
        #expect(waits() == 1 && resumes() == 1, "60 sn'de \(waits()) bekleme, \(resumes()) sürme")
        #expect(count("No space again") == 1)
        let failed = try #require(model.transfer(quota.id))
        #expect(failed.status == .failed && failed.noteKey == .noSpaceDespiteFreeSpace && AppModel.canResume(failed))
        #expect(setup.notifications.items.filter { $0.title == "Transfer failed" }.count == 1)
        #expect(setup.settings.note(.noSpaceDespiteFreeSpace).hasPrefix("Writing failed again for lack of space"))
        // Torrentte de Yeniden Dene kalır (başka notlu hatalı torrentler sürdürülemez).
        var torrent = failed
        torrent.id = TransferID(engine: .transmission, native: "h1")
        #expect(AppModel.canResume(torrent))
        torrent.noteKey = .missingInEngine
        #expect(!AppModel.canResume(torrent))

        // Madde 67'nin olağan durumu: disk gerçekten doldu (300 KB boş); yer açılmadıkça bekler, açılınca bir kez sürer.
        let full = record(.aria2, "a2", .downloading, total: 1_000_000_000, completed: 400_000_000, order: 1)
        model.records[full.id] = full
        setup.probe.setFree(Self.disk, 300_000)
        await refresh([failing, live(full, .failed, problem: .noSpace)], seconds: 30)
        #expect(model.records[full.id]?.status == .waitingForDisk && model.records[full.id]?.diskWait?.freeAtFailure == 300_000)
        let fullWait = try #require(model.records[full.id]?.diskWait)
        #expect(fullWait.freeToResume == nil && settings.diskWait(fullWait) == settings.t(.diskWaitSpace, settings.bytes(600_000_000), settings.bytes(300_000)))
        #expect(settings.diskWaitHelp(fullWait) == settings.t(.diskWaitHelp), "a really full disk keeps the usual text")
        #expect(waits() == 2 && resumes() == 1)
        setup.probe.setFree(Self.disk, 5_000_000_000)
        await refresh([failing, live(full, .failed, problem: .noSpace)], seconds: 1)
        #expect(model.records[full.id]?.status == .queued && resumes() == 2)
        await refresh([failing, live(full, .downloading)], seconds: 60)
        #expect(model.records[full.id]?.status == .downloading && model.records[full.id]?.note == nil)
        #expect(waits() == 2 && resumes() == 2)
    }

    /// Madde 530: klasörlerin bağlamaları ve noktaların çekirdek yolları bağlama tablosu başına bir kez hesaplanır. Sonuç
    /// önbelleksiz aramayla aynıdır ve tablo değişince `refreshDiskMounts` ile yenilenir: klasör içteki yeni diske geçer,
    /// disk çıkınca aktarım bekler, gelince sürer. Aynı noktada iki bağlama varsa eskisi gibi ilki kalır.
    @Test func z530DiskLookupsAreCachedPerMountTableAndFollowItsChanges() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        let inner = Self.disk + "/İç"
        let folder = inner + "/İndirilenler"
        let aria2 = record(.aria2, "a1", .downloading, folder: folder, order: 0)
        model.records[aria2.id] = aria2
        func reference() -> DiskVolume? { DiskVolumes.locate(folder, mounts: setup.probe.mounts(), probe: setup.probe)?.volume }

        model.refreshDiskMounts()
        let outer = try #require(model.diskState(for: aria2))
        #expect(outer.volume == reference() && outer.volume.uuid == "USB-UUID-1" && outer.isMounted && outer.isRemovable)
        // Tablo yenilenmeden sonuç değişmez (bugünkü gibi: tablo yenilemenin başında okunur); yenilenince içteki disk.
        setup.probe.attach(inner, name: "Inner Fake", uuid: "INNER-UUID")
        #expect(model.diskState(for: aria2)?.volume.uuid == "USB-UUID-1")
        model.refreshDiskMounts()
        let nested = try #require(model.diskState(for: aria2))
        #expect(nested.volume == reference() && nested.volume.uuid == "INNER-UUID" && nested.isMounted)

        // Yenilemenin akışı: disk ilk görülünce kayda yazılır, çıkınca aktarım bekler, (UUID'siyle) gelince sürer.
        await check(model, [live(aria2, .downloading)])
        #expect(model.records[aria2.id]?.volume?.uuid == "INNER-UUID" && model.records[aria2.id]?.status == .downloading)
        setup.probe.eject(inner)
        await check(model, [live(aria2, .downloading)])
        #expect(model.records[aria2.id]?.status == .waitingForDisk)
        #expect(model.records[aria2.id]?.diskWait?.volume.uuid == "INNER-UUID" && model.records[aria2.id]?.diskWait?.reason == .diskMissing)
        // Aynı noktada başka bir disk o değildir.
        setup.probe.attach(inner, name: "Inner Fake", uuid: "OTHER-UUID")
        await check(model, [live(aria2, .paused)])
        #expect(model.records[aria2.id]?.status == .waitingForDisk)
        setup.probe.attach(inner, name: "Inner Fake", uuid: "INNER-UUID")
        await check(model, [live(aria2, .paused)])
        #expect(model.records[aria2.id]?.status == .queued && model.records[aria2.id]?.diskWait == nil)

        let root = MountEntry(path: "/", source: "/dev/disk3s1s1", type: "apfs", owner: 0)
        let first = MountEntry(path: "/Volumes/Dup", source: "/dev/disk7s1", type: "apfs", owner: 0)
        let second = MountEntry(path: "/Volumes/Dup/", source: "/dev/disk8s1", type: "msdos", owner: 0)
        #expect(DiskVolumes.mount(containing: "/Volumes/Dup/a", in: [root, first, second]) == first)
        #expect(DiskVolumes.mount(containing: "/Volumes/Dup/a", in: [root, second, first]) == second)
        #expect(DiskVolumes.mount(containing: "/Volumes/Dupe", in: [second, root]) == root)
        #expect(DiskVolumes.mount(containing: "/Volumes/Dup", in: []) == nil)
    }
}
