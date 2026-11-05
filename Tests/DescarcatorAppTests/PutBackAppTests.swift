// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 454, motorsuz model: "Kaldır ve Verileri Çöp Sepeti'ne Taşı" her öğenin Çöp Sepeti'nde düştüğü yeri geçmişe
/// yazar ve Geri Al düğmeli balon gösterir; Geri Al öğeleri (yarım dosyasıyla) yerine koyar; Aktarım Geçmişi'nden Geri
/// Koy dolu yere "ad 2" ile koyar ve kaydın yolunu günceller; Çöp Sepeti'nde olmayan öğe için Geri Koy sunulmaz.
/// Gerçek Çöp Sepeti yok: `trashItem` geçici bir klasöre taşır.
@Suite @MainActor struct PutBackModelTests {
    typealias Setup = TransferHistoryModelTests.Setup

    static func prepare() throws -> (Setup, URL) {
        let setup = try Setup()
        let trash = setup.support.deletingLastPathComponent().appendingPathComponent("trash", isDirectory: true)
        setup.model.trashItem = { url in
            let target = UniqueName.available(for: url.lastPathComponent, in: trash)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
        return (setup, trash)
    }

    static func remove(_ setup: Setup, _ id: TransferID) async throws {
        setup.model.requestRemove([id], trashData: true)
        let action = try #require(setup.model.alert?.action)
        action()
        setup.model.alert = nil
        #expect(await setup.waitUntil { setup.model.records[id] == nil && setup.entries(id).first?.trashedItems != nil })
    }

    @Test func removingWithTrashOffersUndoThatPutsTheDataBack() async throws {
        let (setup, _) = try Self.prepare()
        defer { setup.cleanUp() }
        let model = setup.model
        let partial = try setup.transfer(.aria2, "p1", name: "yarim.mkv", status: .paused)
        let path = try #require(partial.localPath).path
        try Data("ctl".utf8).write(to: URL(fileURLWithPath: path + ".aria2"))
        await setup.report(partial)
        try await Self.remove(setup, partial.id)

        let toast = try #require(model.toast)
        #expect(toast.message == "“yarim.mkv” was moved to the Trash" && toast.putBack.map(\.original) == [path, path + ".aria2"])
        let entry = try #require(setup.entries(partial.id).first)
        #expect(entry.result == .removed && entry.dataTrashed && entry.trashedItems == toast.putBack && model.canPutBack(entry))
        #expect(!FileManager.default.fileExists(atPath: path) && !FileManager.default.fileExists(atPath: path + ".aria2"))

        model.undoTrash(toast)
        #expect(FileManager.default.fileExists(atPath: path) && FileManager.default.fileExists(atPath: path + ".aria2"))
        #expect(model.toast?.message == "“yarim.mkv” was put back" && model.toast?.putBack.isEmpty == true)
        #expect(model.toast?.revealURL?.path == path)
        let after = try #require(setup.entries(partial.id).first)
        #expect(after.trashedItems == nil && !after.dataTrashed && !model.canPutBack(after))
        #expect(model.historyStore.load().entries.first { $0.transferID == partial.id.description }?.trashedItems == nil, "saved at once")
        #expect(model.appLog.entries.contains { $0.message == "Put Back: 2 item(s) put back (0 under a new name), 0 no longer in the Trash, 0 could not be put back" })
        let putBackLines = model.appLog.entries.filter { $0.message.hasPrefix("Put Back") }
        #expect(putBackLines.count == 1 && putBackLines.allSatisfy { $0.detail == nil })
        #expect(!model.appLog.entries.contains { $0.message.contains("yarim") }, "summaries carry no names")
    }

    @Test func historyPutBackNeverOverwritesAndAMissingTrashItemHidesIt() async throws {
        let (setup, trash) = try Self.prepare()
        defer { setup.cleanUp() }
        let model = setup.model
        let report = try setup.transfer(.aria2, "c1", name: "rapor.pdf", status: .completed)
        let path = try #require(report.localPath).path
        await setup.report(report)
        try await Self.remove(setup, report.id)
        let entry = try #require(setup.entries(report.id).first)
        #expect(entry.result == .completed && entry.path == path && model.canPutBack(entry))

        // Dolu yere: kullanıcının yeni dosyası kalır, veri "rapor 2.pdf" olur; kaydın yolu yeni adı alır.
        try Data("new".utf8).write(to: URL(fileURLWithPath: path))
        let result = model.putBackTransferHistoryEntries([entry.id])
        let renamed = setup.downloads.appendingPathComponent("rapor 2.pdf").path
        #expect(result.succeeded && result.message == "“rapor.pdf” was already there; it was put back as “rapor 2.pdf”")
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "new")
        #expect(try FileManager.default.attributesOfItem(atPath: renamed)[.size] as? Int == 2_000)
        #expect(setup.entries(report.id).first?.path == renamed && setup.entries(report.id).first?.trashedItems == nil)

        // Çöp Sepeti boşaltıldı: Geri Koy sunulmaz; denenirse kayıt dokunulmadan kalır.
        let other = try setup.transfer(.aria2, "c2", name: "liste.csv", status: .completed)
        await setup.report(other)
        try await Self.remove(setup, other.id)
        let gone = try #require(setup.entries(other.id).first)
        for item in gone.trashedItems ?? [] { try FileManager.default.removeItem(atPath: item.trashed) }
        #expect(!model.canPutBack(gone))
        let missing = model.putBackTransferHistoryEntries([gone.id])
        #expect(!missing.succeeded && missing.message == "Items no longer in the Trash: 1")
        #expect(setup.entries(other.id).first == gone)
        #expect(!FileManager.default.fileExists(atPath: try #require(other.localPath).path))
        #expect(FileManager.default.fileExists(atPath: trash.path), "the fake Trash folder is the only Trash used")
    }
}
