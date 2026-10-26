// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import DescarcatorCore
import Foundation

// MARK: - Alternatif hız kipi (madde 14)

/// "Kaplumbağa" kipi üç motora birden uygulanır: Transmission'a kendi `alt-speed-*` ayarlarıyla, aria2'ye
/// `max-overall-download-limit`/`max-overall-upload-limit` ile, rclone'a `core/bwlimit` ile. Şu an geçerli sınırların tek
/// kaynağı `AppSettings.limitsInEffect`'tir; motor başlatmaları (açılış, kum havuzu, çökme sonrası) aynı değerleri okur ve
/// başladıktan sonra yeniden alır. Zamanlamayı uygulama yapar (Transmission'ın zamanlayıcısı kapalıdır): her yenilemede
/// saatten hesaplanır ve kip yalnızca başlangıç ya da bitiş geçilince değiştirilir; arada kullanıcı elle değiştirebilir.
extension AppModel {
    /// Kipi açar ya da kapatır (araç çubuğu, menü, menü çubuğu, Ayarlar).
    func setAlternativeSpeed(_ isOn: Bool) {
        guard settings.altSpeedEnabled != isOn else { return }
        settings.altSpeedEnabled = isOn
        applySpeedLimits()
    }

    func toggleAlternativeSpeed() { setAlternativeSpeed(!settings.altSpeedEnabled) }

    /// Geçerli sınırları çalışan bütün motorlara gönderir (yeniden başlatmadan).
    func applySpeedLimits() {
        Task { await pushSpeedLimits() }
    }

    func pushSpeedLimits() async {
        for kind in EngineKind.allCases { await pushSpeedLimits(to: kind) }
    }

    /// Tek motorun hız sınırları: Transmission'a normal ve alternatif sınırlar ile kip, öbürlerine geçerli sınırlar.
    func pushSpeedLimits(to kind: EngineKind) async {
        switch kind {
        case .aria2: try? await aria2.client?.setSpeedLimits(settings.limitsInEffect)
        case .transmission: try? await transmission.client?.setSession(settings.transmissionSettings.speedValues)
        case .rclone: try? await rclone.client?.setBandwidth(settings.limitsInEffect)
        }
    }

    /// Zamanlamayı şimdiki saate göre uygular. Başlangıç geçilince kip açılır, bitiş geçilince kapanır; aynı aralıkta
    /// kullanıcının elle yaptığı değişiklik bir sonraki sınıra kadar kalır. Son hesaplamadan bu yana (uyku, ileri alınan
    /// saat) bir sınır geçildiyse son sınırın durumu uygulanır; saat geri alındıysa ya da ilk kez hesaplanıyorsa
    /// zamanlamanın şimdiki durumu.
    func updateSpeedSchedule() {
        guard settings.altSpeedScheduled else {
            scheduledAltSpeed = nil
            lastScheduleCheck = nil
            return
        }
        let now = clock()
        let schedule = settings.altSpeedSchedule
        let scheduled = schedule.isActive(at: now)
        defer {
            scheduledAltSpeed = scheduled
            lastScheduleCheck = now
        }
        guard let previous = scheduledAltSpeed, let last = lastScheduleCheck, now >= last else {
            setAlternativeSpeed(scheduled)
            return
        }
        if previous != scheduled || schedule.changes(between: last, and: now) { setAlternativeSpeed(scheduled) }
    }

    /// Zamanlama açıldı, kapandı ya da saatleri, günleri değişti: kip hemen yeni zamanlamaya uyar.
    func speedScheduleChanged() {
        scheduledAltSpeed = nil
        lastScheduleCheck = nil
        updateSpeedSchedule()
    }

    /// Uyanınca, saat ya da saat dilimi değişince zamanlama yenilemeyi beklemeden hesaplanır.
    func observeClockChanges() {
        guard speedScheduleObservers.isEmpty else { return }
        let handler: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor in self?.updateSpeedSchedule() }
        }
        speedScheduleObservers = [
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: handler),
            NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main, using: handler),
            NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main, using: handler),
        ]
    }

    func stopObservingClockChanges() {
        for observer in speedScheduleObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        speedScheduleObservers = []
    }
}
