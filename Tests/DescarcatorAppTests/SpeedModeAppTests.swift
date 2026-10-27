// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Alternatif hız kipi (madde 14) uygulamada: tek kaynaktan üç motora gider, motorların bildirdiği değerlerle doğrulanır;
/// kum havuzu yeniden başlatması, çökme sonrası yeniden başlatma ve uygulamanın yeniden açılması kipi korur. Zamanlama
/// yalnızca sınırlarda değiştirir; uyanma ve saat değişikliği hemen yeniden hesaplatır.
@MainActor @Suite(.serialized) struct SpeedModeAppTests {
    /// Motorların şu an bildirdiği sınırlar.
    struct Reported: Equatable, CustomStringConvertible {
        var aria2Download = "", aria2Upload = ""
        var transmissionAlt = false, transmissionAltDown = 0, transmissionAltUp = 0, transmissionDown = 0
        var transmissionScheduler = true
        var rcloneDownload: Int64 = 0, rcloneUpload: Int64 = 0
        var description: String {
            "aria2 \(aria2Download)/\(aria2Upload), transmission alt \(transmissionAlt) \(transmissionAltDown)/\(transmissionAltUp) "
                + "normal \(transmissionDown) scheduler \(transmissionScheduler), rclone \(rcloneDownload)/\(rcloneUpload)"
        }
    }

    static func reported(_ model: AppModel) async -> Reported? {
        guard let aria2 = try? await model.aria2.client?.globalOptions(),
              let session = try? await model.transmission.client?.call("session-get"),
              let rclone = try? await model.rclone.client?.bandwidth() else { return nil }
        return Reported(aria2Download: aria2["max-overall-download-limit"] ?? "", aria2Upload: aria2["max-overall-upload-limit"] ?? "",
                        transmissionAlt: session["alt-speed-enabled"]?.bool ?? false, transmissionAltDown: session["alt-speed-down"]?.int ?? 0,
                        transmissionAltUp: session["alt-speed-up"]?.int ?? 0, transmissionDown: session["speed-limit-down"]?.int ?? 0,
                        transmissionScheduler: session["alt-speed-time-enabled"]?.bool ?? true,
                        rcloneDownload: rclone.download, rcloneUpload: rclone.upload)
    }

    /// Normal sınırlar 800/300 KB/sn, alternatifler 40/20 KB/sn.
    static let normal = Reported(aria2Download: "800000", aria2Upload: "300000", transmissionAlt: false, transmissionAltDown: 40,
                                 transmissionAltUp: 20, transmissionDown: 800, transmissionScheduler: false,
                                 rcloneDownload: 800_000, rcloneUpload: 300_000)
    static let alternative = Reported(aria2Download: "40000", aria2Upload: "20000", transmissionAlt: true, transmissionAltDown: 40,
                                      transmissionAltUp: 20, transmissionDown: 800, transmissionScheduler: false,
                                      rcloneDownload: 40_000, rcloneUpload: 20_000)

    static func expectReported(_ model: AppModel, _ expected: Reported, _ step: String) async {
        let deadline = Date().addingTimeInterval(20)
        var last: Reported?
        while Date() < deadline {
            last = await reported(model)
            if last == expected { return }
            try? await Task.sleep(for: .milliseconds(200))
        }
        Issue.record("\(step): \(last?.description ?? "motor yanıt vermedi") ≠ \(expected)")
    }

    @Test(.enabled(if: allEnginesAvailable))
    func alternativeSpeedReachesEveryEngineAndSurvivesRestarts() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        settings.downloadLimitKB = 800
        settings.uploadLimitKB = 300
        settings.altDownloadLimitKB = 40
        settings.altUploadLimitKB = 20
        await model.launch()
        #expect(EngineKind.allCases.allSatisfy { model.engineStates[$0]?.isRunning == true })
        await Self.expectReported(model, Self.normal, "açılış")

        model.setAlternativeSpeed(true)
        #expect(settings.limitsInEffect == SpeedLimits(download: 40_000, upload: 20_000))
        await Self.expectReported(model, Self.alternative, "kip açıldı")

        // Kum havuzu yeniden başlatması (yeni klasör izni) aynı başlatma yolundan geçer.
        for kind in EngineKind.allCases { await model.restartForSandbox(kind, reason: "test restart") }
        await Self.expectReported(model, Self.alternative, "kum havuzu yeniden başlatması")

