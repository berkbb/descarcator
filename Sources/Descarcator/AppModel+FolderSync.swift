// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import Foundation

/// Eşitleme sayfası (madde 31): yeni ya da düzenlenen çift ve karşılaştırmanın sonucu.
struct SyncPairRequest: Identifiable {
    enum PlanState: Equatable {
        case none
        case comparing
        case done(SyncPlan)
        case failed(String)
    }

    let id = UUID()
    var draft: SyncPair
    let isNew: Bool
    var plan: PlanState = .none
    /// Karşılaştırmanın yapıldığı taslak: yollar ya da yön değişince "Eşitle" yeniden karşılaştırma ister.
    var comparedDraft: SyncPair?
    /// Madde 370: karşılaştırmanın dışında tuttuğu rclone yarım dosyaları (yerel klasöre göre yollar).
    var leftoverPartials: [String] = []
    /// Karşılaştırmanın dışında tuttuğu, adı `‛` içeren yerel öğeler (2026-11-07, `RcloneQuoteName`).
    var quoteNames: [RcloneQuoteName.Found] = []

    /// Taslak karşılaştırıldığı gibi mi (eşitlemeyi değiştiren alanlar aynı).
    var isCompared: Bool {
        guard case .done = plan, let compared = comparedDraft else { return false }
        return compared.localPath == draft.localPath && compared.remote == draft.remote && compared.remotePath == draft.remotePath
            && compared.mode == draft.mode && compared.maxDeletePercent == draft.maxDeletePercent && compared.sameSelection(as: draft)
            && compared.conflictPolicy == draft.conflictPolicy
    }
}

/// Klasör eşitleme (madde 31). Tek yönlü çalışmalar `sync/copy` (yalnızca eksik ya da daha yeni dosyalar, değişen
/// dosyanın öncekisi yedeğe), iki yönlü çalışmalar `sync/bisync` (silinen ve değişen dosyalar iki tarafta da yedeğe,
/// çakışmalarda iki sürüm). Her çalışma aktarım listesinde bir rclone aktarımıdır (sıra, duraklatma, kesilince sürdürme);
/// kendiliğinden çalışmalar ancak kullanıcı bir karşılaştırmayı görüp eşitlemeyi başlattıktan sonra başlar.
extension AppModel {
    /// Mac'teki yedekler (`<destek>/SyncBackups/<çift>/<zaman>`); rclone'un kum havuzunda yazılabilir.
    var syncBackupsDirectory: URL { supportDirectory.appendingPathComponent("SyncBackups", isDirectory: true) }
    /// İki yönlü eşitlemenin kısa bağları (rclone'un kendi klasöründe: rclone okuyabilir, öbür motorlar okuyamaz).
    var syncLinksDirectory: URL { rclone.stateDirectory.appendingPathComponent("sync-links", isDirectory: true) }
    /// bisync'in liste ve kilit dosyaları.
    var syncWorkDirectory: URL { rclone.stateDirectory.appendingPathComponent("bisync", isDirectory: true) }
    var syncPairStore: SyncPairStore { SyncPairStore(url: supportDirectory.appendingPathComponent("sync-pairs.json")) }

    func saveSyncPairs() {
        // Siri cümlelerindeki çift adları (madde 98).
        refreshShortcutParameters()
        do {
            try syncPairStore.save(syncPairs)
        } catch {
            showToast(settings.t(.errorSaveFailed), systemImage: "exclamationmark.triangle")
        }
    }

    func syncPair(_ id: UUID) -> SyncPair? { syncPairs.first { $0.id == id } }

    func updatePair(_ id: UUID, _ change: (inout SyncPair) -> Void) {
        guard let index = syncPairs.firstIndex(where: { $0.id == id }) else { return }
        change(&syncPairs[index])
        saveSyncPairs()
    }

    // MARK: Sayfa

    /// Tarayıcıdaki klasör için yeni çift (yerel klasör kullanıcı seçer).
    func beginSyncPair(remote: String, path: String) {
        presentMainWindow()
        let mode: SyncMode = .upload
        syncPairRequest = SyncPairRequest(draft: SyncPair(localPath: "", remote: remote, remotePath: path, mode: mode), isNew: true)
    }

    func beginEditSyncPair(_ id: UUID, compare: Bool = false) {
        guard let pair = syncPair(id) else { return }
        presentMainWindow()
        syncPairRequest = SyncPairRequest(draft: pair, isNew: false)
        if compare { compareSyncDraft() }
    }

    func updateSyncDraft(_ change: (inout SyncPair) -> Void) {
        guard var request = syncPairRequest else { return }
        change(&request.draft)
        request.draft.remotePath = RemotePath.normalized(request.draft.remotePath)
        if !request.isCompared, case .done = request.plan { request.plan = .none }
        if case .failed = request.plan { request.plan = .none }
        syncPairRequest = request
    }

    func closeSyncPairSheet() {
        syncCompareTask?.cancel()
        syncCompareTask = nil
        syncPairRequest = nil
    }

    /// Taslağın sorunu (kaydedilemez ya da karşılaştırılamaz); nil: sorun yok.
    func syncDraftProblem(_ draft: SyncPair) -> String? {
        let local = draft.localPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard local.hasPrefix("/") else { return settings.t(.syncErrorNoLocal) }
        let canonical = MountPaths.canonical(URL(fileURLWithPath: local, isDirectory: true))
        let home = MountPaths.canonical(FileManager.default.homeDirectoryForCurrentUser)
        let support = MountPaths.canonical(supportDirectory)
        if ["/", "/Volumes", "/Users", home].contains(canonical) || canonical == support || canonical.hasPrefix(support + "/")
            || support.hasPrefix(canonical + "/") {
            return settings.t(.syncErrorFolderNotAllowed)
        }
        guard remotes.contains(where: { $0.name == draft.remote }) else { return settings.t(.syncErrorNoConnection) }
        // Madde 93: yazılan sunucu klasörü sunucuda oluşturulur ve iki yönlüde oturum dosyalarının adına girer.
        if UniqueName.hasControlCharacters(draft.remotePath) { return settings.t(.errorRemoteNameControl) }
        // Madde 113: en küçük boyut en büyükten büyük olamaz.
        if !draft.sizeRangeIsValid { return settings.t(.syncErrorSizeRange) }
        if draft.mode == .twoWay,
           FolderSync.sessionNameLength(path1: FolderSync.linkURL(for: draft.id, in: syncLinksDirectory).path, path2: draft.remoteFs)
            > FolderSync.maxSessionNameLength {
            return settings.t(.syncErrorPathTooLong)
        }
        return nil
    }

