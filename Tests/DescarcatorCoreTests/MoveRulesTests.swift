// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 523: yarıda kalan taşımaların kararları (boş alan, hedefteki kendi verisi, hedef klasörün diski) saf işlevlerdir.
@Suite struct MoveRulesTests {
    static let root = MountEntry(path: "/", source: "/dev/disk3s1s1", type: "apfs", owner: 0)
    static let usb = MountEntry(path: "/Volumes/USB", source: "/dev/disk5s1", type: "exfat", owner: 501)
    static let usbAgain = MountEntry(path: "/Volumes/USB 1", source: "/dev/disk6s1", type: "exfat", owner: 501)

    private func file(_ path: String, length: Int64 = 100, completed: Int64 = 100, source: MoveRules.Item, target: MoveRules.Item) -> MoveRules.File {
        MoveRules.File(path: path, length: length, completed: completed, source: source, target: target)
    }

    @Test func onlyAMoveToAnotherVolumeNeedsRoom() {
        let mounts = [Self.root, Self.usb]
        #expect(MoveRules.crossesVolumes(from: "/Users/biri/Yarım", to: "/Volumes/USB/Filmler", mounts: mounts))
        #expect(MoveRules.crossesVolumes(from: "/Volumes/USB/a", to: "/Users/biri/b", mounts: mounts))
        #expect(!MoveRules.crossesVolumes(from: "/Users/biri/Yarım", to: "/Users/biri/İndirilenler", mounts: mounts))
        #expect(!MoveRules.crossesVolumes(from: "/Volumes/USB/a", to: "/Volumes/USB/b/c", mounts: mounts))
        #expect(!MoveRules.crossesVolumes(from: "/a", to: "/Volumes/USB/b", mounts: []), "bağlama tablosu okunamadı: denetim yok")

        // 16 GB'lık bellek: pay 320 MB (%2).
        let stick = DiskCapacity(available: 1_000_000_000, total: 16_000_000_000)
        #expect(MoveRules.fits(bytes: 680_000_000, capacity: stick))
        #expect(!MoveRules.fits(bytes: 680_000_001, capacity: stick))
        #expect(MoveRules.fits(bytes: 0, capacity: DiskCapacity(available: 0, total: 16_000_000_000)))
        #expect(MoveRules.fits(bytes: Int64.max, capacity: nil), "boş alanı bilinmeyen ağ birimi")
    }

    @Test func theTorrentsOwnMovedHalfIsToldFromSomeoneElsesItem() {
        let whole = MoveRules.Item.file(size: 100, onDisk: 100)
        // Taşınmış dosya: eski klasörde yok, hedefte tam; kalan dosya eski klasörde.
        let half = MoveRules.survey([
            file("film/a.bin", source: .none, target: whole),
            file("film/b.bin", source: .file(size: 100, onDisk: 60), target: .none),
        ])
        // Seyrek dosya: yer bütün boya göre denetlenir (exFAT ve FAT32 deliği tutmaz).
        #expect(half == MoveRules.Survey(bytesAtSource: 100, anyAtTarget: true, foreign: nil))

        // Hiçbir şey taşınmamış.
        let fresh = MoveRules.survey([file("film/a.bin", source: whole, target: .none), file("film/b.bin", source: whole, target: .none)])
        #expect(fresh == MoveRules.Survey(bytesAtSource: 200, anyAtTarget: false, foreign: nil))

        // Eski klasörde de duran dosya (başkasının aynı adlı dosyası ya da kopyası yarıda kesilmiş dosya): kendi verisi sayılmaz.
        #expect(MoveRules.survey([file("film/a.bin", source: whole, target: .file(size: 40, onDisk: 40))]).foreign == "film/a.bin")
        #expect(!MoveRules.isOwnMovedFile(file("a", source: whole, target: whole)))
        // Transmission'ın veri bildirmediği dosya (ad aynı olsa da), boyu aşan dosya, klasör ya da bağlantı.
        #expect(!MoveRules.isOwnMovedFile(file("a", completed: 0, source: .none, target: whole)))
        #expect(!MoveRules.isOwnMovedFile(file("a", source: .none, target: .file(size: 101, onDisk: 101))))
        #expect(!MoveRules.isOwnMovedFile(file("a", source: .none, target: .other)))
        #expect(!MoveRules.isOwnMovedFile(file("a", source: .none, target: .none)))
        // Yarım (".part") dosya boyundan kısadır.
        #expect(MoveRules.isOwnMovedFile(file("a", completed: 30, source: .none, target: .file(size: 30, onDisk: 30))))
        // İlk tanınmayan öğe bildirilir; taşınmış olanlar onu örtmez.
        let mixed = MoveRules.survey([file("film/a.bin", source: .none, target: whole), file("film/b.bin", source: .none, target: .other)])
        #expect(mixed.foreign == "film/b.bin" && mixed.anyAtTarget)
    }

