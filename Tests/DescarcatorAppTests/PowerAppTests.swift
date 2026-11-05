// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Uyku engelinin sahtesi: istekleri kaydeder, doğrulamayı ve bırakmayı istenen sonuçla yanıtlar. Gerçek IOPM engeli
/// alınmaz.
final class FakeSleepGuard: SleepGuarding, @unchecked Sendable {
    var verifies = true
    var displayVerifies = true
    var stillPresentAfterEnd = false
    private(set) var begins: [Bool] = []
    private(set) var ends = 0
    private(set) var isHeld = false

    func begin(keepDisplayAwake: Bool) -> SleepGuard.Status {
        begins.append(keepDisplayAwake)
        isHeld = true
        let display = keepDisplayAwake && displayVerifies
        return SleepGuard.Status(systemSleepPrevented: verifies, displaySleepPrevented: display,
                                 unverified: !verifies || (keepDisplayAwake && !display))
    }

    func end() -> Bool {
        ends += 1
        isHeld = false
        return stillPresentAfterEnd
    }
}

/// Uyku engeli ve güç önerileri modelde, sahte saat, sahte güç durumu ve sahte engelle (motor yok): engel alınır,
/// doğrulanır ve duyurulur; art arda aktarımlarda oynamaz; bütün aktarımlar bitince bırakılır; ayar değişiklikleri hemen
/// uygulanır; yalnızca yeni güç uyarıları bildirilir; çıkışta bırakılır.
@MainActor @Suite struct PowerModelTests {
    /// Engelsiz bir model (motorlar başlatılmaz); saat `advance` ile ilerler.
    @MainActor
    final class Harness {
        let store: TestDefaults
        let support: URL
        var defaults: UserDefaults { store.defaults }
        let settings: AppSettings
        let model: AppModel
        let log = AppLog(directory: nil)
        let fake = FakeSleepGuard()
        let start = ContinuousClock.now
        var elapsed: Duration = .zero
        var power = PowerSnapshot(source: .ac, hasBattery: true, batteryPercent: 80, isCharging: true)
        private(set) var powerReads = 0

        /// - Parameter existing: Başka bir modelin destek klasörü (yeniden açılış: aynı `transfers.json`, madde 476).
        init(support existing: URL? = nil) throws {
            store = try TestDefaults("DescarcatorPower")
            support = existing ?? FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
            settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
            settings.language = .en
            settings.notifyOnFinish = false
            #expect(settings.preventSleep && !settings.keepDisplayAwake)
            model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")),
                             logDirectory: support.appendingPathComponent("Logs", isDirectory: true), appLog: log)
            model.sleepGuard = fake
            model.sleepClock = { [unowned self] in self.start + self.elapsed }
            model.powerProvider = { [unowned self] in
                self.powerReads += 1
                return self.power
            }
        }

        func cleanUp() {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }

        /// Aktarımlar verilen durumlarda; saat ilerler ve bir yenileme gibi etkinlik değerlendirilir.
        func tick(_ statuses: [TransferStatus], after seconds: Double = 1) {
            elapsed += .milliseconds(Int(seconds * 1000))
            model.injectForPreview(statuses.enumerated().map { index, status in
                Transfer(id: TransferID(engine: .aria2, native: "p\(index)"), name: "file-\(index).bin", status: status,
                         direction: .download, totalBytes: 1_000, completedBytes: 10, downloadSpeed: status == .downloading ? 500 : 0)
            })
            model.updateActivity()
        }