    /// Karşılaştırma (deneme çalışması): yerel klasör hazırlanır ve rclone'a açılır, iki yönlüde işaret dosyaları konur
    /// (yoksa; hiçbir dosyanın üzerine yazılmaz), sonra rclone denemeyi yapar. Hiçbir eşitleme yapılmaz.
    func compareSyncDraft() {
        guard var request = syncPairRequest else { return }
        if let problem = syncDraftProblem(request.draft) {
            request.plan = .failed(problem)
            syncPairRequest = request
            return
        }
        let draft = request.draft
        request.plan = .comparing
        syncPairRequest = request
        syncCompareTask?.cancel()
        syncCompareTask = Task { [weak self] in
            guard let self else { return }
            let result: SyncPairRequest.PlanState
            var leftovers: [String] = []
            var quoted: [RcloneQuoteName.Found] = []
            do {
                // Klasör izni rclone'u yeniden başlatabilir: istemci hazırlıktan sonra alınır.
                try await self.prepareSyncFolders(draft)
                guard let client = await self.rclone.client else { throw EngineError.notFound(.rclone) }
                var run = SyncRun.make(draft, backups: self.syncBackupsDirectory, links: self.syncLinksDirectory, workdir: self.syncWorkDirectory,
                                       localFileSystem: self.destinationFileSystem(of: draft.localPath))
                // Madde 420: karşılaştırma çalışmanın göreceği adları kullanır (karar burada kaydedilmez).
                switch await self.portableNamesDecision(draft, run: run) {
                case .on, .switchOn: run.portableNames = true
                case .off: run.portableNames = nil
                case .refuse(let name): throw SyncRunError(message: self.settings.t(.syncPortablePlainName, OpenSafety.visibleName(name)), output: "")
                }
                // Madde 370: rclone'un yerelde kalmış yarım dosyaları plana girmez.
                leftovers = await self.syncLeftoverPartials(draft)
                run.leftoverPartials = leftovers.isEmpty ? nil : leftovers
                // rclone'un tırnağını (U+201B) taşıyan adlar planın dışında kalır ve sayfada adıyla söylenir.
                quoted = await self.syncQuoteNames(draft, symlinks: run.symlinks)
                run.quoteNames = quoted.isEmpty ? nil : quoted
                // Korunan yerler (madde 90–91) karşılaştırmada da dışarıda kalır (okuma hatası yerine).
                let check = await self.protectedContents(of: RcloneSpec(srcFs: draft.localPath, srcRemote: nil, dstFs: run.remoteFs,
                                                                         dstRemote: nil, isDirectory: true, sync: run), direction: .upload)
                // Madde 410: öldürülen çalışmanın bayat kilidi onaylanan çalışmayı durdurmasın (deneme kilide bakmaz, ölçüldü).
                if run.mode == .twoWay { await self.removeKilledRunLock(run, client: client) }
                result = .done(try await client.previewSync(run, exclusions: self.settings.activeTransferExclusions,
                                                            protectedRules: check?.excludeRules(standardNames: run.portableNames == true) ?? []))
                self.touchSession(draft.remote)
            } catch is CancellationError {
                return
            } catch {
                result = .failed(self.syncErrorMessage(error, pair: draft))
            }
            guard !Task.isCancelled, self.syncPairRequest?.draft.id == draft.id else { return }
            self.syncPairRequest?.plan = result
            self.syncPairRequest?.leftoverPartials = leftovers
            self.syncPairRequest?.quoteNames = quoted
            if case .done = result { self.syncPairRequest?.comparedDraft = draft }
        }
    }

    /// Sayfadaki çift kaydedilir; `runNow` ise (karşılaştırma görüldü) eşitleme başlar. Yollar ya da yön değiştiyse çift
    /// yeniden karşılaştırılmayı bekler (iki yönlüde yeni taban çizgisi).
    func saveSyncDraft(runNow: Bool) {
        guard let request = syncPairRequest, syncDraftProblem(request.draft) == nil else { return }
        var pair = request.draft
        if let old = syncPair(pair.id), old.localPath != pair.localPath || old.remote != pair.remote || old.remotePath != pair.remotePath
            || old.mode != pair.mode || (old.mode == .twoWay && !old.sameSelection(as: pair)) {
            // Madde 113 ve 103: iki yönlüde eşitlenen dosyaları değiştiren seçenekler yeni bir taban çizgisi ister.
            pair.hasBaseline = false
            pair.confirmed = false
            // Madde 420: benzer adlar klasöre aittir; yeni klasör yeniden denetlenir.
            if old.localPath != pair.localPath { pair.portableNames = false }
        } else if let old = syncPair(pair.id), !old.sameSelection(as: pair) || old.conflictPolicy != pair.conflictPolicy {
            // Madde 113: çakışma kuralı taban çizgisini değiştirmez ama ne olacağını değiştirir: önce karşılaştırılır.
            pair.confirmed = false
        }
        if runNow {
            guard request.isCompared else { return }
            pair.confirmed = true
        }
        // Sayfa açıkken yazılmış kesilmiş çalışmalar (madde 370) ve iCloud yanıtı (madde 478; "Yeniden Sor" çifte hemen
        // yazar) taslağın eski kopyasıyla silinmez. Yerel klasör değişince yanıt unutulur.
        if let stored = syncPair(pair.id) {
            pair.interruptedRuns = stored.interruptedRuns
            // Madde 410: öldürülen rclone'un sunucuda bıraktığı yarım dosyalar aynı sunucu klasöründe kalır.
            pair.excludesServerPartials = stored.excludesServerPartials && stored.remote == pair.remote && stored.remotePath == pair.remotePath
            pair.iCloudOnly = DiskVolumes.kernelPath(stored.localPath) == DiskVolumes.kernelPath(pair.localPath) ? stored.iCloudOnly : .ask
            // Madde 455: geri alma kaydı sayfanın eski kopyasından gelmez; yerel klasör ya da yön değişince unutulur.
            pair.lastRunUndo = stored.localPath == pair.localPath && stored.mode == pair.mode ? stored.lastRunUndo : nil
            // Madde 501: sunucudaki geri alma kaydı sunucu klasörü ya da yön değişince unutulur.
            pair.lastRunServerUndo = stored.remote == pair.remote && stored.remotePath == pair.remotePath && stored.mode == pair.mode
                ? stored.lastRunServerUndo : nil
            // Madde 231: çiftin kuralı Ayarlar'da (önizlemesiyle) değişir; sayfanın eski kopyası onu geri yazmaz.
            pair.retentionRule = stored.retentionRule
        }
        // Yerel klasörün diski (madde 99): yol değiştiyse eskisi unutulur; takılı çıkarılabilen disk yazılır.
        if pair.recordedVolume == nil { pair.volume = nil }
        if pair.volume?.uuid == nil, case .mounted(let volume) = syncDiskState(pair) { pair.volume = volume }
        if let index = syncPairs.firstIndex(where: { $0.id == pair.id }) { syncPairs[index] = pair } else { syncPairs.append(pair) }
        saveSyncPairs()
        closeSyncPairSheet()
        if runNow { Task { await enqueueSyncRun(pair.id) } }
    }

    // MARK: Çalışmalar

    /// Çiftin bitmemiş (sırada, süren ya da duraklatılmış) çalışması.
    func activeSyncRun(_ pairID: UUID) -> TransferID? {
        records.first { $0.value.rclone?.sync?.pairID == pairID && !$0.value.status.isFinished }?.key
    }

    /// Çiftin bitmemiş bir çalışması var ya da geri alması sürüyor (madde 501): yeni çalışma başlamaz, çift kaldırılamaz.
    func isSyncPairBusy(_ pairID: UUID) -> Bool {
        activeSyncRun(pairID) != nil || syncUndoHolds.contains(pairID)
    }

