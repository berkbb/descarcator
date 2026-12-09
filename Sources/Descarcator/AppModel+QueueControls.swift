// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Zamanlanmış duraklatma (madde 106): verilen anda tüm ya da seçili aktarımlar duraklatılır.
struct ScheduledPause: Equatable {
    var date: Date
    /// nil: o anda duraklatılabilen bütün aktarımlar.
    var targets: Set<TransferID>?
}

/// "Sonra Duraklat…" ve "Sonra Sürdür…" (madde 517) penceresi: açıldığında seçili olanlar.
struct PauseLaterRequest: Identifiable {
    let id = UUID()
    let selection: Set<TransferID>
    /// true: zamanı gelince sürdürür (madde 517).
    var resumes = false
}

/// "Hız Sınırı…" penceresi (madde 112).
struct ItemLimitRequest: Identifiable {
    let id = UUID()
    let ids: Set<TransferID>
}

// MARK: - Kuyruğu beklet (madde 105, Copiator `queueHeld`)

/// Kuyruk bekletilirken sıradaki aktarımlar başlamaz, sürenler sürer. rclone sırası uygulamanındır: yeni iş başlatılmaz
/// (pil beklemesi gibi). aria2 ve Transmission kendi sıralarını yürütür: sırada bekleyen (`queued`) her aktarım motorda
/// duraklatılır ve `pausedForQueueHold`'a yazılır (bekletme sürerken eklenen ya da sıraya düşenler de bir sonraki
/// yenilemede). Kuyruk sürünce yalnızca bunlardan hâlâ duraklatılmış olanlar sürer; pil beklemesi sürüyorsa onlar pilin
/// duraklattıklarına katılır ve güç gelince sürer. Elle Sürdür, Hemen Sürdür ve Tümünü Sürdür bekletmeyi o aktarım için
/// aşar (pil beklemesindeki gibi); elle Duraklat onu bekletmeden çıkarır (kuyruk sürünce kendiliğinden sürmez).
extension AppModel {
    func setQueueHeld(_ held: Bool) {
        guard settings.queueHeld != held else { return }
        settings.queueHeld = held
        if held {
            appLog.info(.app, "Queue held: queued transfers do not start until the queue is released; running ones continue")
            showToast(settings.t(.queueHeldNotice), systemImage: "pause.circle")
            updateQueueHold()
        } else {
            releaseQueueHold()
        }
    }

    /// Bekletmenin duraklatacakları: aria2 ve Transmission'ın sırasında bekleyenler (rclone sırası `settings.queueHeld` ile
    /// bekler), elle sürdürülenler dışında.
    static func queueHoldCandidates(_ transfers: [Transfer], exempt: Set<TransferID>) -> Set<TransferID> {
        Set(transfers.filter { $0.engine != .rclone && $0.status == .queued && !exempt.contains($0.id) }.map(\.id))
    }

    /// Her yenilemede: bekletme sürerken sıraya düşenler duraklatılır.
    func updateQueueHold() {
        guard settings.queueHeld, !isTerminating else { return }
        let ids = Self.queueHoldCandidates(transfers, exempt: queueHoldExempt).subtracting(pausedForQueueHold)
        guard !ids.isEmpty else { return }
        pausedForQueueHold.formUnion(ids)
        appLog.info(.app, "Queue held: paused \(ids.count) queued transfer(s) so that they do not start")
        runQueueAction(pause: true, ids)
    }

    /// Kullanıcı bekletme sürerken aktarımları sürdürüyor: bunlar bekletmeden çıkar, yeniden duraklatılmaz.
    func queueHoldResumedByUser(_ ids: Set<TransferID>) {
        pausedForQueueHold.subtract(ids)
        if settings.queueHeld { queueHoldExempt.formUnion(ids) }
    }

    /// Açılışta: bekletme sürerken çıkılmışsa duraklattıkları yeniden bilinir (kuyruk sürünce onlar sürer).
    func restoreQueueHold() {
        let held = Set(records.values.filter(\.pausedForQueueHold).map(\.id))
        guard settings.queueHeld, !held.isEmpty else { return }
        pausedForQueueHold = held
        appLog.info(.app, "Queue hold restored from the last session: \(held.count) transfer(s) it paused wait for the queue")
    }

