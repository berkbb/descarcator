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
        let undo = try #require(SyncRunUndo.capture(before: before, after: LocalFolderSnapshot.take(local), start: start, end: Date()))

        var pair = SyncPair(localPath: local.path, remote: "srv", remotePath: "www", mode: .download, confirmed: true, lastRun: start)
        let upload = SyncPair(localPath: local.path, remote: "srv", remotePath: "yukle", mode: .upload, confirmed: true, lastRun: start)
        pair.lastRunUndo = undo
        model.syncPairs = [pair, upload]
        #expect(model.canUndoLastSyncRun(pair))
        #expect(!model.canUndoLastSyncRun(upload), "a run without a recorded window is not offered")

        model.requestUndoLastSyncRun(pair.id)
        let alert = try #require(model.alert)
        #expect(alert.title == fixture.settings.t(.syncUndoTitle))
        #expect(alert.message == fixture.settings.t(.syncUndoMessageDownload, 3))
        #expect(alert.actionTitle == fixture.settings.t(.syncTrashButton) && alert.isDestructive)
        #expect(trash.items.isEmpty, "nothing moves before the confirmation")
        let confirm = try #require(alert.action)
        model.alert = nil
        confirm()

        #expect(trash.items.map(\.lastPathComponent).sorted() == ["alt", "derin.txt", "yeni.txt"])
        #expect(Self.files(local) == ["eski.txt"])
        #expect(model.toast?.message == fixture.settings.t(.syncUndoDone, 3))
        let stored = try #require(model.syncPair(pair.id))
        #expect(stored.lastRunUndo == nil && !model.canUndoLastSyncRun(stored))
        #expect(model.syncPairStore.load().first { $0.id == pair.id }?.lastRunUndo == nil, "offered once, also after a relaunch")
        model.requestUndoLastSyncRun(pair.id)
        #expect(model.alert == nil)
    }
}
