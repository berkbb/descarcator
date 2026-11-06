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

    static func z501uItem(_ name: String, size: Int = 3, what: String = "transferring", error: String = "") -> JSONValue {
        ["name": .string(name), "size": .number(Double(size)), "what": .string(what), "error": .string(error)]
    }

    @Test func serverUndoRecordsOnlyCompleteUploadListsAndOldPairsDecode() throws {
        let items = [Self.z501uItem("a.txt"), Self.z501uItem("alt/b.txt", size: 5), Self.z501uItem("bozuk.txt", error: "io"),
                     Self.z501uItem("c.txt", what: "checking"), Self.z501uItem("../dis.txt"),
                     Self.z501uItem(FolderSync.backupFolderName + "/x.txt"), Self.z501uItem(FolderSync.markerName)]
        #expect(SyncServerUndo.uploads(transferred: items, expected: 2) == ["a.txt": 3, "alt/b.txt": 5])
        #expect(SyncServerUndo.uploads(transferred: items, expected: 3) == nil, "rclone dropped older entries: the list is not trusted")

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
