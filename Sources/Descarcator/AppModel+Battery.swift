// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Pil kritik seviyede (madde 445, Copiator 1.1.0'dan)

/// Mac pille çalışırken pil `PowerAdvisor.criticalBatteryPercent` altına inince (ayar açıksa, varsayılan) çalışan aria2
/// indirmeleri, rclone aktarımları ve inen torrentler kullanıcının duraklatması gibi duraklatılır; aria2 ve Transmission'da
/// sırada bekleyenler de duraklatılır (yoksa motorun kendi sırası onları başlatırdı), rclone sırası ve zamanlanmış
/// eşitlemeler `batteryHold` ile bekler. Gönderim (seeding) sürer: yalnızca tamamlanmış veriyi okur, Mac kapansa da veri
/// bozulmaz ve uyku engeli de tutmaz. Adaptör takılınca (ya da pil eşiğin `batteryRecoveryMargin` üstüne çıkınca) yalnızca
/// bu beklemenin duraklattığı ve hâlâ duraklatılmış olanlar sürer. Kullanıcı arada bir aktarımı sürdürürse ya da
/// duraklatırsa o aktarım beklemeden çıkar: yeniden duraklatılmaz, güç gelince de kendiliğinden sürmez.
///
/// Güç durumu uyku engeli tutulurken `refreshPower`'ın dakikalık okumasıyla, engel yokken (uyku engeli kapalı ya da
/// bekleme sürerken veri taşıyan aktarım yok) burada aynı aralıkla okunur; ikisi aynı anda okumaz.
extension AppModel {
    /// Her yenilemede ve ayar değişince: ayar kapandıysa bekleme kalkar; engel tutulmuyorsa güç durumu aralıkla okunur.
    func updateBatteryHold() {
        guard !isTerminating else { return }
        guard settings.pauseOnCriticalBattery else {
            if batteryHold { releaseBatteryHold(reason: "the setting was turned off") }
            return
        }
        guard !sleepHold.isHeld, batteryHold || transfersMoveData else {
            lastBatteryCheck = nil
            return
        }
        let now = sleepClock()
        if let lastBatteryCheck, now - lastBatteryCheck < powerCheckInterval { return }
        lastBatteryCheck = now
        evaluateBattery(powerProvider())
    }

    /// Okunan güç durumuna göre bekleme başlar ya da kalkar.
    func evaluateBattery(_ snapshot: PowerSnapshot) {
        guard settings.pauseOnCriticalBattery, !isTerminating else { return }
        if batteryHold {
            if PowerAdvisor.batteryRecovered(snapshot) { releaseBatteryHold(reason: snapshot.logDescription) }
        } else if PowerAdvisor.pausesForBattery(snapshot) {
            holdForBattery(snapshot)
        }
    }

    /// Pil yüzünden duraklatılacaklar: veri taşıyan aktarımlar ile aria2 ve Transmission'ın sırasında bekleyenler (rclone
    /// sırası uygulamanındır, `batteryHold` ile bekler). Gönderim, duraklatılmış, biten ve diski bekleyenler dışarıda kalır.
    static func batteryPauseCandidates(_ transfers: [Transfer]) -> Set<TransferID> {
        Set(transfers.filter { transfer in
            transfer.status.isActive && (transfer.engine != .rclone || transfer.status != .queued)
        }.map(\.id))
    }

    /// Kullanıcı bekleme sürerken aktarımları sürdürüyor: bunlar beklemeden çıkar (güç gelince yeniden sürdürülmez,
    /// bekleme sürerken yeniden duraklatılmaz).
    func batteryHoldResumedByUser(_ ids: Set<TransferID>) {
        guard batteryHold else { return }
        let mine = pausedForBattery.intersection(ids)
        guard !mine.isEmpty else { return }
        pausedForBattery.subtract(mine)
        appLog.info(.app, "\(mine.count) transfer(s) paused for the critically low battery were resumed by hand and leave the battery hold")
    }

    /// Açılışta (madde 476): bekleme sürerken çıkılmışsa kayıtlarda işaretli olanlarla bekleme yeniden kurulur. Güç durumu
    /// burada okunmaz; ilk yenilemenin `updateBatteryHold`'u (ya da uyku engelinin okuması) okur: Mac güce bağlıysa (ya da
    /// ayar kapalıysa) bekleme kalkar ve yalnızca bunlardan hâlâ duraklatılmış olanlar sürer, pil hâlâ kritikse sürer.
    func restoreBatteryHold() {
        let held = Set(records.values.filter(\.pausedForBattery).map(\.id))
        guard !held.isEmpty else { return }
        pausedForBattery = held
        batteryHold = true
        lastBatteryCheck = nil
        appLog.info(.app, "Battery hold restored from the last session: \(held.count) transfer(s) it paused wait until the power state is read")
    }

    private func holdForBattery(_ snapshot: PowerSnapshot) {
        batteryHold = true
        let ids = Self.batteryPauseCandidates(transfers)
        pausedForBattery = ids
        appLog.warning(.app, "Battery critically low (\(snapshot.logDescription)): paused \(ids.count) transfer(s); nothing new starts from the queue and scheduled sync runs wait until the Mac is connected to power")
        showToast(settings.t(.batteryHoldNotice), systemImage: "battery.0percent")
        notifyPower(title: settings.t(.notifyBatteryPausedTitle), body: settings.t(.notifyBatteryPausedBody))
        guard !ids.isEmpty else { return }
        runBatteryAction(pause: true, ids)
    }

    private func releaseBatteryHold(reason: String) {
        batteryHold = false
        lastBatteryCheck = nil
        let ids = pausedForBattery
        pausedForBattery = []
        // Duraklatma henüz sürüyor olabilir: sürdürülecekler onun ardından, aktarımların o anki durumundan seçilir.
        let previous = batteryTask
        batteryTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            let paused = Set(self.transfers.filter { ids.contains($0.id) && $0.status == .paused }.map(\.id))
            self.appLog.info(.app, "Battery hold ended (\(reason)): resuming \(paused.count) transfer(s) it paused; the queue and scheduled sync runs continue")
            self.showToast(self.settings.t(.notifyBatteryResumedTitle), systemImage: "powerplug.fill")
            self.notifyPower(title: self.settings.t(.notifyBatteryResumedTitle), body: self.settings.t(.notifyBatteryResumedBody))
            guard !paused.isEmpty else { return }
            await self.performBatteryAction(pause: false, paused)
        }
    }

    /// Duraklatma ya da sürdürme bir öncekinin ardından çalışır.
    private func runBatteryAction(pause: Bool, _ ids: Set<TransferID>) {
        let previous = batteryTask
        batteryTask = Task { [weak self] in
            await previous?.value
            await self?.performBatteryAction(pause: pause, ids)
        }
    }

    /// Kullanıcının Duraklat ve Sürdür'ü ile aynı yollar (testler motor yerine `batteryEngineAction` verir).
    private func performBatteryAction(pause: Bool, _ ids: Set<TransferID>) async {
        if let batteryEngineAction {
            await batteryEngineAction(pause, ids)
        } else if pause {
            await pauseNow(ids)
            await refresh()
        } else {
            await resumeTransfers(ids)
        }
    }
}
