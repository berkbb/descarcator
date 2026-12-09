// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 520 (e), motorsuz model: aria2'nin bildirdiği yol uygulamanın seçtiği klasörün dışındaysa aktarım yolsuz kalır
/// (`AppModel.mappedAria2` → `merge`); eski bir sürümün kaydettiği dış rclone yolu okunmaz; klasöre konan bir bağlantının
/// gösterdiği dosya Çöp Sepeti'ne taşınmaz, açılmaz, işaretlenmez. Dışarıdaki dosya gerçek bir dosyadır ve her sınamadan
/// sonra yerinde olmalıdır. Geçici klasörler; gerçek Çöp Sepeti, Finder ya da uygulama yok.
@Suite @MainActor struct ReportedPathModelTests {
    typealias Setup = TransferHistoryModelTests.Setup

    /// İndirme klasörünün yanında, kullanıcının belgesi (motor bunu gösterir).
    static func userDocument(_ setup: Setup) throws -> URL {
        let documents = setup.downloads.deletingLastPathComponent().appendingPathComponent("Documente", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let thesis = documents.appendingPathComponent("teza.docx")
        try Data("teza".utf8).write(to: thesis)
        return thesis
    }

    /// `aria2.tellStatus` biçiminde bitmiş bir indirme (sayılar metin).
    static func status(_ gid: String, dir: URL, paths: [String], following: String? = nil) -> JSONValue {
        var object: [String: JSONValue] = [
            "gid": .string(gid), "status": "complete", "totalLength": "4", "completedLength": "4", "downloadSpeed": "0",
            "uploadSpeed": "0", "errorCode": "0", "dir": .string(dir.path),
            "files": .array(paths.map { path in
                ["path": .string(path), "length": "4", "completedLength": "4", "selected": "true",
                 "uris": [["uri": "https://example.invalid/teza.docx", "status": "used"]]]
            }),
        ]
        if let following { object["following"] = .string(following) }
        return .object(object)
    }

    /// Bitmemiş görülmüş kayıt (uygulamanın verdiği klasörle), sonra aria2'nin yanıtı eşlenip birleştirilir.
    static func report(_ setup: Setup, _ statuses: [JSONValue], records ids: [TransferID], openWhenDone: Bool = false) async {
        for id in ids {
            var record = TransferRecord(id: id, name: "teza.docx", status: .downloading, source: "https://example.invalid/teza.docx",
                                        directory: setup.downloads.path, sawIncomplete: true)
            record.openWhenDone = openWhenDone
            setup.model.records[id] = record
        }
        let live = Dictionary(uniqueKeysWithValues: setup.model.mappedAria2(statuses).map { ($0.transfer.id, $0.transfer) })
        setup.model.merge(live: live, liveEngines: [.aria2])
        for task in Array(setup.model.quarantineTasks.values) { await task.value }
    }

    /// "Kaldır ve Verileri Çöp Sepeti'ne Taşı" onaylanır; kayıt gidene kadar beklenir.
    static func removeWithTrash(_ setup: Setup, _ id: TransferID) async throws {
        setup.model.requestRemove([id], trashData: true)
        let action = try #require(setup.model.alert?.action)
        action()
        setup.model.alert = nil
        #expect(await setup.waitUntil { setup.model.records[id] == nil })
    }

    @Test func anAria2PathOutsideTheFolderIsNeverUsed() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let model = setup.model
        let thesis = try Self.userDocument(setup)
        var opened: [URL] = []
        var openedFolders: [URL] = []
        model.openDownloaded = { opened.append($0) }
        model.openFolder = { openedFolders.append($0) }
        let claimsDocuments = TransferID(engine: .aria2, native: "2089b05ecca35201")
        let traversal = TransferID(engine: .aria2, native: "2089b05ecca35202")
        let sibling = TransferID(engine: .aria2, native: "2089b05ecca35203")
        let siblingFolder = URL(fileURLWithPath: setup.downloads.path + "2", isDirectory: true)
        let statuses = [
            // aria2 kendi `dir`'ini de değiştirir: kayıttaki klasör uygulamanınkidir.
            Self.status(claimsDocuments.native, dir: thesis.deletingLastPathComponent(), paths: [thesis.path]),
            Self.status(traversal.native, dir: setup.downloads, paths: [setup.downloads.path + "/../Documente/teza.docx"]),
            Self.status(sibling.native, dir: siblingFolder, paths: [siblingFolder.appendingPathComponent("teza.docx").path]),
        ]
        await Self.report(setup, statuses, records: [claimsDocuments, traversal, sibling], openWhenDone: true)

        for id in [claimsDocuments, traversal, sibling] {
            let row = try #require(model.transfer(id))
            #expect(row.status == .completed && row.localPath == nil, "\(id)")
            #expect(model.records[id]?.localPath == nil, "\(id)")
            #expect(model.itemState(of: row) == .notEligible, "\(id)")
        }
        #expect(DownloadQuarantine.value(of: thesis) == nil, "dışarıdaki dosya işaretlenmez")
        #expect(opened.isEmpty, "İndirince aç dışarıdaki dosyayı açmaz")
        let refusals = model.appLog.entries.filter { $0.message == "aria2 reported a path outside the transfer's folder; the app does not use it" }
        #expect(refusals.count == 3 && refusals.allSatisfy { $0.message.contains(thesis.lastPathComponent) == false })

        // Aç (⌘↓) ve Finder'da Göster: dışarıdaki dosya açılmaz; açılan klasör kaydınkidir, aria2'ninki değil.
        model.selection = [claimsDocuments, traversal, sibling]
        #expect(model.copyableDownloads(model.selection).isEmpty)
        model.openSelectionCommand(in: nil, editingText: false)
        model.reveal(claimsDocuments)
        #expect(openedFolders.map(\.path) == [setup.downloads.path] && setup.revealed.isEmpty)

        // Kaldır ve Çöp Sepeti'ne taşı: dışarıdaki dosyaya dokunulmaz.
        for id in [claimsDocuments, traversal, sibling] { try await Self.removeWithTrash(setup, id) }
        #expect(setup.trashed.isEmpty && FileManager.default.fileExists(atPath: thesis.path))
        #expect(opened.isEmpty)
    }

