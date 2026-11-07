// SPDX-License-Identifier: GPL-3.0-only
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
        #expect(DiskProblem.rclone(message: "write /Volumes/USB/full/data.bin.84ab2b74.partial: no space left on device") == .noSpace)
        #expect(DiskProblem.rclone(message: "mkdir /Volumes/USB: permission denied") == .writeFailed)
        #expect(DiskProblem.rclone(message: "open /Volumes/USB/a.bin.partial: input/output error") == .writeFailed)
        #expect(DiskProblem.rclone(message: "couldn't connect SSH: dial tcp 127.0.0.1:22: connect: connection refused") == nil)
        #expect(DiskProblem.rclone(message: "write /Volumes/USB/a.bin.partial: disk quota exceeded") == .noSpace)
        #expect(DiskProblem.rclone(message: nil) == nil)
        #expect(DiskProblem.rclone(message: "") == nil)
    }

    /// Madde 87: domain wiki'deki gerçek biçimler eskisi gibi eşlenir (Transmission 4.1.4 yerel hataları, rclone v1.75.2 iş
    /// hataları); Transmission'ın iletisi rclone'unkiyle karışmaz.
    @Test func recordedErrorShapesMapAsBefore() {
        #expect(DiskProblem.transmission(message: "Couldn't get 'film.bin': Permission denied (13)") == .writeFailed)
        #expect(DiskProblem.transmission(message: "Input/output error") == .writeFailed)
        #expect(DiskProblem.transmission(message: "No data found! Ensure your drives are connected or use \"Set Location\". To re-download, use \"Verify Local Data\" and start the torrent afterwards.") == .writeFailed)
        #expect(DiskProblem.transmission(message: "Paused torrent as no data was found! Ensure your drives are connected or use \"Set Location\", then use \"Verify Local Data\" again. To re-download, start the torrent.") == .writeFailed)
        #expect(DiskProblem.transmission(message: "No space left on device") == .noSpace)
        #expect(DiskProblem.transmission(message: "Couldn't get 'Paket/film.bin': No space left on device (28)") == .noSpace)
        #expect(DiskProblem.transmission(message: "Couldn't get 'film.bin': Bad file descriptor (9)") == nil)
        #expect(DiskProblem.transmission(message: "") == nil && DiskProblem.transmission(message: nil) == nil)
        #expect(DiskProblem.rclone(message: "write /Volumes/USB/full/data.bin.84ab2b74.partial: no space left on device") == .noSpace)
        #expect(DiskProblem.rclone(message: "mkdir /Volumes/USB: permission denied") == .writeFailed)
    }

    /// Madde 87: dosya ya da klasör adındaki "No space left on device" (ya da başka bir işaret) hiçbir zaman disk sorunu
    /// sayılmaz; yalnızca hata kısmı okunur. Adın kendisinde ayraç ("': ", ": ") olsa da.
    @Test func fileNamesNeverFakeADiskProblem() throws {
        // Transmission: torrentin dosyası "No space left on device.bin"; gerçek hata izin ya da disk dışı bir hata.
        #expect(DiskProblem.transmission(message: "Couldn't get 'No space left on device.bin': Permission denied (13)") == .writeFailed)
        #expect(DiskProblem.transmission(message: "Couldn't get 'Paket/No space left on device.bin': Bad file descriptor (9)") == nil)
        #expect(DiskProblem.transmission(message: "Couldn't get 'Paket/x': No space left on device (28)': Permission denied (13)") == .writeFailed)
        #expect(DiskProblem.transmission(message: "Couldn't get 'Permission denied (13).bin': Bad file descriptor (9)") == nil)
        #expect(DiskProblem.transmission(message: "Couldn't move 'No data found!' to '/Volumes/USB/x': Resource busy (16)") == nil)
        // rclone: sunucudaki dosya "No space left on device.bin" ya da "x: no space left on device".
        #expect(DiskProblem.rclone(message: "write /Volumes/USB/No space left on device.bin.84ab2b74.partial: permission denied") == .writeFailed)
        #expect(DiskProblem.rclone(message: "write /Volumes/USB/x: no space left on device.84ab2b74.partial: input/output error") == .writeFailed)
        #expect(DiskProblem.rclone(message: "open /srv/x: no space left on device: unexpected EOF") == nil)
        #expect(DiskProblem.rclone(message: "failed to open source object: open /srv/permission denied/no space left on device.bin: object not found") == nil)
        // Transmission eşleyicisi de yalnızca hata kısmına bakar: yerel hata (3) disk dolu sayılmaz, aktarım yer beklemez.
        let crafted = try #require(TransmissionMapper.transfer(from: Self.torrent(error: 3, message:
            "Couldn't get 'No space left on device.bin': Bad file descriptor (9)")))
        #expect(crafted.status == .failed && crafted.diskProblem == nil)
        // Geçmiş: aria2 iletisi okunmaz (sorun yalnızca koddan gelir); rclone ve Transmission iletisinin yalnızca hata kısmı.
        #expect(DiskProblem.from(message: "Failed to write into the file /x/No space left on device.bin, cause: Permission denied", engine: .aria2) == nil)
        #expect(DiskProblem.from(message: "write /x/No space left on device.bin.1a2b3c4d.partial: permission denied", engine: .rclone) == .writeFailed)
        #expect(DiskProblem.from(message: "Couldn't get 'No space left on device.bin': Permission denied (13)", engine: .transmission) == .writeFailed)
    }

    /// Madde 87: geçmişteki hata türü de adı okumaz (önceden "No space left on device.bin" disk dolu yazılırdı).
    @Test func historyFailureReadsOnlyTheErrorPart() {
        func record(_ engine: EngineKind, _ message: String) -> TransferRecord {
            TransferRecord(id: TransferID(engine: engine, native: "x"), name: "No space left on device.bin", status: .failed,
                           direction: .download, source: nil, errorMessage: message)
        }
        #expect(TransferHistory.failure(of: record(.rclone, "write /x/No space left on device.bin.1a2b3c4d.partial: permission denied")) == .diskWrite)
        #expect(TransferHistory.failure(of: record(.rclone, "write /x/data.bin.1a2b3c4d.partial: no space left on device")) == .diskFull)
        #expect(TransferHistory.failure(of: record(.transmission, "Couldn't get 'No space left on device.bin': Bad file descriptor (9)")) == .engineError)
        #expect(TransferHistory.failure(of: record(.aria2, "Failed to write into the file /x/No space left on device.bin, cause: Bad file descriptor")) == .engineError)
        #expect(TransferHistory.failure(of: record(.aria2, "anything"), problem: .noSpace) == .diskFull)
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

    /// Madde 73: disk aynı adlı başka bir disk takılıyken "USB 1" olarak geri geldi: UUID'siyle bulunur, yollar oraya
    /// taşınır (adın kendi yazımı korunur); eski yerde aynı adla takılı başka disk, UUID'siz kayıt ve takılı olmayan disk
    /// taşınmaz.
    @Test func aVolumeBackUnderAnotherMountPathIsFoundByUUIDAndPathsFollowIt() throws {
        let volume = DiskVolume(mountPath: "/Volumes/USB", name: "USB", uuid: "A1B2-UUID")
        let other = MountEntry(path: "/Volumes/USB", source: "/dev/disk6s1", type: "apfs", owner: 501)
        let moved = MountEntry(path: "/Volumes/USB 1", source: "/dev/disk7s1", type: "exfat", owner: 501)
        let probe = StaticDiskProbe(entries: [Self.root, other, moved],
                                    identities: ["/Volumes/USB": ("C3D4-UUID", "USB"), "/Volumes/USB 1": ("a1b2-uuid", "USB")])
        #expect(DiskVolumes.moved(volume, mounts: probe.entries, probe: probe) == DiskVolume(mountPath: "/Volumes/USB 1", name: "USB", uuid: "A1B2-UUID"))
        #expect(DiskVolumes.moved(DiskVolume(mountPath: "/Volumes/USB", name: "USB"), mounts: probe.entries, probe: probe) == nil, "no UUID")
        probe.identities["/Volumes/USB"] = ("A1B2-UUID", "USB")
        #expect(DiskVolumes.moved(volume, mounts: probe.entries, probe: probe) == nil, "still at its recorded mount path")
        probe.entries = [Self.root, other]
        probe.identities["/Volumes/USB"] = ("C3D4-UUID", "USB")
        #expect(DiskVolumes.moved(volume, mounts: probe.entries, probe: probe) == nil, "not connected")

        let folder = "/Volumes/USB/İndirilenler"
        #expect(DiskVolumes.rebase(folder, from: "/Volumes/USB", to: "/Volumes/USB 1") == "/Volumes/USB 1/İndirilenler")
        #expect(DiskVolumes.rebase(folder, from: "/Volumes/USB", to: "/Volumes/USB 1")?.unicodeScalars.elementsEqual(
            "/Volumes/USB 1/İndirilenler".precomposedStringWithCanonicalMapping.unicodeScalars) == true, "the name keeps its spelling")
        #expect(DiskVolumes.rebase("/Volumes/USB", from: "/Volumes/USB/", to: "/Volumes/USB 1/") == "/Volumes/USB 1")
        #expect(DiskVolumes.rebase("/Volumes/USB/a/../b/c.bin", from: "/Volumes/USB", to: "/Volumes/USB 1") == "/Volumes/USB 1/b/c.bin")
        #expect(DiskVolumes.rebase("/Volumes/USB 2/a", from: "/Volumes/USB", to: "/Volumes/USB 1") == nil, "another disk with the same prefix")
        #expect(DiskVolumes.rebase("/Users/me/Downloads", from: "/Volumes/USB", to: "/Volumes/USB 1") == nil)
        #expect(DiskVolumes.rebase("/tmp/USB/a", from: "/private/tmp/USB", to: "/private/tmp/USB 1") == "/private/tmp/USB 1/a")
    }

    /// Madde 330: biten öğenin yolu diskin şu anki yerinde; eski yolda aynı adla takılı başka bir disk hiçbir zaman o değildir.
    /// UUID'siz birim, birimin dışındaki yol ve okunamayan bağlama tablosu yolu değiştirmez.
    @Test func aFinishedItemIsFoundWhereItsDiskIsNow() {
        let volume = DiskVolume(mountPath: "/Volumes/USB", name: "USB", uuid: "A1B2-UUID")
        let other = MountEntry(path: "/Volumes/USB", source: "/dev/disk6s1", type: "apfs", owner: 501)
        let moved = MountEntry(path: "/Volumes/USB 1", source: "/dev/disk7s1", type: "exfat", owner: 501)
        let probe = StaticDiskProbe(entries: [Self.root, other, moved],
                                    identities: ["/Volumes/USB": ("C3D4-UUID", "USB"), "/Volumes/USB 1": ("A1B2-UUID", "USB")])
        let file = "/Volumes/USB/İndirilenler/raport.pdf"
        #expect(DiskVolumes.place(of: file, on: volume, mounts: probe.entries, probe: probe) == .moved("/Volumes/USB 1/İndirilenler/raport.pdf"))
        #expect(DiskVolumes.place(of: file, on: DiskVolume(mountPath: "/Volumes/USB", name: "USB"), mounts: probe.entries, probe: probe) == .unchanged)
        #expect(DiskVolumes.place(of: file, on: nil, mounts: probe.entries, probe: probe) == .unchanged)
        #expect(DiskVolumes.place(of: "/Users/me/raport.pdf", on: volume, mounts: probe.entries, probe: probe) == .unchanged)
        #expect(DiskVolumes.place(of: file, on: volume, mounts: [], probe: probe) == .unchanged)
        // Yalnızca öbür disk takılı: öğe yok sayılır.
        #expect(DiskVolumes.place(of: file, on: volume, mounts: [Self.root, other], probe: probe) == .diskMissing)
        #expect(DiskVolumes.place(of: file, on: volume, mounts: [Self.root], probe: probe) == .diskMissing)
        // Kendi yerinde (UUID'si okunamayan birim de madde 67'deki gibi kabul edilir).
        probe.identities["/Volumes/USB"] = ("a1b2-uuid", "USB")
        #expect(DiskVolumes.place(of: file, on: volume, mounts: probe.entries, probe: probe) == .unchanged)
        probe.identities["/Volumes/USB"] = (nil, nil)
        #expect(DiskVolumes.place(of: file, on: volume, mounts: [Self.root, other], probe: probe) == .unchanged)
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
        for status in [TransferStatus.downloading, .queued, .checking, .fetchingMetadata, .seeding, .uploading] {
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

    /// Madde 137: motor yer bildiren birimde "yer yok" dedi; bekleme ancak boş alan hatadan bu yana artınca sürer, sürdükten
    /// kısa süre sonra yine "yer yok" gerçek hatadır.
    @Test func aNoSpaceErrorOnADiskThatReportsRoomResumesOnlyWhenSpaceGrows() {
        // 100 GB'lık diskte pay 1 GiB, alt sınır 512 MiB; kalan 2 GB; motor hata verdiğinde birim 50 GB boş bildirdi.
        let quota = DiskWait(reason: .notEnoughSpace, volume: Self.usb, needed: 2_000_000_000, available: 50_000_000_000,
                             freeAtFailure: 50_000_000_000)
        func verdict(free: Int64?, total: Int64? = 3_000_000_000, claimed: Int64 = 0, wait: DiskWait = quota) -> DiskWaitRules.Verdict {
            DiskWaitRules.resumeVerdict(wait: wait, total: total, completed: 1_000_000_000, state: Self.state(free: free), claimed: claimed)
        }
        // Boş alan değişmedi (ya da birkaç MB oynadı): bekler; eski kural burada hemen sürerdi.
        #expect(verdict(free: 50_000_000_000) == .wait(.notEnoughSpace, needed: 2_000_000_000, available: 50_000_000_000))
        #expect(verdict(free: 51_999_999_999) == .wait(.notEnoughSpace, needed: 2_000_000_000, available: 51_999_999_999))
        #expect(DiskWaitRules.resumeVerdict(wait: { var old = quota; old.freeAtFailure = nil; return old }(), total: 3_000_000_000,
                                            completed: 1_000_000_000, state: Self.state()) == .proceed)
        // Kalan boyut kadar arttı: sürer; aynı yenilemede sürdürülen öbürlerinin alanı sayılır.
        #expect(verdict(free: 52_000_000_000) == .proceed)
        #expect(verdict(free: 52_000_000_000, claimed: 1) == .wait(.notEnoughSpace, needed: 2_000_000_000, available: 52_000_000_000))
        // Boyutu bilinmeyen ya da kalanı küçük indirme: en az alt sınır (512 MiB) kadar artış.
        #expect(DiskWaitRules.growthNeeded(needed: 10_000_000, state: Self.state()) == 536_870_912)
        #expect(DiskWaitRules.growthNeeded(needed: nil, state: Self.state()) == 536_870_912)
        let unknown = DiskWait(reason: .notEnoughSpace, volume: Self.usb, available: 50_000_000_000, freeAtFailure: 50_000_000_000)
        #expect(verdict(free: 50_400_000_000, total: nil, wait: unknown) == .wait(.notEnoughSpace, needed: nil, available: 50_400_000_000))
        #expect(verdict(free: 50_600_000_000, total: nil, wait: unknown) == .proceed)

        // Madde 270: birim payı ve kalanı bildiriyor ama yazmadı: satır beklenen artışı (hata anı + kalan) söyler; artış
        // sağlanınca ya da yer zaten yetmiyorsa nil.
        #expect(DiskWaitRules.freeToResume(wait: quota, needed: 2_000_000_000, state: Self.state(free: 50_000_000_000)) == 52_000_000_000)
        #expect(DiskWaitRules.freeToResume(wait: quota, needed: 2_000_000_000, state: Self.state(free: 52_000_000_000)) == nil)
        #expect(DiskWaitRules.freeToResume(wait: unknown, needed: nil, state: Self.state(free: 50_000_000_000)) == 50_536_870_912)
        var shown = quota
        shown.freeToResume = 52_000_000_000
        #expect(shown.growthStillNeeded == 2_000_000_000)
        shown.available = 52_000_000_000
        #expect(shown.growthStillNeeded == nil)

        // Gerçekten dolu disk (madde 67'nin olağan durumu): hatada 300 KB boştu; yer açılınca bir kez sürer.
        let full = DiskWait(reason: .notEnoughSpace, volume: Self.usb, needed: 2_000_000_000, available: 300_000, freeAtFailure: 300_000)
        #expect(DiskWaitRules.freeToResume(wait: full, needed: 2_000_000_000, state: Self.state(free: 300_000)) == nil)
        #expect(DiskWaitRules.freeToResume(wait: full, needed: 2_000_000_000, state: Self.state(free: 2_500_000_000)) == nil, "pay hâlâ yetmiyor")
        #expect(verdict(free: 300_000, wait: full) == .wait(.notEnoughSpace, needed: 2_000_000_000, available: 300_000))
        #expect(verdict(free: 2_500_000_000, wait: full) == .wait(.notEnoughSpace, needed: 2_000_000_000, available: 2_500_000_000),
                "pay hâlâ korunur")
        #expect(verdict(free: 3_100_000_000, wait: full) == .proceed)
        // Disk bu arada çıkarılıp geri takıldı: hatadaki boş alan yine geçerli.
        var ejected = quota
        ejected.reason = .diskMissing
        #expect(verdict(free: 50_000_000_000, wait: ejected) == .wait(.notEnoughSpace, needed: 2_000_000_000, available: 50_000_000_000))
        // Boş alanı bilinmeyen birimde (ağ birimi) eski kural: sürer; ikinci hatayı aşağıdaki kural yakalar.
        #expect(verdict(free: nil) == .proceed)

        // Sürdükten kısa süre sonra yine "yer yok": gerçek hata. Pencere dolduysa, başka bir hatada ya da sürüş yoksa beklenir.
        let resumed = Date(timeIntervalSince1970: 1_900_000_000)
        #expect(DiskWaitRules.failsAgain(problem: .noSpace, resumedAt: resumed, now: resumed + 3))
        #expect(DiskWaitRules.failsAgain(problem: .noSpace, resumedAt: resumed, now: resumed + DiskWaitRules.noSpaceRepeatWindow - 1))
        #expect(!DiskWaitRules.failsAgain(problem: .noSpace, resumedAt: resumed, now: resumed + DiskWaitRules.noSpaceRepeatWindow))
        #expect(!DiskWaitRules.failsAgain(problem: .noSpace, resumedAt: resumed, now: resumed - 10), "saat geri alındı")
        #expect(!DiskWaitRules.failsAgain(problem: .writeFailed, resumedAt: resumed, now: resumed + 3))
        #expect(!DiskWaitRules.failsAgain(problem: nil, resumedAt: resumed, now: resumed + 3))
        #expect(!DiskWaitRules.failsAgain(problem: .noSpace, resumedAt: nil, now: resumed))
    }
}

