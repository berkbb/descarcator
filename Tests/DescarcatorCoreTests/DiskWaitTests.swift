// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 67: motorların disk hatalarının eşlenmesi, boş alan payı, birimler ve bekleme kuralları (motor gerekmez). Hata
/// biçimleri `DiskWaitLiveTests`'te gerçek motorlarla ve gerçek bir disk görüntüsüyle doğrulandı.
@Suite struct DiskWaitMappingTests {
    /// aria2 1.37.0'ın `tellStatus` yanıtları (canlı sınamadaki biçim; sayılar metindir).
    static func aria2Status(code: String, message: String, completed: String = "0") -> JSONValue {
        [
            "gid": "6d2f3c1a9b8e7f00", "status": "error", "totalLength": "5000000", "completedLength": .string(completed),
            "downloadSpeed": "0", "uploadSpeed": "0", "connections": "0", "errorCode": .string(code), "errorMessage": .string(message),
            "dir": "/Volumes/USB/İndirilenler",
            "files": [["index": "1", "path": "/Volumes/USB/İndirilenler/film.mkv", "length": "5000000", "completedLength": .string(completed),
                       "selected": "true", "uris": [["uri": "http://127.0.0.1:8080/film.mkv", "status": "used"]]]],
        ]
    }

    @Test func aria2DiskErrorsAreDiskProblems() throws {
        let full = try #require(Aria2Mapper.transfer(from: Self.aria2Status(code: "9", message: "Write disk cache flush failure index=18",
                                                                              completed: "18874368")))
        #expect(full.status == .failed && full.diskProblem == .noSpace)
        let yanked = try #require(Aria2Mapper.transfer(from: Self.aria2Status(code: "17", message: "Write disk cache flush failure index=0")))
        #expect(yanked.status == .failed && yanked.diskProblem == .writeFailed)
        let noFolder = try #require(Aria2Mapper.transfer(from: Self.aria2Status(code: "18", message: "Download aborted.")))
        #expect(noFolder.diskProblem == .writeFailed)
        // Sunucu hataları disk sorunu değildir.
        #expect(Aria2Mapper.transfer(from: Self.aria2Status(code: "3", message: "Resource not found"))?.diskProblem == nil)
        #expect(Aria2Mapper.transfer(from: Self.aria2Status(code: "1", message: "Failed to establish connection"))?.diskProblem == nil)
        // Etkin indirmede eski hata kodu disk sorunu sayılmaz.
        guard case .object(var active) = Self.aria2Status(code: "9", message: "") else { return }
        active["status"] = "active"
        #expect(Aria2Mapper.transfer(from: .object(active))?.diskProblem == nil)
    }

    /// transmission-daemon 4.1.4'ün `torrent-get` yanıtları (canlı sınamadaki iletiler).
    static func torrent(error: Int, message: String, status: Int = 0) -> JSONValue {
        [
            "hashString": "0123456789abcdef0123456789abcdef01234567", "name": "film.bin", "status": .number(Double(status)),
            "error": .number(Double(error)), "errorString": .string(message), "sizeWhenDone": 6_000_000, "leftUntilDone": 1_818_624,
            "percentDone": 0.697, "metadataPercentComplete": 1, "rateDownload": 0, "rateUpload": 0, "eta": -1,
            "downloadDir": "/Volumes/USB/Torrentler", "uploadedEver": 0, "uploadRatio": 0, "downloadedEver": 4_181_376,
        ]
    }

    @Test func transmissionLocalErrorsAreDiskProblems() throws {
        let ejected = try #require(TransmissionMapper.transfer(from: Self.torrent(error: 3, message: "Couldn't get 'film.bin': Permission denied (13)")))
        #expect(ejected.status == .failed && ejected.diskProblem == .writeFailed)
        #expect(ejected.totalBytes == 6_000_000 && ejected.completedBytes == 6_000_000 - 1_818_624)
        let noData = try #require(TransmissionMapper.transfer(from: Self.torrent(error: 3, message:
            "No data found! Ensure your drives are connected or use \"Set Location\". To re-download, use \"Verify Local Data\" and start the torrent afterwards.")))
        #expect(noData.diskProblem == .writeFailed)
        let seedGone = try #require(TransmissionMapper.transfer(from: Self.torrent(error: 3, message:
            "Paused torrent as no data was found! Ensure your drives are connected or use \"Set Location\", then use \"Verify Local Data\" again. To re-download, start the torrent.")))
        #expect(seedGone.diskProblem == .writeFailed)
        let full = try #require(TransmissionMapper.transfer(from: Self.torrent(error: 3, message: "No space left on device")))
        #expect(full.status == .failed && full.diskProblem == .noSpace)
        // İzleyici uyarı ve hataları (1, 2) aktarımı durdurmaz, disk sorunu değildir.
        #expect(TransmissionMapper.transfer(from: Self.torrent(error: 2, message: "Tracker gave HTTP response code 404 (Not Found)", status: 4))?.diskProblem == nil)
        #expect(TransmissionMapper.transfer(from: Self.torrent(error: 0, message: "", status: 4))?.diskProblem == nil)
    }

    @Test func rcloneJobErrorsAreDiskProblems() {
        #expect(DiskProblem.from(message: "write /Volumes/USB/full/data.bin.84ab2b74.partial: no space left on device") == .noSpace)
        #expect(DiskProblem.from(message: "mkdir /Volumes/USB: permission denied") == .writeFailed)
        #expect(DiskProblem.from(message: "open /Volumes/USB/a.bin.partial: input/output error") == .writeFailed)
        #expect(DiskProblem.from(message: "couldn't connect SSH: dial tcp 127.0.0.1:22: connect: connection refused") == nil)
        #expect(DiskProblem.from(message: nil) == nil)
        #expect(DiskProblem.from(message: "") == nil)
    }
}

