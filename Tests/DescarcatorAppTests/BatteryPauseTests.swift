// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Pil kritik seviyede (madde 445): sahte güç durumu, sahte saat ve sahte uyku engeliyle (`PowerModelTests.Harness`, gerçek
/// pil okunmaz); motor çağrıları yerine `batteryEngineAction` kaydedilir. Duraklatılanlar tam olarak çalışanlar ile aria2 ve
/// Transmission sırasındakilerdir; güç gelince yalnızca onlar sürer; kullanıcının önceden ya da arada duraklattığı duraklatılmış
/// kalır, elle sürdürdüğü sürer ve beklemeden çıkar; ayar kapalıyken hiçbir şey olmaz.
@MainActor @Suite struct BatteryPauseTests {
    typealias Harness = PowerModelTests.Harness

    @MainActor final class Calls {
        var paused: [Set<TransferID>] = []
        var resumed: [Set<TransferID>] = []
    }

    struct Setup {
        let harness: Harness
        let calls: Calls
        let notifications: NotificationBox
        var model: AppModel { harness.model }
        var settings: AppSettings { harness.settings }
    }

    /// - Parameter support: Önceki modelin destek klasörü (yeniden açılış, madde 476).
    private func makeSetup(support: URL? = nil) throws -> Setup {
        let harness = try Harness(support: support)
        #expect(harness.settings.pauseOnCriticalBattery, "varsayılan açık")
        harness.settings.notifyOnFinish = true
        let calls = Calls()
        harness.model.batteryEngineAction = { pause, ids in
            if pause { calls.paused.append(ids) } else { calls.resumed.append(ids) }
        }
        let box = NotificationBox()
        harness.model.notificationSink = { box.items.append($0) }
        return Setup(harness: harness, calls: calls, notifications: box)
    }

    private static func id(_ engine: EngineKind, _ native: String) -> TransferID { TransferID(engine: engine, native: native) }

    /// Aktarımlar verilen durumlarda (motorun gösterdiği gibi); saat ilerler ve bir yenileme gibi etkinlik değerlendirilir.
    private func show(_ setup: Setup, _ list: [(TransferID, TransferStatus)], after seconds: Double = 1) {
        setup.harness.elapsed += .milliseconds(Int(seconds * 1000))
        setup.model.injectForPreview(list.map { id, status in
            Transfer(id: id, name: "\(id.native).bin", status: status, direction: status == .uploading ? .upload : .download,
                     totalBytes: 1_000, completedBytes: 10, downloadSpeed: status == .downloading ? 500 : 0)
        })
        setup.model.updateActivity()
    }

    private func settle(_ setup: Setup) async { await setup.model.batteryTask?.value }

    @Test func pausesExactlyTheRunningTransfersHoldsTheQueueAndResumesOnlyThemOnPower() async throws {
        let setup = try makeSetup()
        defer { setup.harness.cleanUp() }
        let model = setup.model
        let running = Self.id(.aria2, "a1"), waiting = Self.id(.aria2, "a2"), userPaused = Self.id(.aria2, "a3")
        let done = Self.id(.aria2, "a4"), torrent = Self.id(.transmission, "t1"), seeding = Self.id(.transmission, "t2")
        let upload = Self.id(.rclone, "r1"), queuedUpload = Self.id(.rclone, "r2")
        let before: [(TransferID, TransferStatus)] = [(running, .downloading), (waiting, .queued), (userPaused, .paused), (done, .completed),
                                                      (torrent, .downloading), (seeding, .seeding), (upload, .uploading), (queuedUpload, .queued)]
        setup.harness.power = PowerSnapshot(source: .battery, hasBattery: true, batteryPercent: 10)
        show(setup, before)
        #expect(!model.batteryHold && setup.calls.paused.isEmpty, "%10 kritik değil")

        setup.harness.power = PowerSnapshot(source: .battery, hasBattery: true, batteryPercent: 9)
        show(setup, before, after: 60)
        await settle(setup)
        let paused: Set = [running, waiting, torrent, upload]
        #expect(model.batteryHold)
        #expect(model.pausedForBattery == paused)
        #expect(setup.calls.paused == [paused], "gönderim, sıradaki rclone aktarımı ve duraklatılmışlar dışarıda")
        #expect(setup.notifications.items.map(\.title) == [setup.settings.t(.notifyBatteryPausedTitle)])
        #expect(model.toast?.message == setup.settings.t(.batteryHoldNotice))
        #expect(setup.harness.count("Battery critically low (power source battery, battery 9%") == 1)

        // Bekleme sürerken: yeniden duraklatılmaz, bildirim yinelenmez; aktarımlar durunca engel bırakılır ve güç yine okunur.
        let stopped: [(TransferID, TransferStatus)] = before.map { ($0.0, paused.contains($0.0) ? TransferStatus.paused : $0.1) }
        for _ in 0..<3 { show(setup, stopped, after: 60) }
        #expect(setup.harness.fake.isHeld == false && model.batteryHold)
        let reads = setup.harness.powerReads
        show(setup, stopped, after: 60)
        #expect(setup.harness.powerReads == reads + 1, "engel yokken bekleme gücü dakikada bir okur")
        #expect(setup.calls.paused.count == 1 && setup.notifications.items.count == 1)

        setup.harness.power = PowerSnapshot(source: .ac, hasBattery: true, batteryPercent: 9, isCharging: true)
        show(setup, stopped, after: 60)
        await settle(setup)
        #expect(!model.batteryHold && model.pausedForBattery.isEmpty)
        #expect(setup.calls.resumed == [paused], "kullanıcının duraklattığı sürmez")
        #expect(setup.notifications.items.map(\.title).last == setup.settings.t(.notifyBatteryResumedTitle))
        #expect(setup.harness.count("Battery hold ended (power source ac") == 1)
    }