    @Test func legitimatePathsInsideTheFolderKeepWorking() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let model = setup.model
        // aria2 `out` alt yolla ve Metalink'in kaydı henüz olmayan (bağlantının klasörüyle sınırlanan) indirmesi.
        let sub = setup.downloads.appendingPathComponent("alt/a.iso")
        try FileManager.default.createDirectory(at: sub.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("isoo".utf8).write(to: sub)
        let link = TransferID(engine: .aria2, native: "2089b05ecca35210")
        let output = TransferID(engine: .aria2, native: "2089b05ecca35211")
        let follower = TransferID(engine: .aria2, native: "2089b05ecca35212")
        let strayFollower = TransferID(engine: .aria2, native: "2089b05ecca35213")
        model.records[link] = TransferRecord(id: link, name: "list", status: .downloading, directory: setup.downloads.path)
        let thesis = try Self.userDocument(setup)
        let mapped = model.mappedAria2([
            Self.status(output.native, dir: setup.downloads, paths: [sub.path]),
            Self.status(follower.native, dir: setup.downloads, paths: [setup.downloads.appendingPathComponent("Proj/b.txt").path,
                                                                        setup.downloads.appendingPathComponent("Proj/c.txt").path],
                        following: link.native),
            Self.status(strayFollower.native, dir: setup.downloads, paths: [thesis.path], following: link.native),
        ])
        let byID = Dictionary(uniqueKeysWithValues: mapped.map { ($0.transfer.id, $0.transfer) })
        // Kaydı yokken kum havuzu bilgisi de yok: bugünkü davranış (sınırlanmaz).
        #expect(byID[output]?.localPath?.path == sub.path)
        #expect(byID[follower]?.localPath?.path == setup.downloads.appendingPathComponent("Proj").path)
        #expect(byID[strayFollower]?.localPath == nil, "bağlantının klasörünün dışı")

        await Self.report(setup, [Self.status(output.native, dir: setup.downloads, paths: [sub.path])], records: [output])
        let row = try #require(model.transfer(output))
        #expect(model.records[output]?.localPath == sub.path)
        #expect(model.itemState(of: row) == .available(sub.standardizedFileURL))
        #expect(DownloadQuarantine.value(of: sub) != nil, "içerideki indirme işaretlenir")
        try await Self.removeWithTrash(setup, output)
        #expect(setup.trashed == ["a.iso"] && !FileManager.default.fileExists(atPath: sub.path))
    }