@Suite struct DiskSpaceTests {
    @Test func reserveIsAtMostOneGibibyteAndTwoPercent() {
        #expect(DiskSpace.reserve(forVolumeCapacity: 1_000_000_000_000) == 1 << 30)
        #expect(DiskSpace.reserve(forVolumeCapacity: 16_000_000_000) == 320_000_000)
        #expect(DiskSpace.reserve(forVolumeCapacity: 20_971_520) == 419_430)
        #expect(DiskSpace.reserve(forVolumeCapacity: nil) == 1 << 30)
        #expect(DiskSpace.reserve(forVolumeCapacity: 0) == 1 << 30)
        #expect(DiskSpace.floor(forVolumeCapacity: 16_000_000_000) == 160_000_000)
        #expect(DiskSpace.hasRoom(needed: 100, available: 1100, reserve: 1000))
        #expect(!DiskSpace.hasRoom(needed: 101, available: 1100, reserve: 1000))
        #expect(!DiskSpace.hasRoom(needed: 1, available: 500, reserve: 1000))
        #expect(DiskSpace.hasRoom(needed: 0, available: 0, reserve: 1000))
    }

    @Test func capacityOfTheStartupDiskIsRead() throws {
        let capacity = try #require(DiskSpace.capacity(atMountPath: "/"))
        #expect(capacity.available > 0)
        #expect((capacity.total ?? 0) >= capacity.available)
    }
}

/// Testlerin birimleri: bağlama tablosu, UUID'ler ve boş alan değiştirilebilir.
final class StaticDiskProbe: DiskProbing, @unchecked Sendable {
    var entries: [MountEntry]
    var identities: [String: (uuid: String?, name: String?)]
    var capacities: [String: DiskCapacity]

    init(entries: [MountEntry], identities: [String: (uuid: String?, name: String?)] = [:], capacities: [String: DiskCapacity] = [:]) {
        self.entries = entries
        self.identities = identities
        self.capacities = capacities
    }

    func mounts() -> [MountEntry] { entries }
    func identity(ofVolumeAt mountPath: String) -> (uuid: String?, name: String?) { identities[mountPath] ?? (nil, nil) }
    func capacity(ofVolumeAt mountPath: String) -> DiskCapacity? { capacities[mountPath] }
}

@Suite struct DiskVolumeTests {
    static let root = MountEntry(path: "/", source: "/dev/disk3s1s1", type: "apfs", owner: 0)
    static let data = MountEntry(path: "/System/Volumes/Data", source: "/dev/disk3s5", type: "apfs", owner: 0)
    static let usb = MountEntry(path: "/Volumes/USB", source: "/dev/disk5s1", type: "exfat", owner: 501)
    static let finderVolume = MountEntry(path: "/Users/me/Library/Application Support/Descarcator/Volumes.noindex/nas",
                                         source: "localhost:/", type: "nfs", owner: 501)
    static let nas = MountEntry(path: "/Volumes/Paylaşım", source: "//me@nas/share", type: "smbfs", owner: 501)