    /// Madde 527: çiftin tek bitmemiş çalışması duraklatılmış (kullanıcı duraklattı ya da uygulama çalışırken kapandı).
    /// Çift "duraklatıldı" görünür, hatırlatması sürer; Şimdi Eşitle bu çalışmayı sürdürür, yenisini başlatmaz (bir çiftin
    /// aynı anda tek çalışması olur). Hiçbir şey kendiliğinden sürdürülmez, değiştirilmez ya da kaldırılmaz.
    func pausedSyncRun(_ pairID: UUID) -> TransferID? {
        let unfinished = records.values.filter { $0.rclone?.sync?.pairID == pairID && !$0.status.isFinished }
        guard unfinished.count == 1, let only = unfinished.first, only.status == .paused else { return nil }
        return only.id
    }

    /// "Şimdi Eşitle": hazır çift hemen sıraya girer; karşılaştırılmamış çiftte önce karşılaştırma gösterilir. Çiftin
    /// duraklatılmış çalışması varsa o sürdürülür (madde 527).
    func syncNow(_ id: UUID) {
        guard let pair = syncPair(id) else { return }
        if let paused = pausedSyncRun(id), !syncUndoHolds.contains(id) {
            appLog.info(.transfer, "Folder sync: Sync Now resumes the pair's paused run", detail: "pair: \(id.uuidString)")
            resume([paused])
            return
        }
        guard !isSyncPairBusy(id) else {
            showToast(settings.t(.syncErrorRunning), systemImage: "arrow.triangle.2.circlepath")
            return
        }
        guard pair.isReady else {
            beginEditSyncPair(id, compare: true)
            return
        }
        Task { await enqueueSyncRun(id) }
    }

    /// Çalışmayı aktarım listesine ekler (sırayla başlar). Yerel klasör hazırlanır ve sunucudan dosya gelecekse önce
    /// klasörün hâli kaydedilir (bitince gelen dosyalar karantinaya alınır).
    func enqueueSyncRun(_ id: UUID) async {
        guard let current = syncPair(id), !isSyncPairBusy(id), engineStates[.rclone]?.isRunning == true else { return }
        // Aşağıdaki beklemelerde (klasör hazırlığı, önceki hâlin kaydı) ikinci bir çağrı aynı çifti yeniden sıraya koymasın.
        guard syncPairsStarting.insert(id).inserted else { return }
        defer { syncPairsStarting.remove(id) }
        // Yerel klasörün diski (madde 99): takılıysa çifte yazılır (başka bir noktadaysa yol oraya taşınır); takılı değilse
        // çalışma klasöre dokunmadan bekler ve disk gelince sürer.
        refreshDiskMounts()
        let state = syncDiskState(current)
        if case .mounted(let volume) = state { adoptSyncVolume(id, volume) }
        guard let pair = syncPair(id) else { return }
        if case .missing(let volume) = state {
            enqueueWaitingSyncRun(pair, DiskWait(reason: .diskMissing, volume: volume, since: clock()))
            return
        }
        do {
            try await prepareSyncFolders(pair)
        } catch {
            updatePair(id) { $0.lastError = syncErrorMessage(error, pair: pair) }
            return
        }
        guard !isSyncPairBusy(id) else { return }
        let run = SyncRun.make(pair, backups: syncBackupsDirectory, links: syncLinksDirectory, workdir: syncWorkDirectory,
                               localFileSystem: destinationFileSystem(of: pair.localPath))
        let recordID = TransferID(engine: .rclone, native: UUID().uuidString)
        // Madde 505: hâl diske de yazılır (çıkıştan sonra sürünce önceki oturumda gelen dosyalar da karantinaya alınır).
        if pair.mode != .upload { await recordBeforeState(recordID, root: pair.localURL) }
        // Madde 455: önceki çalışma artık son çalışma değildir; geri alınamaz.
        updatePair(id) {
            $0.lastRun = Date()
            $0.lastRunUndo = nil
            $0.lastRunServerUndo = nil
        }
        let towardLocal = pair.mode == .download
        insertRecord(TransferRecord(
            id: recordID, name: syncRunName(pair), status: .queued, direction: towardLocal ? .download : .upload,
            source: pair.remoteFs, directory: pair.localPath,
            rclone: RcloneSpec(srcFs: towardLocal ? pair.remoteFs : pair.localPath, srcRemote: nil,
                               dstFs: towardLocal ? pair.localPath : pair.remoteFs, dstRemote: nil, isDirectory: true, sync: run)
        ))
        saveRecords(force: true)
        await refresh()
    }

    /// Diski takılı olmayan çiftin çalışması: kayıt "Disk bekleniyor" olarak eklenir (klasör, bağ ve izin disk gelince).
    private func enqueueWaitingSyncRun(_ pair: SyncPair, _ wait: DiskWait) {
        let run = SyncRun.make(pair, backups: syncBackupsDirectory, links: syncLinksDirectory, workdir: syncWorkDirectory)
        let recordID = TransferID(engine: .rclone, native: UUID().uuidString)
        updatePair(pair.id) {
            $0.lastRun = Date()
            $0.lastRunUndo = nil
            $0.lastRunServerUndo = nil
        }
        let towardLocal = pair.mode == .download
        insertRecord(TransferRecord(
            id: recordID, name: syncRunName(pair), status: .queued, direction: towardLocal ? .download : .upload,
            source: pair.remoteFs, directory: pair.localPath,
            rclone: RcloneSpec(srcFs: towardLocal ? pair.remoteFs : pair.localPath, srcRemote: nil,
                               dstFs: towardLocal ? pair.localPath : pair.remoteFs, dstRemote: nil, isDirectory: true, sync: run)
        ))
        markWaiting(recordID, wait)
        saveRecords(force: true)
    }

    /// Aralığı dolan hazır çiftler sıraya girer (her yenilemede); diski takılan çiftler "Bu disk takılınca eşitle" ile.
    func scheduleDueSyncRuns() async {
        // Pil beklemesinde (madde 445) zamanlanmış ve disk takılınca başlayan çalışmalar bekler; güç gelince sıraya girer.
        guard engineStates[.rclone]?.isRunning == true, !isTerminating else { return }
        recountServerSyncBackups()
        guard !batteryHold else { return }
        await scheduleDiskConnectedSyncRuns()
        let now = Date()
        for pair in syncPairs where pair.isDue(now: now) && !isSyncPairBusy(pair.id) {
            if let attempt = syncAttempts[pair.id], now.timeIntervalSince(attempt) < Self.syncRetryInterval { continue }
            syncAttempts[pair.id] = now
            await enqueueSyncRun(pair.id)
        }
    }

