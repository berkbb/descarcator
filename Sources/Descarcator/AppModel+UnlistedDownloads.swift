// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Çıkıştan hemen önce biten aria2 indirmeleri (madde 59)

/// aria2 1.37.0 bitmiş indirmeleri oturum dosyasına yazmaz. Son yenilemeden sonra biten bir indirmenin kaydı "iniyor"
/// der; eskiden yeniden açılışta aria2 onu listelemeyince "motorda yok" hatası oluyordu, dosya tamamken. İki yol:
/// - Çıkışta (`finishBeforeQuit`): aria2 durdurulmadan önce durumları bir kez daha okunur ve olağan birleştirme
///   (`merge`) çalışır: bitiş, karantina, bildirim, geçmiş, "İndirince aç", arşiv çıkarma. Karantina ve ardından gelen
///   işler çıkıştan önce en çok `quitFinishWait` beklenir. Madde 153: aynı adımda Transmission'ın torrentleri ve rclone'un
///   bu arada biten işleri de okunur (bitmiş rclone işi durdurulup "kesildi" diye kaydedilmez).
/// - Bir sonraki açılışta ya da aria2 yeniden başlayınca (`checkUnlistedAria2Download`): çökme, zorla kapatma ve son okuma
///   ile durdurma arasındaki an için. Dosya yalnızca güçlü kanıtla bitmiş sayılır (`Aria2Leftover`: tam boyut, `.aria2`
///   denetim dosyası yok, beklenen özet varsa uyuyor); değilse eskisi gibi "motorda yok" (Yeniden Dene denetim dosyasıyla
///   kaldığı yerden sürer). Diski bekleyen kayda (madde 67) hiç bakılmaz; klasörünün diski takılı olmayan kayıt bakılmadan
///   diski beklemeye alınır ve disk gelince bakılır (madde 151). "Motorda yok" kaydın Yeniden Dene'si de önce bakar.
extension AppModel {
    /// Çıkışta bitiş işlerinin (karantina, "İndirince aç", arşiv çıkarma) en çok bekleneceği süre.
    static let quitFinishWait: Duration = .seconds(10)
    /// Çıkışta bildirimlerin Bildirim Merkezi'ne verilmesi en çok bu kadar beklenir (madde 152).
    static let quitNotificationWait: Duration = .seconds(3)

