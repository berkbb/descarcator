// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 454, Geri Koy: Çöp Sepeti'ne taşınan öğenin düştüğü yer kaydedilir; boş yere aynı adla, dolu yere Finder'daki
/// gibi "ad 2" ile (yarım dosyası da o adla) konur, hiçbir şeyin üzerine yazılmaz; Çöp Sepeti'nde olmayan ya da yerine
/// başka bir öğe konan kayıt geri konmaz; özgün klasör yoksa öğe Çöp Sepeti'nde kalır. Eski geçmiş dosyaları okunur.
/// Gerçek Çöp Sepeti yok: sahte bir Çöp Sepeti klasörü geçici klasördedir.
@Suite struct TrashPutBackTests {
    /// macOS'un Çöp Sepeti gibi: aynı ad varsa yeni adla taşır ve düştüğü yolu verir.
    static func fakeTrash(_ folder: URL) -> (URL) throws -> URL? {
        { url in
            let target = UniqueName.available(for: url.lastPathComponent, in: folder)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
    }

    @Test func putBackToAnEmptyAndToAnOccupiedPlace() throws {
        let workspace = try Workspace("TrashPutBack")
        let downloads = try workspace.mkdir("downloads")
        let trash = try workspace.mkdir("trash")
        let film = try workspace.write("downloads/film.mkv", Data("film".utf8))
        try workspace.write("downloads/film.mkv.aria2", Data("control".utf8))
        // Çöp Sepeti'nde aynı adlı bir öğe zaten var: yeni öğe başka adla düşer, yolu yine bilinir.
        try workspace.write("trash/film.mkv", Data("older".utf8))

        let items = try DownloadTrash.moveToTrashRecording(film, engine: .aria2, inside: downloads, trash: Self.fakeTrash(trash))
        #expect(items.map(\.original) == [film.path, film.path + ".aria2"])
        #expect(items.map { ($0.trashed as NSString).lastPathComponent } == ["film 2.mkv", "film.mkv.aria2"])
        #expect(items.allSatisfy { $0.inode != nil && TrashPutBack.isInTrash($0) }, "APFS keeps persistent IDs")
        #expect(!FileManager.default.fileExists(atPath: film.path))

        // Boş yere: aynı adla, yarım dosyasıyla birlikte; tek ana öğe.
        let first = TrashPutBack.putBack(items)
        #expect(first.placed.map(\.placed) == [film.path, film.path + ".aria2"] && first.missing.isEmpty && first.failed.isEmpty)
        #expect(first.mainItems.count == 1 && !first.mainItems[0].isRenamed)
        #expect(try String(contentsOf: film, encoding: .utf8) == "film")
        #expect(try String(contentsOf: trash.appendingPathComponent("film.mkv"), encoding: .utf8) == "older", "Trash neighbours stay")

        // Dolu yere: kullanıcının yeni dosyası yerinde kalır, geri konan "film 2.mkv" ve yarım dosyası onun adıyla.
        let again = try DownloadTrash.moveToTrashRecording(film, engine: .aria2, inside: downloads, trash: Self.fakeTrash(trash))
        try Data("new".utf8).write(to: film)
        let second = TrashPutBack.putBack(again)
        let renamed = downloads.appendingPathComponent("film 2.mkv").path
        #expect(second.placed.map(\.placed) == [renamed, renamed + ".aria2"])
        #expect(second.mainItems.map(\.placed) == [renamed] && second.mainItems[0].isRenamed)
        #expect(try String(contentsOf: film, encoding: .utf8) == "new", "never overwritten")
        #expect(try String(contentsOf: URL(fileURLWithPath: renamed), encoding: .utf8) == "film")
        #expect(!FileManager.default.fileExists(atPath: film.path + ".aria2"), "the control file follows the new name")

        // Hedef taşıma anında alınırsa (EEXIST) yeni bir boş adla yeniden denenir; yine üzerine yazılmaz.
        let third = try DownloadTrash.moveToTrashRecording(URL(fileURLWithPath: renamed), engine: .aria2, inside: downloads,
                                                          trash: Self.fakeTrash(trash))
        var raced = false
        let outcome = TrashPutBack.putBack([third[0]]) { source, target in
            if !raced {
                raced = true
                try Data("raced".utf8).write(to: target)
            }
            try TrashPutBack.moveExclusively(source, target)
        }
        #expect(outcome.placed.map { ($0.placed as NSString).lastPathComponent } == ["film 2 2.mkv"])
        #expect(try String(contentsOf: URL(fileURLWithPath: renamed), encoding: .utf8) == "raced")
    }

    @Test func aMissingReplacedOrHomelessTrashItemIsNotPutBack() throws {
        let workspace = try Workspace("TrashPutBackMissing")
        let downloads = try workspace.mkdir("downloads")
        let trash = try workspace.mkdir("trash")
        let file = try workspace.write("downloads/a.zip", Data("a".utf8))
        let items = try DownloadTrash.moveToTrashRecording(file, engine: .aria2, inside: downloads, trash: Self.fakeTrash(trash))
        let item = try #require(items.first)

        // Çöp Sepeti boşaltıldı: geri konacak bir şey yok.
        try FileManager.default.removeItem(atPath: item.trashed)
        #expect(!TrashPutBack.isInTrash(item) && TrashPutBack.restorable(items).isEmpty)
        #expect(TrashPutBack.putBack(items).missing == [item])

        // Aynı yola başka bir öğe kondu (başka inode): o geri konmaz.
        try Data("someone else".utf8).write(to: URL(fileURLWithPath: item.trashed))
        #expect(!TrashPutBack.isInTrash(item))
        #expect(TrashPutBack.isInTrash(TrashedItem(original: item.original, trashed: item.trashed)), "no inode: the path decides")
        #expect(!FileManager.default.fileExists(atPath: file.path))

        // Özgün klasör yok (diski takılı değil): öğe Çöp Sepeti'nde kalır, klasör oluşturulmaz.
        let gone = try workspace.write("gone/b.zip", Data("b".utf8))
        let trashedB = try DownloadTrash.moveToTrashRecording(gone, engine: .rclone, inside: workspace.url("gone"), trash: Self.fakeTrash(trash))
        try FileManager.default.removeItem(at: workspace.url("gone"))
        let outcome = TrashPutBack.putBack(trashedB)
        #expect(outcome.failed == trashedB && outcome.placed.isEmpty)
        #expect(TrashPutBack.isInTrash(trashedB[0]) && !FileManager.default.fileExists(atPath: workspace.url("gone").path))
        // Göreli ya da boş yollar hiç kabul edilmez.
        #expect(!TrashPutBack.isInTrash(TrashedItem(original: "b.zip", trashed: trashedB[0].trashed)))
    }

    @Test func anOldHistoryFileLoadsAndTrashedItemsRoundTrip() throws {
        let workspace = try Workspace("TrashPutBackHistory")
        let url = workspace.url("history.json")
        // Madde 454'ten önceki dosya: alan yok. Bozuk bir değer kaydı düşürmez, yalnızca Geri Koy'u.
        let old = """
        {"version":1,"entries":[
          {"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","transferID":"aria2:1","name":"a.iso","kind":"link","direction":"download",
           "result":"removed","completedBytes":5,"startedAt":"2026-10-01T10:00:00Z","endedAt":"2026-10-01T10:05:00Z","dataTrashed":true},
          {"transferID":"aria2:2","name":"b.iso","result":"removed","endedAt":"2026-10-01T10:06:00Z","dataTrashed":true,
           "trashedItems":"not a list"},
          {"transferID":"aria2:3","name":"c.iso","result":"removed","endedAt":"2026-10-01T10:07:00Z","dataTrashed":true,
           "trashedItems":[{"original":"c.iso","trashed":"/x/.Trash/c.iso"}]}
        ]}
        """
        try Data(old.utf8).write(to: url)
        let store = TransferHistoryStore(url: url)
        let loaded = store.load()
        #expect(loaded.entries.count == 3 && loaded.skipped == 0 && loaded.setAside == nil)
        #expect(loaded.entries.allSatisfy { $0.trashedItems == nil && $0.dataTrashed })

        var entry = loaded.entries[0]
        entry.trashedItems = [TrashedItem(original: "/d/a.iso", trashed: "/d/.Trashes/501/a 2.iso", inode: 42),
                              TrashedItem(original: "/d/a.iso.aria2", trashed: "/d/.Trashes/501/a.iso.aria2")]
        try store.save([entry])
        #expect(store.load().entries == [entry])
    }
}
