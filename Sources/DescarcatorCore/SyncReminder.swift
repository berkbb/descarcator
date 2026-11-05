// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Madde 116 (Copiator 1.1.0'daki eski yedek hatırlatması gibi): yalnızca "Şimdi Eşitle" ile çalışan (aralıksız) bir çift
/// ayarlanan gün sayısı kadar başarıyla eşitlenmediyse hatırlatılır. Hatırlatma hiçbir şeyi kendiliğinden çalıştırmaz;
/// aynı çift için günde en çok bir kez gelir (`SyncPair.lastReminded`). Hangi çiftin hatırlatılacağına burada, saatten ve
/// çiftin kaydından karar verilir; diskin takılı olup olmadığına ve çalışmanın sürüp sürmediğine uygulama bakar.
public enum SyncReminder {
    /// Ayarın varsayılanı (gün); 0 kapalı.
    public static let defaultDays = 7
    /// Ayarlarda sunulan değerler (gün; 0 kapalı).
    public static let choices = [0, 3, 7, 14, 30]
    /// Aynı çiftin iki hatırlatması arasındaki en kısa süre.
    public static let minimumGap: TimeInterval = 86_400

    /// Ayarda saklanan değer sunulanlardan biri değilse varsayılan kullanılır.
    public static func sanitized(_ days: Int?) -> Int {
        days.flatMap { choices.contains($0) ? $0 : nil } ?? defaultDays
    }

    /// Son başarılı çalışma. Madde 116'dan önceki kayıtlarda yoktur: son çalışma hatasız bittiyse (özeti var, hatası yok)
    /// onun anı, yoksa çiftin oluşturulduğu an sayılır.
    public static func lastSuccess(of pair: SyncPair) -> Date {
        if let success = pair.lastSuccess { return success }
        if let run = pair.lastRun, pair.lastSummary != nil, pair.lastError == nil { return run }
        return pair.createdAt
    }

    /// Son başarılı çalışmadan bu yana geçen tam gün sayısı (saat geri alındıysa 0).
    public static func daysSinceSuccess(_ pair: SyncPair, now: Date) -> Int {
        max(0, Int(now.timeIntervalSince(lastSuccess(of: pair)) / 86_400))
    }

    /// Çift hiç başarıyla eşitlenmedi mi (eski kayıtlarda son çalışma da başarılı sayılmadıysa).
    public static func neverSucceeded(_ pair: SyncPair) -> Bool {
        pair.lastSuccess == nil && !(pair.lastRun != nil && pair.lastSummary != nil && pair.lastError == nil)
    }

    /// Elle çalışan çift `days` gündür başarıyla eşitlenmedi mi (0: ayar kapalı, hiçbir çift).
    public static func isOverdue(_ pair: SyncPair, days: Int, now: Date) -> Bool {
        guard days > 0, pair.intervalMinutes == nil else { return false }
        return now.timeIntervalSince(lastSuccess(of: pair)) >= Double(days) * 86_400
    }

    /// Çift yeniden hatırlatılabilir mi: hiç hatırlatılmadı ya da son hatırlatmanın üzerinden en az bir gün geçti (saat bir
    /// günden fazla geri alındıysa da; yoksa ileri tarihli bir kayıt hatırlatmayı hep susturur).
    public static func canRemind(_ pair: SyncPair, now: Date) -> Bool {
        guard let last = pair.lastReminded else { return true }
        return abs(now.timeIntervalSince(last)) >= minimumGap
    }
}