    @Test func foldersAreMatchedToTheirMountByPathOnly() {
        let mounts = [Self.root, Self.data, Self.usb, Self.finderVolume, Self.nas]
        #expect(DiskVolumes.mount(containing: "/Volumes/USB/İndirilenler", in: mounts) == Self.usb)
        #expect(DiskVolumes.mount(containing: "/Volumes/USB", in: mounts) == Self.usb)
        #expect(DiskVolumes.mount(containing: "/Volumes/USB 1/x", in: mounts) == Self.root, "aynı önekli başka ad")
        #expect(DiskVolumes.mount(containing: "/Users/me/Downloads", in: mounts) == Self.root)
        #expect(DiskVolumes.kernelPath("/tmp/a/") == "/private/tmp/a")
        #expect(DiskVolumes.kernelPath("/var/folders/x") == "/private/var/folders/x")
        #expect(DiskVolumes.kernelPath("/Volumes/USB/../USB/a") == "/Volumes/USB/a")
        // Başlangıç diski ve Descarcator'ın kendi Finder birimleri hedef disk değildir; ağ birimi ve USB bellek öyledir.
        #expect(!DiskVolumes.isRemovableDestination(Self.root))
        #expect(!DiskVolumes.isRemovableDestination(Self.data))
        #expect(!DiskVolumes.isRemovableDestination(Self.finderVolume))
        #expect(!DiskVolumes.isRemovableDestination(MountEntry(path: "/dev", source: "devfs", type: "devfs", owner: 0)))
        #expect(DiskVolumes.isRemovableDestination(Self.usb))
        #expect(DiskVolumes.isRemovableDestination(Self.nas))
        #expect(Self.usb.isLocal && !Self.nas.isLocal && !Self.finderVolume.isLocal)
    }

    @Test func volumesAreIdentifiedByUUIDNotOnlyByName() throws {
        let probe = StaticDiskProbe(entries: [Self.root, Self.usb], identities: ["/Volumes/USB": ("A1B2-UUID", "USB")])
        let location = try #require(DiskVolumes.locate("/Volumes/USB/İndirilenler", mounts: probe.entries, probe: probe))
        let volume = try #require(location.volume)
        #expect(volume == DiskVolume(mountPath: "/Volumes/USB", name: "USB", uuid: "A1B2-UUID"))
        #expect(DiskVolumes.locate("/Users/me/Downloads", mounts: probe.entries, probe: probe)?.volume == nil)
        #expect(DiskVolumes.isMounted(volume, mounts: probe.entries, probe: probe))
        // Aynı adla başka bir disk takıldı: o bu disk değildir.
        probe.identities["/Volumes/USB"] = ("C3D4-UUID", "USB")
        #expect(!DiskVolumes.isMounted(volume, mounts: probe.entries, probe: probe))
        // UUID'yi bilinmeyen (eski kayıt) disk adıyla eşleşir; çıkarılan disk takılı değildir.
        #expect(DiskVolumes.isMounted(DiskVolume(mountPath: "/Volumes/USB", name: "USB"), mounts: probe.entries, probe: probe))
        probe.entries = [Self.root]
        #expect(!DiskVolumes.isMounted(volume, mounts: probe.entries, probe: probe))
        // Madde 67'den önceki kayıt: birim yoldan çıkarılır (yalnızca /Volumes altında ve takılı değilken).
        #expect(DiskVolumes.inferredVolume(for: "/Volumes/USB/İndirilenler", mounts: probe.entries) == DiskVolume(mountPath: "/Volumes/USB", name: "USB"))
        #expect(DiskVolumes.inferredVolume(for: "/Volumes/USB/İndirilenler", mounts: [Self.root, Self.usb]) == nil)
        #expect(DiskVolumes.inferredVolume(for: "/Users/me/Downloads", mounts: probe.entries) == nil)
        #expect(DiskVolumes.inferredVolume(for: "/Volumes", mounts: probe.entries) == nil)
    }

