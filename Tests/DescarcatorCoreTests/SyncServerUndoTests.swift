// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 501: Son Çalışmayı Sunucuda Geri Al. Kayıt yalnızca tam bir yükleme listesinden yazılır, eski çift kayıtları
/// çözülür; geri alma hiçbir şeyin üzerine yazmaz, hiçbir şeyi silmez ve çalışmadan sonra değişen dosyayı bırakır.
@Suite struct SyncServerUndoTests {
    /// Bellekte bir sunucu: taşıma hedef doluysa hata atar (rclone `move`'un `requireFree`'si gibi).
    actor Z501uServer: SyncServerMover {
        var files: [String: String]
        init(_ files: [String: String]) { self.files = files }
        func size(at path: String) async throws -> Int64? { files[path].map { Int64($0.utf8.count) } }
        func move(from source: String, to destination: String) async throws {
            guard files[destination] == nil else { throw RemoteFileError.exists(destination) }
            guard let text = files.removeValue(forKey: source) else { throw RemoteFileError.invalidName }
            files[destination] = text
        }
    }

    static let z501uMac = "/Users/z/Belgeler"
    static let z501uServer = "srv:site"

    /// `core/transferred` öğesi, rclone v1.75.2'de ölçülen alanlarla (yükleme: `srcFs` Mac, `dstFs` sunucu klasörü).
    static func z501uItem(_ name: String, size: Int = 3, what: String = "transferring", error: String = "",
                          from: String = z501uMac, to: String = z501uServer, started: String = "t0") -> JSONValue {
        ["name": .string(name), "size": .number(Double(size)), "what": .string(what), "error": .string(error),
         "srcFs": .string(from), "dstFs": .string(to), "group": "job/7", "started_at": .string(started)]
    }

    @Test func serverUndoRecordsOnlyCompleteUploadListsAndOldPairsDecode() throws {
        let items = [Self.z501uItem("a.txt"), Self.z501uItem("alt/b.txt", size: 5), Self.z501uItem("bozuk.txt", error: "io"),
                     Self.z501uItem("c.txt", what: "checking"), Self.z501uItem("../dis.txt"),
                     Self.z501uItem(FolderSync.backupFolderName + "/x.txt"), Self.z501uItem(FolderSync.markerName)]
        #expect(SyncServerUndo.uploads(transferred: items, expected: 5, serverFs: Self.z501uServer) == ["a.txt": 3, "alt/b.txt": 5])
        #expect(SyncServerUndo.uploads(transferred: items, expected: 6, serverFs: Self.z501uServer) == nil,
                "rclone dropped older entries: the list is not trusted")
        #expect(SyncServerUndo.reportedFs(name: "local", root: "/tmp/srv/site") == "/tmp/srv/site", "an alias resolves to its folder")
        #expect(SyncServerUndo.reportedFs(name: "srv", root: "site") == Self.z501uServer)

        let undo = SyncServerUndo(backup: "2026-11-06 10.00.00.000", uploaded: ["a.txt": 3, "alt/b.txt": 5])
        let plan = undo.plan(backupFiles: ["alt/b.txt", "silinen.txt", "../kacak.txt"])
        #expect(plan.setAside == ["a.txt"] && plan.restore == ["alt/b.txt", "silinen.txt"])
        #expect(SyncServerUndo(backup: "../x").backupFolder(remotePath: "site") == nil)
        #expect(undo.backupFolder(remotePath: "site") == "site/" + FolderSync.backupFolderName + "/2026-11-06 10.00.00.000")

        // Eski kayıt (anahtar yok) ve okunamayan değer nil; yeni değer gidip gelir.
        var pair = SyncPair(localPath: "/tmp/z501u", remote: "srv", remotePath: "site", mode: .upload)
        let old = try JSONDecoder().decode(SyncPair.self, from: JSONEncoder().encode(pair))
        #expect(old.lastRunServerUndo == nil)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(pair)) as? [String: Any])
        object["lastRunServerUndo"] = ["backup": 42]
        let unreadable = try JSONDecoder().decode(SyncPair.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(unreadable.lastRunServerUndo == nil && unreadable.remotePath == "site")
        pair.lastRunServerUndo = undo
        #expect(try JSONDecoder().decode(SyncPair.self, from: JSONEncoder().encode(pair)).lastRunServerUndo == undo)
    }