extension DiskWaitRuleTests {
    /// Madde 67, yükleme kaynağı: yalnızca okunan disk yalnızca yokken bekletir; boş alan ve motorun "yer yok" hatası
    /// (sunucunun hatası) bekletmez.
    @Test func z603AnUploadSourceWaitsOnlyForItsMissingDisk() {
        let missing = Self.state(mounted: false)
        let full = Self.state(free: 1)
        #expect(DiskWaitRules.verdict(status: .uploading, total: 10, completed: 4, problem: nil, failedNow: false, state: missing,
                                      readsOnly: true) == .wait(.diskMissing, needed: 6, available: nil))
        #expect(DiskWaitRules.verdict(status: .failed, total: 10, completed: 4, problem: .writeFailed, failedNow: true, state: missing,
                                      readsOnly: true) == .wait(.diskMissing, needed: 6, available: nil))
        for status in [TransferStatus.queued, .uploading] {
            #expect(DiskWaitRules.verdict(status: status, total: 10, completed: 4, problem: nil, failedNow: false, state: full,
                                          readsOnly: true) == .proceed)
        }
        #expect(DiskWaitRules.verdict(status: .failed, total: 10, completed: 4, problem: .noSpace, failedNow: true, state: full,
                                      readsOnly: true) == .proceed)
        #expect(DiskWaitRules.verdict(status: .queued, total: 10, completed: 4, problem: nil, failedNow: false, state: full) != .proceed,
                "an engine that writes still waits for space")
        let wait = DiskWait(reason: .diskMissing, volume: Self.usb)
        #expect(DiskWaitRules.resumeVerdict(wait: wait, total: 10, completed: 0, state: full, readsOnly: true) == .proceed)
        #expect(DiskWaitRules.resumeVerdict(wait: wait, total: 10, completed: 0, state: missing, readsOnly: true)
            == .wait(.diskMissing, needed: 10, available: nil))
    }

    /// İz boyut ve değişiklik zamanıyla karşılaştırılır; kayıt dosyasının ISO 8601 tarihleri saniyenin kesirini atar, iz
    /// atmaz.
    @Test func z603AnUploadSourceStampMatchesOnlyTheSameFileAndSurvivesTheRecordFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("z603-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("kaynak.bin")
        try Data(repeating: 1, count: 1000).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_800_000_000.123456)], ofItemAtPath: file.path)
        let stamp = try #require(UploadSourceStamp.read(file.path))
        #expect(stamp.size == 1000 && abs(stamp.modified - 1_800_000_000.123456) < 0.001)
        #expect(stamp.matches(UploadSourceStamp.read(file.path)) && !stamp.matches(nil))
        #expect(UploadSourceStamp.read(folder.path) == nil && UploadSourceStamp.read(folder.appendingPathComponent("yok").path) == nil)

        var record = TransferRecord(id: TransferID(engine: .rclone, native: "u"), name: "kaynak.bin", status: .uploading, direction: .upload,
                                    localPath: file.path)
        record.uploadSource = stamp
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let again = try decoder.decode(TransferRecord.self, from: try encoder.encode(record))
        #expect(again.uploadSource.map { stamp.matches($0) } == true)
        #expect(try decoder.decode(TransferRecord.self, from: Data(#"{"id":{"engine":"rclone","native":"u"},"uploadSource":{"size":"x"}}"#.utf8)).uploadSource == nil)

        // Aynı boyut, başka bir değişiklik zamanı; ya da başka bir boyut: başka dosya.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_800_000_001)], ofItemAtPath: file.path)
        #expect(!stamp.matches(UploadSourceStamp.read(file.path)))
        try Data(repeating: 1, count: 1001).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_800_000_000.123456)], ofItemAtPath: file.path)
        #expect(!stamp.matches(UploadSourceStamp.read(file.path)))
    }

    /// Madde 410 ve 67: klasör yüklemesinin ağacı bir kez okunur. Yollar rclone'un sunucuya yazdığı yollardır (bağ olarak
    /// `.rclonelink`, izlemede bağın gösterdiği dosyalar bağın yolunun altında, benzer adlarla rclone'un adları; ölçüldü,
    /// `UploadTree`); izlemede kendi atasını gösteren bağa inilmez. Klasör izi dosya sayısı, toplam boyut ve en yeni
    /// değişiklik zamanıdır: dışlanan `.DS_Store` onu değiştirmez, eklenen, büyüyen ya da yeniden yazılan dosya değiştirir.
    @Test func z704AnUploadTreeReadsServerPathsAndAFolderStampSeesEveryChange() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("z704-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let source = base.appendingPathComponent("kaynak", isDirectory: true)
        let outside = base.appendingPathComponent("dis", isDirectory: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside.appendingPathComponent("dir/deep"), withIntermediateDirectories: true)
        func z704Write(_ url: URL, _ text: String, at seconds: Double) throws {
            try Data(text.utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: seconds)], ofItemAtPath: url.path)
        }
        try z704Write(source.appendingPathComponent("plain.txt"), "p", at: 1_800_000_000)
        try z704Write(source.appendingPathComponent("a：b.txt"), "ab", at: 1_800_000_100.25)
        try z704Write(source.appendingPathComponent("sub/q？.txt"), "q", at: 1_800_000_050)
        try z704Write(outside.appendingPathComponent("target.txt"), "t", at: 1_800_000_000)
        try z704Write(outside.appendingPathComponent("dir/inner.txt"), "in", at: 1_800_000_000)
        try z704Write(outside.appendingPathComponent("dir/deep/d.txt"), "d", at: 1_800_000_000)
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("lf.txt").path, withDestinationPath: "../dis/target.txt")
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("sub/ld").path, withDestinationPath: "../../dis/dir")
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("sub/self").path, withDestinationPath: "..")
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("broken").path, withDestinationPath: "yok")

        let plain: Set = ["plain.txt", "a：b.txt", "sub/q？.txt"]
        #expect(UploadTree.sentPaths(under: source.path, links: .skip, portableNames: false) == plain)
        #expect(UploadTree.sentPaths(under: source.path, links: .links, portableNames: false)
            == plain.union(["lf.txt.rclonelink", "sub/ld.rclonelink", "sub/self.rclonelink", "broken.rclonelink"]))
        let followed: Set = ["lf.txt", "sub/ld/inner.txt", "sub/ld/deep/d.txt"]
        #expect(UploadTree.sentPaths(under: source.path, links: .follow, portableNames: false) == plain.union(followed))
        #expect(UploadTree.sentPaths(under: source.path, links: .follow, portableNames: true)
            == followed.union(["plain.txt", "a:b.txt", "sub/q?.txt"]))
        #expect(UploadTree.sentPaths(under: source.path, links: .skip, portableNames: false, limit: 2).count == 2)
        #expect(UploadTree.read(source.appendingPathComponent("plain.txt").path, links: .skip, portableNames: false) == nil)
        #expect(UploadTree.read(base.appendingPathComponent("yok").path, links: .skip, portableNames: false) == nil)

        // Klasör izi: atlamada 3 dosya, 4 bayt, en yeni zaman `a：b.txt`'ninki; izlemede bağların dosyaları da.
        let excluded = TransferExclusions.defaultPatterns
        let stamp = try #require(UploadSourceStamp.readFolder(source.path, links: .skip, excluding: excluded))
        #expect(stamp.files == 3 && stamp.size == 4 && abs(stamp.modified - 1_800_000_100.25) < 0.001)
        let followStamp = try #require(UploadSourceStamp.readFolder(source.path, links: .follow, excluding: excluded))
        #expect(followStamp.files == 6 && followStamp.size == 8)
        #expect(UploadSourceStamp.readFolder(source.appendingPathComponent("plain.txt").path, links: .skip) == nil)
        try Data("finder".utf8).write(to: source.appendingPathComponent(".DS_Store"))
        try Data("finder".utf8).write(to: source.appendingPathComponent("sub/.DS_Store"))
        #expect(stamp.matches(UploadSourceStamp.readFolder(source.path, links: .skip, excluding: excluded)))
        #expect(!stamp.matches(UploadSourceStamp.readFolder(source.path, links: .skip, excluding: [])), "not excluded: two more files")

        // Bağın gösterdiği dosya yeniden yazılır: yalnızca izleyen yüklemenin izi değişir.
        try z704Write(outside.appendingPathComponent("dir/inner.txt"), "IN", at: 1_800_000_200)
        #expect(stamp.matches(UploadSourceStamp.readFolder(source.path, links: .skip, excluding: excluded)))
        #expect(!followStamp.matches(UploadSourceStamp.readFolder(source.path, links: .follow, excluding: excluded)))
        // Eklenen dosya (boş da olsa), büyüyen dosya, aynı boyutta yeniden yazılan dosya.
        let added = source.appendingPathComponent("sub/yeni.txt")
        try z704Write(added, "", at: 1_700_000_000)
        #expect(!stamp.matches(UploadSourceStamp.readFolder(source.path, links: .skip, excluding: excluded)))
        try FileManager.default.removeItem(at: added)
        #expect(stamp.matches(UploadSourceStamp.readFolder(source.path, links: .skip, excluding: excluded)))
        try z704Write(source.appendingPathComponent("plain.txt"), "pp", at: 1_800_000_000)
        #expect(!stamp.matches(UploadSourceStamp.readFolder(source.path, links: .skip, excluding: excluded)))
        try z704Write(source.appendingPathComponent("plain.txt"), "p", at: 1_800_000_000)
        #expect(stamp.matches(UploadSourceStamp.readFolder(source.path, links: .skip, excluding: excluded)))
        try z704Write(source.appendingPathComponent("a：b.txt"), "AB", at: 1_800_000_300)
        #expect(!stamp.matches(UploadSourceStamp.readFolder(source.path, links: .skip, excluding: excluded)))

        // Kayıt dosyasında: `files` isteğe bağlıdır; eski iz onsuz okunur ve bir klasör iziyle eşleşmez.
        var record = TransferRecord(id: TransferID(engine: .rclone, native: "z704"), name: "kaynak", status: .uploading, direction: .upload,
                                    localPath: source.path)
        record.uploadSource = stamp
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(TransferRecord.self, from: try encoder.encode(record)).uploadSource == stamp)
        let old = try decoder.decode(TransferRecord.self, from: Data(#"{"id":{"engine":"rclone","native":"u"},"uploadSource":{"size":4,"modified":1800000100.25}}"#.utf8))
        #expect(old.uploadSource == UploadSourceStamp(size: 4, modified: 1_800_000_100.25) && old.uploadSource?.files == nil)
        #expect(old.uploadSource?.matches(UploadSourceStamp(size: 4, modified: 1_800_000_100.25)) == true && old.uploadSource?.matches(stamp) == false)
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
                                    since: Date(timeIntervalSince1970: 1_800_000_000), notified: true, freeAtFailure: 400,
                                    freeToResume: 2_600)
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
        #expect(decoded.diskWait?.freeAtFailure == nil, "madde 137'den önceki bekleme")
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
        // Yer bildiren birimde yine "yer yok" (madde 137): not, aktarım hatalı kaldıkça kalır.
        record.status = .failed
        record.note = .noSpaceDespiteFreeSpace
        engine.status = .failed
        engine.errorMessage = "No space left on device"
        record.update(from: engine)
        #expect(record.note == .noSpaceDespiteFreeSpace && record.transfer.noteKey == .noSpaceDespiteFreeSpace)
        engine.status = .downloading
        record.update(from: engine)
        #expect(record.note == nil)
        #expect(!TransferStatus.waitingForDisk.isActive && !TransferStatus.waitingForDisk.isFinished && !TransferStatus.waitingForDisk.isDone)
        #expect(TransferFilter.waitingForDisk.matches(record.transfer) == false)
        #expect(!TransferFilter.alwaysShown.contains(.waitingForDisk) && TransferFilter.alwaysShown.count == TransferFilter.allCases.count - 1)
    }
}