    /// Çalışma bitti: özet, çiftin durumu, sunucudan gelen dosyaların karantinası, bildirim. İlk taban çizgisi rclone
    /// v1.75.2'nin zaman karşılaştırması yüzünden "out of sync" ile biterse bir kez yeniden çalışır.
    /// - Parameter job: rclone iş kimliği (madde 501: yüklemenin `core/transferred` listesi sunucuda geri alma için okunur).
    func finishSyncRun(_ id: TransferID, run: SyncRun, status: RcloneClient.JobStatus, stats: RcloneClient.Stats?, client: RcloneClient,
                       job: Int? = nil) async {
        // Madde 501: çalışma boyunca biriken `core/transferred` öğeleri yalnızca bu çalışmanındır.
        defer { syncTransferLogs[id] = nil }
        let output = status.output?["output"]?.string ?? ""
        let failure = status.success ? nil : FolderSync.failure(error: status.error, output: output)
        if failure == .outOfSyncAfterResync, run.resync, !run.retried {
            records[id]?.rclone?.sync?.retried = true
            records[id]?.rclone?.sync?.carriedCopies = stats?.transfers
            records[id]?.status = .queued
            return
        }
        // Disk çalışırken çıkarıldı (madde 99): hata değil bekleme; disk gelince çalışma yeniden sıraya girer (klasörün
        // önceki hâli saklı kalır: bu denemede gelen dosyalar da bitince karantinaya alınır).
        if !status.success, let pair = syncPair(run.pairID), let wait = syncDiskWait(pair) {
            noteSyncInterruption(id)
            markWaiting(id, wait)
            return
        }
        // Madde 526: geri almanın adayları yalnızca rclone'un bu çalışmada Mac'e yazdığını bildirdiği dosyalardır.
        let received = status.success ? await receivedByRun(id, run: run, job: job, stats: stats, client: client) : []
        quarantineSyncedFiles(id, run: run, received: received)
        guard let record = records[id] else { return }
        if status.success {
            let localFiles = await Task.detached(priority: .utility) { Self.fileCount(URL(fileURLWithPath: run.localBackup)) }.value
            var summary: SyncSummary
            if let stats {
                // Madde 180: çıkışta sunucudaki yedek klasörü listelenmez (120 sn'ye kadar sürebilir); özet bunu belirtir.
                summary = await client.summary(of: run, output: output, stats: stats, localBackupFiles: localFiles, listRemoteBackups: !isTerminating)
            } else {
                summary = SyncSummary(backedUp: localFiles, conflicts: FolderSync.conflicts(in: output))
            }
            // Madde 103: "Atla" ile Mac'ten giden çalışmada atlanan sembolik bağlar özette sayılır.
            if run.mode != .download, (run.symlinks ?? .skip) == .skip {
                let root = run.localPath
                let patterns = settings.activeTransferExclusions
                let links = await Task.detached(priority: .utility) { SymlinkMode.count(under: root, excluding: patterns) }.value
                summary.skippedLinks = links > 0 ? links : nil
            }
            // Saklama kuralı (madde 100): yalnızca başarılı çalışmadan sonra; Mac'te Çöp Sepeti'ne, sunucuda onayla.
            // Madde 501: sunucuda geri alma kaydı (saklama kuralından önce: yedek klasörü hâlâ yerindedir).
            let serverUndo = await serverRunUndo(id, run: run, job: job, stats: stats, summary: summary, localBackups: localFiles,
                                                 client: client)
            syncServerFoldersBefore[id] = nil
            pruneLocalSyncBackups(run.pairID, finishing: run)
            await pruneServerSyncBackups(run, client: client)
            records[id]?.status = .completed
            records[id]?.note = nil
            records[id]?.errorMessage = nil
            records[id]?.finishedAt = Date()
            records[id]?.syncSummary = summary
            if let total = records[id]?.totalBytes { records[id]?.completedBytes = total }
            let undoCapture = syncUndoCaptures.removeValue(forKey: id)
            updatePair(run.pairID) { pair in
                // Çift çalışma sürerken düzenlendiyse (başka klasör, sunucu yolu ya da yön) bu çalışma onu doğrulamaz: yeni
                // klasörler hiç karşılaştırılmadı, geri alma kayıtları da eski klasörlere aittir.
                let unchanged = pair.localPath == run.localPath && pair.remoteFs == run.remoteFs && pair.mode == run.mode
                if unchanged {
                    pair.confirmed = true
                    if run.resync { pair.hasBaseline = true }
                }
                pair.lastSummary = summary
                pair.lastError = nil
                // Madde 116: hatırlatma son başarılı çalışmadan sayılır.
                pair.lastSuccess = clock()
                // Madde 455: karantina önce bittiyse geri alma kaydı beklemededir; bitmediyse karantina kendisi yazar.
                pair.lastRunUndo = unchanged ? undoCapture : nil
                pair.lastRunServerUndo = unchanged ? serverUndo : nil
            }
            notify(title: settings.t(.notifySyncedTitle), body: OpenSafety.visibleName(record.name) + "\n" + summaryText(summary), id: id)
            // Geçmiş (madde 72): eşitlemenin çalışması bir kayıttır; madde 79: yapacak bir şeyi olmayan çalışma yazılmaz.
            if summary.didWork, let finished = records[id] { recordHistory(finished, result: .completed) }
        } else {
            // Diski giden çalışma, disk gelince yeni bir karşılaştırma ister (madde 210; ölçüldü): `--resync` kendiliğinden
            // yapılmaz (yerel taraf kazanır, sunucuda o arada değişen dosya geri alınırdı); çift karşılaştırmayı bekler.
            let interrupted = failure == .needsBaseline && run.interruptedByDisk == true
            let message = interrupted ? settings.t(.syncErrorDiskInterrupted)
                : syncErrorMessage(SyncRunError(message: status.error ?? "", output: output), pair: syncPair(run.pairID))
            if interrupted {
                appLog.warning(.transfer, "Folder sync: the two-way run was interrupted by its disk and rclone needs a new comparison; nothing runs until the folders are compared again",
                               detail: "pair: \(run.pairID.uuidString)")
            }
            records[id]?.status = .failed
            records[id]?.errorMessage = message
            syncUndoCaptures[id] = nil
            syncServerFoldersBefore[id] = nil
            updatePair(run.pairID) { pair in
                pair.lastError = message
                // rclone bu durumlarda yeni bir taban çizgisi ister; işaret dosyası eksikse kullanıcı klasörleri yeniden karşılaştırmalı.
                // Madde 410: "prior lock file found" yarıda öldürülmüş bir çalışmanın kilididir: taban çizgisi akışı gibi karşılaştırma ister.
                // Madde 512: uzun yolların "file name too long"u (`pathTooLong`) taban çizgisini bırakmaz: karşılaştırma onu düzeltmez.
                if [.needsBaseline, .outOfSyncAfterResync, .markerMissing, .locked].contains(failure) { pair.hasBaseline = false }
            }
            if let updated = records[id] { notifyFailure(updated) }
        }
    }

    /// Çalışmadan önce kaydedilen klasör hâliyle karşılaştırılır: yeni ya da değişen yerel dosyalar sunucudan gelmiştir.
    /// Görev `quarantineTasks`'ta tutulur: çıkışta biten çalışmanın (madde 180) karantinası çıkıştan önce beklenir.
    /// - Parameter received: Madde 526: rclone'un Mac'e yazdığını bildirdiği dosyalar (`receivedByRun`); geri alma yalnızca
    ///   bunları sunar. Karantina bütün farka uygulanır (bildirilen liste eksik olabilir; gelen hiçbir dosya işaretsiz kalmaz).
    private func quarantineSyncedFiles(_ id: TransferID, run: SyncRun, received: Set<String>) {
        guard let before = syncSnapshots.removeValue(forKey: id) else { return }
        let origin = run.remoteFs
        let start = records[id]?.addedAt
        // Madde 505: yeniden başlarken başlayan karantina önce beklenir; diskteki önceki hâl bitince silinir.
        let previous = quarantineTasks[id]
        let store = runBeforeStates
        quarantineTasks[id] = Task.detached(priority: .utility) { [weak self] in
            await previous?.value
            let after = LocalFolderSnapshot.take(before.root)
            for file in Self.receivedItems(before: before, after: after, sync: true) {
                _ = DownloadQuarantine.apply(to: file, agent: "Descarcator", origin: origin)
            }
            store.remove(for: id)
            // Madde 455: aralığın sonu karantinadan sonradır (öznitelik durum değişim zamanını ilerletir). Madde 488: çalışmanın
            // değiştirdiği ya da kaldırdığı dosyalar Mac'teki yedeğindeyse geri almadan sonra geri yüklenmeleri sunulur.
            let backup = URL(fileURLWithPath: run.localBackup, isDirectory: true)
            let backedUp = !DirectoryEntries.regularFiles(under: backup.path, limit: 1).isEmpty
            let undo = start.flatMap { SyncRunUndo.capture(before: before, after: after, start: $0, end: Date(),
                                                           backup: backedUp ? backup.lastPathComponent : nil, received: received,
                                                           standardNames: run.portableNames == true) }
            await MainActor.run {
                _ = self?.quarantineTasks.removeValue(forKey: id)
                if let undo { self?.keepSyncRunUndo(undo, for: id, pairID: run.pairID) }
            }
        }
    }