    @Test func realMountTableHasTheStartupDisk() throws {
        let entries = MountTable.entries()
        let root = try #require(entries.first { $0.path == "/" })
        #expect(root.isLocal)
        #expect(DiskVolumes.mount(containing: FileManager.default.temporaryDirectory.path, in: entries) != nil)
    }
}

@Suite struct DiskWaitRuleTests {
    static let usb = DiskVolume(mountPath: "/Volumes/USB", name: "USB", uuid: "A1B2")
    static func state(mounted: Bool = true, free: Int64? = 50_000_000_000, total: Int64 = 100_000_000_000) -> DiskWaitRules.VolumeState {
        .init(volume: usb, isMounted: mounted, capacity: mounted ? free.map { DiskCapacity(available: $0, total: total) } : nil)
    }

    @Test func missingDiskStopsTransfersThatUseIt() {
        let missing = Self.state(mounted: false)
        for status in [TransferStatus.downloading, .queued, .checking, .fetchingMetadata, .seeding] {
            #expect(DiskWaitRules.verdict(status: status, total: 10, completed: 4, problem: nil, failedNow: false, state: missing)
                == .wait(.diskMissing, needed: 6, available: nil), "\(status)")
        }
        // Duraklatılan, biten, durdurulan ve eskiden hatalı olanlar beklemez.
        for status in [TransferStatus.paused, .completed, .stopped, .failed] {
            #expect(DiskWaitRules.verdict(status: status, total: 10, completed: 4, problem: nil, failedNow: false, state: missing) == .proceed)
        }
        // Bu yenilemede ya da disk yüzünden hata veren bekler.
        #expect(DiskWaitRules.verdict(status: .failed, total: nil, completed: 0, problem: nil, failedNow: true, state: missing)
            == .wait(.diskMissing, needed: nil, available: nil))
        #expect(DiskWaitRules.verdict(status: .failed, total: 10, completed: 0, problem: .writeFailed, failedNow: false, state: missing)
            == .wait(.diskMissing, needed: 10, available: nil))
        // Başlangıç diski hiçbir zaman "takılı değil" olmaz; bağlama tablosu okunamadıysa hiçbir şey yapılmaz.
        let startup = DiskWaitRules.VolumeState(volume: DiskVolume(mountPath: "/", name: "Macintosh HD"), isMounted: false,
                                                capacity: DiskCapacity(available: 50_000_000_000, total: 100_000_000_000), isRemovable: false)
        #expect(DiskWaitRules.verdict(status: .downloading, total: 10, completed: 0, problem: nil, failedNow: false, state: startup) == .proceed)
        #expect(DiskWaitRules.verdict(status: .downloading, total: 10, completed: 0, problem: nil, failedNow: false, state: nil) == .proceed)
    }

    @Test func freeSpaceIsCheckedBeforeAndWhileDownloading() {
        // 100 GB'lık diskte pay 1 GiB: 2 GB kalan indirme 3,1 GB boşta sığar, 2,5 GB boşta sığmaz.
        let roomy = Self.state(free: 3_100_000_000)
        let tight = Self.state(free: 2_500_000_000)
        #expect(DiskWaitRules.verdict(status: .queued, total: 5_000_000_000, completed: 3_000_000_000, problem: nil, failedNow: false, state: roomy) == .proceed)
        #expect(DiskWaitRules.verdict(status: .downloading, total: 5_000_000_000, completed: 3_000_000_000, problem: nil, failedNow: false, state: tight)
            == .wait(.notEnoughSpace, needed: 2_000_000_000, available: 2_500_000_000))
        // Gönderen ve doğrulanan torrent yazmaz: yer denetlenmez.
        #expect(DiskWaitRules.verdict(status: .seeding, total: 5_000_000_000, completed: 5_000_000_000, problem: nil, failedNow: false,
                                      state: Self.state(free: 1)) == .proceed)
        #expect(DiskWaitRules.verdict(status: .checking, total: 5_000_000_000, completed: 0, problem: nil, failedNow: false,
                                      state: Self.state(free: 1)) == .proceed)
        // Boyutu bilinmeyen indirme: alt sınır payın yarısı (512 MiB).
        #expect(DiskWaitRules.verdict(status: .downloading, total: nil, completed: 9, problem: nil, failedNow: false,
                                      state: Self.state(free: 600_000_000)) == .proceed)
        #expect(DiskWaitRules.verdict(status: .downloading, total: nil, completed: 9, problem: nil, failedNow: false,
                                      state: Self.state(free: 500_000_000)) == .wait(.notEnoughSpace, needed: nil, available: 500_000_000))
        // Boş alanı okunamayan (ağ) birim yer yüzünden beklemez.
        #expect(DiskWaitRules.verdict(status: .downloading, total: 10, completed: 0, problem: nil, failedNow: false,
                                      state: Self.state(free: nil)) == .proceed)
    }

    @Test func engineErrorsBecomeSpaceWaitsOnlyWhenTheDiskIsFull() {
        let full = Self.state(free: 100_000_000)
        let roomy = Self.state(free: 40_000_000_000)
        #expect(DiskWaitRules.verdict(status: .failed, total: 10, completed: 2, problem: .noSpace, failedNow: true, state: roomy)
            == .wait(.notEnoughSpace, needed: 8, available: 40_000_000_000))
        #expect(DiskWaitRules.verdict(status: .failed, total: 10, completed: 2, problem: .writeFailed, failedNow: true, state: full)
            == .wait(.notEnoughSpace, needed: 8, available: 100_000_000))
        // Yer varken yazılamadı (ör. izin): gerçek bir hatadır.
        #expect(DiskWaitRules.verdict(status: .failed, total: 10, completed: 2, problem: .writeFailed, failedNow: true, state: roomy) == .proceed)
        #expect(DiskWaitRules.verdict(status: .failed, total: 10, completed: 2, problem: nil, failedNow: true, state: full) == .proceed)
    }

    @Test func waitsResumeWhenTheDiskIsBackOrThereIsRoom() {
        let missingWait = DiskWait(reason: .diskMissing, volume: Self.usb, needed: 6)
        #expect(DiskWaitRules.resumeVerdict(wait: missingWait, total: 10, completed: 4, state: Self.state(mounted: false))
            == .wait(.diskMissing, needed: 6, available: nil))
        #expect(DiskWaitRules.resumeVerdict(wait: missingWait, total: 10, completed: 4, state: Self.state()) == .proceed)
        // Disk geldi ama dolu: yer beklenir.
        #expect(DiskWaitRules.resumeVerdict(wait: missingWait, total: 2_000_000_000, completed: 0, state: Self.state(free: 2_000_000_000))
            == .wait(.notEnoughSpace, needed: 2_000_000_000, available: 2_000_000_000))
        // Aynı yenilemede sürdürülen öbür bekleyenlerin alanı sayılır.
        let spaceWait = DiskWait(reason: .notEnoughSpace, volume: Self.usb, needed: 1_000_000_000)
        let state = Self.state(free: 3_200_000_000)
        #expect(DiskWaitRules.resumeVerdict(wait: spaceWait, total: 1_000_000_000, completed: 0, state: state) == .proceed)
        #expect(DiskWaitRules.resumeVerdict(wait: spaceWait, total: 1_000_000_000, completed: 0, state: state, claimed: 1_000_000_000) == .proceed)
        #expect(DiskWaitRules.resumeVerdict(wait: spaceWait, total: 1_000_000_000, completed: 0, state: state, claimed: 2_000_000_000)
            == .wait(.notEnoughSpace, needed: 1_000_000_000, available: 3_200_000_000))
        // Boyutu bilinmeyen: yer yüzünden bekleyen tam pay kadar boş alan ister.
        let unknown = DiskWait(reason: .notEnoughSpace, volume: Self.usb)
        #expect(DiskWaitRules.resumeVerdict(wait: unknown, total: nil, completed: 0, state: Self.state(free: 1_000_000_000))
            == .wait(.notEnoughSpace, needed: nil, available: 1_000_000_000))
        #expect(DiskWaitRules.resumeVerdict(wait: unknown, total: nil, completed: 0, state: Self.state(free: 1_100_000_000)) == .proceed)
        // Durumu bilinmeyen birimde (bağlama tablosu okunamadı) bekleme sürer.
        #expect(DiskWaitRules.resumeVerdict(wait: missingWait, total: 10, completed: 4, state: nil) == .wait(.diskMissing, needed: 6, available: nil))
    }
}