        var messages: [String] { log.entries.map(\.message) }
        func count(_ prefix: String) -> Int { messages.filter { $0.hasPrefix(prefix) }.count }
    }

    @Test func acquiresVerifiesLogsAndAnnouncesAfterTheDelay() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let model = harness.model
        harness.tick([.queued, .seeding, .paused])
        #expect(harness.fake.begins.isEmpty && model.sleepStatus == nil, "sırada bekleyen ve gönderilen torrent engel almaz")

        harness.tick([.downloading])
        #expect(harness.fake.begins == [false])
        #expect(model.sleepStatus == SleepGuard.Status(systemSleepPrevented: true))
        #expect(harness.count("Sleep prevented while transfers move data") == 1)
        #expect(harness.count("Power while sleep is prevented: power source ac, battery 80% (charging)") == 1)
        #expect(model.powerAdvice == [.lidClosesSleep, .displayMaySleep])
        #expect(model.toast == nil, "kısa bir indirme duyurulmaz")

        harness.tick([.downloading], after: 3.9)
        #expect(model.toast == nil)
        harness.tick([.downloading], after: 1.1)
        #expect(model.toast?.message == model.settings.t(.toastSleepPrevented))
        model.toast = nil
        harness.tick([.downloading], after: 20)
        #expect(model.toast == nil, "bir kez duyurulur")
        #expect(harness.fake.begins == [false] && harness.fake.ends == 0)
        // Günlük özetlerinde yol ya da ad yok.
        #expect(!harness.messages.contains { $0.contains("file-") || $0.contains("/") })
    }

    @Test func unverifiedPreventionIsAWarning() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.fake.verifies = false
        harness.tick([.uploading])
        #expect(harness.model.sleepStatus?.unverified == true)
        #expect(harness.log.entries.contains { $0.level == .warning && $0.message.hasPrefix("Sleep prevention was requested but does not appear") })
        harness.tick([.uploading], after: 5)
        #expect(harness.model.toast?.message == harness.model.settings.t(.toastSleepUnverified))
        // Bırakıldıktan sonra hâlâ görünen engel de uyarıdır.
        harness.fake.stillPresentAfterEnd = true
        harness.model.settings.preventSleep = false
        harness.model.sleepSettingsChanged()
        #expect(harness.log.entries.contains { $0.level == .warning && $0.message.hasPrefix("Sleep prevention was released but still appears") })
    }

    /// Biten indirmenin ardından sıradaki (araya sırada bekleme ve boş yenilemeler girer) engeli bırakmaz ve yeniden
    /// duyurmaz; bütün aktarımlar bitince 30 sn sonra bırakılır ve bir kez duyurulur.
    @Test func backToBackTransfersDoNotFlapAndAllDoneRestores() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let model = harness.model
        harness.tick([.downloading, .queued])
        harness.tick([.downloading, .queued], after: 6)
        #expect(model.toast?.message == model.settings.t(.toastSleepPrevented))
        model.toast = nil
        for _ in 0..<4 {
            // Biri bitti, sıradaki henüz başlamadı (aria2 sırası, rclone'un sırası, Transmission'ın durum değişimi).
            harness.tick([.completed, .queued], after: 1)
            harness.tick([.completed, .queued], after: 3)
            harness.tick([.completed, .checking], after: 20)
            harness.tick([.completed, .downloading], after: 3)
        }
        #expect(harness.fake.begins == [false] && harness.fake.ends == 0)
        #expect(model.toast == nil)
        #expect(harness.count("Sleep prevention released") == 0)

        // Hepsi bitti: bekleme dolmadan bırakılmaz.
        harness.tick([.completed, .seeding], after: 1)
        harness.tick([.completed, .seeding], after: 29)
        #expect(harness.fake.ends == 0 && model.sleepStatus != nil)
        harness.tick([.completed, .seeding], after: 1)
        #expect(harness.fake.ends == 1 && model.sleepStatus == nil)
        #expect(model.toast?.message == model.settings.t(.toastSleepRestored))
        #expect(harness.count("Sleep prevention released; the Mac uses its normal sleep settings again") == 1)
        #expect(model.powerAdvice.isEmpty && model.powerSnapshot == nil)
        model.toast = nil
        harness.tick([.completed, .seeding], after: 60)
        #expect(harness.fake.ends == 1 && model.toast == nil)
    }

    /// Birkaç saniyelik bir indirme: engel alınır, bırakılır, hiçbir bildirim gösterilmez.
    @Test func aShortDownloadShowsNoToasts() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.tick([.downloading])
        harness.tick([.completed], after: 2)
        harness.tick([.completed], after: 30)
        #expect(harness.fake.begins == [false] && harness.fake.ends == 1)
        #expect(harness.model.toast == nil)
        #expect(harness.count("Sleep prevention released") == 1)
    }

    /// Aktarım sürerken ayarlar hemen uygulanır: engel kapanınca bırakılır, açılınca alınır, ekran engeli eklenir ve
    /// kaldırılır (sistem engeli bırakılmadan). Ekran engeli tutulurken "ekran kararabilir" önerisi gösterilmez.
    @Test func settingChangesWhileActiveApplyAtOnce() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let model = harness.model
        let settings = model.settings
        harness.tick([.downloading])
        harness.tick([.downloading], after: 6)

        settings.keepDisplayAwake = true
        model.sleepSettingsChanged()
        #expect(harness.fake.begins == [false, true] && harness.fake.ends == 0)
        #expect(model.sleepStatus?.displaySleepPrevented == true)
        #expect(model.powerAdvice == [.lidClosesSleep])
        #expect(harness.count("The display is kept awake too (as caffeinate -d); verified in the system's assertion list (setting changed)") == 1)

        settings.keepDisplayAwake = false
        model.sleepSettingsChanged()
        #expect(harness.fake.begins == [false, true, false] && harness.fake.ends == 0)
        #expect(model.powerAdvice == [.lidClosesSleep, .displayMaySleep])
        #expect(harness.count("The display may sleep again") == 1)

        model.toast = nil
        settings.preventSleep = false
        model.sleepSettingsChanged()
        #expect(harness.fake.ends == 1 && model.sleepStatus == nil)
        #expect(model.toast?.message == settings.t(.toastSleepRestored))
        harness.tick([.downloading], after: 10)
        #expect(harness.fake.begins.count == 3, "kapalıyken engel alınmaz")

        // Ekran ayarı açıkken engel açılınca ekran engeli de alınır; doğrulanmazsa uyarı yazılır.
        settings.keepDisplayAwake = true
        harness.fake.displayVerifies = false
        settings.preventSleep = true
        model.sleepSettingsChanged()
        #expect(harness.fake.begins == [false, true, false, true])
        #expect(model.sleepStatus?.unverified == true && model.sleepStatus?.systemSleepPrevented == true)
        #expect(harness.log.entries.contains { $0.level == .warning && $0.message.hasPrefix("Keeping the display awake was requested") })
        #expect(model.powerAdvice.contains(.displayMaySleep), "ekran engeli doğrulanmadı: ekran kararabilir")
    }

    /// Güç durumu yalnızca engel tutulurken ve aralıkla okunur; yalnızca yeni uyarılar günlüğe yazılır ve bildirilir.
    @Test func onlyNewPowerWarningsAreAnnounced() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let model = harness.model
        // %4 pilde aktarımlar duraklatılırdı (madde 445, `BatteryPauseTests`): burada yalnızca uyarılar sınanır.
        model.settings.pauseOnCriticalBattery = false
        harness.tick([.paused], after: 120)
        #expect(harness.powerReads == 0, "engel yokken güç okunmaz")
        harness.tick([.downloading])
        #expect(harness.powerReads == 1)
        harness.tick([.downloading], after: 6)
        model.toast = nil

        harness.power = PowerSnapshot(source: .battery, hasBattery: true, batteryPercent: 64)
        harness.tick([.downloading], after: 50)
        #expect(harness.powerReads == 1 && model.toast == nil, "aralık dolmadan okunmaz")
        harness.tick([.downloading], after: 4)
        #expect(harness.powerReads == 2)
        #expect(model.powerAdvice == [.onBattery, .lidClosesSleep, .displayMaySleep])
        #expect(model.toast?.message == model.settings.t(.adviceOnBattery, model.settings.percent(0.64)))
        #expect(harness.count("Power warning: onBattery; power source battery, battery 64%") == 1)

        model.toast = nil
        harness.tick([.downloading], after: 60)
        #expect(harness.powerReads == 3 && model.toast == nil, "aynı uyarı yeniden bildirilmez")

        harness.power = PowerSnapshot(source: .battery, hasBattery: true, batteryPercent: 15, lowPowerMode: true)
        harness.tick([.downloading], after: 60)
        #expect(model.toast?.message == model.settings.t(.adviceBatteryLow, model.settings.percent(0.15)), "en önemlisi bildirilir")
        #expect(harness.count("Power warning: batteryLow") == 1 && harness.count("Power warning: lowPowerMode") == 1)

        harness.power = PowerSnapshot(source: .battery, hasBattery: true, batteryPercent: 4, lowPowerMode: true)
        harness.tick([.downloading], after: 60)
        #expect(model.toast?.message == model.settings.t(.adviceBatteryCritical, model.settings.percent(0.04)))
        #expect(harness.count("Power warning: lowPowerMode") == 1)

        model.toast = nil
        harness.power = PowerSnapshot(source: .ac, hasBattery: true, batteryPercent: 5, isCharging: true)
        harness.tick([.downloading], after: 60)
        #expect(model.toast == nil)
        #expect(harness.count("Power adapter connected") == 1)
        #expect(model.powerAdvice == [.lidClosesSleep, .displayMaySleep])

        // Bırakıldıktan sonra güç okunmaz.
        harness.tick([.completed], after: 1)
        harness.tick([.completed], after: 30)
        let reads = harness.powerReads
        harness.tick([.completed], after: 600)
        #expect(harness.powerReads == reads)
    }

    /// Çıkış: engel duyurulmadan bırakılır; çıkarken süren son yenileme engeli yeniden almaz.
    @Test func quittingReleasesTheGuard() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let model = harness.model
        harness.tick([.downloading])
        harness.tick([.downloading], after: 6)
        model.toast = nil
        await model.prepareForTermination()
        #expect(harness.fake.ends == 1 && !harness.fake.isHeld && model.sleepStatus == nil)
        #expect(model.toast == nil)
        harness.tick([.downloading], after: 1)
        model.sleepSettingsChanged()
        #expect(harness.fake.begins == [false] && harness.fake.ends == 1)
    }

    /// Gerçek engel (kısa süre): model aktarım sürerken sistemin listesine kendi adıyla girer, çıkışta listeden çıkar.
    @Test func realAssertionIsHeldAndReleasedOnQuit() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let model = harness.model
        let reason = "Descarcator test model \(UUID().uuidString)"
        let real = SleepGuard(reason: reason)
        defer { real.end() }
        model.sleepGuard = real
        harness.tick([.downloading])
        #expect(model.sleepStatus == SleepGuard.Status(systemSleepPrevented: true))
        #expect(SleepAssertion.activeAssertionNames().contains(reason))
        model.settings.keepDisplayAwake = true
        model.sleepSettingsChanged()
        #expect(model.sleepStatus?.displaySleepPrevented == true)
        #expect(SleepAssertion.activeAssertionNames().contains(reason + " (display)"))
        await model.prepareForTermination()
        let names = SleepAssertion.activeAssertionNames()
        #expect(!names.contains(reason) && !names.contains(reason + " (display)"))
        #expect(harness.count("Sleep prevention released; the Mac uses its normal sleep settings again") == 1)
    }

    /// Eski sürümlerin ayarlarında anahtar yoktur: kapalı; kalıcıdır; sıfırlama kapatır.
    @Test func keepDisplayAwakeIsBackwardCompatible() throws {
        let store = try TestDefaults("DescarcatorPowerSetting")
        let defaults = store.defaults
        defer { store.remove() }
        defaults.set(false, forKey: "preventSleep")
        let old = AppSettings(defaults: defaults, bundle: .main)
        #expect(!old.preventSleep && !old.keepDisplayAwake)
        old.keepDisplayAwake = true
        #expect(AppSettings(defaults: defaults, bundle: .main).keepDisplayAwake)
        old.resetAll()
        let reset = AppSettings(defaults: defaults, bundle: .main)
        #expect(reset.preventSleep && !reset.keepDisplayAwake)
        #expect(defaults.object(forKey: "keepDisplayAwake") == nil)
    }
}