    /// aria2'nin listelemediği, kaydı bitmemiş indirme: dosyası arka planda denetlenir (ölü bir ağ biriminde `lstat`
    /// ana iş parçacığını bekletmesin, büyük dosyanın özeti saniyeler sürer). Bu sırada aktarım "denetleniyor"dur.
    /// - Parameter retryIfUnfinished: Yeniden Dene ya da diski gelen bekleme (madde 151): dosya bitmemişse "motorda yok"
    ///   yerine bağlantı aynı klasöre yeniden eklenir (`retryAria2`; `.aria2` dosyasıyla aynı dosyaya sürer, dosya yoksa
    ///   baştan). Tam dosya yeniden eklenmez: aria2 denetim dosyası olmayan dosyanın yanına ikinci kopya indirirdi.
    func checkUnlistedAria2Download(_ id: TransferID, retryIfUnfinished: Bool = false) {
        guard let record = records[id] else { return }
        records[id]?.status = .checking
        records[id]?.errorMessage = nil
        if retryIfUnfinished { records[id]?.note = nil }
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
            // Yeniden ekleme sürerken denetim kayıtlı kalır: araya giren bir yenileme kayda yeniden bakmasın.
            // Çıkışta yarıda kalan yeniden ekleme de karar sayılmaz (kayıt "denetleniyor" kalır).
            if retryIfUnfinished, case .unfinished = decision {
                let added = await self.retryUnlistedAria2Download(id, decision)
                if added || Task.isCancelled {
                    self.leftoverChecks[id] = nil
                    return
                }
            }
            self.leftoverChecks[id] = nil
            self.settleUnlistedAria2Download(id, decision)
        }
    }

    /// Bitmemiş dosya (madde 151): bağlantı aynı klasöre yeniden eklenir. - Returns: Karar işlendi (yeniden eklendi ya da
    /// kayıt artık bu denetimin değil); false ise eklenemedi, kayıt eskisi gibi "motorda yok" olur.
    private func retryUnlistedAria2Download(_ id: TransferID, _ decision: Aria2Leftover.Decision) async -> Bool {
        guard let record = records[id], record.status == .checking, !removedTransfers.contains(id) else { return true }
        var transfer = record.transfer
        transfer.status = .failed
        do {
            try await retryAria2(transfer)
        } catch {
            if !Task.isCancelled { showToast(settings.engineError(error), systemImage: "exclamationmark.triangle") }
            return false
        }
        logUnlistedDownload(record, decision, addedAgain: true)
        return true
    }

    /// Denetimin sonucu kayda işlenir: bitti ise olağan bitiş yolu (`complete`: karantina, bildirim, geçmiş, "İndirince aç",
    /// arşiv çıkarma, beklenen özetin doğrulaması), özet uymadıysa madde 69'daki gibi hatalı, bitmediyse "motorda yok".
    func settleUnlistedAria2Download(_ id: TransferID, _ decision: Aria2Leftover.Decision) {
        // Bu arada durduruldu, kaldırıldı ya da yeniden denendi: karar artık bu kaydın değildir.
        guard var record = records[id], record.status == .checking, !removedTransfers.contains(id) else { return }
        switch decision {
        case .finished(var file, let changedAt):
            // Madde 82: FAT ya da exFAT klasörüne uygun olmayan adıyla biten bağlantı indirmesi burada da uygun ada taşınır
            // (yenilemedeki `renameFinishedUnportableAria2Names` kurallarıyla; 2026-11-07).
            if record.fromMetalink != true, let source = record.source, LinkClassifier.classify(source)?.kind == .web,
               !RemoteMetalink.isMetalinkURL(source), let directory = record.directory.map({ URL(fileURLWithPath: $0, isDirectory: true) }),
               let moved = renameFinishedAria2File(file, in: directory, totalBytes: record.totalBytes) {
                announceDiskRenamed([.init(old: file.lastPathComponent, new: moved.name)])
                appLog.info(.engine, "aria2: a download that finished after the last refresh was renamed to a portable name at launch")
                file = moved.url
                record.name = moved.name
                record.topItemInode = nil
            }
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

    /// Çıkışta, motorlar durdurulmadan önce: son yenilemeden sonra biten aria2 indirmeleri, torrentler ve rclone işleri
    /// (madde 153) olağan yoldan biter. Okunamayan motor için bir şey yapılmaz: aria2'nin bitirdiklerine bir sonraki açılış
    /// dosyalarına bakarak, torrentlere Transmission'ın listesiyle karar verir; rclone işleri eskisi gibi durdurulur.
    func finishBeforeQuit() async {
        let started = ContinuousClock.now
        // Süren bir yenileme önce biter: iki birleştirme aynı bitişi işlemesin (bitiş işleri zaten bir kezliktir).
        while refreshInFlight, ContinuousClock.now - started < .seconds(2) { try? await Task.sleep(for: .milliseconds(20)) }
        let claimed = !refreshInFlight
        if claimed { refreshInFlight = true }
        defer { if claimed { refreshInFlight = false } }
        let doneBefore = Set(records.filter { $0.value.status.isDone }.keys)
        var live: [TransferID: Transfer] = [:]
        var read = Set<EngineKind>()
        if engineStates[.aria2]?.isRunning == true, let client = await aria2.client {
            if let statuses = try? await client.statuses(timeout: 3) {
                // Madde 82: son yenilemeden sonra FAT ya da exFAT klasörüne uygun olmayan adıyla biten indirme burada da uygun
                // ada taşınır ve biter (2026-11-07); yeniden okunamazsa taşınanlar birleştirmeye eski yollarıyla girmez.
                let doneBeforeRename = Set(records.filter { $0.value.status.isDone }.keys)
                // Madde 530: durumlar bir kez eşlenir; yalnızca yeniden okununca yeniden.
                var mapped = mappedAria2(statuses)
                if await renameFinishedUnportableAria2Names(mapped, client: client, atQuit: true) {
                    if let again = try? await client.statuses(timeout: 3) {
                        mapped = mappedAria2(again)
                    } else {
                        let renamed = Set(records.filter { $0.value.status.isDone && !doneBeforeRename.contains($0.key) }.keys)
                        mapped.removeAll { renamed.contains($0.transfer.id) }
                    }
                }
                read.insert(.aria2)
                for (_, transfer) in mapped { live[transfer.id] = transfer }
            } else {
                appLog.warning(.engine, "Quit: aria2's statuses could not be read once more; downloads it finished since the last refresh are settled at the next launch")
            }
        }
        if engineStates[.transmission]?.isRunning == true, let client = await transmission.client {
            if let torrents = try? await client.torrents(timeout: 3) {
                read.insert(.transmission)
                // Gönderim sınırına bu arada ulaşan torrent (madde 16) bir sonraki açılışa kalır: oradaki yenileme bildirir
                // ve ayar açıksa listeden kaldırır (kaldırma Transmission dururken yarıda kalırdı).
                for transfer in torrents.compactMap(TransmissionMapper.transfer)
                where !(transfer.seedLimitReached && transfer.status == .completed && records[transfer.id]?.status != .completed) {
                    live[transfer.id] = transfer
                }
            } else {
                appLog.warning(.engine, "Quit: Transmission's torrents could not be read once more; torrents it finished since the last refresh are settled at the next launch")
            }
        }
        let shown = transfers
        if !read.isEmpty {
            refreshDiskMounts()
            // Torrentler için kaldırma taraması yapılmaz (kaldırılan torrentin kaydı bir sonraki açılışta gider). Yarım
            // klasörde biten torrent (madde 22) burada bitmez: `merge` onu yalnızca hedefine taşındıktan sonra bitirir ve
            // çıkışta taşıma başlatılmaz (madde 180; Transmission dururken yarıda kalırdı). Bir sonraki açılışın ilk
            // yenilemesi taşır, sonra karantina, bildirim ve geçmiş gelir.
            merge(live: live, liveEngines: read.intersection([.aria2]))
            // Kapanışta hata veren indirme de aria2'den silinir: durdurulurken yazılan oturumda kalmaz (madde 75).
            await forgetFailedAria2Results(live: live)
        }
        // rclone: `job/list`'in artık sürmüyor dediği işler olağan yoldan biter; eşitleme çalışmaları da (madde 180), özetleri
        // sunucudaki yedek klasörü listelemeden (`finishSyncRun`, çıkışta). Liste okunamazsa işler eskisi gibi durdurulur.
        let jobs = Set(records.values.filter { $0.id.engine == .rclone && $0.status.isActive }.compactMap { $0.rclone?.jobID })
        if !jobs.isEmpty, engineStates[.rclone]?.isRunning == true, let client = await rclone.client {
            if let running = try? await client.runningJobs(timeout: 3) {
                let finished = jobs.subtracting(running)
                if !finished.isEmpty { await refreshRcloneJobs(client, only: finished, timeout: 3) }
            } else {
                appLog.warning(.engine, "Quit: rclone's jobs could not be listed once more; transfers it finished since the last refresh are kept as interrupted")
            }
        }
        // Okunmayan motorların aktarımları son yenilemedeki hâlleriyle kalır (rclone'unkiler kayıttan gösterilir).
        for transfer in shown where live[transfer.id] == nil && transfer.id.engine != .rclone
            && !(transfer.id.engine == .aria2 && read.contains(.aria2)) {
            live[transfer.id] = transfer
        }
        rebuildTransfers(live: live)
        let finished = records.filter { $0.value.status.isDone && !doneBefore.contains($0.key) }
        if !finished.isEmpty {
            let done = await waitForFinishWork(limit: Self.quitFinishWait)
            let counts = EngineKind.allCases.map { kind in "\(kind.rawValue) \(finished.keys.filter { $0.engine == kind }.count)" }
            appLog.info(.transfer, "Quit: \(finished.count) transfer(s) finished since the last refresh (\(counts.joined(separator: ", "))); finish work "
                        + "\(done ? "done" : "still running") after \(AppLog.milliseconds(since: started)) ms")
        }
        // Madde 535: öbeğinin bitmesini bekleyen bitiş bildirimleri çıkmadan önce gönderilir (kalanlar bu oturumda bitmez).
        flushFinishedBatches(force: true)
        // Madde 152: "İndirme bitti" ve öbür bildirimler (karantinadan sonraki açma ve çıkarmanınkiler de) Bildirim Merkezi
        // yanıt verene dek beklenir; süreç motorlar durunca çıkar ve yolda kalan istek kaybolabilirdi.
        let pending = notificationDeliveries.count
        guard pending > 0 else { return }
        let waited = ContinuousClock.now
        let delivered = await waitForNotificationDeliveries(limit: Self.quitNotificationWait)
        appLog.log(delivered ? .info : .warning, .app, "Quit: \(pending) notification(s) \(delivered ? "handed to" : "still on the way to") "
                   + "Notification Center after \(AppLog.milliseconds(since: waited)) ms")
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

// MARK: - aria2'nin oturumundaki hatalı indirmeler (madde 75)

/// aria2 1.37.0 hatalı indirmeleri (404, reddedilen bağlantı, özet uyuşmazlığı) oturum dosyasına sıradakilerden ayırt
/// edilemeyen biçimde yazar (15 sn'de bir ve kapanırken) ve bir sonraki açılışta yeniden başlatır: 404 her açılışta sessizce
/// bir kez daha istenir, özeti uymayan indirme `.aria2` dosyasıyla korunan dosyanın üzerine yeniden iner. Kaydı hatalı yazılan
/// her sonuç aria2'den silinir (oturum hemen yazılır); bu ikisinin arasında kapanan uygulamanın kalanlarını aria2
/// başlamadan oturumdan çıkarmak `Aria2Service.start(failedGIDs:)`'ındır. Yeniden Dene kayıttan yeniden ekler.
extension AppModel {
    /// aria2'nin hatalı bildirdiği ve kaydı hatalı olan indirmeler: önce kayıtlar yazılır (aria2 unuttuktan sonra uygulama
    /// kapansa da kayıt hatalı kalır), sonra sonuçlar silinir ve oturum kaydedilir. Diski bekleyen kayda (madde 67)
    /// dokunulmaz. Kayıtlar yazılamadıysa bir sonraki yenilemeye kalır.
    func forgetFailedAria2Results(live: [TransferID: Transfer]) async {
        let failed = live.values.filter { transfer in
            transfer.id.engine == .aria2 && transfer.status == .failed
                && records[transfer.id]?.status == .failed && records[transfer.id]?.diskWait == nil
        }.map(\.id)
        guard !failed.isEmpty, let client = await aria2.client else { return }
        saveRecords(force: true)
        guard !recordsDirty else { return }
        var forgotten = 0
        for id in failed where (try? await client.removeDownloadResult(id.native)) != nil { forgotten += 1 }
        guard forgotten > 0 else { return }
        try? await client.saveSession()
        appLog.info(.engine, "aria2: \(forgotten) failed download result(s) removed so its session does not restart them")
    }
}