    /// Madde 455: çalışma başarıyla bittiyse ve hâlâ çiftin son çalışmasıysa geri alma kaydı çifte yazılır; çalışma henüz
    /// bitmiş sayılmıyorsa (özet bekleniyor) `finishSyncRun` yazar. Başarısız çalışmanın kaydı tutulmaz.
    private func keepSyncRunUndo(_ undo: SyncRunUndo, for id: TransferID, pairID: UUID) {
        guard let record = records[id] else { return }
        guard record.status.isFinished else {
            syncUndoCaptures[id] = undo
            return
        }
        guard record.status == .completed, activeSyncRun(pairID) == nil, let pair = syncPair(pairID),
              pair.lastRun.map({ $0 <= record.addedAt }) ?? true else { return }
        updatePair(pairID) { $0.lastRunUndo = undo }
    }

    /// Madde 501: çalışma sürerken `core/transferred` öğeleri biriktirilir (rclone yalnızca son 100'ü tutar). Madde 526:
    /// indirme çalışmasında da (Mac'e gelen dosyalar geri almanın adaylarıdır).
    func collectSyncTransfers(_ id: TransferID, run: SyncRun, job: Int, client: RcloneClient, timeout: TimeInterval = 15) async {
        guard let transferred = try? await client.call("core/transferred", ["group": .string("job/\(job)")], timeout: timeout)["transferred"]?.array
        else { return }
        var log = syncTransferLogs[id].flatMap { $0.job == job ? $0 : nil } ?? SyncTransferLog(job: job)
        log.add(transferred)
        syncTransferLogs[id] = log
    }

    /// Madde 526: başarıyla biten indirme ya da iki yönlü çalışmanın Mac'e yazdığını rclone'un bildirdiği dosyalar (yerel
    /// klasöre göre; `SyncRunUndo.received`). Klasörün önceki hâliyle farkı çalışma sırada, duraklatılmış ya da diskini
    /// beklerken kullanıcının koyduğu dosyaları da içerir; geri alma yalnızca bu listedekileri sunar. Liste ancak çalışma
    /// tek bir rclone işiyle sürdüyse (duraklatılıp sürdürülmedi, çıkışta kesilmedi, taban çizgisi yeniden denenmedi) ve
    /// biriken öğeler işin aktarım sayısını karşılıyorsa kullanılır; yoksa boş: hiçbir dosya geri alınmaz (yalnızca yedeğin
    /// geri yüklenmesi sunulur), kullanıcının bir dosyası hiçbir zaman Çöp Sepeti'ne gitmez.
    private func receivedByRun(_ id: TransferID, run: SyncRun, job: Int?, stats: RcloneClient.Stats?, client: RcloneClient) async -> Set<String> {
        guard run.mode != .upload, !run.retried, let job, let stats,
              (records[id]?.timeline ?? []).filter({ $0.kind == .started }).count == 1,
              let info = try? await client.call("operations/fsinfo", ["fs": .string(run.remoteFs)]),
              let name = info["Name"]?.string, let root = info["Root"]?.string else { return [] }
        await collectSyncTransfers(id, run: run, job: job, client: client)
        guard let log = syncTransferLogs[id], log.job == job, !log.overflowed else { return [] }
        return SyncRunUndo.received(transferred: log.items, expected: stats.transfers,
                                    serverFs: SyncServerUndo.reportedFs(name: name, root: root)) ?? []
    }

    /// Madde 501: yükleme ve iki yönlü çalışmanın sunucuda geri alınması için kayıt: çalışmanın sunucudaki yedek klasörü ve
    /// (biriken liste tamsa) `core/transferred`'daki Mac'ten sunucuya yüklenen dosyalar. Geri alınacak bir şey yoksa nil.
    private func serverRunUndo(_ id: TransferID, run: SyncRun, job: Int?, stats: RcloneClient.Stats?, summary: SyncSummary,
                               localBackups: Int, client: RcloneClient) async -> SyncServerUndo? {
        guard run.mode != .download, let stamp = run.remoteBackup.split(separator: "/").last.map(String.init) else { return nil }
        var uploaded: [String: Int64]?
        // Sunucu klasörünün rclone'un öğelerde yazdığı biçimi (bir `alias` yerel yoluna çözülür).
        if let job, let stats, let info = try? await client.call("operations/fsinfo", ["fs": .string(run.remoteFs)]),
           let name = info["Name"]?.string, let root = info["Root"]?.string {
            await collectSyncTransfers(id, run: run, job: job, client: client)
            if let final = syncTransferLogs[id], final.job == job, !final.overflowed {
                uploaded = SyncServerUndo.uploads(transferred: final.items, expected: stats.transfers,
                                                  serverFs: SyncServerUndo.reportedFs(name: name, root: root))
            }
        }
        let backedUp = summary.remoteBackupsListed == false || summary.backedUp > localBackups
        guard uploaded?.isEmpty == false || backedUp else { return nil }
        // Çalışmadan önce sunucuda olmayan klasörler (kanıt): yalnızca bunlar bütün olarak kenara konabilir.
        let before = syncServerFoldersBefore[id] ?? nil
        let created = uploaded.flatMap { files in before.flatMap { SyncServerUndo.newFolders(uploaded: files.keys, existing: $0) } }
        return SyncServerUndo(backup: stamp, uploaded: uploaded, newFolders: created)
    }

    /// Yedek klasöründeki dosyalar (`readdir`; FileManager "._" ile başlayan dosyaları saymazdı, madde 85).
    nonisolated static func fileCount(_ folder: URL) -> Int {
        DirectoryEntries.regularFiles(under: folder.standardizedFileURL.path, limit: LocalFolderSnapshot.maxFiles).count
    }

    // MARK: Hazırlık

