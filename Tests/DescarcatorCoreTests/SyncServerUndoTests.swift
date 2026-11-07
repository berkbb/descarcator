// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 501: Son Çalışmayı Sunucuda Geri Al. Kayıt yalnızca tam bir yükleme listesinden yazılır, eski çift kayıtları
/// çözülür; geri alma hiçbir şeyin üzerine yazmaz, hiçbir şeyi silmez ve çalışmadan sonra değişen dosyayı bırakır.
@Suite struct SyncServerUndoTests {
    /// Bellekte bir sunucu: taşıma hedef doluysa hata atar (rclone `move`'un `requireFree`'si gibi).
    /// Klasörler dosyalarının yollarından ve `folders`'taki boş klasörlerden çıkar; `refusesFolders`: klasör taşıması hata atar.
    actor Z501uServer: SyncServerMover {
        var files: [String: String]
        var folders: Set<String>
        let refusesFolders: Bool
        init(_ files: [String: String], folders: Set<String> = [], refusesFolders: Bool = false) {
            self.files = files
            self.folders = folders
            self.refusesFolders = refusesFolders
        }
        func isFolder(_ path: String) -> Bool {
            folders.contains(path) || (files.keys.map { $0 } + folders).contains { $0.hasPrefix(path + "/") }
        }
        func size(at path: String) async throws -> Int64? {
            if let text = files[path] { return Int64(text.utf8.count) }
            return isFolder(path) ? -2 : nil
        }
        func move(from source: String, to destination: String) async throws {
            guard files[destination] == nil, !isFolder(destination) else { throw RemoteFileError.exists(destination) }
            guard let text = files.removeValue(forKey: source) else { throw RemoteFileError.invalidName }
            files[destination] = text
        }
        func files(under folder: String) async throws -> [String: Int64] {
            guard isFolder(folder) else { throw RemoteFileError.invalidName }
            return Dictionary(uniqueKeysWithValues: files.filter { $0.key.hasPrefix(folder + "/") }
                .map { (String($0.key.dropFirst(folder.count + 1)), Int64($0.value.utf8.count)) })
        }
        func moveFolder(from source: String, to destination: String) async throws {
            guard !refusesFolders else { throw RemoteFileError.invalidName }
            guard files[destination] == nil, !isFolder(destination) else { throw RemoteFileError.exists(destination) }
            for (path, text) in files where path.hasPrefix(source + "/") {
                files[path] = nil
                files[destination + path.dropFirst(source.count)] = text
            }
            for path in folders where path == source || path.hasPrefix(source + "/") {
                folders.remove(path)
                folders.insert(destination + path.dropFirst(source.count))
            }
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

    /// Çalışmanın oluşturduğu klasör (yalnızca değişmemiş yüklemeleri ve boş bir alt klasörü var) bütün olarak kenara konur;
    /// başka dosyası olan ve geri yüklenen dosyanın klasörü (çalışmadan önce vardı) kalır; klasör taşınamazsa dosyaları kenara
    /// konur, boş kalan klasör yerinde kalır ve sayılır. Hiçbir şey silinmez.
    @Test func z702CreatedFoldersAreSetAsideWholeOnlyWhenTheyHoldOnlyTheRunsUploads() async throws {
        let backup = "site/" + FolderSync.backupFolderName + "/2026-11-07 10.00.00.000"
        let aside = "site/" + FolderSync.backupFolderName + "/2026-11-07 11.00.00.000"
        let uploads: [String: Int64] = ["yeni/a.txt": 3, "yeni/alt/b.txt": 3, "karisik/c.txt": 3, "eski/d.txt": 3, "eski/e.txt": 3]
        // Çalışmadan önce sunucuda yalnızca "eski" vardı (kanıt).
        let undo = SyncServerUndo(backup: "2026-11-07 10.00.00.000", uploaded: uploads,
                                  newFolders: SyncServerUndo.newFolders(uploaded: uploads.keys, existing: ["eski"]))
        #expect(undo.newFolders == ["karisik", "yeni", "yeni/alt"])
        let plan = undo.plan(backupFiles: ["eski/e.txt"])
        #expect(SyncServerUndo.createdFolders(plan) == ["karisik", "yeni", "yeni/alt"], "eski held a file before the run")
        let start: [String: String] = [
            "site/yeni/a.txt": "aaa", "site/yeni/alt/b.txt": "bbb", "site/karisik/c.txt": "ccc", "site/karisik/baska.txt": "kullanici",
            "site/eski/d.txt": "ddd", "site/eski/e.txt": "run", backup + "/eski/e.txt": "eski",
        ]
        let server = Z501uServer(start, folders: ["site/yeni/bos"])
        let outcome = await undo.undo(plan, remotePath: "site", setAside: aside, mover: server)
        #expect(outcome == SyncServerUndo.Outcome(setAside: 5, restored: 1, kept: 0, failed: 0, foldersSetAside: 1, foldersKept: 0), "\(outcome)")
        let files = await server.files
        let folders = await server.folders
        #expect(files[aside + "/yeni/a.txt"] == "aaa" && files[aside + "/yeni/alt/b.txt"] == "bbb")
        #expect(folders == [aside + "/yeni/bos"], "the run's empty sub-folder goes with it")
        let stillThere = await server.isFolder("site/yeni")
        #expect(!stillThere, "the created folder is no longer in the server folder")
        #expect(files["site/karisik/baska.txt"] == "kullanici" && files[aside + "/karisik/c.txt"] == "ccc")
        #expect(files["site/eski/e.txt"] == "eski" && files[aside + "/eski/e.txt"] == "run" && files[aside + "/eski/d.txt"] == "ddd")
        #expect(files.count == start.count, "nothing is deleted")

        // Klasör taşınamıyor: dosyalar tek tek kenara konur, boş kalan klasör yerinde kalır ve sayılır.
        let stuck = Z501uServer(start, folders: ["site/yeni/bos"], refusesFolders: true)
        let left = await undo.undo(plan, remotePath: "site", setAside: aside, mover: stuck)
        #expect(left == SyncServerUndo.Outcome(setAside: 5, restored: 1, kept: 0, failed: 0, foldersSetAside: 0, foldersKept: 1), "\(left)")
        let emptyLeft = await stuck.isFolder("site/yeni/bos")
        let stuckFiles = await stuck.files
        #expect(emptyLeft && stuckFiles.count == start.count)
    }

    /// Madde 501 (2026-11-07): çalışmadan önce boş olan sunucu klasörü, yüklemelerin kenara konmasından sonra yerinde kalır.
    /// Kanıt varken (çalışmadan önceki klasör listesinde vardı) sayılmaz; kanıt yoksa (eski kayıt) hiçbir klasör taşınmaz,
    /// boş kalan klasör sayılır. Hiçbir şey silinmez.
    @Test func z803AFolderThatWasEmptyBeforeTheRunStays() async throws {
        let aside = "site/" + FolderSync.backupFolderName + "/2026-11-07 12.00.00.000"
        let uploads: [String: Int64] = ["bos/a.txt": 3, "yeni/b.txt": 3]
        let start: [String: String] = ["site/bos/a.txt": "aaa", "site/yeni/b.txt": "bbb"]
        let proven = SyncServerUndo(backup: "2026-11-07 11.00.00.000", uploaded: uploads,
                                    newFolders: SyncServerUndo.newFolders(uploaded: uploads.keys, existing: ["bos", "baska"]))
        #expect(proven.newFolders == ["yeni"])
        let plan = proven.plan(backupFiles: [])
        // Gerçek sunucuda klasör, dosyaları taşınınca da kalır (sahte sunucuda `folders`).
        let server = Z501uServer(start, folders: ["site/bos"])
        let outcome = await proven.undo(plan, remotePath: "site", setAside: aside, mover: server)
        #expect(outcome == SyncServerUndo.Outcome(setAside: 2, restored: 0, kept: 0, failed: 0, foldersSetAside: 1, foldersKept: 0), "\(outcome)")
        let files = await server.files
        #expect(files[aside + "/bos/a.txt"] == "aaa" && files[aside + "/yeni/b.txt"] == "bbb")
        let emptyStays = await server.isFolder("site/bos")
        let createdGone = await server.isFolder("site/yeni")
        #expect(emptyStays && !createdGone, "the folder that was there before the run stays")

        // Kanıt yok (eski kayıt): klasör taşınmaz, dosyalar tek tek kenara konur, boş kalan iki klasör sayılır.
        let old = SyncServerUndo(backup: "2026-11-07 11.00.00.000", uploaded: uploads)
        let unproven = Z501uServer(start, folders: ["site/bos", "site/yeni"])
        let left = await old.undo(old.plan(backupFiles: []), remotePath: "site", setAside: aside, mover: unproven)
        #expect(left == SyncServerUndo.Outcome(setAside: 2, restored: 0, kept: 0, failed: 0, foldersSetAside: 0, foldersKept: 2), "\(left)")
        let bosStays = await unproven.isFolder("site/bos")
        let yeniStays = await unproven.isFolder("site/yeni")
        #expect(bosStays && yeniStays)
        let oldFiles = await unproven.files
        #expect(oldFiles.count == start.count, "nothing is deleted")

        // Eski kayıt çözülür; yeni alan yazılır ve okunur.
        let decoded = try JSONDecoder().decode(SyncServerUndo.self, from: Data(#"{"backup":"2026-11-07 11.00.00.000"}"#.utf8))
        #expect(decoded.newFolders == nil)
        #expect(try JSONDecoder().decode(SyncServerUndo.self, from: JSONEncoder().encode(proven)) == proven)
    }
}
