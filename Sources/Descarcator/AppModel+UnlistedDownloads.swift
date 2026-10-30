// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import Foundation

// MARK: - Çıkıştan hemen önce biten aria2 indirmeleri (madde 59)

/// aria2 1.37.0 bitmiş indirmeleri oturum dosyasına yazmaz. Son yenilemeden sonra biten bir indirmenin kaydı "iniyor"
/// der; eskiden yeniden açılışta aria2 onu listelemeyince "motorda yok" hatası oluyordu, dosya tamamken. İki yol:
/// - Çıkışta (`finishAria2BeforeQuit`): aria2 durdurulmadan önce durumları bir kez daha okunur ve olağan birleştirme
///   (`merge`) çalışır: bitiş, karantina, bildirim, geçmiş, "İndirince aç", arşiv çıkarma. Karantina ve ardından gelen
///   işler çıkıştan önce en çok `quitFinishWait` beklenir.
/// - Bir sonraki açılışta ya da aria2 yeniden başlayınca (`checkUnlistedAria2Download`): çökme, zorla kapatma ve son okuma
///   ile durdurma arasındaki an için. Dosya yalnızca güçlü kanıtla bitmiş sayılır (`Aria2Leftover`: tam boyut, `.aria2`
///   denetim dosyası yok, beklenen özet varsa uyuyor); değilse eskisi gibi "motorda yok" (Yeniden Dene denetim dosyasıyla
///   kaldığı yerden sürer). Diski bekleyen kayda (madde 67) hiç bakılmaz.
extension AppModel {
    /// Çıkışta bitiş işlerinin (karantina, "İndirince aç", arşiv çıkarma) en çok bekleneceği süre.
    static let quitFinishWait: Duration = .seconds(10)

    /// aria2'nin listelemediği, kaydı bitmemiş indirme: dosyası arka planda denetlenir (ölü bir ağ biriminde `lstat`
    /// ana iş parçacığını bekletmesin, büyük dosyanın özeti saniyeler sürer). Bu sırada aktarım "denetleniyor"dur.
    func checkUnlistedAria2Download(_ id: TransferID) {
        guard let record = records[id] else { return }
        records[id]?.status = .checking
        records[id]?.errorMessage = nil
        recordsDirty = true
        let path = record.localPath
        let total = record.totalBytes
        let expected = record.expectedChecksum
        leftoverChecks[id] = Task { [weak self] in
            let work = Task.detached(priority: .utility) {
                Aria2Leftover.decide(localPath: path, totalBytes: total, expected: expected) { Task.isCancelled }
            }
            let decision = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            // Çıkışta durduruldu: kayıt "denetleniyor" kalır, bir sonraki açılış yeniden bakar.
            guard !Task.isCancelled, let self else { return }
            self.leftoverChecks[id] = nil
            self.settleUnlistedAria2Download(id, decision)
        }
    }

    /// Denetimin sonucu kayda işlenir: bitti ise olağan bitiş yolu (`complete`: karantina, bildirim, geçmiş, "İndirince aç",
    /// arşiv çıkarma, beklenen özetin doğrulaması), özet uymadıysa madde 69'daki gibi hatalı, bitmediyse "motorda yok".
    func settleUnlistedAria2Download(_ id: TransferID, _ decision: Aria2Leftover.Decision) {
        // Bu arada durduruldu, kaldırıldı ya da yeniden denendi: karar artık bu kaydın değildir.
        guard var record = records[id], record.status == .checking, !removedTransfers.contains(id) else { return }
        switch decision {
        case .finished(let file, let changedAt):
            record.status = .completed
            record.note = nil
            record.errorMessage = nil
            record.localPath = file.path
            if let total = record.totalBytes { record.completedBytes = total }
            record.finishedAt = record.finishedAt ?? Aria2Leftover.finishDate(changedAt: changedAt, addedAt: record.addedAt, now: clock())
            complete(&record, transfer: record.transfer)
        case .checksumMismatch:
            record.status = .failed
            record.note = .checksumMismatch
            record.errorMessage = nil
            checksumMismatched(&record, transfer: record.transfer)
            notifyFailure(record)
        case .unfinished:
            record.status = .failed
            record.note = .missingInEngine
        }
        logUnlistedDownload(record, decision)
        records[id] = record
        recordsDirty = true
        var shown = Dictionary(uniqueKeysWithValues: transfers.map { ($0.id, $0) })
        shown[id] = nil
        rebuildTransfers(live: shown)
    }

