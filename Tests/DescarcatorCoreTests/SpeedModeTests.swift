// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Alternatif hız kipi (madde 14): geçerli sınırların tek kuralı, zamanlama ve motorlara giden değerler.
@Suite struct SpeedModeTests {
    /// Kip açıkken alternatif sınırlar normal sınırların yerine geçer (Transmission'daki gibi; daha yüksekse de);
    /// alternatif sınır hiçbir zaman sınırsız değildir.
    @Test func alternativeLimitsReplaceTheNormalOnes() {
        let normal = SpeedLimits(downloadKB: 800, uploadKB: 0)
        let alternative = SpeedLimits(downloadKB: 40, uploadKB: 20)
        #expect(AlternativeSpeed.inEffect(normal: normal, alternative: alternative, isOn: false) == normal)
        #expect(AlternativeSpeed.inEffect(normal: normal, alternative: alternative, isOn: true) == SpeedLimits(download: 40_000, upload: 20_000))
        let higher = SpeedLimits(downloadKB: 5_000, uploadKB: 5_000)
        #expect(AlternativeSpeed.inEffect(normal: normal, alternative: higher, isOn: true).download == 5_000_000)
        #expect(AlternativeSpeed.inEffect(normal: normal, alternative: SpeedLimits(), isOn: true) == SpeedLimits(download: 1_000, upload: 1_000))
        #expect(SpeedLimits(download: -5, upload: -1) == .unlimited)
    }

    /// Günler Transmission'ın bit maskesidir; aralık başlangıçta açılır, bitişte kapanır, gece yarısını geçen aralık
    /// başladığı güne aittir, başlangıç ile bitiş aynıysa bütün gün. Saat dilimi takvimden gelir.
    @Test func scheduleFollowsDaysTimesAndMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Bucharest"))
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) throws -> Date {
            // 2026-10-19 bir Pazartesi.
            try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute, second: second)))
        }
        let monday = SpeedSchedule.bit(weekday: 2)
        let friday = SpeedSchedule.bit(weekday: 6)
        #expect(SpeedSchedule.bit(weekday: 1) == 1 && SpeedSchedule.bit(weekday: 7) == 64)
        let office = SpeedSchedule(days: monday, start: 9 * 60, end: 17 * 60)
        #expect(office.isActive(at: try at(19, 9), calendar: calendar))
        #expect(office.isActive(at: try at(19, 16, 59), calendar: calendar))
        #expect(!office.isActive(at: try at(19, 17), calendar: calendar))
        #expect(!office.isActive(at: try at(19, 8, 59), calendar: calendar))
        #expect(!office.isActive(at: try at(20, 10), calendar: calendar), "Salı seçilmedi")

        let night = SpeedSchedule(days: friday, start: 22 * 60, end: 6 * 60)
        #expect(night.isActive(at: try at(23, 23), calendar: calendar), "Cuma 23.00")
        #expect(night.isActive(at: try at(24, 5, 59), calendar: calendar), "Cumartesi sabahı Cuma'nın aralığıdır")
        #expect(!night.isActive(at: try at(24, 6), calendar: calendar))
        #expect(!night.isActive(at: try at(24, 23), calendar: calendar), "Cumartesi seçilmedi")
        #expect(!night.isActive(at: try at(23, 5), calendar: calendar), "Cuma sabahı Perşembe'nin aralığıdır")

        let allDay = SpeedSchedule(days: monday, start: 600, end: 600)
        #expect(allDay.isActive(at: try at(19, 0), calendar: calendar))
        #expect(allDay.isActive(at: try at(19, 23, 59), calendar: calendar))
        #expect(!allDay.isActive(at: try at(20, 12), calendar: calendar))
        #expect(!SpeedSchedule(days: 0, start: 0, end: 600).isActive(at: try at(19, 1), calendar: calendar))
        // Yaz saatinden kışa geçilen gece (2026-10-25 04.00 → 03.00) yerel saat kullanılır.
        let sunday = SpeedSchedule(days: SpeedSchedule.bit(weekday: 1), start: 3 * 60, end: 4 * 60)
        #expect(sunday.isActive(at: try at(25, 3, 30), calendar: calendar))
        // Uykuda geçilen sınırlar: 12.00 ile ertesi gün 09.30 arasında kip kapandı ve yeniden açıldı (durum aynı görünse de).
        let weekdays = SpeedSchedule(days: monday | SpeedSchedule.bit(weekday: 3), start: 9 * 60, end: 17 * 60)
        #expect(weekdays.changes(between: try at(19, 12), and: try at(20, 9, 30), calendar: calendar))
        #expect(!weekdays.changes(between: try at(19, 12), and: try at(19, 16, 59), calendar: calendar))
        #expect(weekdays.changes(between: try at(19, 16, 59), and: try at(19, 17, 0, 1), calendar: calendar))
        #expect(!weekdays.changes(between: try at(19, 18), and: try at(19, 17), calendar: calendar), "geri giden saat")
        #expect(weekdays.changes(between: try at(1, 12), and: try at(19, 12), calendar: calendar), "sekiz günden uzun")
        // Geçersiz değerler sınırlara oturtulur.
        #expect(SpeedSchedule(days: 0xFFFF, start: -5, end: 5_000) == SpeedSchedule(days: 127, start: 0, end: 1_439))
    }

    /// Transmission'a normal ve alternatif sınırlar ile kip gider (KB/sn); daemon'un kendi zamanlayıcısı hep kapalıdır.
    /// settings.json da aynı değerleri taşır.
    @Test func transmissionGetsBothLimitSetsAndTheMode() {
        let settings = TransmissionConfiguration.Settings(downloadLimit: 800_000, uploadLimit: 0, altSpeedEnabled: true,
                                                          altDownloadLimit: 40_000, altUploadLimit: 0)
        let values = settings.speedValues
        #expect(values["speed-limit-down-enabled"] == true && values["speed-limit-down"]?.int == 800)
        #expect(values["speed-limit-up-enabled"] == false)
        #expect(values["alt-speed-enabled"] == true && values["alt-speed-down"]?.int == 40)
        #expect(values["alt-speed-up"]?.int == 1, "alternatif sınır en az 1 KB/sn")
        #expect(values["alt-speed-time-enabled"] == false)
        for (key, value) in values { #expect(settings.sessionValues[key] == value, "\(key)") }
        let file = TransmissionConfiguration.settings(existing: ["alt-speed-time-enabled": true, "alt-speed-time-begin": 60], port: 1,
                                                      user: "u", password: "p", downloadDirectory: URL(fileURLWithPath: "/tmp"),
                                                      settings: settings)
        #expect(file["alt-speed-enabled"] == true && file["alt-speed-down"]?.int == 40 && file["alt-speed-time-enabled"] == false)
        #expect(TransmissionConfiguration.Settings().speedValues["alt-speed-enabled"] == false)
    }

    /// aria2'ye ve rclone'a geçerli sınırlar gider (bayt/sn; rclone "YÜKLEME:İNDİRME").
    @Test func aria2AndRcloneGetTheLimitsInEffect() {
        let limits = SpeedLimits(download: 40_000, upload: 0)
        #expect(Aria2Configuration.speedOptions(limits) == ["max-overall-download-limit": "40000", "max-overall-upload-limit": "0"])
        #expect(Aria2Configuration.Settings(downloadLimit: 40_000).runtimeOptions["max-overall-download-limit"] == "40000")
        #expect(RcloneClient.bandwidthRate(download: limits.download, upload: limits.upload) == "off:40000B")
    }
}
