// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Eklenen torrentin adları hedef klasörde (reflexion episode 46): çakışma, Finder'daki gibi boş ad, yerine koyulacak
/// öğeler, kayıtta saklanan bekleyen denetim ve Transmission'a giden çağrılar.
struct TorrentNameTests {
    @Test func topLevelOfSingleAndMultiFileTorrents() {
        #expect(TorrentNames.topLevel(of: ["film.mkv"])! == ("film.mkv", true))
        #expect(TorrentNames.topLevel(of: ["Albüm/1.flac", "Albüm/alt/2.flac"])! == ("Albüm", false))
        // Tek dosyası olan çok dosyalı torrent yine bir klasördür.
        #expect(TorrentNames.topLevel(of: ["Albüm/1.flac"])! == ("Albüm", false))
        #expect(TorrentNames.topLevel(of: []) == nil)
    }

    @Test func conflictsCountExistingFilesAndPartialFiles() throws {
        let workspace = try Workspace("torrent-names")
        let folder = workspace.root
        #expect(TorrentNames.conflict(paths: ["film.mkv"], in: folder) == nil)
        // Yalnızca ".part" kalmış tek dosya da adı kullanır (Transmission onu yarım dosya sayar).
        try workspace.write("film.mkv.part", Data("x".utf8))
        #expect(TorrentNames.conflict(paths: ["film.mkv"], in: folder) == TorrentNameConflict(name: "film.mkv", isFile: true, existingFiles: 1, totalFiles: 1))
        let paths = ["Albüm/1.flac", "Albüm/alt/2.flac", "Albüm/3.flac"]
        #expect(TorrentNames.conflict(paths: paths, in: folder) == nil)
        try workspace.mkdir("Albüm")
        #expect(TorrentNames.conflict(paths: paths, in: folder) == TorrentNameConflict(name: "Albüm", isFile: false, existingFiles: 0, totalFiles: 3))
        try workspace.write("Albüm/1.flac", Data("1".utf8))
        try workspace.write("Albüm/alt/2.flac.part", Data("2".utf8))
        #expect(TorrentNames.conflict(paths: paths, in: folder)?.existingFiles == 2)
        // Kırık sembolik bağlantı da adı kullanır.
        try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("kırık").path, withDestinationPath: "/yok/böyle/bir/yer")
        #expect(TorrentNames.conflict(paths: ["kırık"], in: folder)?.name == "kırık")
    }

    @Test func freeNamesFollowFinderAndSkipPartialFiles() throws {
        let workspace = try Workspace("torrent-free-names")
        let folder = workspace.root
        #expect(TorrentNames.freeName(for: "film.mkv", isFile: true, in: folder) == "film.mkv")
        try workspace.write("film.mkv", Data())
        try workspace.write("film 2.mkv.part", Data())
        #expect(TorrentNames.freeName(for: "film.mkv", isFile: true, in: folder) == "film 3.mkv")
        // Klasör adındaki nokta uzantı sayılmaz.
        try workspace.mkdir("Albüm v1.2")
        #expect(TorrentNames.freeName(for: "Albüm v1.2", isFile: false, in: folder) == "Albüm v1.2 2")
        try workspace.write(".gizli", Data())
        #expect(TorrentNames.freeName(for: ".gizli", isFile: true, in: folder) == ".gizli 2")
    }

    /// Madde 521: başka bir torrentin tuttuğu ad diskte henüz yokken de kullanılıyordur (harf büyüklüğü ve Unicode biçimi
    /// ayrımsız); boş ad o adları da atlar.
    @Test func aNameHeldByAnotherTorrentIsTakenBeforeAnythingIsOnDisk() throws {
        let workspace = try Workspace("torrent-reserved-names")
        let reserved: Set<String> = [TorrentNames.reservedKey("Film.mkv"), TorrentNames.reservedKey("film 2.mkv"),
                                     TorrentNames.reservedKey("Dizi"), TorrentNames.reservedKey("Çöl")]
        #expect(TorrentNames.conflict(paths: ["film.mkv"], in: workspace.root) == nil)
        let held = try #require(TorrentNames.conflict(paths: ["film.mkv"], in: workspace.root, reserved: reserved))
        #expect(held.name == "film.mkv" && held.isFile && held.existingFiles == 0 && held.totalFiles == 1)
        #expect(TorrentNames.conflict(paths: ["dizi/a.mkv", "dizi/b.mkv"], in: workspace.root, reserved: reserved)?.existingFiles == 0)
        #expect(TorrentNames.conflict(paths: ["C\u{0327}o\u{0308}l/a.bin"], in: workspace.root, reserved: reserved) != nil, "ayrışık Unicode")
        #expect(TorrentNames.conflict(paths: ["baska.mkv"], in: workspace.root, reserved: reserved) == nil)
        #expect(TorrentNames.freeName(for: "film.mkv", isFile: true, in: [workspace.root], reserved: reserved) == "film 3.mkv")
        #expect(TorrentNames.freeName(for: "Dizi", isFile: false, in: [workspace.root], reserved: reserved) == "Dizi 2")
        #expect(TorrentNames.freeName(for: "baska.mkv", isFile: true, in: [workspace.root], reserved: reserved) == "baska.mkv")
    }

    @Test func replacedItemsAreTheTopLevelItemAndItsPartialFile() throws {
        let workspace = try Workspace("torrent-replace")
        let folder = workspace.root
        try workspace.write("film.mkv", Data())
        try workspace.write("film.mkv.part", Data())
        #expect(TorrentNames.itemsToReplace(name: "film.mkv", isFile: true, in: folder).map(\.lastPathComponent) == ["film.mkv", "film.mkv.part"])
        try workspace.mkdir("Albüm")
        try workspace.write("Albüm.part", Data())
        #expect(TorrentNames.itemsToReplace(name: "Albüm", isFile: false, in: folder).map(\.lastPathComponent) == ["Albüm"])
        #expect(TorrentNames.itemsToReplace(name: "yok", isFile: true, in: folder).isEmpty)
    }

    /// Bekleyen denetim kayıtla saklanır; eski kayıtlarda yoktur, bilinmeyen seçim "ikisini de tut" olur.
    @Test func pendingChecksRoundTripAndDecodeSafely() throws {
        let workspace = try Workspace("torrent-name-records")
        let store = TransferRecordStore(url: workspace.url("transfers.json"))
        let check = TorrentNameCheck(choice: .useExisting, starts: true, staging: "/tmp/adding/x")
        try store.save([TransferRecord(id: TransferID(engine: .transmission, native: "abc"), name: "a", status: .fetchingMetadata,
                                       directory: "/tmp/hedef", nameCheck: check)])
        guard case .loaded(let records) = store.load() else { Issue.record("not loaded"); return }
        #expect(records.first?.nameCheck == check)
        try workspace.write("old.json", Data("""
        {"version": 1, "records": [
          {"id": {"engine": "transmission", "native": "t1"}, "status": "paused"},
          {"id": {"engine": "transmission", "native": "t2"}, "status": "paused", "nameCheck": {"choice": "teleport", "staging": "/x"}}
        ]}
        """.utf8))
        guard case .loaded(let old) = TransferRecordStore(url: workspace.url("old.json")).load() else { Issue.record("not loaded"); return }
        #expect(old[0].nameCheck == nil)
        #expect(old[1].nameCheck == TorrentNameCheck(choice: .keepBoth, starts: false, staging: "/x"))
    }

    /// Bekleyen denetimde motor torrenti hazırlık klasöründe bildirir: kayıt hedef klasörü ve yolu korur, veriyi eksik görmüş
    /// saymaz.
    @Test func pendingRecordsKeepTheirDestination() {
        var record = TransferRecord(id: TransferID(engine: .transmission, native: "abc"), name: "a", status: .paused, directory: "/hedef",
                                    nameCheck: TorrentNameCheck(choice: .keepBoth, starts: true, staging: "/destek/adding/x"))
        let live = Transfer(id: record.id, name: "a", status: .downloading, directory: URL(fileURLWithPath: "/destek/adding/x"),
                            localPath: URL(fileURLWithPath: "/destek/adding/x/a"))
        record.update(from: live)
        #expect(record.directory == "/hedef" && record.localPath == nil)
        #expect(!record.sawIncomplete, "hedefteki veri henüz bu torrentin değil (karantinaya alınmaz)")
        record.nameCheck = nil
        record.update(from: live)
        // Madde 520: klasör uygulamanındır (kum havuzu izni ondan doğar); motorun bildirdiği klasör kayda yazılmaz.
        #expect(record.directory == "/hedef" && record.localPath == "/destek/adding/x/a" && record.sawIncomplete)
    }

    @Test func renameAndLocationCallsNeverMoveData() async throws {
        let ok = FakeTransport.json(["result": "success", "arguments": ["id": 1, "name": "a 2.bin", "path": "a.bin"]])
        let transport = FakeTransport([ok, FakeTransport.json(["result": "success", "arguments": [:]])])
        let client = TransmissionClient(port: 9091, user: "u", password: "p", transport: transport)
        #expect(try await client.renamePath("abc", path: "a.bin", to: "a 2.bin") == "a 2.bin")
        try await client.setLocation(["abc"], to: URL(fileURLWithPath: "/tmp/İndirilenler", isDirectory: true))
        try await client.setLocation([], to: URL(fileURLWithPath: "/tmp"))
        let bodies = transport.recorded.map(\.body)
        #expect(bodies.count == 2)
        #expect(bodies[0] == ["method": "torrent-rename-path", "arguments": ["ids": ["abc"], "path": "a.bin", "name": "a 2.bin"]])
        #expect(bodies[1] == ["method": "torrent-set-location", "arguments": ["ids": ["abc"], "location": "/tmp/İndirilenler", "move": false]])
    }

    /// Madde 15 ve 22: taşınan torrentin yeni adı hem bulunduğu hem gideceği klasörde boş olmalı ("film 3.bin": "film 2.bin"
    /// bir klasörde, ".part"ı öbüründe kullanılıyor); verileri taşıyan çağrı `move: true` gönderir.
    @Test func freeNamesAcrossFoldersAndMovingCall() async throws {
        let workspace = try Workspace("torrent-free-across")
        let here = try workspace.mkdir("burada")
        let there = try workspace.mkdir("orada")
        try workspace.write("orada/film.bin", Data())
        try workspace.write("orada/film 2.bin", Data())
        try workspace.write("burada/film.bin", Data())
        #expect(TorrentNames.freeName(for: "film.bin", isFile: true, in: there) == "film 3.bin")
        try workspace.write("burada/film 3.bin.part", Data())
        #expect(TorrentNames.freeName(for: "film.bin", isFile: true, in: [there, here]) == "film 4.bin")
        #expect(TorrentNames.freeName(for: "Albüm", isFile: false, in: [there, here]) == "Albüm")

        let transport = FakeTransport([FakeTransport.json(["result": "success", "arguments": [:]])])
        let client = TransmissionClient(port: 9091, user: "u", password: "p", transport: transport)
        try await client.setLocation(["abc"], to: there, move: true)
        #expect(transport.recorded.first?.body["arguments"]?["move"] == true)
    }
}