    /// Yerel klasör (yoksa oluşturulur) ve yedek klasörü rclone'a açılır; iki yönlüde kısa bağ, taban çizgisi kurulurken
    /// işaret dosyaları. İşaret dosyası yalnızca yoksa yazılır (yerelde `withoutOverwriting`, sunucuda önce `operations/stat`).
    func prepareSyncFolders(_ pair: SyncPair) async throws {
        // Takılı olmayan diskin bağlama noktasında sahte bir klasör oluşturulmaz (madde 67 ve 99).
        if case .missing(let volume) = syncDiskState(pair) { throw SyncPrepareError.diskMissing(volume.name) }
        let local = pair.localURL
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        let backupsExisted = FileManager.default.fileExists(atPath: syncBackupsDirectory.path)
        try FileManager.default.createDirectory(at: syncBackupsDirectory, withIntermediateDirectories: true)
        // Yeni oluşturulan yedek klasörü seçeneğe göre Time Machine dışında tutulur (madde 458; işaret yapışkandır).
        if !backupsExisted, settings.syncBackupsOutOfTimeMachine { await applyBackupExclusions() }
        guard await prepareFolderAccess(local, for: .rclone), await prepareFolderAccess(syncBackupsDirectory, for: .rclone) else {
            throw SyncPrepareError.engineBusy
        }
        guard pair.mode == .twoWay else { return }
        try FileManager.default.createDirectory(at: syncLinksDirectory, withIntermediateDirectories: true)
        let link = FolderSync.linkURL(for: pair.id, in: syncLinksDirectory)
        let target = MountPaths.canonical(local)
        if let existing = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) {
            if existing != target {
                // Uygulamanın kendi bağı: yalnızca bağ kaldırılır, gösterdiği klasöre dokunulmaz.
                try FileManager.default.removeItem(at: link)
                try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target)
            }
        } else {
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target)
        }
        // Çalışma dosyasının adı 255 baytı aşmamalı (yerel klasörlere giden `alias` bağlantılarında uzak yol uzun olabilir).
        // Madde 512: rclone'un kuralıyla tam ölçülür; kodlamalı yerel taraf (FAT ve exFAT'te açılabilir, madde 420) başka bir
        // bağlantı adıdır (`:local{…}`) ve adı uzatır.
        guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
        let portable = pair.portableNames || destinationFileSystem(of: pair.localPath).restrictsNames
        if try await client.sessionNameLength(path1: portable ? PortableEncoding.localFs(link.path) : link.path, path2: pair.remoteFs)
            > FolderSync.maxSessionNameLength {
            throw SyncPrepareError.pathTooLong
        }
        // İşaret dosyaları yalnızca taban çizgisi kurulurken konur: sonraki çalışmalarda eksik bir işaret, boş ya da yanlış
        // bir klasörü gösterir ve çalışmayı durdurmalıdır (`checkAccess`).
        guard pair.needsBaseline else { return }
        let marker = local.appendingPathComponent(FolderSync.markerName)
        if !FileManager.default.fileExists(atPath: marker.path) {
            try FolderSync.markerContents.write(to: marker, options: .withoutOverwriting)
        }
        guard let remote = remotes.first(where: { $0.name == pair.remote }) else { throw SyncPrepareError.noConnection }
        let remoteMarker = RemotePath.join(pair.remotePath, FolderSync.markerName)
        if try await client.stat(remote, path: remoteMarker) == nil {
            try await client.createFile(remote, path: remoteMarker, contents: FolderSync.markerContents, staging: stagingDirectory)
        }
    }

    // MARK: Çiftin işlemleri

    func requestRemoveSyncPair(_ id: UUID) {
        guard let pair = syncPair(id) else { return }
        guard !isSyncPairBusy(id) else {
            // Madde 527: duraklatılmış çalışmanın çifti kaldırılmadan önce çalışma sürdürülür ya da listeden kaldırılır.
            let paused = pausedSyncRun(id) != nil && !syncUndoHolds.contains(id)
            alert = AlertItem(title: settings.t(.errorTitle), message: settings.t(paused ? .syncErrorPausedRun : .syncErrorRunning))
            return
        }
        alert = AlertItem(title: settings.t(.syncRemoveTitle, syncRunName(pair)), message: settings.t(.syncRemoveMessage),
                          actionTitle: settings.t(.syncRemoveButton), action: { [weak self] in self?.removeSyncPair(id) }, isDestructive: true)
    }

    func removeSyncPair(_ id: UUID) {
        guard !isSyncPairBusy(id) else { return }
        syncPairs.removeAll { $0.id == id }
        saveSyncPairs()
        // Madde 231: Ayarlar'da bu çiftin kuralı düzenleniyordu.
        if pendingPairRetention?.pairID == id { cancelPendingRetentionRule() }
        if retentionTargetPair == id { retentionTargetPair = nil }
        // Uygulamanın kısa bağı kaldırılır (yalnızca bağ; yerel klasöre ve yedeklere dokunulmaz).
        let link = FolderSync.linkURL(for: id, in: syncLinksDirectory)
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil { try? FileManager.default.removeItem(at: link) }
    }

    func showSyncLocalFolder(_ id: UUID) {
        guard let pair = syncPair(id), FileManager.default.fileExists(atPath: pair.localPath) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([pair.localURL])
    }

    func syncBackups(_ id: UUID) -> URL { syncBackupsDirectory.appendingPathComponent(id.uuidString, isDirectory: true) }

    func showSyncBackups(_ id: UUID) {
        let folder = syncBackups(id)
        guard FileManager.default.fileExists(atPath: folder.path) else {
            showToast(settings.t(.syncNoBackups), systemImage: "clock.arrow.circlepath")
            return
        }
        NSWorkspace.shared.open(folder)
    }

    /// Yerel yedekler yalnızca kullanıcı isteyince ve onaylayınca Çöp Sepeti'ne taşınır (kalıcı silme yok).
    func requestTrashSyncBackups(_ id: UUID) {
        guard let pair = syncPair(id) else { return }
        let folder = syncBackups(id)
        guard FileManager.default.fileExists(atPath: folder.path) else {
            showToast(settings.t(.syncNoBackups), systemImage: "clock.arrow.circlepath")
            return
        }
        alert = AlertItem(title: settings.t(.syncTrashTitle), message: settings.t(.syncTrashMessage, syncRunName(pair)),
                          actionTitle: settings.t(.syncTrashButton), action: { [weak self] in
                              guard let self else { return }
                              do {
                                  try self.moveToTrash(folder)
                              } catch {
                                  self.alert = AlertItem(title: self.settings.t(.errorTitle), message: self.settings.engineError(error))
                              }
                          }, isDestructive: true)
    }

    /// Madde 410: diski yarıda giden iki yönlü taban çizgisi çalışması (`SyncRun.mustCompareBeforeResuming`) başlamadan
    /// biter. Madde 210'un yolu gibi: kayıt ve çift açıklayıcı hatayı alır, taban çizgisi yok sayılır (çift hazır değildir,
    /// zamanlanmış çalışma başlamaz), bildirim gider. Dosyalara dokunulmaz.
    func failInterruptedBaseline(_ id: TransferID, run: SyncRun) {
        guard records[id] != nil else { return }
        // Madde 410: rclone'u öldürülen iki yönlü çalışma da (kilidi kalır) aynı yoldan karşılaştırma bekler.
        let killed = run.killed == true
        let message = settings.t(killed ? .syncErrorLocked : .syncErrorDiskInterrupted)
        appLog.warning(.transfer, killed ? "Folder sync: rclone was killed during a two-way run; it does not run again by itself, the folders must be compared again"
                       : "Folder sync: a two-way baseline run was interrupted by its disk; it does not run --resync again by itself, the folders must be compared again",
                       detail: "pair: \(run.pairID.uuidString)")
        records[id]?.status = .failed
        records[id]?.diskWait = nil
        records[id]?.note = nil
        records[id]?.errorMessage = message
        records[id]?.rclone?.jobID = nil
        recordsDirty = true
        // Madde 505: kesilen taban çizgisinin getirdiği dosyalar da karantinaya alınır (önceki hâl de unutulur).
        quarantineSyncedFiles(id, run: run, received: [])
        syncUndoCaptures[id] = nil
        updatePair(run.pairID) { pair in
            pair.lastError = message
            pair.hasBaseline = false
        }
        if let updated = records[id] { notifyFailure(updated) }
    }

    // MARK: Öldürülen rclone (madde 410)

    /// rclone bu kayıtların işleri sürerken öldü (motor beklenmedik biçimde kapandı ya da açılışta önceki oturumdan süren
    /// kayıtlar): eşitleme çalışması `killed` olur, çifti rclone'un yarım dosya desenini bundan sonra dışarıda bırakır ve
    /// kullanıcıya söylenir. Sunucudaki yarım dosyalar silinmez (kalıcı olurdu): bildirilir ve Mac'e gelmez.
    func noteKilledRcloneRuns(_ ids: [TransferID]) {
        // Düz tek dosya yüklemeleri de işaretlenir: bitince hedef klasörlerine bir kez bakılır.
        noteKilledUploads(ids)
        var names: [String] = []
        for id in ids {
            guard let run = records[id]?.rclone?.sync, syncPair(run.pairID) != nil else { continue }
            records[id]?.rclone?.sync?.killed = true
            if run.mode != .upload { records[id]?.rclone?.sync?.excludesServerPartials = true }
            updatePair(run.pairID) { pair in
                pair.excludesServerPartials = true
                // bisync'in kilidi kalır: sonraki karşılaştırma ya da çalışmadan önce kaldırılır.
                if run.mode == .twoWay { pair.killedRunLock = true }
            }
            recordsDirty = true
            if let pair = syncPair(run.pairID) { names.append(syncRunName(pair)) }
        }
        guard let first = names.first else { return }
        appLog.warning(.transfer, "Folder sync: rclone was killed during \(names.count) run(s); rclone's unfinished .partial files on the server are left out of later downloads and two-way runs of those pairs")
        showToast(settings.t(.toastServerPartialsExcluded, OpenSafety.visibleName(first)), systemImage: "exclamationmark.triangle")
    }

    /// Madde 410: rclone'u öldürülen iki yönlü çalışmanın bisync kilidi `maxLock` (2 dk) dolana kadar sonraki çalışmayı
    /// "prior lock file found" ile durdurur (ölçüldü, v1.75.2 `alias`; deneme kilide bakmaz). Çift işaretliyse ve çiftin başka
    /// süren rclone işi yoksa yalnızca çalışmanın oturum adından çıkan tam kilit yolu, düzenli dosyaysa ve şu anki rclone'un
    /// değilse kaldırılır; sonra işaret düşer. Başka hiçbir dosyaya dokunulmaz.
    /// - Parameter starting: Başlatılan kayıt (kendisi etkin sayılır, sayılmaz).
    func removeKilledRunLock(_ run: SyncRun, client: RcloneClient, starting: TransferID? = nil) async {
        guard run.mode == .twoWay, syncPair(run.pairID)?.killedRunLock == true else { return }
        let busy = records.values.contains { record in
            record.id != starting && record.rclone?.sync?.pairID == run.pairID && record.status.isActive
        }
        guard !busy, let lock = try? await client.bisyncLockFile(of: run) else { return }
        // fsinfo beklenirken çiftin bir işi başlamış olabilir.
        guard !records.values.contains(where: { $0.id != starting && $0.rclone?.sync?.pairID == run.pairID && $0.status.isActive }) else { return }
        let livePID = await rclone.pid
        let workdir = URL(fileURLWithPath: run.workdir, isDirectory: true)
        let result = await Task.detached(priority: .utility) { FolderSync.removeStaleLock(lock, workdir: workdir, livePID: livePID) }.value
        switch result {
        case .removed:
            appLog.info(.transfer, "Folder sync: the stale bisync lock of a killed two-way run was removed", detail: "pair: \(run.pairID.uuidString)")
        case .absent:
            break
        case .kept:
            appLog.warning(.transfer, "Folder sync: the bisync lock of a killed two-way run was left in place (not a plain file or held by the running rclone)",
                           detail: "pair: \(run.pairID.uuidString)")
        }
        updatePair(run.pairID) { $0.killedRunLock = nil }
    }

    // MARK: rclone'un yarım dosyaları (madde 370)

    /// Başlamış çalışmanın diski gitti: çalışma kesildi sayılır ve zaman aralığı (kaydın eklenmesinden şimdiye; dosyaların
    /// oluşturma zamanıyla karşılaştırıldığı için gerçek saat) çifte yazılır. Bu aralıkta oluşan yarım dosyalar artıktır.
    func noteSyncInterruption(_ id: TransferID) {
        guard let record = records[id], let run = record.rclone?.sync else { return }
        records[id]?.rclone?.sync?.interruptedByDisk = true
        let now = Date()
        updatePair(run.pairID) { $0.noteInterruptedRun(DateInterval(start: min(record.addedAt, now), end: now)) }
    }

    /// Çiftin yerel klasöründeki rclone artıkları (köke göre yollar). Tarama tamamsa artık bırakmamış kesilmiş çalışmalar
    /// çiftten düşer (tarama sürerken yazılan yeni bir kesilme korunur). - Parameter pair: Kayıtlı çift ya da sayfanın taslağı.
    func syncLeftoverPartials(_ pair: SyncPair) async -> [String] {
        let root = pair.localURL
        let runs = syncPair(pair.id).map { $0.localPath == pair.localPath ? $0.interruptedRuns : [] } ?? pair.interruptedRuns
        let scan = await Task.detached(priority: .utility) { RclonePartials.scan(root, interruptedRuns: runs) }.value
        if scan.complete, scan.matchedRuns != runs, syncPair(pair.id)?.localPath == pair.localPath {
            updatePair(pair.id) { stored in stored.interruptedRuns.removeAll { runs.contains($0) && !scan.matchedRuns.contains($0) } }
        }
        return scan.paths
    }

    /// Mac'ten sunucuya ve iki yönlü çiftin yerel klasöründe adı `‛` içeren öğeler (arka planda, `readdir`; bağlar yalnızca
    /// yüklemenin "Bağları izle" seçimiyle izlenir). İndirme çiftlerinde boş: yerel klasör okunmaz, yazılır.
    func syncQuoteNames(_ pair: SyncPair, symlinks: SymlinkMode?) async -> [RcloneQuoteName.Found] {
        guard pair.mode != .download else { return [] }
        let root = pair.localURL
        let follow = pair.mode == .upload && symlinks == .follow
        return await Task.detached(priority: .utility) { RcloneQuoteName.paths(in: root, followLinks: follow) }.value
    }

    /// Çalışma başlarken dışarıda kalan `‛` adları adıyla söylenir; aynı çiftin aynı adları bu oturumda bir kez.
    func announceSyncQuoteNames(_ pairID: UUID, _ quoted: [RcloneQuoteName.Found]) {
        guard let first = quoted.first, announcedSyncQuoteNames[pairID] != quoted else { return }
        announcedSyncQuoteNames[pairID] = quoted
        showToast(settings.t(.syncQuoteNameNote, OpenSafety.visibleName(first.path), quoted.count), systemImage: "exclamationmark.triangle")
        appLog.info(.engine, "rclone: \(quoted.count) local item(s) with rclone's quote character left out of a sync run")
    }

    /// Karşılaştırmanın dışında tuttuğu yarım dosyalar, onaylanınca Çöp Sepeti'ne taşınır (kalıcı silme yok).
    func requestTrashSyncLeftovers() {
        guard let request = syncPairRequest, let pair = request.comparedDraft, !request.leftoverPartials.isEmpty else { return }
        let paths = request.leftoverPartials
        alert = AlertItem(title: settings.t(.syncLeftoversTrashTitle), message: settings.t(.syncLeftoversTrashMessage, paths.count),
                          actionTitle: settings.t(.syncTrashButton), action: { [weak self] in
                              Task { await self?.trashSyncLeftovers(pair, paths: paths) }
                          }, isDestructive: true)
    }

    /// Onaydan sonra klasör yeniden taranır: yalnızca onaylanan ve hâlâ artık sayılan sıradan dosyalar, yerel klasörün
    /// içindeyse taşınır.
    func trashSyncLeftovers(_ pair: SyncPair, paths: [String]) async {
        let current = Set(await syncLeftoverPartials(pair))
        var failed = 0
        for path in paths where current.contains(path) {
            let item = pair.localURL.appendingPathComponent(path)
            var info = stat()
            do {
                try DownloadTrash.check(item, inside: pair.localURL)
                guard lstat(item.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
                try moveToTrash(item)
            } catch {
                failed += 1
            }
        }
        let remaining = await syncLeftoverPartials(pair)
        if syncPairRequest?.comparedDraft?.id == pair.id { syncPairRequest?.leftoverPartials = remaining }
        if failed > 0 { showToast(settings.t(.toastTrashFailed, failed), systemImage: "exclamationmark.triangle") }
    }

    // MARK: Metinler

    func syncRunName(_ pair: SyncPair) -> String {
        let local = OpenSafety.visibleName(pair.localURL.lastPathComponent)
        let remote = OpenSafety.visibleName(pair.remoteFs)
        switch pair.mode {
        case .upload: return settings.t(.syncRunNameUpload, local, remote)
        case .download: return settings.t(.syncRunNameDownload, local, remote)
        case .twoWay: return settings.t(.syncRunNameTwoWay, local, remote)
        }
    }

    func summaryText(_ summary: SyncSummary) -> String {
        var text = settings.t(.syncSummaryFormat, summary.copied, summary.backedUp, summary.conflicts)
        // Madde 380: çıkışta biten çalışmada sunucudaki yedekler sayılmadı (açılışta yeniden sayılana kadar).
        if summary.remoteBackupsListed == false { text += " (" + settings.t(.syncServerBackupsNotCounted) + ")" }
        if let links = summary.skippedLinks { text += " · " + settings.t(.skippedSymlinks, links) }
        return text
    }

    /// Madde 380: çıkışta biten çalışmaların (`remoteBackupsListed == false`) sunucudaki yedekleri açılıştan sonra bir kez
    /// sayılır; kayıt ve (hâlâ son çalışmaysa) çiftin özeti düzelir. Bağlantı yanıt vermezse not kalır, sonraki açılışta
    /// yeniden denenir. Yenilemeyi bekletmez (listeleme 120 sn'ye kadar sürebilir).
    func recountServerSyncBackups() {
        let pending = records.values.filter {
            $0.status == .completed && $0.rclone?.sync != nil && $0.syncSummary?.remoteBackupsListed == false
                && !syncBackupRecounts.contains($0.id)
        }
        guard !pending.isEmpty else { return }
        for record in pending { syncBackupRecounts.insert(record.id) }
        Task { [weak self] in
            for record in pending {
                guard let self, let run = record.rclone?.sync, let client = await self.rclone.client else { return }
                guard let count = try? await client.remoteBackupCount(of: run), var summary = self.records[record.id]?.syncSummary,
                      summary.remoteBackupsListed == false else { continue }
                let old = summary
                summary.backedUp += count
                summary.remoteBackupsListed = nil
                self.records[record.id]?.syncSummary = summary
                self.recordsDirty = true
                if self.syncPair(run.pairID)?.lastSummary == old { self.updatePair(run.pairID) { $0.lastSummary = summary } }
                // Madde 79: sayılan yedeklerle hiçbir şey yapmamış çıkan çalışma geçmişten düşmez (yazıldıysa kalır).
                self.appLog.info(.transfer, "Folder sync: the server backups of a run settled at quit were counted (\(count))")
            }
        }
    }

    /// Kenar çubuğundaki satırın durumu.
    func syncStatusText(_ pair: SyncPair) -> String {
        if let run = activeSyncRun(pair.id) {
            if let wait = records[run]?.diskWait, records[run]?.status == .waitingForDisk {
                return settings.t(.diskWaitMissing, OpenSafety.visibleName(wait.volume.name))
            }
            // Madde 527: duraklatılmış çalışma "eşitleniyor" değildir.
            if pausedSyncRun(pair.id) != nil { return settings.t(.syncStatusPaused) }
            return settings.t(.syncStatusRunning)
        }
        if let error = pair.lastError { return settings.t(.syncStatusFailed, error) }
        if !pair.isReady { return settings.t(.syncStatusNeedsCompare) }
        guard let last = pair.lastRun else { return settings.t(.syncStatusNever) }
        let summary = pair.lastSummary.map { " · " + summaryText($0) } ?? ""
        return settings.t(.syncStatusLast, settings.date(last)) + summary
    }

    /// Hatanın açıklaması: bilinen rclone durumları çevrilir, ötekilerde rclone'un hata satırları gösterilir.
    func syncErrorMessage(_ error: Error, pair: SyncPair?) -> String {
        switch error {
        case SyncPrepareError.engineBusy: return settings.t(.syncErrorEngineBusy)
        case SyncPrepareError.noConnection: return settings.t(.syncErrorNoConnection)
        case SyncPrepareError.pathTooLong: return settings.t(.syncErrorPathTooLong)
        case SyncPrepareError.diskMissing(let name): return settings.t(.syncErrorDiskMissing, OpenSafety.visibleName(name))
        case let error as SyncRunError:
            switch error.failure {
            case .tooManyDeletes: return settings.t(.syncErrorTooManyDeletes, pair?.maxDeletePercent ?? FolderSync.defaultMaxDeletePercent)
            case .markerMissing: return settings.t(.syncErrorMarkerMissing)
            case .needsBaseline, .outOfSyncAfterResync: return settings.t(.syncErrorNeedsBaseline)
            case .locked: return settings.t(.syncErrorLocked)
            case .pathTooLong: return settings.t(.syncErrorPathTooLong)
            case nil:
                let lines = FolderSync.errorLines(in: error.output)
                return OpenSafety.visibleName(lines.isEmpty ? error.message : lines.joined(separator: "\n"))
            }
        default: return settings.engineError(error)
        }
    }
}

/// Eşitlemenin hazırlığı yapılamadı.
enum SyncPrepareError: Error {
    /// rclone'un klasöre erişmesi için yeniden başlatılması gerekiyor ama aktarım yapıyor.
    case engineBusy
    case noConnection
    /// bisync'in çalışma dosyasının adı 255 baytı aşar.
    case pathTooLong
    /// Yerel klasörün diski takılı değil (madde 99; diskin adı).
    case diskMissing(String)
}
