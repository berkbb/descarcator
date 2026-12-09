// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Çalışmayan motor, motorsuz model (madde 524, 525) ve Kaldır uyarısının basıldığı andaki aktarım (madde 529): çöken ya da
/// başlayamayan motorun satırları veri taşıyor görünmez, başlamakta olan ve geç yanıt veren motorun satırları görünür;
/// motor çalışmazken kaldırılan ya da durdurulan aktarım saklanır, motor başlayınca bırakılır, yeniden eklenen aynı torrent
/// kaldırılmaz. Geçici klasörler; gerçek motor, Çöp Sepeti ya da bildirim yok.
@Suite @MainActor struct EngineDownModelTests {
    @MainActor final class Setup {
        let store: TestDefaults
        let root: URL
        let support: URL
        let downloads: URL
        let settings: AppSettings
        let model: AppModel
        var trashed: [String] = []

        init() throws {
            store = try TestDefaults("DescarcatorEngineDown")
            root = DownloadTrash.resolved(FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true))
            support = root.appendingPathComponent("support", isDirectory: true)
            downloads = root.appendingPathComponent("downloads", isDirectory: true)
            try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
            settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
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
        }

        static func makeModel(_ settings: AppSettings, _ support: URL) -> AppModel {
            let model = AppModel(settings: settings, supportDirectory: support,
                                 keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
            model.notificationSink = { _ in }
            // Kaldırmanın yenilemesi uyku engelini değerlendirir: gerçek engel alınmaz, güç durumu okunmaz.
            model.sleepGuard = FakeSleepGuard()
            model.powerProvider = { PowerSnapshot(source: .ac, hasBattery: true, batteryPercent: 80, isCharging: true) }
            return model
        }

        func cleanUp() {
            store.remove()
            try? FileManager.default.removeItem(at: root)
        }

        /// İndirme klasöründe yarım bir dosya ve onun kaydı.
        @discardableResult
        func record(_ engine: EngineKind, _ native: String, name: String, status: TransferStatus) throws -> TransferID {
            let id = TransferID(engine: engine, native: native)
            let file = downloads.appendingPathComponent(name)
            try Data(repeating: 7, count: 64).write(to: file)
            model.records[id] = TransferRecord(id: id, name: name, status: status, directory: downloads.path, localPath: file.path,
                                               totalBytes: 128, completedBytes: 64)
            return id
        }

        /// Kaldırma ve durdurma arka planda biter (motordan bırakma, Çöp Sepeti).
        func waitUntil(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<200 {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(25))
            }
            return condition()
        }
    }

    @Test func rowsOfAFailedEngineAreShownInterruptedButAStartingOrSlowEngineKeepsThem() throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let model = setup.model
        let link = try setup.record(.aria2, "a1", name: "a.iso", status: .downloading)
        let torrent = try setup.record(.transmission, "b2", name: "b", status: .downloading)
        let seeding = try setup.record(.transmission, "c3", name: "c", status: .seeding)
        let paused = try setup.record(.aria2, "d4", name: "d.bin", status: .paused)

        // Açılışta motorlar başlamadan ve başlarken satırlar son durumlarıyla kalır (hepsi "kesildi" görünüp sönmez).
        for state in [EngineState.stopped, .starting] {
            model.engineStates[.aria2] = state
            model.engineStates[.transmission] = state
            model.rebuildTransfers()
            #expect(model.transfer(link)?.status == .downloading && model.transfer(seeding)?.status == .seeding)
            #expect(model.transfersMoveData && model.whenDoneActivities().contains { $0.work == .transfer })
        }

        // Çöktü ya da başlayamadı: veri taşıyan ve gönderen satırlar duraklatılmış, notuyla; kayıt değişmez.
        model.engineStates[.aria2] = .failed(message: "x")
        model.engineStates[.transmission] = .failed(message: "x")
        model.rebuildTransfers()
        for id in [link, torrent, seeding] {
            let shown = try #require(model.transfer(id))
            #expect(shown.status == .paused && shown.noteKey == .engineNotRunning && shown.downloadSpeed == 0, "\(id)")
            #expect(AppModel.stopKind(shown) == nil)
        }
        #expect(model.transfer(paused)?.status == .paused && model.transfer(paused)?.noteKey == nil)
        #expect(model.records[link]?.status == .downloading && model.records[seeding]?.status == .seeding)
        // Uyku engeli ve 1 sn'lik yenileme bunları iş saymaz; veri taşıma süresi artmaz.
        #expect(!model.transfersMoveData && model.activeCount == 0)
        // "Bitince" eylemleri (uyut, kapat, çık) ise onları bitmemiş sayar: çöken motor yüzünden Mac kapatılmaz. Gönderen
        // torrent gönderimdir; kullanıcının duraklattığı indirme eskisi gibi engellemez.
        #expect(model.whenDoneActivities().map(\.work).sorted { $0.rawValue < $1.rawValue } == [.paused, .seeding, .transfer, .transfer])
        #expect(model.sleepVerdict() != .finished)
        model.settings.sleepWhileSeeding = true
        #expect(model.sleepVerdict() != .finished, "indirmeler bitmedi")
        let now = Date()
        model.creditActiveTime(now: now)
        model.creditActiveTime(now: now.addingTimeInterval(2))
        #expect(model.records[link]?.activeSeconds == 0)

        // Transmission çalışıyor ama bu yenilemede yanıt vermedi: torrentin önceki satırı kalır (durmuş motor değildir).
        model.engineStates[.transmission] = .running(version: "4.1.4")
        let live = Transfer(id: torrent, name: "b", status: .downloading, totalBytes: 128, completedBytes: 64, downloadSpeed: 500)
        model.rebuildTransfers(live: [torrent: live])
        model.rebuildTransfers()
        #expect(model.transfer(torrent)?.status == .downloading && model.transfer(torrent)?.downloadSpeed == 500)
        #expect(model.transfersMoveData)
    }

    @Test func aRemovalOrStopWhileTheEngineIsDownIsKeptAndReplayedAfterItsStart() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let model = setup.model
        let link = try setup.record(.aria2, "a1", name: "a.iso", status: .downloading)
        let torrent = try setup.record(.transmission, "b2", name: "b", status: .downloading)
        let stopped = try setup.record(.transmission, "c3", name: "c", status: .downloading)
        let trashed = try setup.record(.aria2, "d4", name: "d.bin", status: .downloading)
        model.rebuildTransfers()

        // Durdur (motorun istemcisi yok): kayıt "durduruldu" kalır, bırakma bekler.
        model.requestStop([stopped])
        let stop = try #require(model.alert?.action)
        model.alert = nil
        stop()
        #expect(await setup.waitUntil { model.pendingEngineRemovals.contains(stopped) })
        #expect(model.records[stopped]?.status == .stopped)

        // Motor çöktü: Kaldır ve verileri Çöp Sepeti'ne taşıyarak Kaldır. Veri eskisi gibi Çöp Sepeti'ne gider.
        model.engineStates[.aria2] = .failed(message: "x")
        model.engineStates[.transmission] = .failed(message: "x")
        model.rebuildTransfers()
        model.requestRemove([link, torrent], trashData: false)
        #expect(await setup.waitUntil { model.records[link] == nil && model.records[torrent] == nil })
        model.requestRemoveFromList([trashed])
        let removeAndTrash = try #require(model.alert?.secondaryAction)
        model.alert = nil
        removeAndTrash()
        #expect(await setup.waitUntil { model.records[trashed] == nil })
        #expect(setup.trashed == ["d.bin"])
        #expect(model.pendingEngineRemovals == [link, torrent, stopped, trashed])
        let file = setup.support.appendingPathComponent(AppModel.pendingEngineRemovalsFile)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        // Yeniden açılış: bekleyen bırakmalar okunur; motor onları bildirse de yenileme kaldırılanları geri getirmez.
        let again = Setup.makeModel(setup.settings, setup.support)
        again.loadPendingEngineRemovals()
        #expect(again.pendingEngineRemovals == [link, torrent, stopped, trashed])
        #expect(again.removedTransfers.isSuperset(of: [link, torrent, trashed]))

        // Motor yine onaylamadı: bekler.
        again.engineRemoval = { _ in throw EngineError.notFound(.transmission) }
        await again.replayPendingEngineRemovals(.transmission)
        #expect(again.pendingEngineRemovals == [link, torrent, stopped, trashed])

        // Motor gelmeden aynı torrent yeniden eklendi: yeni aktarım kaldırılmaz. Öbürü bırakılır, aria2'ninkiler bekler.
        again.insertRecord(TransferRecord(id: torrent, name: "b", status: .queued))
        var asked: [TransferID] = []
        again.engineRemoval = { asked.append($0) }
        await again.replayPendingEngineRemovals(.transmission)
        #expect(asked == [stopped])
        #expect(again.pendingEngineRemovals == [link, trashed])
        await again.replayPendingEngineRemovals(.aria2)
        #expect(asked == [stopped, link, trashed] && again.pendingEngineRemovals.isEmpty)

        // Dosya izler: bir sonraki açılışta bekleyen yok.
        let third = Setup.makeModel(setup.settings, setup.support)
        third.loadPendingEngineRemovals()
        #expect(third.pendingEngineRemovals.isEmpty)
    }

    /// Madde 524: listeden kaldırılmış ama Transmission'ın bırakmadığı torrent yeniden eklenince (Transmission "zaten var" der)
    /// satırı geri gelir, bekleyen bırakma ve "bu oturumda kaldırıldı" işareti düşer; motorun tuttuğu klasör yalnızca şimdi
    /// seçilen klasörse kayda geçer. Kaldırılmamış torrentte ve kaydı duran torrentte hiçbir şey değişmez.
    @Test func aRemovedTorrentTheEngineStillHoldsComesBackWhenItIsAddedAgain() throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let model = setup.model
        let pending = TransferID(engine: .transmission, native: String(repeating: "a", count: 40))
        let removed = TransferID(engine: .transmission, native: String(repeating: "b", count: 40))
        let unknown = TransferID(engine: .transmission, native: String(repeating: "c", count: 40))
        model.pendingEngineRemovals.insert(pending)
        model.removedTransfers = [pending, removed]
        #expect(model.isRemovedButKeptByEngine(pending) && model.isRemovedButKeptByEngine(removed) && !model.isRemovedButKeptByEngine(unknown))

        model.readoptRemovedTorrent(pending, name: "film", source: "magnet:?xt=urn:btih:\(pending.native)", labels: ["etiket"],
                                    engineFolder: setup.downloads.path, chosen: setup.downloads)
        let back = try #require(model.records[pending])
        #expect(back.name == "film" && back.status == .paused && back.directory == setup.downloads.path && back.labels == ["etiket"])
        #expect(!model.pendingEngineRemovals.contains(pending) && !model.removedTransfers.contains(pending))

        // Motor torrenti başka bir klasörde tutuyor: kayıt klasörsüz doğar (motorun bildirdiği klasör izne geçmez, madde 520).
        let other = setup.root.appendingPathComponent("baska", isDirectory: true)
        model.readoptRemovedTorrent(removed, name: "dizi", source: nil, labels: [], engineFolder: other.path, chosen: setup.downloads)
        #expect(model.records[removed]?.directory == nil && !model.removedTransfers.contains(removed))

        // Kaldırılmamış torrent (sıradan "zaten var") ve kaydı duran torrent: dokunulmaz.
        model.readoptRemovedTorrent(unknown, name: "yeni", source: nil, labels: [], engineFolder: nil, chosen: setup.downloads)
        #expect(model.records[unknown] == nil)
        model.removedTransfers.insert(pending)
        model.readoptRemovedTorrent(pending, name: "başka ad", source: nil, labels: [], engineFolder: nil, chosen: setup.downloads)
        #expect(model.records[pending]?.name == "film")
    }

    @Test func aRemovalTheEngineConfirmsLeavesNothingPending() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let model = setup.model
        let link = try setup.record(.aria2, "a1", name: "a.iso", status: .paused)
        model.rebuildTransfers()
        var asked: [TransferID] = []
        model.engineRemoval = { asked.append($0) }
        model.requestRemove([link], trashData: false)
        #expect(await setup.waitUntil { model.records[link] == nil })
        #expect(asked == [link] && model.pendingEngineRemovals.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: setup.support.appendingPathComponent(AppModel.pendingEngineRemovalsFile).path))
    }

    @Test func theRemoveAlertActsOnTheTransferAsItIsWhenTheButtonIsPressed() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let model = setup.model
        model.engineRemoval = { _ in }
        let moved = try setup.record(.aria2, "a1", name: "eski.bin", status: .paused)
        model.rebuildTransfers()
        model.requestRemoveFromList([moved])
        let trash = try #require(model.alert?.secondaryAction)
        model.alert = nil
        // Uyarı açıkken indirme başka bir ada geçti: basılınca güncel öğe Çöp Sepeti'ne gider, eskisine dokunulmaz.
        let current = setup.downloads.appendingPathComponent("yeni.bin")
        try Data(repeating: 1, count: 64).write(to: current)
        model.records[moved]?.localPath = current.path
        model.rebuildTransfers()
        trash()
        #expect(await setup.waitUntil { model.records[moved] == nil })
        #expect(setup.trashed == ["yeni.bin"])
        #expect(FileManager.default.fileExists(atPath: setup.downloads.appendingPathComponent("eski.bin").path))

        let other = try setup.record(.aria2, "b2", name: "ikinci.bin", status: .paused)
        model.rebuildTransfers()
        model.requestRemoveFromList([other])
        let removeOther = try #require(model.alert?.action)
        let trashOther = try #require(model.alert?.secondaryAction)
        model.alert = nil
        model.requestRemove([other], trashData: true)
        let trashAsked = try #require(model.alert?.action)
        model.alert = nil

        // Uyarı açıkken aktarım listeden kalktı: hiçbir düğme bir şey yapmaz (veri yerinde, kaldırma başlamaz).
        model.records[other] = nil
        model.rebuildTransfers()
        removeOther()
        trashOther()
        trashAsked()
        #expect(!model.removedTransfers.contains(other))
        #expect(setup.trashed == ["yeni.bin"])
        #expect(FileManager.default.fileExists(atPath: setup.downloads.appendingPathComponent("ikinci.bin").path))
    }
}