    /// Tüm Ayarları Sıfırla (madde 499): kuyruk bekletiliyorsa önce bırakılır, bekletmenin duraklattıkları sürer (elle
    /// sürdürmek gerekmez); motor ve uyku ayarları yeniden uygulanır. Zamanlanmış duraklatma bir ayar değildir, kalır.
    func resetAllSettings() {
        setQueueHeld(false)
        updateDownloadState = .idle
        settings.resetAll()
        applyEngineSettings()
        sleepSettingsChanged()
    }

    private func releaseQueueHold() {
        let ids = pausedForQueueHold
        pausedForQueueHold = []
        queueHoldExempt = []
        appLog.info(.app, "Queue released: resuming the \(ids.count) transfer(s) the hold paused")
        guard !ids.isEmpty else { return }
        // Pil beklemesi sürüyor (madde 445): bunlar da güç gelince sürer.
        if batteryHold {
            pausedForBattery.formUnion(ids)
            return
        }
        let previous = queueTask
        queueTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            let paused = Set(self.transfers.filter { ids.contains($0.id) && $0.status == .paused }.map(\.id))
            guard !paused.isEmpty else { return }
            await self.performQueueAction(pause: false, paused)
        }
    }

    private func runQueueAction(pause: Bool, _ ids: Set<TransferID>) {
        let previous = queueTask
        queueTask = Task { [weak self] in
            await previous?.value
            await self?.performQueueAction(pause: pause, ids)
        }
    }

    /// Kullanıcının Duraklat ve Sürdür'ü ile aynı yollar (testler motor yerine `queueEngineAction` verir).
    private func performQueueAction(pause: Bool, _ ids: Set<TransferID>) async {
        if let queueEngineAction {
            await queueEngineAction(pause, ids)
        } else if pause {
            await pauseNow(ids)
            await refresh()
        } else {
            // Bekletmenin kendi sürdürmesi: elle sürdürme sayılmaz (`resumeTransfers` kümeleri zaten boşalmış bulur).
            await resumeTransfers(ids)
        }
    }
}

// MARK: - Sonra duraklat (madde 106, Copiator `--stop-at` / `--stop-after`)

/// Tüm ya da seçili aktarımlar verilen saatte ya da N dakika sonra bir kez duraklatılır (kullanıcının Duraklat'ı gibi:
/// pil ve kuyruk beklemesinden çıkarlar, elle sürdürülebilir); bildirim mevcut bildirim yolundan gider. Zamanlama
/// yenilemede (`updateActivity`) `clock` ile denetlenir; Mac uykudayken geçen an uyanınca hemen işler. Madde 499: ayarlarla
/// saklanır ve sonraki açılışta geri gelir; uygulama kapalıyken zamanı geçtiyse bırakılır.
extension AppModel {
    static let pauseLaterMinuteRange = 1...1440

    /// Saat ve dakikanın `now`'dan sonraki ilk karşılığı (geçtiyse ertesi gün).
    static func nextOccurrence(ofTimeIn time: Date, after now: Date, calendar: Calendar = .current) -> Date {
        let parts = calendar.dateComponents([.hour, .minute], from: time)
        return calendar.nextDate(after: now, matching: DateComponents(hour: parts.hour, minute: parts.minute, second: 0),
                                 matchingPolicy: .nextTime) ?? now.addingTimeInterval(60)
    }

    /// - Parameter targets: nil tümü.
    func schedulePause(at date: Date, targets: Set<TransferID>?) {
        scheduledPause = ScheduledPause(date: date, targets: targets.flatMap { $0.isEmpty ? nil : $0 })
        let seconds = Int(max(0, date.timeIntervalSince(clock())))
        appLog.info(.app, "Pause scheduled in \(seconds) s for \(targets.map { "\($0.count) selected transfer(s)" } ?? "all transfers")")
    }

    func schedulePause(afterMinutes minutes: Int, targets: Set<TransferID>?) {
        let minutes = min(max(minutes, Self.pauseLaterMinuteRange.lowerBound), Self.pauseLaterMinuteRange.upperBound)
        schedulePause(at: clock().addingTimeInterval(TimeInterval(minutes) * 60), targets: targets)
    }