    /// Kullanıcıyla çekişilmez: elle sürdürülen sürer ve beklemeden çıkar (rclone sırayı beklemeden başlar), yeniden
    /// duraklatılmaz; arada sürdürülüp yeniden duraklatılan ve önceden duraklatılmış olan güç gelince sürmez.
    @Test func theUserWinsDuringTheHold() async throws {
        let setup = try makeSetup()
        defer { setup.harness.cleanUp() }
        let model = setup.model
        let first = Self.id(.aria2, "a1"), second = Self.id(.aria2, "a2"), before = Self.id(.aria2, "a0")
        let server = Self.id(.rclone, "r1")
        model.records[server] = TransferRecord(id: server, name: "r1.bin", status: .downloading,
                                               rclone: RcloneSpec(srcFs: "sunucu:", srcRemote: "r1.bin", dstFs: "/tmp", dstRemote: "r1.bin", isDirectory: false))
        setup.harness.power = PowerSnapshot(source: .battery, hasBattery: true, batteryPercent: 5)
        show(setup, [(first, .downloading), (second, .downloading), (before, .paused), (server, .downloading)])
        await settle(setup)
        #expect(model.pausedForBattery == [first, second, server])

        // Motor duraklattı; kullanıcı ilk indirmeyi ve sunucu aktarımını elle sürdürür.
        model.records[server]?.status = .paused
        show(setup, [(first, .paused), (second, .paused), (before, .paused), (server, .paused)])
        await model.resumeTransfers([first, server])
        #expect(model.pausedForBattery == [second])
        #expect(model.records[server]?.status == .queued && model.startNowRcloneTransfers.contains(server),
                "bekleyen sıra elle sürdürüleni tutmaz")
        #expect(setup.harness.count("2 transfer(s) paused for the critically low battery were resumed by hand") == 1)

        // Pil hâlâ kritik: sürdürülen yeniden duraklatılmaz.
        show(setup, [(first, .downloading), (second, .paused), (before, .paused), (server, .downloading)], after: 60)
        show(setup, [(first, .downloading), (second, .paused), (before, .paused), (server, .downloading)], after: 60)
        await settle(setup)
        #expect(setup.calls.paused.count == 1 && model.batteryHold)

