// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Bir motorun toplam hız sınırları (bayt/sn; 0 sınırsız).
public struct SpeedLimits: Equatable, Sendable {
    public var download: Int64
    public var upload: Int64

    public init(download: Int64 = 0, upload: Int64 = 0) {
        self.download = max(0, download)
        self.upload = max(0, upload)
    }

    /// Ayarlardaki KB/sn değerlerinden (1 KB = 1000 bayt, Transmission'ın `speed-units` birimi).
    public init(downloadKB: Int, uploadKB: Int) {
        self.init(download: Int64(max(0, downloadKB)) * 1000, upload: Int64(max(0, uploadKB)) * 1000)
    }

    public static let unlimited = SpeedLimits()
}

/// Alternatif hız kipi ("kaplumbağa", madde 14): kendi indirme ve gönderme sınırları vardır ve açıkken normal sınırların
/// yerine geçer (Transmission'daki gibi: alternatif sınır normalden yüksekse kip hızlandırır da). Üç motor aynı kuralı
/// izler; şu an geçerli sınırların tek kaynağı `inEffect`'tir.
public enum AlternativeSpeed {
    /// KB/sn. Sınırsız seçeneği yoktur: Transmission'ın `alt-speed-down/up` değerleri her zaman bir sınırdır.
    public static let limitRange = 1...1_000_000
    /// Transmission'ın varsayılanı (50 KB/sn).
    public static let defaultLimitKB = 50

    /// Şu an geçerli sınırlar: kip açıksa alternatif sınırlar, değilse normal sınırlar.
    public static func inEffect(normal: SpeedLimits, alternative: SpeedLimits, isOn: Bool) -> SpeedLimits {
        guard isOn else { return normal }
        // Alternatif sınır hiçbir zaman "sınırsız" değildir (en az 1 KB/sn).
        return SpeedLimits(download: max(1000, alternative.download), upload: max(1000, alternative.upload))
    }
}

/// Alternatif hız kipinin zamanlaması (madde 14): seçilen günlerde başlangıç ve bitiş saati arasında. Uygulama her
/// yenilemede (1–3 sn) saatten yeniden hesaplar; uyku, saat ve saat dilimi değişiklikleri böylece kendiliğinden
/// karşılanır. Transmission'ın kendi zamanlayıcısı (`alt-speed-time-enabled`) kullanılmaz: aria2 ve rclone'da zamanlayıcı
/// yoktur ve iki ayrı zamanlayıcı aynı anda karar verirdi.
public struct SpeedSchedule: Codable, Equatable, Sendable {
    /// Transmission'ın `alt-speed-time-day` bit maskesi: Pazar 1, Pazartesi 2, … Cumartesi 64; 127 her gün.
    public var days: Int
    /// Gece yarısından sonraki dakika (0…1439).
    public var start: Int
    public var end: Int

    public static let everyDay = 127
    public static let minuteRange = 0...1_439
    /// Transmission'ın varsayılanları: 09.00–17.00.
    public static let defaultStart = 540
    public static let defaultEnd = 1_020

    public init(days: Int = SpeedSchedule.everyDay, start: Int = SpeedSchedule.defaultStart, end: Int = SpeedSchedule.defaultEnd) {
        self.days = days & Self.everyDay
        self.start = min(max(start, Self.minuteRange.lowerBound), Self.minuteRange.upperBound)
        self.end = min(max(end, Self.minuteRange.lowerBound), Self.minuteRange.upperBound)
    }

    /// `Calendar` hafta günü (1 Pazar … 7 Cumartesi) için bit.
    public static func bit(weekday: Int) -> Int { 1 << ((weekday - 1) % 7) }

    public func includes(weekday: Int) -> Bool { days & Self.bit(weekday: weekday) != 0 }

    /// Bu anda kip açık olmalı mı. Bitiş başlangıçtan önceyse aralık gece yarısını geçer ve başladığı günün sayılır (22.00
    /// Cuma – 06.00 Cumartesi, Cuma seçiliyse); başlangıç ile bitiş aynıysa seçilen günlerin tamamı.
    public func isActive(at date: Date, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        guard let weekday = parts.weekday else { return false }
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        if start == end { return includes(weekday: weekday) }
        if start < end { return includes(weekday: weekday) && start <= minute && minute < end }
        if minute >= start { return includes(weekday: weekday) }
        if minute < end { return includes(weekday: weekday == 1 ? 7 : weekday - 1) }
        return false
    }

    /// İki an arasında (başlangıç hariç) kipin durumu bir kez bile değişti mi. Mac uyurken ya da saat ileri alınınca
    /// iki sınır birden geçilebilir (17.00 kapanış ve ertesi sabah 09.00 açılış): son geçilen sınır şimdiki durumu
    /// verir ve kullanıcının arada yaptığı elle seçim artık geçerli değildir. Dakika dakika bakılır; normal yenilemelerde
    /// (1–3 sn) en çok bir adımdır, sekiz günden uzun aralıklarda zamanlama her durumda değişmiştir.
    public func changes(between start: Date, and end: Date, calendar: Calendar = .current) -> Bool {
        guard end > start else { return false }
        let state = isActive(at: end, calendar: calendar)
        guard end.timeIntervalSince(start) <= 8 * 86_400 else {
            return (0..<(7 * 1_440)).contains { isActive(at: end.addingTimeInterval(-Double($0) * 60), calendar: calendar) != state }
        }
        if isActive(at: start, calendar: calendar) != state { return true }
        guard var moment = calendar.dateInterval(of: .minute, for: start)?.end else { return false }
        while moment < end {
            if isActive(at: moment, calendar: calendar) != state { return true }
            moment = moment.addingTimeInterval(60)
        }
        return false
    }
}