/// Gerçek bir aria2 indirmesi (yavaş sunucu): yenileme engeli alır, indirme bitince bekleme sonunda bırakır. Sahte engel
/// ve kısa bekleme; `AppModelTests` ile aynı sırada çalışır.
extension AppModelTests {
    @Test func aLiveDownloadHoldsAndReleasesTheSleepGuard() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let fake = FakeSleepGuard()
        model.sleepGuard = fake
        model.sleepHold = SleepHoldMachine(releaseGrace: .seconds(2), announceDelay: .seconds(1))
        model.powerProvider = { PowerSnapshot(source: .ac, hasBattery: false) }
        fixture.settings.preventSleep = true
        await model.launch()

        let www = fixture.root.appendingPathComponent("www", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        try Self.pseudoRandom(count: 1_500_000, seed: 87).write(to: www.appendingPathComponent("uyku.bin"))
        let (server, port) = try await Self.slowServer(www, bwlimit: "400k")
        defer { Task { await server.terminate(gracePeriod: 2) } }
        #expect(await model.add([try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/uyku.bin"))], directory: fixture.downloads).isEmpty)
        #expect(await waitUntil(model) { model.transfers.first?.status == .downloading && model.sleepStatus != nil })
        #expect(fake.begins == [false] && fake.ends == 0)
        #expect(model.powerAdvice == [.displayMaySleep])
        #expect(await waitUntil(model) { model.transfers.first?.status == .completed })
        #expect(await waitUntil(model, timeout: 10) { model.sleepStatus == nil })
        #expect(fake.begins == [false] && fake.ends == 1)
    }
}