    /// Açılışta (madde 499): önceki oturumda kurulan zamanlanmış duraklatma geri gelir. Uygulama kapalıyken zamanı geçtiyse
    /// ya da seçili aktarımlarından hiçbiri kalmadıysa bırakılır: açılışta hiçbir şey kendiliğinden duraklatılmaz.
    func restoreScheduledPause() {
        guard var pending = settings.storedScheduledPause else { return }
        pending.targets = pending.targets.map { $0.intersection(records.keys) }
        guard pending.date > clock(), pending.targets?.isEmpty != true else {
            settings.storedScheduledPause = nil
            appLog.info(.app, "Scheduled pause from the last session dropped: its time passed while the app was not running or its transfers are gone")
            return
        }
        scheduledPause = pending
        let seconds = Int(pending.date.timeIntervalSince(clock()))
        let scope = pending.targets.map { "\($0.count) selected transfer(s)" } ?? "all transfers"
        appLog.info(.app, "Scheduled pause restored from the last session: in \(seconds) s for \(scope)")
    }

    func cancelScheduledPause() {
        guard scheduledPause != nil else { return }
        scheduledPause = nil
        appLog.info(.app, "Scheduled pause cancelled")
    }

    /// Her yenilemede: zamanı gelen Sonra Duraklat ve Sonra Sürdür kurulduğu saat sırasıyla işler. İkisinin de zamanı aynı
    /// yenilemede gelmişse (Mac ikisini de uykuda geçirdi) sonraki, öncekinin az önce değiştirdiği aktarımları da kapsar:
    /// sonuç, ikisi kendi saatinde işlemiş gibidir.
    func checkSchedules() {
        if let pause = scheduledPause, let resume = scheduledResume, resume.date < pause.date, clock() >= pause.date {
            let resumed = checkScheduledResume()
            if !resumed.isEmpty { settleAfterFirstSchedule() }
            checkScheduledPause(including: resumed)
        } else if let pause = scheduledPause, let resume = scheduledResume, clock() >= resume.date, clock() >= pause.date {
            let paused = checkScheduledPause()
            if !paused.isEmpty { settleAfterFirstSchedule() }
            checkScheduledResume(including: paused)
        } else {
            checkScheduledResume(including: checkScheduledPause())
        }
    }

    /// Madde 529: ikisinin de zamanı geçtiyse ikincisi birincinin bıraktığı hâl üzerinde işler. Aynı sırada, birincinin
    /// motor çağrısından sonra süren yenilemenin (kaç saniye sürerse sürsün) bitmesi beklenir ve bir yenileme daha yapılır:
    /// birincinin kendi yenilemesi süren bir yenileme yüzünden atlanırsa liste eski hâli gösterir, ikincisi (Duraklat ve
    /// Sürdür'ün kendi denetimleriyle) o aktarımları atlar ve önceki zamanlama kazanırdı. Testlerin sahte motoru yenilenmez.
    ///
    /// Bekleme `settleWaitLimit` ile sınırlıdır (modelin saatiyle): hiç dönmeyen bir yenileme sonraki bütün kuyruk
    /// bekletme ve zamanlama işlemlerini tutardı. Süre dolunca yenileme dönmüş gibi devam edilir; süren yenileme bırakılır
    /// (`abandonedRefreshes`): geç dönerse okuduğu durumu yazmaz, sonraki işlemi geri almaz.
    private func settleAfterFirstSchedule() {
        guard queueEngineAction == nil else { return }
        let previous = queueTask
        queueTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            let started = self.clock()
            while self.refreshInFlight, self.clock().timeIntervalSince(started) < Self.settleWaitLimit {
                try? await Task.sleep(for: .milliseconds(20))
            }
            if self.refreshInFlight {
                self.abandonedRefreshes = self.startedRefreshes
                self.appLog.warning(.app, "Scheduled actions: the refresh in flight did not return within \(Int(Self.settleWaitLimit)) s; going on without it and discarding its result")
            }
            await self.refresh()
        }
    }

    /// Madde 529: zamanlamanın süren yenilemeyi en çok bu kadar beklemesi (saniye, modelin saatiyle).
    static let settleWaitLimit: TimeInterval = 30

    /// Bu sıradaki yenilemenin okudukları bırakıldı mı (`abandonedRefreshes`).
    func refreshIsAbandoned(_ serial: Int) -> Bool { serial <= abandonedRefreshes }

    /// Bir aktarım yeni kimlikle yeniden eklendi (başka klasöre indirme, veriyi taşıma, yeniden deneme): seçili aktarımlar
    /// için kurulmuş zamanlamalar onu izler.
    func rekeySchedules(from old: TransferID, to new: TransferID) {
        if scheduledPause?.targets?.remove(old) != nil { scheduledPause?.targets?.insert(new) }
        if scheduledResume?.targets?.remove(old) != nil { scheduledResume?.targets?.insert(new) }
    }

    /// Zamanı geldiyse bir kez duraklatır.
    /// - Parameter resumed: aynı yenilemede az önce sürdürülenler (henüz çalışır görünmezler).
    /// - Returns: duraklatılanlar.
    @discardableResult
    func checkScheduledPause(including resumed: Set<TransferID> = []) -> Set<TransferID> {
        guard let pending = scheduledPause, clock() >= pending.date else { return [] }
        scheduledPause = nil
        let ids = Set(transfers.filter { (pending.targets?.contains($0.id) ?? true) && (Self.canPause($0) || resumed.contains($0.id)) }
            .map(\.id))
        pausedForBattery.subtract(ids)
        pausedForQueueHold.subtract(ids)
        appLog.info(.app, "Scheduled pause reached: pausing \(ids.count) transfer(s)")
        showToast(settings.t(.notifyScheduledPauseTitle), systemImage: "pause.circle")
        notifyPower(title: settings.t(.notifyScheduledPauseTitle), body: settings.t(.notifyScheduledPauseBody, ids.count))
        guard !ids.isEmpty else { return [] }
        runScheduledPause(ids)
        return ids
    }

    private func runScheduledPause(_ ids: Set<TransferID>) {
        let previous = queueTask
        queueTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            if let action = self.queueEngineAction {
                await action(true, ids)
            } else {
                await self.pauseTransfers(ids)
            }
        }
    }
}

