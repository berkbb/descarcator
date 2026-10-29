// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 72, motorsuz model: her sonuç (bitti, hata verdi, durduruldu, bitmeden kaldırıldı, Çöp Sepeti'yle ya da
/// onsuz) tek kayıt bırakır; gönderimin durup başlaması, yeniden okunan kayıt ve aynı hatanın yinelenmesi yeni kayıt değildir;
/// geçmiş yeniden açılışta kalır, temizlenir, kapatılabilir; günlükte yol ya da ad yoktur. Geçici klasörler, gerçek
/// Finder ve Çöp Sepeti yok.
@Suite @MainActor struct TransferHistoryModelTests {
    @MainActor final class Setup {
        let model: AppModel
        let settings: AppSettings
        let support: URL
        let downloads: URL
        let suite: String
        let defaults: UserDefaults
        var revealed: [URL] = []
        var trashed: [String] = []

        init() throws {
            suite = "DescarcatorHistory-\(UUID().uuidString)"
            defaults = try #require(UserDefaults(suiteName: suite))
            let root = DownloadTrash.resolved(FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true))
            support = root.appendingPathComponent("support", isDirectory: true)
            downloads = root.appendingPathComponent("downloads", isDirectory: true)
            try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
            settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
            settings.language = .en
            settings.notifyOnFinish = false
            settings.downloadDirectory = downloads
            model = Self.makeModel(settings, support)
            let trash = root.appendingPathComponent("trash", isDirectory: true)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            model.moveToTrash = { [unowned self] url in
                trashed.append(url.lastPathComponent)
                try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent))
            }
            model.revealInFinder = { [unowned self] in revealed.append($0) }
        }

        static func makeModel(_ settings: AppSettings, _ support: URL) -> AppModel {
            AppModel(settings: settings, supportDirectory: support, keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")),
                     appLog: AppLog(directory: nil))
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: support.deletingLastPathComponent())
        }

        /// İndirilmiş gibi bir dosya ve onu bildiren motor aktarımı.
        func transfer(_ engine: EngineKind, _ native: String, name: String, status: TransferStatus, bytes: Int = 2_000,
                      source: String? = nil, error: String? = nil, note: TransferNote? = nil, problem: DiskProblem? = nil) throws -> Transfer {
            let file = downloads.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: file.path) { try Data(repeating: 7, count: bytes).write(to: file) }
            return Transfer(id: TransferID(engine: engine, native: native), name: name, status: status, totalBytes: Int64(bytes),
                            completedBytes: status.isDone ? Int64(bytes) : Int64(bytes / 2), directory: downloads, localPath: file,
                            source: source, errorMessage: error, noteKey: note, diskProblem: problem)
        }

        /// Kayıt bitmemiş görünür, sonra motor `transfer`'ı bildirir (`merge`: bitiş, hata).
        func report(_ transfer: Transfer, fresh: Bool = true) async {
            if fresh || model.records[transfer.id] == nil {
                model.records[transfer.id] = TransferRecord(
                    id: transfer.id, name: transfer.name, status: .downloading, source: transfer.source, directory: downloads.path,
                    localPath: transfer.localPath?.path, totalBytes: transfer.totalBytes, addedAt: Date(timeIntervalSince1970: 1_792_900_000),
                    sawIncomplete: true)
            }
            model.merge(live: [transfer.id: transfer], liveEngines: [transfer.engine])
            for task in Array(model.quarantineTasks.values) { await task.value }
        }

        func entries(_ id: TransferID) -> [TransferHistoryEntry] { model.transferHistory.filter { $0.transferID == id.description } }

        /// Kaldırma ve durdurma arka planda biter (motordan bırakma, Çöp Sepeti).
        func waitUntil(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<200 {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(25))
            }
            return condition()
        }
    }

    @Test func eachOutcomeLeavesExactlyOneEntry() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let model = setup.model

        // Bitti: bir kez (sonraki yenilemeler ve yeniden okunan kayıt yeni kayıt yazmaz).
        let iso = try setup.transfer(.aria2, "g1", name: "ubuntu.iso", status: .completed, bytes: 4_096,
                                     source: "https://user:pw@releases.example.org:8443/ubuntu.iso?sig=abc")
        await setup.report(iso)
        await setup.report(iso, fresh: false)
        let saved = try JSONDecoder().decode(TransferRecord.self, from: JSONEncoder().encode(try #require(model.records[iso.id])))
        model.records[iso.id] = saved
        model.records[iso.id]?.status = .downloading
        model.records[iso.id]?.finishedAt = nil
        await setup.report(iso, fresh: false)
        let finished = setup.entries(iso.id)
        try #require(finished.count == 1)
        #expect(finished[0].result == .completed && finished[0].kind == .link && finished[0].size == 4_096)
        #expect(finished[0].host == "releases.example.org" && finished[0].path == iso.localPath?.path && finished[0].folder == setup.downloads.path)

        // Torrent: indirme kısmı bitince bir kez; gönderimi durdurup yeniden başlatmak yeni kayıt değildir.
        let torrent = try setup.transfer(.transmission, "aa11", name: "Paket", status: .seeding, bytes: 3_000, source: "magnet:?xt=urn:btih:aa11&tr=x")
        await setup.report(torrent)
        var stopped = torrent
        stopped.status = .completed
        await setup.report(stopped, fresh: false)
        await setup.report(torrent, fresh: false)
        stopped.status = .paused
        await setup.report(stopped, fresh: false)
        await setup.report(torrent, fresh: false)
        #expect(setup.entries(torrent.id).map(\.result) == [.completed])
        #expect(setup.entries(torrent.id).first?.host == nil && setup.entries(torrent.id).first?.kind == .torrent)

        // Hata verdi: türüyle; aynı çalışma sonra biterse aynı kayıt güncellenir.
        let broken = try setup.transfer(.transmission, "bb22", name: "kirik", status: .failed, error: "No space left on device")
        await setup.report(broken)
        #expect(setup.entries(broken.id).map(\.result) == [.failed] && setup.entries(broken.id).first?.failure == .diskFull)
        await setup.report(try setup.transfer(.transmission, "bb22", name: "kirik", status: .seeding), fresh: false)
        #expect(setup.entries(broken.id).map(\.result) == [.completed] && setup.entries(broken.id).first?.failure == nil)

        // Özeti uymayan dosya (madde 69): türü saklanır, yol saklanmaz.
        let mismatch = try setup.transfer(.aria2, "g2", name: "kit.pdf", status: .failed, source: "http://127.0.0.1:9/kit.pdf", note: .checksumMismatch)
        await setup.report(mismatch)
        #expect(setup.entries(mismatch.id).map(\.failure) == [.checksumMismatch] && setup.entries(mismatch.id).first?.path == nil)
        // aria2'nin disk sorunu koddadır (iletide değil).
        let full = try setup.transfer(.aria2, "g3", name: "dolu.bin", status: .failed, error: "Download aborted.", problem: .writeFailed)
        await setup.report(full)
        #expect(setup.entries(full.id).map(\.failure) == [.diskWrite])

        // Biten aktarım listeden kaldırılınca kaydı "kaldırıldı" olur; yeni kayıt yazılmaz, dosyaya dokunulmaz.
        model.requestRemoveFromList([iso.id])
        #expect(await setup.waitUntil { model.records[iso.id] == nil })
        #expect(setup.entries(iso.id).count == 1 && setup.entries(iso.id).first?.removedAt != nil && setup.entries(iso.id).first?.dataTrashed == false)
        #expect(FileManager.default.fileExists(atPath: try #require(iso.localPath).path))

        // Bitmemiş aktarım, verisiyle Çöp Sepeti'ne: "bitmeden kaldırıldı" ve Çöp Sepeti işareti.
        let partial = try setup.transfer(.aria2, "g4", name: "yarim.mkv", status: .paused)
        await setup.report(partial)
        #expect(setup.entries(partial.id).isEmpty, "duraklatılmak bir sonuç değildir")
        model.requestRemove([partial.id], trashData: true)
        let trashAction = try #require(model.alert?.action)
        trashAction()
        #expect(await setup.waitUntil { model.records[partial.id] == nil })
        let removed = setup.entries(partial.id)
        #expect(removed.map(\.result) == [.removed] && removed.first?.dataTrashed == true && removed.first?.path == nil)
        #expect(setup.trashed == ["yarim.mkv"])

        // Durduruldu, sonra listeden kaldırıldı: tek kayıt.
        let active = try setup.transfer(.aria2, "g5", name: "iptal.zip", status: .downloading)
        await setup.report(active)
        model.requestStop([active.id])
        let stopAction = try #require(model.alert?.action)
        stopAction()
        #expect(await setup.waitUntil { setup.entries(active.id).count == 1 })
        #expect(setup.entries(active.id).first?.result == .stopped)
        model.requestRemoveFromList([active.id])
        #expect(await setup.waitUntil { model.records[active.id] == nil })
        #expect(setup.entries(active.id).count == 1 && setup.entries(active.id).first?.removedAt != nil)

        // Günlükte geçmişin adı, yolu ya da sunucusu yoktur.
        model.removeTransferHistoryEntries([try #require(setup.entries(full.id).first?.id)])
        #expect(setup.entries(full.id).isEmpty)
        model.clearTransferHistory()
        #expect(model.transferHistory.isEmpty)
        let historyLines = model.appLog.entries.filter { $0.message.contains("history") }
        #expect(historyLines.map(\.message) == ["Transfer history: 1 entry(ies) removed", "Transfer history cleared: 6 entry(ies)"])
        #expect(historyLines.allSatisfy { $0.detail == nil })
        #expect(FileManager.default.fileExists(atPath: try #require(iso.localPath).path), "temizlemek dosyaya dokunmaz")
        #expect(setup.revealed.isEmpty)
    }

    @Test func historySurvivesARelaunchIsSavedPrivatelyAndCanBeTurnedOff() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let model = setup.model
        let file = try setup.transfer(.aria2, "g1", name: "rapor.pdf", status: .completed, source: "https://a.example/rapor.pdf")
        await setup.report(file)
        #expect(model.historyDirty)
        model.saveHistory()
        #expect(!model.historyDirty)
        let url = setup.support.appendingPathComponent("history.json")
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(setup.defaults.dictionaryRepresentation().keys.allSatisfy { !$0.lowercased().contains("historyentries") })
        #expect(setup.defaults.object(forKey: "keepTransferHistory") == nil, "açık varsayılandır; kayıtlar UserDefaults'ta değil")

        // Yeniden açılış: aynı kayıt, aynı kimlik.
        let reopened = Setup.makeModel(setup.settings, setup.support)
        reopened.loadHistory()
        #expect(reopened.transferHistory == model.transferHistory)

        // Finder'da Göster yalnızca dosya yerindeyken.
        let entry = try #require(model.transferHistory.first)
        #expect(model.revealTransferHistoryEntry(entry))
        #expect(setup.revealed == [try #require(file.localPath)])
        try FileManager.default.removeItem(at: try #require(file.localPath))
        #expect(!model.revealTransferHistoryEntry(entry) && setup.revealed.count == 1)

        // Kapalıyken hiçbir şey yazılmaz; var olan geçmiş görülür ve temizlenir.
        setup.settings.keepTransferHistory = false
        await setup.report(try setup.transfer(.aria2, "g2", name: "ikinci.pdf", status: .completed))
        await setup.report(try setup.transfer(.aria2, "g3", name: "ucuncu.pdf", status: .failed, error: "x"))
        model.requestRemoveFromList([TransferID(engine: .aria2, native: "g2")])
        #expect(await setup.waitUntil { model.records[TransferID(engine: .aria2, native: "g2")] == nil })
        #expect(model.transferHistory.count == 1)
        model.clearTransferHistory()
        #expect(model.transferHistory.isEmpty)
        let empty = Setup.makeModel(setup.settings, setup.support)
        empty.loadHistory()
        #expect(empty.transferHistory.isEmpty)
    }

    @Test func retryKeepsOneEntryAndActiveTimeIsMeasuredBetweenRefreshes() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let model = setup.model
        // Hata verdi; Yeniden Dene aria2'de yeni bir kimlik verir, kayıt yeni kimlikle biter.
        let failed = try setup.transfer(.aria2, "old", name: "film.mkv", status: .failed, error: "timeout")
        await setup.report(failed)
        let newID = TransferID(engine: .aria2, native: "new")
        model.rekeyHistory(from: failed.id, to: newID)
        model.records[failed.id] = nil
        var retried = try setup.transfer(.aria2, "new", name: "film.mkv", status: .completed)
        retried.id = newID
        await setup.report(retried)
        #expect(model.transferHistory.map(\.result) == [.completed] && model.transferHistory.first?.transferID == newID.description)

        // Veri taşıma süresi: indirirken geçen yenileme aralıkları (30 sn'den uzun boşluklar sayılmaz).
        let id = TransferID(engine: .aria2, native: "busy")
        model.records[id] = TransferRecord(id: id, name: "busy.bin", status: .downloading, totalBytes: 10_000)
        let paused = TransferID(engine: .aria2, native: "rest")
        model.records[paused] = TransferRecord(id: paused, name: "rest.bin", status: .paused)
        model.rebuildTransfers()
        let start = Date(timeIntervalSince1970: 1_792_900_000)
        model.creditActiveTime(now: start)
        model.creditActiveTime(now: start.addingTimeInterval(2))
        model.creditActiveTime(now: start.addingTimeInterval(3.5))
        model.creditActiveTime(now: start.addingTimeInterval(200))
        model.creditActiveTime(now: start.addingTimeInterval(201))
        #expect(model.records[id]?.activeSeconds == 4.5)
        #expect(model.records[paused]?.activeSeconds == 0)
        model.records[id]?.completedBytes = 9_000
        model.records[id]?.status = .stopped
        model.recordHistory(try #require(model.records[id]), result: .stopped)
        let stopped = try #require(model.transferHistory.last)
        #expect(stopped.activeSeconds == 4.5 && stopped.duration == 4.5 && stopped.averageSpeed == 2_000)
    }

    @Test func theCapDropsTheOldestAndACorruptFileIsSetAside() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let model = setup.model
        model.historyCapacity = 3
        for index in 0..<5 {
            await setup.report(try setup.transfer(.aria2, "c\(index)", name: "file\(index).bin", status: .completed))
        }
        #expect(model.transferHistory.map(\.name) == ["file2.bin", "file3.bin", "file4.bin"])
        #expect(model.appLog.entries.filter { $0.message.hasPrefix("Transfer history reached its limit") }.count == 1, "günlüğe bir kez")

        try FileManager.default.createDirectory(at: setup.support, withIntermediateDirectories: true)
        let url = setup.support.appendingPathComponent("history.json")
        try Data("{ bozuk".utf8).write(to: url)
        let reopened = Setup.makeModel(setup.settings, setup.support)
        reopened.loadHistory()
        #expect(reopened.transferHistory.isEmpty)
        let aside = try FileManager.default.contentsOfDirectory(atPath: setup.support.path).filter { $0.hasPrefix("history.json.corrupt-") }
        #expect(aside.count == 1)
        #expect(reopened.toast?.message == setup.settings.t(.transferHistoryFileSetAside, try #require(aside.first)))
        #expect(reopened.appLog.entries.contains { $0.message == "Transfer history could not be read; the file was set aside and a new history was started" })
    }

    /// 10 000 kayıtlık geçmişte süzme ve sıralama (pencerenin her çiziminde yapılır) kısa sürer.
    @Test func filteringAndSortingTenThousandEntriesIsFast() {
        let entries = (0..<TransferHistory.capacity).map { index in
            TransferHistoryEntry(transferID: "aria2:\(index)", name: "İndirme \(index) " + String(repeating: "uzun ad ", count: 12), kind: .link,
                                 result: [.completed, .failed, .stopped, .removed, HistoryResult(rawValue: "future")][index % 5],
                                 totalBytes: Int64(index), completedBytes: Int64(index), startedAt: Date(timeIntervalSince1970: 1_792_000_000),
                                 endedAt: Date(timeIntervalSince1970: 1_792_000_000 + Double(index * 7 % 10_000)), host: "h\(index % 9).example")
        }
        let started = Date()
        let orders: [[KeyPathComparator<TransferHistoryEntry>]] = [
            [KeyPathComparator(\.endedAt, order: .reverse)], [KeyPathComparator(\.sortName)], [KeyPathComparator(\.size, order: .reverse)],
            [KeyPathComparator(\.duration)], [KeyPathComparator(\.sortSpeed)], [KeyPathComparator(\.sortHost)], [KeyPathComparator(\.sortResult)],
        ]
        for order in orders {
            #expect(TransferHistoryView.visibleEntries(entries, query: "", filter: .all, sortOrder: order).count == 10_000)
        }
        #expect(TransferHistoryView.visibleEntries(entries, query: "h3.example", filter: .all, sortOrder: orders[0]).count == 1_111)
        #expect(TransferHistoryView.visibleEntries(entries, query: "", filter: .failed, sortOrder: orders[0]).count == 2_000)
        #expect(TransferHistoryView.visibleEntries(entries, query: "  ", filter: .removed, sortOrder: orders[0]).count == 2_000)
        #expect(TransferHistoryView.visibleEntries(entries, query: "yok böyle bir ad", filter: .all, sortOrder: orders[0]).isEmpty)
        let sorted = TransferHistoryView.visibleEntries(entries, query: "", filter: .all, sortOrder: orders[0])
        #expect(zip(sorted, sorted.dropFirst()).allSatisfy { $0.endedAt >= $1.endedAt })
        #expect(Date().timeIntervalSince(started) < 3, "\(Date().timeIntervalSince(started)) s")
    }
}