        // Kullanıcı ilk indirmeyi yeniden duraklattı; pil eşiğin payla üstüne çıktı (pille çalışırken de bekleme kalkar).
        setup.harness.power = PowerSnapshot(source: .battery, hasBattery: true,
                                            batteryPercent: PowerAdvisor.criticalBatteryPercent + PowerAdvisor.batteryRecoveryMargin)
        show(setup, [(first, .paused), (second, .paused), (before, .paused), (server, .downloading)], after: 60)
        await settle(setup)
        #expect(!model.batteryHold)
        #expect(setup.calls.resumed == [[second]])
    }

    /// Ayar kapalıyken hiçbir şey olmaz; bekleme sürerken kapatılınca bekleme kalkar. Uyku engeli kapalıyken de pil izlenir.
    @Test func theSettingDecides() async throws {
        let setup = try makeSetup()
        defer { setup.harness.cleanUp() }
        let model = setup.model
        let link = Self.id(.aria2, "a1")
        setup.settings.pauseOnCriticalBattery = false
        setup.harness.power = PowerSnapshot(source: .battery, hasBattery: true, batteryPercent: 3)
        show(setup, [(link, .downloading)])
        show(setup, [(link, .downloading)], after: 120)
        await settle(setup)
        #expect(!model.batteryHold && model.pausedForBattery.isEmpty && setup.calls.paused.isEmpty)
        #expect(setup.notifications.items.isEmpty && setup.harness.count("Battery") == 0)

        // Uyku engeli kapalı: güç bu kez beklemenin kendi denetimiyle okunur.
        setup.settings.preventSleep = false
        model.sleepSettingsChanged()
        setup.settings.pauseOnCriticalBattery = true
        show(setup, [(link, .downloading)], after: 60)
        await settle(setup)
        #expect(setup.harness.fake.isHeld == false)
        #expect(model.batteryHold && setup.calls.paused == [[link]])

        show(setup, [(link, .paused)], after: 1)
        setup.settings.pauseOnCriticalBattery = false
        model.updateBatteryHold()
        await settle(setup)
        #expect(!model.batteryHold && setup.calls.resumed == [[link]])
        #expect(setup.harness.count("Battery hold ended (the setting was turned off)") == 1)
    }

    /// Madde 476: bekleme sürerken çıkılırsa duraklattıkları kayıtlarla saklanır. Açılışta pil hâlâ kritikse bekleme sürer
    /// ve hiçbir şey sürmez; Mac güce bağlanınca yalnızca onlar sürer: kullanıcının önceden duraklattığı ve bekleme sürerken
    /// elle sürdürdüğü bunlara girmez.
    @Test func theHoldIsSavedAtQuitAndResumesOnlyItsTransfersAfterTheNextLaunch() async throws {
        let first = try makeSetup()
        defer { first.harness.cleanUp() }
        let held = Self.id(.aria2, "a1"), torrent = Self.id(.transmission, "t1")
        let userPaused = Self.id(.aria2, "a2"), byHand = Self.id(.aria2, "a3")
        let running: [(TransferID, TransferStatus)] = [(held, .downloading), (torrent, .downloading), (userPaused, .paused), (byHand, .downloading)]
        for (id, status) in running { first.model.records[id] = TransferRecord(id: id, name: "\(id.native).bin", status: status) }
        first.harness.power = PowerSnapshot(source: .battery, hasBattery: true, batteryPercent: 5)
        show(first, running)
        await settle(first)
        #expect(first.model.pausedForBattery == [held, torrent, byHand])
        first.model.batteryHoldResumedByUser([byHand])
        first.model.saveRecords(force: true)
        #expect(first.model.batteryHold && first.model.pausedForBattery == [held, torrent])

        // Yeniden açılış, pil hâlâ kritik: bekleme kayıtlardan kurulur, hiçbir şey sürmez ve yeniden duraklatılmaz.
        let second = try makeSetup(support: first.harness.support)
        defer { second.harness.cleanUp() }
        second.model.loadRecords()
        #expect(second.model.batteryHold && second.model.pausedForBattery == [held, torrent])
        #expect(second.harness.count("Battery hold restored from the last session: 2 transfer(s)") == 1)
        let afterLaunch: [(TransferID, TransferStatus)] = [(held, .paused), (torrent, .paused), (userPaused, .paused), (byHand, .downloading)]
        second.harness.power = PowerSnapshot(source: .battery, hasBattery: true, batteryPercent: 6)
        show(second, afterLaunch)
        await settle(second)
        #expect(second.harness.powerReads == 1 && second.model.batteryHold)
        #expect(second.calls.paused.isEmpty && second.calls.resumed.isEmpty)

        // Adaptör takıldı: yalnızca beklemenin duraklattıkları sürer.
        second.harness.power = PowerSnapshot(source: .ac, hasBattery: true, batteryPercent: 6, isCharging: true)
        show(second, afterLaunch, after: 60)
        await settle(second)
        #expect(!second.model.batteryHold && second.model.pausedForBattery.isEmpty)
        #expect(second.calls.resumed == [[held, torrent]] && second.calls.paused.isEmpty)
        // Bekleme bitti: bir sonraki kayıtta işaret kalmaz.
        second.model.saveRecords(force: true)
        let third = try makeSetup(support: first.harness.support)
        defer { third.harness.cleanUp() }
        third.model.loadRecords()
        #expect(!third.model.batteryHold && third.model.pausedForBattery.isEmpty)
    }

    /// Madde 476: işaretsiz eski bir `transfers.json` aynen okunur ve bekleme kurulmaz.
    @Test func anOldRecordsFileLoadsWithoutAHold() async throws {
        let setup = try makeSetup()
        defer { setup.harness.cleanUp() }
        try FileManager.default.createDirectory(at: setup.harness.support, withIntermediateDirectories: true)
        try Data("""
        {"version": 1, "records": [
          {"id": {"engine": "aria2", "native": "a1"}, "name": "a1.bin", "status": "paused", "direction": "download",
           "addedAt": "2026-01-01T00:00:00Z", "completedBytes": 10, "quarantined": false, "notified": false, "labels": []}
        ]}
        """.utf8).write(to: setup.harness.support.appendingPathComponent("transfers.json"))
        let link = Self.id(.aria2, "a1")
        setup.model.loadRecords()
        #expect(setup.model.records[link]?.status == .paused && setup.model.records[link]?.pausedForBattery == false)
        #expect(!setup.model.batteryHold && setup.model.pausedForBattery.isEmpty)
        show(setup, [(link, .paused)])
        await settle(setup)
        #expect(setup.calls.resumed.isEmpty && setup.harness.powerReads == 0, "bekleme yokken duraklatılmış aktarım için güç okunmaz")
    }

    /// Madde 477: bekleme sürerken kum havuzu izinlerinin uzlaştırılması aria2 ve Transmission'da klasör izni bekleyenleri
    /// başlatmaz (motor yeniden başlatılmaz); bekleme bitince bir sonraki uzlaştırma onları bırakır.
    @Test func aGrantReconcileDuringTheHoldStartsNothing() async throws {
        let setup = try makeSetup()
        defer { setup.harness.cleanUp() }
        let model = setup.model
        let running = Self.id(.aria2, "a1"), waitingLink = Self.id(.aria2, "a2"), waitingTorrent = Self.id(.transmission, "t1")
        for id in [waitingLink, waitingTorrent] {
            model.records[id] = TransferRecord(id: id, name: "\(id.native).bin", status: .paused, note: .waitingForFolderAccess)
        }
        // Motorlar çalışıyor görünür (süreç yok, istemci yok; kum havuzu kaydı yok: uzlaştırma doğrudan bırakır).
        model.engineStates[.aria2] = .running(version: "test")
        model.engineStates[.transmission] = .running(version: "test")
        setup.harness.power = PowerSnapshot(source: .battery, hasBattery: true, batteryPercent: 4)
        show(setup, [(running, .downloading), (waitingLink, .paused), (waitingTorrent, .paused)])
        await settle(setup)
        #expect(model.batteryHold && setup.calls.paused == [[running]])

        await model.reconcileSandboxGrants()
        #expect(model.records[waitingLink]?.note == .waitingForFolderAccess && model.records[waitingTorrent]?.note == .waitingForFolderAccess)
        #expect(setup.harness.count("Restarting") == 0 && setup.calls.resumed.isEmpty)

        setup.harness.power = PowerSnapshot(source: .ac, hasBattery: true, batteryPercent: 4, isCharging: true)
        show(setup, [(running, .paused), (waitingLink, .paused), (waitingTorrent, .paused)], after: 60)
        await settle(setup)
        #expect(!model.batteryHold && setup.calls.resumed == [[running]])
        await model.reconcileSandboxGrants()
        #expect(model.records[waitingLink]?.note == nil && model.records[waitingTorrent]?.note == nil, "bekleme bitince bırakılır")
    }

    @Test func thresholds() {
        let battery = { (percent: Int) in PowerSnapshot(source: .battery, hasBattery: true, batteryPercent: percent) }
        #expect(PowerAdvisor.pausesForBattery(battery(9)) && !PowerAdvisor.pausesForBattery(battery(10)))
        #expect(!PowerAdvisor.pausesForBattery(PowerSnapshot(source: .ac, hasBattery: true, batteryPercent: 2)))
        #expect(!PowerAdvisor.pausesForBattery(PowerSnapshot(source: .battery, hasBattery: true)), "yüzde bilinmiyorsa duraklatmaz")
        #expect(!PowerAdvisor.batteryRecovered(battery(14)) && PowerAdvisor.batteryRecovered(battery(15)))
        #expect(PowerAdvisor.batteryRecovered(PowerSnapshot(source: .ups, hasBattery: true, batteryPercent: 3)))
        #expect(PowerAdvisor.advice(for: battery(9), keepDisplayAwake: true).first == .batteryCritical, "aynı eşik")
    }
}