    /// Çıkışta durur (kayıtlar "denetleniyor" kalır).
    func cancelLeftoverChecks() {
        for task in leftoverChecks.values { task.cancel() }
        leftoverChecks = [:]
    }

    /// Testler: süren denetimler biter.
    func waitForLeftoverChecks() async {
        while let task = leftoverChecks.values.first { await task.value }
    }

    /// Çıkışta, aria2 durdurulmadan önce: son yenilemeden sonra biten indirmeler olağan yoldan biter. aria2 durumları
    /// okunamazsa (yanıt vermiyor) bir şey yapılmaz; bir sonraki açılış dosyalara bakar.
    func finishAria2BeforeQuit() async {
        guard engineStates[.aria2]?.isRunning == true, let client = await aria2.client else { return }
        let started = ContinuousClock.now
        // Süren bir yenileme önce biter: iki birleştirme aynı bitişi işlemesin (bitiş işleri zaten bir kezliktir).
        while refreshInFlight, ContinuousClock.now - started < .seconds(2) { try? await Task.sleep(for: .milliseconds(20)) }
        let claimed = !refreshInFlight
        if claimed { refreshInFlight = true }
        defer { if claimed { refreshInFlight = false } }
        guard let statuses = try? await client.statuses(timeout: 3) else {
            appLog.warning(.engine, "Quit: aria2's statuses could not be read once more; downloads it finished since the last refresh are settled at the next launch")
            return
        }
        let doneBefore = Set(records.filter { $0.key.engine == .aria2 && $0.value.status.isDone }.keys)
        var live: [TransferID: Transfer] = [:]
        for transfer in statuses.compactMap(Aria2Mapper.transfer) { live[transfer.id] = transfer }
        refreshDiskMounts()
        let others = transfers.filter { $0.id.engine != .aria2 }
        merge(live: live, liveEngines: [.aria2])
        // Liste yalnızca aria2'yi okumuş bir yenilemeyle torrentleri kaybetmesin (son yenilemedeki hâlleri kalır).
        for transfer in others where live[transfer.id] == nil { live[transfer.id] = transfer }
        rebuildTransfers(live: live)
        let finished = records.filter { $0.key.engine == .aria2 && $0.value.status.isDone && !doneBefore.contains($0.key) }.count
        guard finished > 0 else { return }
        let done = await waitForFinishWork(limit: Self.quitFinishWait)
        appLog.info(.transfer, "Quit: \(finished) aria2 download(s) finished since the last refresh; finish work "
                    + "\(done ? "done" : "still running") after \(AppLog.milliseconds(since: started)) ms")
    }

    /// Karantina (ve ardından "İndirince aç") ile arşiv çıkarma biter ya da süre dolar. - Returns: Hepsi bitti.
    func waitForFinishWork(limit: Duration) async -> Bool {
        let tasks = Array(quarantineTasks.values) + Array(autoExtractTasks.values)
        guard !tasks.isEmpty else { return true }
        let flag = FinishWorkFlag()
        Task {
            for task in tasks { await task.value }
            flag.done = true
        }
        let deadline = ContinuousClock.now + limit
        while !flag.done, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        return flag.done
    }
}

/// `waitForFinishWork`'ün bekleyen görevleri bitti mi.
final class FinishWorkFlag {
    var done = false
}