// MARK: - Sonra sürdür (madde 517)

/// Duraklatılmış tüm ya da seçili aktarımlar verilen saatte ya da N dakika sonra bir kez sürdürülür (gece indirme):
/// kullanıcının Sürdür'ü gibidir, sıra ve aynı anda indirme sınırı yine geçerlidir. Sonra Duraklat ile aynı kalıptır:
/// yenilemede `clock` ile denetlenir, Mac uykudayken geçen an uyanınca işler, ayarlarla saklanır ve sonraki açılışta geri
/// gelir; uygulama kapalıyken zamanı geçtiyse bırakılır (açılışta hiçbir şey kendiliğinden başlamaz).
extension AppModel {
    /// - Parameter targets: nil, o anda duraklatılmış olan bütün aktarımlar.
    func scheduleResume(at date: Date, targets: Set<TransferID>?) {
        scheduledResume = ScheduledPause(date: date, targets: targets.flatMap { $0.isEmpty ? nil : $0 })
        let seconds = Int(max(0, date.timeIntervalSince(clock())))
        appLog.info(.app, "Resume scheduled in \(seconds) s for \(targets.map { "\($0.count) selected transfer(s)" } ?? "all paused transfers")")
    }

    func scheduleResume(afterMinutes minutes: Int, targets: Set<TransferID>?) {
        let minutes = min(max(minutes, Self.pauseLaterMinuteRange.lowerBound), Self.pauseLaterMinuteRange.upperBound)
        scheduleResume(at: clock().addingTimeInterval(TimeInterval(minutes) * 60), targets: targets)
    }

    func restoreScheduledResume() {
        guard var pending = settings.storedScheduledResume else { return }
        pending.targets = pending.targets.map { $0.intersection(records.keys) }
        guard pending.date > clock(), pending.targets?.isEmpty != true else {
            settings.storedScheduledResume = nil
            appLog.info(.app, "Scheduled resume from the last session dropped: its time passed while the app was not running or its transfers are gone")
            return
        }
        scheduledResume = pending
        appLog.info(.app, "Scheduled resume restored from the last session: in \(Int(pending.date.timeIntervalSince(clock()))) s")
    }

    func cancelScheduledResume() {
        guard scheduledResume != nil else { return }
        scheduledResume = nil
        appLog.info(.app, "Scheduled resume cancelled")
    }