    /// İki yönlü çalışma, rclone v1.75.2'de ölçülen biçimle: yalnızca Mac'ten sunucu klasörüne gidenler yüklemedir; sunucudan
    /// gelenler ve sunucu tarafı taşıması olmayan bağlantıda yedeğe kopyalar sayılır ama kaydedilmez. Uzun çalışmada her okuma
    /// yalnızca son 100'ü gösterir: biriken liste her yüklemeyi bir kez tutar.
    @Test func z501lTwoWayRunsRecordOnlyMacToServerCopiesAcrossPolls() {
        let backup = Self.z501uServer + "/" + FolderSync.backupFolderName + "/2026-11-07 10.00.00.000"
        let run = [Self.z501uItem("from-mac.txt", size: 8),
                   Self.z501uItem("from-server.txt", size: 17, from: Self.z501uServer, to: Self.z501uMac),
                   Self.z501uItem("both.txt", size: 8, from: Self.z501uServer, to: backup), Self.z501uItem("both.txt", size: 17),
                   Self.z501uItem("base.txt", size: 5, what: "moving", from: "", to: ""),
                   Self.z501uItem("x.txt", what: "listing file - Path1", from: "", to: "")]
        #expect(SyncServerUndo.uploads(transferred: run, expected: 4, serverFs: Self.z501uServer) == ["from-mac.txt": 8, "both.txt": 17])
        let unknown = run + [["name": "y.txt", "size": 1, "what": "transferring", "error": ""]]
        #expect(SyncServerUndo.uploads(transferred: unknown, expected: 4, serverFs: Self.z501uServer) == nil, "direction unknown: not trusted")

        // 250 yükleme; her okumada son 100'ü görünür (önceki okumanın yarısı yeniden).
        let all = (0..<250).map { Self.z501uItem("f\($0).txt", started: "t\($0)") }
        var log = SyncTransferLog(job: 7)
        for end in stride(from: 50, through: 250, by: 50) { log.add(Array(all[max(0, end - 100)..<end])) }
        log.add(run.filter { $0["what"]?.string != "transferring" })
        #expect(log.items.count == 250 && !log.overflowed)
        #expect(SyncServerUndo.uploads(transferred: log.items, expected: 250, serverFs: Self.z501uServer)?.count == 250)
        #expect(SyncServerUndo.uploads(transferred: Array(all.suffix(100)), expected: 250, serverFs: Self.z501uServer) == nil,
                "the last list alone is not enough")
    }

    @Test func serverUndoMovesOnlyWithFreeTargetsAndKeepsLaterChanges() async throws {
        let backup = "site/" + FolderSync.backupFolderName + "/2026-11-06 10.00.00.000"
        let aside = "site/" + FolderSync.backupFolderName + "/2026-11-06 11.00.00.000"
        let server = Z501uServer([
            "site/yeni.txt": "new", "site/degisti.txt": "sonra degisti", "site/yerine.txt": "run",
            backup + "/yerine.txt": "eski", backup + "/silinen.txt": "gitti", backup + "/dolu.txt": "eski",
            "site/dolu.txt": "baskasi",
        ])
        let undo = SyncServerUndo(backup: "2026-11-06 10.00.00.000",
                                  uploaded: ["yeni.txt": 3, "degisti.txt": 3, "yerine.txt": 3, "yok.txt": 3, "dolu.txt": 3])
        let plan = undo.plan(backupFiles: ["yerine.txt", "silinen.txt", "dolu.txt"])
        let outcome = await undo.undo(plan, remotePath: "site", setAside: aside, mover: server)
        let files = await server.files
        #expect(outcome == SyncServerUndo.Outcome(setAside: 2, restored: 2, kept: 3, failed: 0), "\(outcome)")
        #expect(files["site/yeni.txt"] == nil && files[aside + "/yeni.txt"] == "new")
        #expect(files["site/yerine.txt"] == "eski" && files[aside + "/yerine.txt"] == "run")
        #expect(files["site/silinen.txt"] == "gitti")
        #expect(files["site/degisti.txt"] == "sonra degisti", "changed after the run: stays")
        #expect(files["site/dolu.txt"] == "baskasi" && files[backup + "/dolu.txt"] == "eski", "never over a name")
        #expect(files.count == 7, "nothing is deleted")
    }
}