    @Test func itemsAreReadWithoutFollowingLinks() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DescarcatorMoveRules-\(UUID().uuidString)", isDirectory: true)
        let source = folder.appendingPathComponent("eski", isDirectory: true)
        let target = folder.appendingPathComponent("yeni", isDirectory: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("film"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target.appendingPathComponent("film/alt"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(count: 300).write(to: source.appendingPathComponent("film/b.bin.part"))
        try Data(count: 500).write(to: target.appendingPathComponent("film/a.bin"))
        try FileManager.default.createSymbolicLink(at: target.appendingPathComponent("film/c.bin"), withDestinationURL: source)

        #expect(MoveRules.item("film/a.bin", in: source) == .none)
        if case .file(let size, let onDisk) = MoveRules.item("film/a.bin", in: target) {
            #expect(size == 500 && onDisk <= 500)
        } else {
            Issue.record("sıradan dosya okunmadı")
        }
        if case .file(let size, _) = MoveRules.item("film/b.bin", in: source) { #expect(size == 300, ".part adı") } else { Issue.record(".part okunmadı") }
        #expect(MoveRules.item("film/c.bin", in: target) == .other, "bağlantı izlenmez")
        #expect(MoveRules.item("film/alt", in: target) == .other)

        let files = [TransferFile(path: "film/a.bin", length: 500, completed: 500), TransferFile(path: "film/b.bin", length: 900, completed: 300)]
        let survey = MoveRules.survey(MoveRules.probe(files, from: source, to: target))
        #expect(survey.anyAtTarget && survey.foreign == nil && survey.bytesAtSource <= 300)
    }

    @Test func keptBothNamesAreAppliedToEveryPath() {
        let files = [TransferFile(path: "film/a.bin", length: 1, completed: 1), TransferFile(path: "film/alt/b.bin", length: 1, completed: 1),
                     TransferFile(path: "filmler.txt", length: 1, completed: 1)]
        #expect(MoveRules.renamed(files, top: "film", to: "film 2").map(\.path) == ["film 2/a.bin", "film 2/alt/b.bin", "filmler.txt"])
        #expect(MoveRules.renamed([TransferFile(path: "film.bin", length: 1, completed: 1)], top: "film.bin", to: "film 2.bin").map(\.path) == ["film 2.bin"])
        #expect(MoveRules.renamed(files, top: "film", to: "film") == files)
    }

    /// Hedef klasörün diski: aynı adla takılı başka bir diske taşınmaz; seçilen disk başka bir bağlama noktasındaysa oraya.
    @Test func theFinalFolderFollowsTheChosenDiskOnly() {
        let chosen = DiskVolume(mountPath: "/Volumes/USB", name: "USB", uuid: "AAAA")
        let folder = "/Volumes/USB/Filmler"
        let same = StaticDiskProbe(entries: [Self.root, Self.usb], identities: ["/Volumes/USB": ("aaaa", "USB")])
        #expect(MoveRules.finalFolder(folder, on: chosen, mounts: same.entries, probe: same) == .folder(folder))

        let other = StaticDiskProbe(entries: [Self.root, Self.usb], identities: ["/Volumes/USB": ("BBBB", "USB")])
        #expect(MoveRules.finalFolder(folder, on: chosen, mounts: other.entries, probe: other) == .otherDisk)

        let both = StaticDiskProbe(entries: [Self.root, Self.usb, Self.usbAgain],
                                   identities: ["/Volumes/USB": ("BBBB", "USB"), "/Volumes/USB 1": ("AAAA", "USB")])
        #expect(MoveRules.finalFolder(folder, on: chosen, mounts: both.entries, probe: both) == .folder("/Volumes/USB 1/Filmler"))

        let gone = StaticDiskProbe(entries: [Self.root])
        #expect(MoveRules.finalFolder(folder, on: chosen, mounts: gone.entries, probe: gone) == .diskMissing)

        // Diski bilinmeyen (eski kayıt, başlangıç diski) ya da UUID'siz klasör olduğu gibi kullanılır.
        #expect(MoveRules.finalFolder(folder, on: nil, mounts: other.entries, probe: other) == .folder(folder))
        let unnamed = DiskVolume(mountPath: "/Volumes/USB", name: "USB")
        #expect(MoveRules.finalFolder(folder, on: unnamed, mounts: other.entries, probe: other) == .folder(folder))
    }

    /// Kayıt: yeni alanlar isteğe bağlıdır (eski kayıtlar okunur), saklanır; hedef klasör değişince diski yeniden öğrenilir.
    @Test func theRecordKeepsTheMoveTargetAndTheFinalDisk() throws {
        var record = TransferRecord(id: TransferID(engine: .transmission, native: "h"), name: "film", status: .seeding,
                                    finalDirectory: "/Volumes/USB/Filmler")
        record.finalVolume = DiskVolume(mountPath: "/Volumes/USB", name: "USB", uuid: "AAAA")
        record.moveTarget = "/Volumes/USB/Filmler"
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(TransferRecord.self, from: encoder.encode(record))
        #expect(decoded.finalVolume == record.finalVolume && decoded.moveTarget == "/Volumes/USB/Filmler")

        let old = try decoder.decode(TransferRecord.self, from: Data(#"{"id":{"engine":"transmission","native":"h"},"finalDirectory":"/Volumes/USB/Filmler"}"#.utf8))
        #expect(old.finalDirectory == "/Volumes/USB/Filmler" && old.finalVolume == nil && old.moveTarget == nil)

        record.finalDirectory = "/Volumes/USB/Filmler"
        #expect(record.finalVolume != nil, "aynı klasör: disk kalır")
        record.finalDirectory = "/Volumes/Başka/Filmler"
        #expect(record.finalVolume == nil)
    }
}