    /// Zamanı geldiyse duraklatılmış hedefleri bir kez sürdürür. Başarısız ve bitmiş aktarımlar (elle Sürdür'ün yeniden
    /// denediği ya da yeniden gönderdiği) burada başlatılmaz: yalnızca duraklatılmış olanlar. Kritik pilin ve bekletilen
    /// kuyruğun duraklattıkları da başlatılmaz (onları bekleme kalkınca kendi yolu sürdürür) ve sürdürülenler "elle
    /// sürdürüldü" sayılmaz: başında kimse yokken hiçbir bekleme aşılmaz.
    /// - Parameter paused: aynı yenilemede az önce duraklatılanlar (henüz duraklatılmış görünmezler).
    /// - Returns: sürdürülenler.
    @discardableResult
    func checkScheduledResume(including paused: Set<TransferID> = []) -> Set<TransferID> {
        guard let pending = scheduledResume, clock() >= pending.date else { return [] }
        scheduledResume = nil
        let ids = Set(transfers.filter { (pending.targets?.contains($0.id) ?? true) && ($0.status == .paused || paused.contains($0.id)) }
            .map(\.id)).subtracting(pausedForBattery).subtracting(pausedForQueueHold)
        appLog.info(.app, "Scheduled resume reached: resuming \(ids.count) transfer(s)")
        showToast(settings.t(.notifyScheduledResumeTitle), systemImage: "play.circle")
        notifyPower(title: settings.t(.notifyScheduledResumeTitle), body: settings.t(.notifyScheduledResumeBody, ids.count))
        guard !ids.isEmpty else { return [] }
        resumingScheduled.formUnion(ids)
        let previous = queueTask
        queueTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            if let action = self.queueEngineAction {
                await action(false, ids)
            } else {
                await self.resumeTransfers(ids, byUser: false)
                // Süren bir yenileme motoru sürdürmeden önce okumuş olabilir (`resumeTransfers`'ın kendi yenilemesi o zaman
                // atlanır) ve satırlar bir an daha duraklatılmış görünür: kimlikler sürdürmeden sonra başlayan bir yenileme
                // bitene kadar korunur, yoksa "bitince" geri sayımı ve bildirimi boşuna başlardı.
                let started = ContinuousClock.now
                while self.refreshInFlight, ContinuousClock.now - started < .seconds(2) { try? await Task.sleep(for: .milliseconds(20)) }
                await self.refresh()
            }
            self.resumingScheduled.subtract(ids)
        }
        return ids
    }
}

// MARK: - Aktarım başına hız sınırı (madde 112)

/// Bağlantılar (aria2 `max-download-limit`, GID başına, hemen geçerli) ve sunucu aktarımları (rclone işinin `_config`'i:
/// `BwLimitFile`, klasörlerde dosyalar birer birer; süren iş değişmez, sınır iş yeniden başlayınca geçerlidir). Torrentlerin
/// sınırları Ayrıntılar › Ayarlar'dadır (madde 13); klasör eşitlemeleri kendi ayarlarıyla çalışır.
extension AppModel {
    static func supportsItemLimit(_ transfer: Transfer) -> Bool {
        switch transfer.engine {
        case .aria2: transfer.direction == .download && !transfer.status.isDone
        case .rclone: transfer.syncSummary == nil && !transfer.status.isDone
        case .transmission: false
        }
    }

    func itemLimitTargets(_ ids: Set<TransferID>) -> [Transfer] {
        transfers.filter { ids.contains($0.id) && Self.supportsItemLimit($0) && records[$0.id]?.rclone?.sync == nil }
    }

    /// Seçilenlerin ortak sınırı (KB/sn); farklıysa ya da yoksa nil.
    func itemLimit(_ ids: Set<TransferID>) -> Int? {
        let limits = Set(itemLimitTargets(ids).map { records[$0.id]?.speedLimitKB ?? 0 })
        guard limits.count == 1, let only = limits.first, only > 0 else { return nil }
        return only
    }

    /// - Parameter kilobytes: KB/sn (1000 bayt); nil ya da 0 sınırsız.
    func setItemLimit(_ kilobytes: Int?, for ids: Set<TransferID>) async {
        let limit = kilobytes.flatMap { $0 > 0 ? min($0, AppSettings.speedLimitRange.upperBound) : nil }
        let targets = itemLimitTargets(ids)
        guard !targets.isEmpty else { return }
        for transfer in targets {
            records[transfer.id]?.speedLimitKB = limit
            recordsDirty = true
            guard transfer.engine == .aria2 else { continue }
            let options = Aria2Configuration.itemLimitOptions(kilobytes: limit)
            do {
                if let aria2ItemOptions {
                    try await aria2ItemOptions(transfer.id.native, options)
                } else {
                    try await aria2.client?.changeOptions(transfer.id.native, options)
                }
            } catch {
                showToast(settings.engineError(error), systemImage: "exclamationmark.triangle")
            }
        }
        appLog.info(.transfer, "Speed limit \(limit.map { "\($0) KB/s" } ?? "removed") for \(targets.count) transfer(s)")
        saveRecords(force: true)
    }
}
