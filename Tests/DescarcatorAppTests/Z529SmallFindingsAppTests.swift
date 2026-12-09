// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 529, motorsuz model: geçmiş "Çöp Sepeti'ne taşındı" işaretini yalnızca Çöp Sepeti'ne gerçekten bir şey
/// taşındıysa koyar. Eski yolda hiçbir şey yoksa konmaz; düştüğü yer bilinmeyen öğe taşınmışsa (liste boş) yine konur.
/// Gerçek Çöp Sepeti yok: `moveToTrash` geçici bir klasöre taşır ve düştüğü yeri bildirmez.
@Suite @MainActor struct Z529TrashHistoryTests {
    typealias Setup = TransferHistoryModelTests.Setup

    @Test func z529DataTrashedOnlyWhenSomethingWentToTheTrash() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let model = setup.model

        // Kaldır ve Verileri Çöp Sepeti'ne Taşı; eski yolda hiçbir şey yok (dosya başka yere taşınmış ya da silinmiş).
        let gone = try setup.transfer(.aria2, "z529-gone", name: "gitti.mkv", status: .paused)
        await setup.report(gone)
        try FileManager.default.removeItem(at: try #require(gone.localPath))
        model.requestRemove([gone.id], trashData: true)
        let removeGone = try #require(model.alert?.action)
        removeGone()
        model.alert = nil
        #expect(await setup.waitUntil { model.records[gone.id] == nil })
        let removed = try #require(setup.entries(gone.id).first)
        #expect(removed.result == .removed && !removed.dataTrashed && removed.trashedItems == nil)
        #expect(setup.trashed.isEmpty)

        // Taşınan ama Çöp Sepeti'nde düştüğü yer bilinmeyen öğe: liste boş, işaret yine konur.
        let moved = try setup.transfer(.aria2, "z529-moved", name: "tasindi.mkv", status: .paused)
        await setup.report(moved)
        model.requestRemove([moved.id], trashData: true)
        let removeMoved = try #require(model.alert?.action)
        removeMoved()
        model.alert = nil
        #expect(await setup.waitUntil { model.records[moved.id] == nil })
        let trashed = try #require(setup.entries(moved.id).first)
        #expect(trashed.result == .removed && trashed.dataTrashed && trashed.trashedItems == nil)
        #expect(setup.trashed == ["tasindi.mkv"])

        // Durdur ve Verileri Çöp Sepeti'ne Taşı: eski yolda hiçbir şey yoksa "durduruldu" kaydında da işaret yok.
        let active = try setup.transfer(.aria2, "z529-active", name: "iptal.zip", status: .downloading)
        await setup.report(active)
        try FileManager.default.removeItem(at: try #require(active.localPath))
        model.requestStop([active.id])
        let stopAndTrash = try #require(model.alert?.secondaryAction)
        stopAndTrash()
        model.alert = nil
        #expect(await setup.waitUntil { setup.entries(active.id).first?.result == .stopped })
        #expect(setup.entries(active.id).first?.dataTrashed == false)
        #expect(setup.trashed == ["tasindi.mkv"])
    }
}

/// Madde 529: ikisinin de zamanı geçmiş Sonra Duraklat ve Sonra Sürdür arasında süren yenilemenin beklenmesi
/// `AppModel.settleWaitLimit` ile sınırlıdır ve modelin saatiyle ölçülür (gerçek zamanda süre beklenmez). Hiç dönmeyen
/// yenileme sonraki işlemi en çok o kadar tutar; süre dolunca işlem yenileme dönmüş gibi yürür ve o yenileme bırakılır:
/// geç dönerse okuduğunu yazmaz. Sonraki yenileme bırakılmaz. Motorsuz rclone kaydı, gerçek Duraklat ve Sürdür yolları.
@Suite @MainActor struct Z529ScheduleSettleTests {
    @Test func z529AHungRefreshHoldsTheSecondScheduleOnlyUntilTheLimit() async throws {
        let harness = try PowerModelTests.Harness()
        defer { harness.cleanUp() }
        let model = harness.model
        model.notificationSink = { _ in }
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        model.clock = { now }
        let id = TransferID(engine: .rclone, native: "52900000-0000-4000-8000-000000000529")
        model.records[id] = TransferRecord(id: id, name: "klasor", status: .downloading,
                                           rclone: RcloneSpec(srcFs: "sunucu:", srcRemote: "klasor", dstFs: FileManager.default.temporaryDirectory.path,
                                                              dstRemote: "klasor", isDirectory: true))
        model.rebuildTransfers()
        model.schedulePause(at: now + 60, targets: nil)
        model.scheduleResume(at: now + 120, targets: nil)
        now += 300

        // Motorları duraklatmadan önce okumuş, dönmeyen bir yenileme sürüyor.
        model.startedRefreshes += 1
        let hung = model.startedRefreshes
        model.refreshInFlight = true
        model.updateActivity()
        for _ in 0..<1_000 {
            if model.records[id]?.status == .paused { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.records[id]?.status == .paused, "önce duraklatma")
        #expect(!model.refreshIsAbandoned(hung), "süre dolmadı, yenileme bekleniyor")

        // Süre modelin saatinde dolar: yenileme bırakılır, sonraki işlem onu beklemeden yürür.
        now += AppModel.settleWaitLimit
        for _ in 0..<1_000 {
            if model.refreshIsAbandoned(hung) { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.refreshIsAbandoned(hung) && !model.refreshIsAbandoned(hung + 1))
        #expect(harness.messages.contains { $0.hasPrefix("Scheduled actions: the refresh in flight did not return within 30 s") })
        // Bırakılan yenileme sonunda döner (okudukları yazılmaz); sürdürmenin kendi yenilemesi yeni bir yenilemedir.
        model.refreshInFlight = false
        await model.queueTask?.value
        #expect(model.startedRefreshes > hung, "sürdürmeden sonra yeni bir yenileme")
        #expect(model.scheduledPause == nil && model.scheduledResume == nil && model.resumingScheduled.isEmpty)
        // Liste süren yenileme yüzünden eski hâli gösterdiği için sürdürme bu aktarımı atladı (yerleşme olmadan önceki
        // davranış): kuyruk tutulmaz, önceki zamanlamanın hâli kalır.
        #expect(model.records[id]?.status == .paused)
    }
}
