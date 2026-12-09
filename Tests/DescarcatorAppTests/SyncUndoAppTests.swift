// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 455: Son Çalışmayı Geri Al. Sayı onaydan önce gösterilir; onaylanınca yalnızca son çalışmanın eklediği öğeler
/// sahte Çöp Sepeti'ne taşınır (kullanıcının Çöp Sepeti'ne dokunulmaz) ve geri alma bir daha sunulmaz.
extension AppModelTests {
    @Test func undoLastRunShowsTheCountFirstAndTrashesOnlyWhatTheRunAdded() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let trash = FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = { try trash.move($0) }
        let local = fixture.root.appendingPathComponent("Site", isDirectory: true)
        try Self.write("önceden vardı", to: local.appendingPathComponent("eski.txt"))
        let before = LocalFolderSnapshot.take(local)
        let start = Date()
        try Self.write("sunucudan", to: local.appendingPathComponent("yeni.txt"), modified: Date(timeIntervalSinceNow: -86_400))
        try Self.write("sunucudan", to: local.appendingPathComponent("alt/derin.txt"))
        let undo = try #require(SyncRunUndo.capture(before: before, after: LocalFolderSnapshot.take(local), start: start, end: Date(),
                                                    received: ["yeni.txt", "alt/derin.txt"]))

        var pair = SyncPair(localPath: local.path, remote: "srv", remotePath: "www", mode: .download, confirmed: true, lastRun: start)
        let upload = SyncPair(localPath: local.path, remote: "srv", remotePath: "yukle", mode: .upload, confirmed: true, lastRun: start)
        pair.lastRunUndo = undo
        model.syncPairs = [pair, upload]
        #expect(model.canUndoLastSyncRun(pair))
        #expect(!model.canUndoLastSyncRun(upload), "a run without a recorded window is not offered")

        model.requestUndoLastSyncRun(pair.id)
        #expect(await waitUntil(model) { model.alert != nil }, "the plan is made off the main thread")
        let alert = try #require(model.alert)
        #expect(alert.title == fixture.settings.t(.syncUndoTitle))
        #expect(alert.message == fixture.settings.t(.syncUndoMessageDownload, 3))
        #expect(alert.actionTitle == fixture.settings.t(.syncTrashButton) && alert.isDestructive)
        #expect(trash.items.isEmpty, "nothing moves before the confirmation")
        let confirm = try #require(alert.action)
        model.alert = nil
        confirm()

        #expect(await waitUntil(model) { model.toast?.message == fixture.settings.t(.syncUndoDone, 3) }, "the undo runs off the main thread")
        #expect(trash.items.map(\.lastPathComponent).sorted() == ["alt", "derin.txt", "yeni.txt"])
        #expect(Self.files(local) == ["eski.txt"])
        #expect(model.toast?.message == fixture.settings.t(.syncUndoDone, 3))
        let stored = try #require(model.syncPair(pair.id))
        #expect(stored.lastRunUndo == nil && !model.canUndoLastSyncRun(stored))
        #expect(model.syncPairStore.load().first { $0.id == pair.id }?.lastRunUndo == nil, "offered once, also after a relaunch")
        model.requestUndoLastSyncRun(pair.id)
        #expect(model.alert == nil)
    }

    /// Madde 488: geri almadan sonra çalışmanın değiştirdiği ve kaldırdığı dosyalar onun yedeğinden geri yüklenir
    /// (çalışmanın yazdığı sürüm fixture'ın sahte Çöp Sepeti'ne); geri yüklenenler bugünün tarihini alır (madde 494).
    @Test func undoLastRunOffersToPutBackWhatTheRunReplacedFromItsBackup() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let local = fixture.root.appendingPathComponent("Site", isDirectory: true)
        let start = Date()
        try Self.write("sunucudan", to: local.appendingPathComponent("a.txt"))
        try Self.write("sunucudan", to: local.appendingPathComponent("yeni.txt"))
        var pair = SyncPair(localPath: local.path, remote: "srv", remotePath: "www", mode: .twoWay, confirmed: true, lastRun: start)
        let stamp = FolderSync.stamp(start)
        let backup = model.syncBackups(pair.id).appendingPathComponent(stamp, isDirectory: true)
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try Self.write("önceki a", to: backup.appendingPathComponent("a.txt"), modified: old)
        try Self.write("silinen b", to: backup.appendingPathComponent("klasor/b.txt"), modified: old)
        pair.lastRunUndo = SyncRunUndo(start: start, end: Date(), files: ["yeni.txt"], backup: stamp)
        model.syncPairs = [pair]

        model.requestUndoLastSyncRun(pair.id)
        #expect(await waitUntil(model) { model.alert != nil })
        let confirm = try #require(model.alert?.action)
        model.alert = nil
        confirm()
        #expect(await waitUntil(model) { model.alert?.title == fixture.settings.t(.syncUndoPutBackTitle) })
        let question = try #require(model.alert)
        #expect(question.message == fixture.settings.t(.syncUndoPutBackMessage, 2) && !question.isDestructive)
        #expect(model.toast?.message == fixture.settings.t(.syncUndoDone, 1) && Self.files(local) == ["a.txt"])
        #expect(try String(contentsOf: local.appendingPathComponent("a.txt"), encoding: .utf8) == "sunucudan", "nothing before the answer")

        let putBack = try #require(question.action)
        model.alert = nil
        putBack()
        #expect(await waitUntil(model) { model.toast?.message == fixture.settings.t(.syncUndoPutBackDone, 2) })
        #expect(try String(contentsOf: local.appendingPathComponent("a.txt"), encoding: .utf8) == "önceki a")
        #expect(try String(contentsOf: local.appendingPathComponent("klasor/b.txt"), encoding: .utf8) == "silinen b")
        let modified = try #require(try FileManager.default.attributesOfItem(atPath: local.appendingPathComponent("a.txt").path)[.modificationDate] as? Date)
        #expect(modified > start.addingTimeInterval(-1), "restored files get today's date")
        #expect(Self.files(backup) == ["a.txt", "klasor/b.txt"], "the backup is not changed")
        let trashed = Self.files(fixture.root.appendingPathComponent("Trash.test", isDirectory: true))
        #expect(trashed.contains { $0.hasSuffix("-a.txt") } && trashed.contains { $0.hasSuffix("-yeni.txt") }, "the fixture's fake Trash")
        #expect(model.syncPair(pair.id)?.lastRunUndo == nil)
    }

    /// Madde 501: geri alma ana iş parçacığının dışında sürerken çift tutulur: Şimdi Eşitle, kestirme ve kaldırma çalışmaz,
    /// zamanlanmış çalışma sıraya girmez; iş bitince çift serbesttir.
    @Test func aRunningUndoHoldsThePairUntilItFinishes() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let local = fixture.root.appendingPathComponent("Site", isDirectory: true)
        let start = Date()
        try Self.write("sunucudan", to: local.appendingPathComponent("yeni.txt"))
        var pair = SyncPair(localPath: local.path, remote: "srv", remotePath: "www", mode: .download, intervalMinutes: 15,
                            confirmed: true, lastRun: start.addingTimeInterval(-86_400))
        pair.lastRunUndo = SyncRunUndo(start: start, end: Date(), files: ["yeni.txt"])
        model.syncPairs = [pair]
        // Sahte Çöp Sepeti kapı açılana kadar bekler: geri alma "sürüyor" durumunda tutulur.
        let gate = UndoGate()
        let fakeTrash = model.trashItem
        model.trashItem = { url in
            gate.wait()
            return try fakeTrash(url)
        }

        model.requestUndoLastSyncRun(pair.id)
        #expect(await waitUntil(model) { model.alert != nil })
        let confirm = try #require(model.alert?.action)
        model.alert = nil
        confirm()
        #expect(model.isSyncPairBusy(pair.id) && !model.canUndoLastSyncRun(pair))
        model.syncNow(pair.id)
        #expect(model.shownToasts.last == fixture.settings.t(.syncErrorRunning))
        // Çift zamanı gelmiş bir çifttir: zamanlayıcı onu denemez bile (deneme zamanı yazılmaz).
        #expect(model.syncPair(pair.id)?.isDue() == true)
        let engine = model.engineStates[.rclone]
        model.engineStates[.rclone] = .running(version: "v1.75.2")
        await model.scheduleDueSyncRuns()
        model.engineStates[.rclone] = engine
        #expect(model.syncAttempts[pair.id] == nil, "the scheduler skips a held pair")
        #expect(!model.records.values.contains { $0.rclone?.sync?.pairID == pair.id }, "no run is queued during the undo")
        model.requestRemoveSyncPair(pair.id)
        #expect(model.alert?.message == fixture.settings.t(.syncErrorRunning))
        model.alert = nil

        gate.open()
        #expect(await waitUntil(model) { model.shownToasts.last == fixture.settings.t(.syncUndoDone, 1) })
        #expect(!model.isSyncPairBusy(pair.id) && model.syncUndoHolds.isEmpty)
        #expect(Self.files(local).isEmpty)
    }
}

/// Testin sahte Çöp Sepeti'ni açılana kadar bekleten kapı (ayrık işten çağrılır).
private final class UndoGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false

    func open() { lock.withLock { isOpen = true } }

    /// En çok 60 sn bekler (test takılı kalmasın).
    func wait() {
        let deadline = Date().addingTimeInterval(60)
        while !lock.withLock({ isOpen }), Date() < deadline { usleep(10_000) }
    }
}