        // Çökme: motorlar SIGKILL ile öldürülür, Yeniden Başlat (`restartEngine` ile aynı adımlar) kipi geri getirir.
        for kind in EngineKind.allCases {
            let pid: Int32? = switch kind {
            case .aria2: await model.aria2.pid
            case .transmission: await model.transmission.pid
            case .rclone: await model.rclone.pid
            }
            kill(try #require(pid), SIGKILL)
        }
        #expect(await until(timeout: 15) { EngineKind.allCases.allSatisfy { if case .failed = model.engineStates[$0] { true } else { false } } })
        for kind in EngineKind.allCases {
            await model.stopEngine(kind)
            await model.startEngine(kind)
        }
        await Self.expectReported(model, Self.alternative, "çökme sonrası")

        model.setAlternativeSpeed(false)
        await Self.expectReported(model, Self.normal, "kip kapandı")
        model.setAlternativeSpeed(true)
        await Self.expectReported(model, Self.alternative, "kip yeniden açıldı")

        // Uygulama yeniden açılır: kip ayarlarda kalır, motorlar ilk başlatmada alternatif sınırlarla açılır.
        await fixture.shutdown()
        let reopened = AppModel(settings: settings, supportDirectory: fixture.root.appendingPathComponent("support", isDirectory: true),
                                keychain: RcloneKeychain(keychain: fixture.keychain.url))
        await reopened.launch()
        await Self.expectReported(reopened, Self.alternative, "yeniden açılış")
        await reopened.prepareForTermination()
    }

    /// Zamanlama kipi başlangıçta açar, bitişte kapatır; arada kullanıcının seçimi bir sonraki sınıra kadar kalır. Uykuda
    /// geçilen bir sınır uyanınca, geri alınan saat saat değişikliği bildirimiyle hemen uygulanır.
    @Test func scheduleSwitchesAtItsBoundariesAndAfterSleepOrClockChanges() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
            // 2026-10-19 Pazartesi; saat yerel saattir (Calendar.current), uygulamadaki gibi.
            try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute)))
        }
        var now = try at(19, 8)
        model.clock = { now }
        model.observeClockChanges()
        settings.altSpeedDays = SpeedSchedule.bit(weekday: 2) | SpeedSchedule.bit(weekday: 3)
        settings.altSpeedStart = 9 * 60
        settings.altSpeedEnd = 17 * 60
        settings.altSpeedScheduled = true
        model.speedScheduleChanged()
        #expect(!settings.altSpeedEnabled, "08.00: aralık dışında")

        now = try at(19, 9)
        model.updateSpeedSchedule()
        #expect(settings.altSpeedEnabled, "09.00: başladı")
        model.setAlternativeSpeed(false)
        now = try at(19, 12)
        model.updateSpeedSchedule()
        #expect(!settings.altSpeedEnabled, "elle kapatıldı: bir sonraki sınıra kadar kapalı")
        now = try at(20, 9, 30)
        model.updateSpeedSchedule()
        #expect(settings.altSpeedEnabled, "Salı 09.30: aralık yeniden başladı")

        // Mac 17.00'yi uykuda geçirdi: uyanınca kapanır.
        now = try at(20, 18)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: NSWorkspace.shared)
        #expect(await until(timeout: 5) { !settings.altSpeedEnabled })
        // Saat geri alındı (Salı 10.00): saat değişikliği bildirimiyle hemen açılır.
        now = try at(20, 10)
        NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
        #expect(await until(timeout: 5) { settings.altSpeedEnabled })
        // Seçilmeyen gün (Çarşamba) aralık dışında sayılır.
        now = try at(21, 10)
        model.updateSpeedSchedule()
        #expect(!settings.altSpeedEnabled)
        // Zamanlama kapatılınca kip olduğu gibi kalır ve artık değişmez.
        settings.altSpeedScheduled = false
        model.speedScheduleChanged()
        model.setAlternativeSpeed(true)
        now = try at(21, 23)
        model.updateSpeedSchedule()
        #expect(settings.altSpeedEnabled)
    }

    /// Eski ayarlarla açılan uygulama: yeni anahtarların varsayılanları (kapalı, 50 KB/sn, 09.00–17.00, her gün), bozuk
    /// değerler sınırlara oturtulur; eski anahtarlar silinmez.
    @Test func alternativeSpeedSettingsHaveDefaultsAndRanges() throws {
        let suite = "DescarcatorTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(700, forKey: "downloadLimitKB")
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        #expect(!settings.altSpeedEnabled && !settings.altSpeedScheduled)
        #expect(settings.altDownloadLimitKB == 50 && settings.altUploadLimitKB == 50)
        #expect(settings.altSpeedSchedule == SpeedSchedule(days: 127, start: 540, end: 1_020))
        #expect(settings.limitsInEffect == SpeedLimits(download: 700_000, upload: 0))
        defaults.set(0, forKey: "altDownloadLimitKB")
        defaults.set(5_000, forKey: "altSpeedEnd")
        defaults.set(999, forKey: "altSpeedDays")
        let clamped = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        #expect(clamped.altDownloadLimitKB == 1 && clamped.altSpeedEnd == 1_439 && clamped.altSpeedDays == 999 & 127)
        #expect(defaults.integer(forKey: "downloadLimitKB") == 700)
    }
}