    @Test func anRclonePathOutsideTheFolderSavedByAnOlderVersionIsNeverUsed() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let model = setup.model
        let thesis = try Self.userDocument(setup)
        var opened: [URL] = []
        model.openDownloaded = { opened.append($0) }
        // rclone yolu bildirmez (uygulama hedefi kurar); dış yolu yalnızca eski bir sürümün kaydı taşıyabilir.
        let id = TransferID(engine: .rclone, native: "0F0A6C1E-6E1B-4C55-9A0E-2D2C7B1B5201")
        let saved = TransferRecord(id: id, name: "teza.docx", status: .completed, direction: .download, source: "srv:teza.docx",
                                   directory: setup.downloads.path, localPath: thesis.path, totalBytes: 4, sawIncomplete: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let loaded = try decoder.decode(TransferRecord.self, from: encoder.encode(saved))
        #expect(saved.localPath == thesis.path && loaded.localPath == nil)
        model.records[id] = loaded
        model.rebuildTransfers()
        let row = try #require(model.transfer(id))
        #expect(row.localPath == nil && model.itemState(of: row) == .notEligible)
        model.selection = [id]
        #expect(model.copyableDownloads(model.selection).isEmpty)
        try await Self.removeWithTrash(setup, id)
        #expect(setup.trashed.isEmpty && FileManager.default.fileExists(atPath: thesis.path) && opened.isEmpty)
    }

    @Test func aSymlinkPlantedInTheDownloadFolderCannotReachTheOutsideFile() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let model = setup.model
        let thesis = try Self.userDocument(setup)
        var opened: [URL] = []
        var openedFolders: [URL] = []
        model.openDownloaded = { opened.append($0) }
        model.openFolder = { openedFolders.append($0) }
        // aria2 klasöre yazabilir: `x -> Documente` bağını koyar ve `x/teza.docx` bildirir (sözcük denetiminden geçer).
        try FileManager.default.createSymbolicLink(at: setup.downloads.appendingPathComponent("x"),
                                                   withDestinationURL: thesis.deletingLastPathComponent())
        let planted = setup.downloads.appendingPathComponent("x/teza.docx")
        let id = TransferID(engine: .aria2, native: "2089b05ecca35220")
        await Self.report(setup, [Self.status(id.native, dir: setup.downloads, paths: [planted.path])], records: [id], openWhenDone: true)

        #expect(model.records[id]?.localPath == planted.path, "yol sözcük düzeyinde klasörün içindedir")
        let row = try #require(model.transfer(id))
        #expect(model.itemState(of: row) == .notEligible, "açma, Hızlı Bakış, sürükleme ve çıkarma eylem anında çözer")
        #expect(DownloadQuarantine.value(of: thesis) == nil && opened.isEmpty)
        model.selection = [id]
        #expect(model.copyableDownloads(model.selection).isEmpty)
        model.reveal(id)
        #expect(setup.revealed.isEmpty && openedFolders.map(\.path) == [setup.downloads.path])

        // Bağın gösterdiği yerde aria2'nin denetim dosyası da olsa (Çöp Sepeti adayıdır) hiçbir şey taşınmaz.
        try Data("ctl".utf8).write(to: URL(fileURLWithPath: thesis.path + ".aria2"))
        try await Self.removeWithTrash(setup, id)
        #expect(setup.trashed.isEmpty, "\(setup.trashed)")
        #expect(FileManager.default.fileExists(atPath: thesis.path) && FileManager.default.fileExists(atPath: thesis.path + ".aria2"))
        #expect(opened.isEmpty)
    }
}
