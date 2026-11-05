// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Uyku engeli ve güç önerileri (Copiator'dan uyarlandı)

/// Copiator engeli iş başına tutar; Descarcator herhangi bir aktarım veri taşırken tutar. Art arda başlayıp biten
/// aktarımlar engeli ve bildirimleri oynatmasın diye kararlar `SleepHoldMachine`'dedir (bırakmadan önce 30 sn, duyurmadan
/// önce 5 sn). Her yenilemede (`updateActivity`) ve uyku ayarları değişince değerlendirilir. Olaylar uygulama günlüğüne
/// yazılır: özetlerde yol ya da ad yoktur.
extension AppModel {
    /// `pmset -g assertions` ve Etkinlik Monitörü'nde görünen ad (ekran engeli " (display)" ekiyle).
    static let sleepReason = "Descarcator: transfers in progress"

    /// Veri taşıyan bir aktarım var mı (sırada bekleyen ve gönderilen torrentler sayılmaz).
    var transfersMoveData: Bool {
        transfers.contains { $0.status.isActive && $0.status != .queued }
    }

    /// Engeli alır, bırakır, duyurur; ekran ayarı değiştiyse engeli yeniler; engel tutulurken güç durumunu aralıkla okur.
    func updateSleepGuard() {
        let now = sleepClock()
        for event in sleepHold.update(active: transfersMoveData, enabled: settings.preventSleep, now: now) {
            switch event {
            case .acquire: beginSleepGuard()
            case .announce: announceSleepGuard()
            case .release(let announce): endSleepGuard(announce: announce)
            }
        }
        guard sleepHold.isHeld else { return }
        if settings.keepDisplayAwake != sleepKeepsDisplay {
            applyDisplaySetting()
        } else if let lastPowerCheck, now - lastPowerCheck >= powerCheckInterval {
            refreshPower(announceAll: false)
        }
    }

    /// Ayarlar › Genel'de "Mac'in uyumasını engelle" ya da "Ekranı da açık tut" değişti: aktarımlar sürerken hemen
    /// uygulanır (engel alınır, bırakılır ya da ekran engeli eklenir veya kaldırılır).
    func sleepSettingsChanged() {
        guard !isTerminating else { return }
        updateSleepGuard()
    }

    /// Çıkış: engel beklemeden ve duyurmadan bırakılır.
    func stopSleepGuardForQuit() {
        sleepHold.reset()
        endSleepGuard(announce: false)
    }

    /// Engeli alır ve sistemde doğrular, günlüğe yazar; güç önerilerini hesaplar.
    private func beginSleepGuard() {
        let keepDisplay = settings.keepDisplayAwake
        let status = sleepGuard.begin(keepDisplayAwake: keepDisplay)
        sleepStatus = status
        sleepKeepsDisplay = keepDisplay
        if status.systemSleepPrevented {
            appLog.info(.app, "Sleep prevented while transfers move data (idle system sleep, as caffeinate -i); verified in the system's assertion list")
        } else {
            appLog.warning(.app, "Sleep prevention was requested but does not appear in the system's assertion list; the Mac may sleep when idle")
        }
        logDisplayState(status, requested: keepDisplay, changed: false)
        refreshPower(announceAll: true)
    }

    /// Engel bir süredir tutuluyor ve aktarım sürüyor: kullanıcıya duyurulur (doğrulanmadıysa uyarı olarak).
    private func announceSleepGuard() {
        if sleepStatus?.systemSleepPrevented == true {
            showToast(settings.t(.toastSleepPrevented), systemImage: "cup.and.saucer.fill")
        } else {
            showToast(settings.t(.toastSleepUnverified), systemImage: "exclamationmark.triangle.fill")
        }
    }

    /// Engel tutulurken "Ekranı da açık tut" değişti: sistem engeli korunur, ekran engeli alınır ya da bırakılır.
    private func applyDisplaySetting() {
        let keepDisplay = settings.keepDisplayAwake
        let status = sleepGuard.begin(keepDisplayAwake: keepDisplay)
        sleepStatus = status
        sleepKeepsDisplay = keepDisplay
        logDisplayState(status, requested: keepDisplay, changed: true)
        refreshPower(announceAll: false)
    }

    private func logDisplayState(_ status: SleepGuard.Status, requested: Bool, changed: Bool) {
        let suffix = changed ? " (setting changed)" : ""
        if requested, status.displaySleepPrevented {
            appLog.info(.app, "The display is kept awake too (as caffeinate -d); verified in the system's assertion list\(suffix)")
        } else if requested {
            appLog.warning(.app, "Keeping the display awake was requested but does not appear in the system's assertion list\(suffix)")
        } else if changed {
            appLog.info(.app, "The display may sleep again; idle system sleep is still prevented\(suffix)")
        }
    }

    /// Engeli bırakır ve sistemde bırakıldığını doğrular.
    private func endSleepGuard(announce: Bool) {
        guard sleepStatus != nil || sleepGuard.isHeld else { return }
        let stillPresent = sleepGuard.end()
        sleepStatus = nil
        sleepKeepsDisplay = false
        powerAdvice = []
        powerSnapshot = nil
        lastPowerCheck = nil
        if stillPresent {
            appLog.warning(.app, "Sleep prevention was released but still appears in the system's assertion list")
        } else {
            appLog.info(.app, "Sleep prevention released; the Mac uses its normal sleep settings again")
        }
        if announce { showToast(settings.t(.toastSleepRestored), systemImage: "moon.zzz.fill") }
    }

    /// Güç durumunu okur ve önerileri günceller. Engel alınınca durum ve bütün öneriler günlüğe yazılır (bildirim yok: durum
    /// çubuğu gösterir); sonraki denetimlerde yalnızca yeni çıkan uyarılar (pille çalışmaya geçme, pilin azalması, Düşük Güç
    /// Modu) günlüğe yazılır ve en önemlisi bildirilir; adaptör takılınca bu da yazılır.
    func refreshPower(announceAll: Bool) {
        let snapshot = powerProvider()
        let previous = powerAdvice
        let previousSource = powerSnapshot?.source
        let advice = PowerAdvisor.advice(for: snapshot, keepDisplayAwake: sleepStatus?.displaySleepPrevented ?? false)
        powerSnapshot = snapshot
        powerAdvice = advice
        lastPowerCheck = sleepClock()
        // Pil kritik seviyede (madde 445): engel tutulurken pil beklemesi bu okumayla değerlendirilir.
        defer { evaluateBattery(snapshot) }
        if announceAll {
            let names = advice.isEmpty ? "none" : advice.map(\.rawValue).joined(separator: ", ")
            appLog.log(advice.contains(where: \.isWarning) ? .warning : .info, .app,
                       "Power while sleep is prevented: \(snapshot.logDescription); advice: \(names)")
            return
        }
        let warnings = PowerAdvisor.newWarnings(previous: previous, current: advice)
        for warning in warnings {
            appLog.warning(.app, "Power warning: \(warning.rawValue); \(snapshot.logDescription)")
        }
        if previousSource == .battery, snapshot.source == .ac {
            appLog.info(.app, "Power adapter connected; \(snapshot.logDescription)")
        }
        if let warning = warnings.first {
            showToast(warning.text(snapshot, settings), systemImage: warning.systemImage)
        }
    }
}