@Suite struct DiskWaitRecordTests {
    @Test func oldRecordsLoadAndNewFieldsRoundTrip() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // Madde 67'den önceki kayıt: birim ve bekleme yok.
        let old = Data(#"{"id":{"engine":"aria2","native":"abc"},"name":"film.mkv","status":"downloading","direction":"download","completedBytes":10,"addedAt":"2026-10-01T10:00:00Z","directory":"/Volumes/USB/İndirilenler"}"#.utf8)
        let record = try decoder.decode(TransferRecord.self, from: old)
        #expect(record.status == .downloading && record.volume == nil && record.diskWait == nil)

        var waiting = record
        waiting.status = .waitingForDisk
        waiting.volume = DiskVolume(mountPath: "/Volumes/USB", name: "USB", uuid: "A1B2")
        waiting.diskWait = DiskWait(reason: .notEnoughSpace, volume: waiting.volume!, needed: 2_000, available: 500,
                                    since: Date(timeIntervalSince1970: 1_800_000_000), notified: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let again = try decoder.decode(TransferRecord.self, from: try encoder.encode(waiting))
        #expect(again == waiting)

        // Nedeni okunamayan bekleme duraklatılmış sayılır; bilinmeyen neden disk beklemesidir; bekleme durumu olmayan kaydın
        // nedeni atılır.
        let broken = Data(#"{"id":{"engine":"aria2","native":"abc"},"name":"x","status":"waitingForDisk","diskWait":{"reason":"diskMissing"}}"#.utf8)
        #expect(try decoder.decode(TransferRecord.self, from: broken).status == .paused)
        let future = Data(#"{"id":{"engine":"aria2","native":"abc"},"name":"x","status":"waitingForDisk","diskWait":{"reason":"cosmicRays","volume":{"mountPath":"/Volumes/USB"}}}"#.utf8)
        let decoded = try decoder.decode(TransferRecord.self, from: future)
        #expect(decoded.status == .waitingForDisk && decoded.diskWait?.reason == .diskMissing && decoded.diskWait?.volume.name == "USB")
        let stray = Data(#"{"id":{"engine":"aria2","native":"abc"},"name":"x","status":"paused","diskWait":{"reason":"diskMissing","volume":{"mountPath":"/Volumes/USB"}}}"#.utf8)
        #expect(try decoder.decode(TransferRecord.self, from: stray).diskWait == nil)
        // Eski sürümler bilinmeyen durumu duraklatılmış okur (TransferStatus'un kuralı).
        #expect(try JSONDecoder().decode([TransferStatus].self, from: Data(#"["waitingForDisk","someday"]"#.utf8)) == [.waitingForDisk, .paused])
    }

    @Test func engineUpdatesDoNotEndAWait() {
        var record = TransferRecord(id: TransferID(engine: .transmission, native: "h"), name: "film", status: .waitingForDisk,
                                    completedBytes: 400)
        record.diskWait = DiskWait(reason: .diskMissing, volume: DiskVolume(mountPath: "/Volumes/USB", name: "USB"))
        var engine = Transfer(id: record.id, name: "film", status: .failed, totalBytes: 1000, completedBytes: 0,
                              errorMessage: "No data found!", diskProblem: .writeFailed)
        record.update(from: engine)
        #expect(record.status == .waitingForDisk && record.completedBytes == 400 && record.totalBytes == 1000 && record.errorMessage == nil)
        #expect(record.transfer.status == .waitingForDisk && record.transfer.diskWait == record.diskWait)

        // Beklerken duraklatıldı: motorun disk hatası duraklatılmış kalır; motor başka bir durum bildirince not kalkar.
        record.diskWait = nil
        record.status = .paused
        record.note = .pausedWhileWaitingForDisk
        record.update(from: engine)
        #expect(record.status == .paused && record.note == .pausedWhileWaitingForDisk && record.errorMessage == nil)
        engine.status = .downloading
        engine.errorMessage = nil
        record.update(from: engine)
        #expect(record.status == .downloading && record.note == nil)
        #expect(!TransferStatus.waitingForDisk.isActive && !TransferStatus.waitingForDisk.isFinished && !TransferStatus.waitingForDisk.isDone)
        #expect(TransferFilter.waitingForDisk.matches(record.transfer) == false)
        #expect(!TransferFilter.alwaysShown.contains(.waitingForDisk) && TransferFilter.alwaysShown.count == TransferFilter.allCases.count - 1)
    }
}
