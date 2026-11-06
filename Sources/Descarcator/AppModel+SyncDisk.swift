// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Klasör eşitlemesi ve diski (madde 99; Copiator'daki "Hedef disk takılınca başlat")

/// Yerel klasörü çıkarılabilen bir diskte olan çiftin çalışması disk yokken hata vermez, bekler (madde 67'nin
/// `waitingForDisk` durumu, satırı ve bildirimleri) ve aynı disk (UUID'si; başka bir bağlama noktasında da) takılınca
/// sürer. Diskin birimi çiftte saklanır (`SyncPair.volume`); disk başka bir noktada takılıysa yerel yol oraya taşınır.
/// Bekleyen çalışma diske hiç dokunmaz: klasör oluşturulmaz, kısa bağ ve rclone izni disk gelince hazırlanır.
///
/// "Bu disk takılınca eşitle" (`SyncPair.runWhenDiskConnected`, kapalı varsayılan): Descarcator açıkken diskin takılı
/// olmadığı görüldükten sonra takıldığı görülürse çift bir kez sıraya girer. Açılışta (ya da seçenek açıldığında) zaten
/// takılı olan disk çalışma başlatmaz: uygulama kapalıyken takılıp takılmadığı bilinemez; aralık ve "Şimdi Eşitle" sürer.
/// Bir çiftin aynı anda tek çalışması olur (`activeSyncRun`; bekleyen çalışma da bitmemiş sayılır).
extension AppModel {
    /// Çiftin diskinin şu anki durumu.
    enum SyncDiskState: Equatable {
        /// Klasör başlangıç diskinde, bir ağ biriminde ya da bağlama tablosu okunamadı: beklenmez.
        case notRemovable
        /// Disk takılı (bağlama noktası şu anki).
        case mounted(DiskVolume)
        /// Disk takılı değil ya da çıkarılmak üzere.
        case missing(DiskVolume)
    }

    func syncDiskState(_ pair: SyncPair) -> SyncDiskState {
        if diskMounts.isEmpty { refreshDiskMounts() }
        guard !diskMounts.isEmpty, pair.localPath.hasPrefix("/") else { return .notRemovable }
        if let volume = pair.recordedVolume, Self.isRemovable(volume) {
            if let uuid = volume.uuid {
                // Aynı UUID: kaydedildiği yerde ya da başka bir bağlama noktasında.
                guard let entry = DiskVolumes.mount(ofVolume: uuid, preferring: volume.mountPath, mounts: diskMounts, probe: diskProbe),
                      !isEjecting(entry.path) else { return .missing(volume) }
                var found = volume
                found.mountPath = MountPaths.key(entry.path)
                if let name = diskProbe.identity(ofVolumeAt: entry.path).name, !name.isEmpty { found.name = name }
                return .mounted(found)
            }
            // UUID'siz kayıt (ağ ya da UUID'si okunamayan birim): yalnızca kaydedildiği yerde (madde 67'nin kuralı).
            guard DiskVolumes.isMounted(volume, mounts: diskMounts, probe: diskProbe), !isEjecting(volume.mountPath) else { return .missing(volume) }
            return .mounted(volume)
        }
        // Disk bilinmiyor: takılı olmayan `/Volumes/<ad>` yoldan çıkarılır, takılı olan bağlama tablosundan bulunur.
        if let inferred = DiskVolumes.inferredVolume(for: pair.localPath, mounts: diskMounts) { return .missing(inferred) }
        guard let location = DiskVolumes.locate(pair.localPath, mounts: diskMounts, probe: diskProbe), let volume = location.volume,
              location.mount.isLocal else { return .notRemovable }
        return isEjecting(volume.mountPath) ? .missing(volume) : .mounted(volume)
    }

    /// Takılı bulunan disk çifte yazılır (yoksa ya da başka bir noktadaysa; yerel yol da taşınır).
    func adoptSyncVolume(_ pairID: UUID, _ volume: DiskVolume) {
        guard let index = syncPairs.firstIndex(where: { $0.id == pairID }), syncPairs[index].volume != volume else { return }
        let old = syncPairs[index].localPath
        if syncPairs[index].adopt(volume) {
            appLog.info(.transfer, "Folder sync: the pair's disk is connected under another mount path; the local folder follows it",
                        detail: "pair: \(pairID.uuidString)\nfrom: \(old)\nto: \(syncPairs[index].localPath)")
        }
        saveSyncPairs()
    }

    /// Diski takılı olmayan çiftin çalışması için bekleme.
    func syncDiskWait(_ pair: SyncPair) -> DiskWait? {
        guard case .missing(let volume) = syncDiskState(pair) else { return nil }
        return DiskWait(reason: .diskMissing, volume: volume, since: clock())
    }

    // MARK: Yenileme

    /// Yenilemede (`checkDisks` içinde): diski giden çalışmalar bekler (rclone işi durdurulur), diski gelen bekleyen
    /// çalışmalar hazırlanıp sıraya girer. - Returns: Süren beklemeler (bildirim için).
    func checkSyncDisks() async -> [ResumedDiskWait] {
        var resumed: [ResumedDiskWait] = []
        let runs = records.values.filter { $0.rclone?.sync != nil }.sorted { ($0.queueKey, $0.id) < ($1.queueKey, $1.id) }
        for snapshot in runs {
            let id = snapshot.id
            guard let record = records[id], let run = record.rclone?.sync, let pair = syncPair(run.pairID) else { continue }
            // Biten çalışmaların diskine bakılmaz (listede çok sayıda olabilirler).
            guard record.status == .waitingForDisk || record.status.isActive else { continue }
            let state = syncDiskState(pair)
            if record.status == .waitingForDisk, let wait = record.diskWait {
                guard case .mounted(let volume) = state else { continue }
                if await resumeSyncRun(id, volume: volume) { resumed.append(ResumedDiskWait(id: id, name: record.name, wait: wait)) }
                continue
            }
            guard record.status.isActive else { continue }
            let wait: DiskWait
            switch state {
            case .missing(let volume):
                wait = DiskWait(reason: .diskMissing, volume: volume, since: clock())
            case .mounted(let volume) where pair.recordedVolume.map({ DiskVolumes.kernelPath($0.mountPath) != DiskVolumes.kernelPath(volume.mountPath) }) == true:
                // Disk başka bir noktada yeniden takıldı: eski yol yok; çalışma bekler ve bir sonraki yenilemede yeni yolda sürer.
                wait = DiskWait(reason: .diskMissing, volume: pair.recordedVolume ?? volume, since: clock())
            default:
                continue
            }
            // rclone işi başlamışsa çalışma yarıda kalır (madde 210): iki yönlüde rclone sonra yeni bir karşılaştırma ister.
            // Madde 370: çalışmanın zaman aralığı çifte yazılır (bu arada kalan rclone yarım dosyaları eşitlenmez).
            if record.rclone?.jobID != nil { noteSyncInterruption(id) }
            await enterDiskWait(id, wait, engineStatus: record.status)
        }
        return resumed
    }

    /// Bekleyen çalışmanın diski geldi: çift ve çalışma yeni yola alınır, klasör hazırlanır, çalışma sıraya girer.
    /// rclone klasör izni için meşgulse bekleme sürer (sonraki yenilemede yeniden denenir). - Returns: Sıraya girdi mi.
    func resumeSyncRun(_ id: TransferID, volume: DiskVolume) async -> Bool {
        guard let run = records[id]?.rclone?.sync, syncPair(run.pairID) != nil else { return false }
        // Madde 410: yarıda kalan taban çizgisi disk gelince yeniden `--resync` yapmaz; çift karşılaştırma bekler.
        if run.mustCompareBeforeResuming {
            failInterruptedBaseline(id, run: run)
            return false
        }
        adoptSyncVolume(run.pairID, volume)
        guard let pair = syncPair(run.pairID) else { return false }
        do {
            try await prepareSyncFolders(pair)
        } catch SyncPrepareError.engineBusy {
            return false
        } catch {
            guard records[id]?.status == .waitingForDisk, let record = records[id] else { return false }
            let message = syncErrorMessage(error, pair: pair)
            records[id]?.status = .failed
            records[id]?.diskWait = nil
            records[id]?.errorMessage = message
            recordsDirty = true
            updatePair(pair.id) { $0.lastError = message }
            notifyFailure(record)
            return false
        }
        // Hazırlık beklenirken kullanıcı çalışmayı kaldırmış ya da duraklatmış olabilir.
        guard let record = records[id], record.status == .waitingForDisk, let wait = record.diskWait else { return false }
        if DiskVolumes.kernelPath(run.localPath) != DiskVolumes.kernelPath(pair.localPath) {
            records[id]?.rclone?.sync?.localPath = pair.localPath
            switch pair.mode {
            case .download: records[id]?.rclone?.dstFs = pair.localPath
            case .upload, .twoWay: records[id]?.rclone?.srcFs = pair.localPath
            }
            records[id]?.directory = pair.localPath
            syncSnapshots[id] = nil
        } else if pair.mode != .upload {
            // Madde 505: çıkıştan önce kaydedilen hâl (aynı yolda) geçerlidir.
            _ = await restoreBeforeState(id, sync: true, origin: run.remoteFs)
        }
        // Sunucudan gelecek dosyalar karantinaya alınsın diye klasörün hâli (disk yokken alınamamıştı).
        if pair.mode != .upload, syncSnapshots[id] == nil { await recordBeforeState(id, root: pair.localURL) }
        guard records[id]?.status == .waitingForDisk else { return false }
        records[id]?.diskWait = nil
        records[id]?.status = .queued
        records[id]?.note = nil
        records[id]?.errorMessage = nil
        recordsDirty = true
        logDiskResumed(record, wait)
        return true
    }

    /// Madde 211: açılıştaki ilk bakış. Disk, Descarcator'ın gördüğü son takılmasından (`diskMountedAt`) ve çiftin son
    /// çalışmasından (yoksa oluşturulmasından) sonra takıldıysa (Descarcator kapalıyken) çift bir kez çalışır. Takılma anı
    /// bilinmiyorsa ya da çift bu takılmayı görmediyse yalnızca kaydedilir.
    nonisolated static func mountedWhileClosed(appeared: Date?, pair: SyncPair) -> Bool {
        guard let appeared, let seen = pair.diskMountedAt else { return false }
        let tolerance: TimeInterval = 1
        return appeared > seen.addingTimeInterval(tolerance) && appeared > (pair.lastRun ?? pair.createdAt).addingTimeInterval(tolerance)
    }

    /// Diskin takılma anı çiftte saklanır (yalnızca değişince; kaydetme her yenilemede olmaz).
    private func recordDiskMount(_ pairID: UUID, _ appeared: Date?) {
        guard let appeared, let index = syncPairs.firstIndex(where: { $0.id == pairID }) else { return }
        if let seen = syncPairs[index].diskMountedAt, abs(seen.timeIntervalSince(appeared)) <= 1 { return }
        syncPairs[index].diskMountedAt = appeared
        saveSyncPairs()
    }

    /// "Bu disk takılınca eşitle": diskin takılmadığı görülen çift, disk takıldığı görülünce bir kez sıraya girer.
    func scheduleDiskConnectedSyncRuns() async {
        for pair in syncPairs {
            // Madde 211: açılıştan sonraki ilk bakış; seçenek kapalıyken de tüketilir (sonradan açmak yalnızca kaydeder).
            let launchLook = syncDiskLaunchLooked.insert(pair.id).inserted
            guard pair.runWhenDiskConnected else {
                syncDiskPresence[pair.id] = nil
                continue
            }
            let present: Bool
            var appeared: Date?
            switch syncDiskState(pair) {
            case .notRemovable:
                syncDiskPresence[pair.id] = nil
                continue
            case .mounted(let volume):
                present = true
                if pair.recordedVolume?.uuid == nil { adoptSyncVolume(pair.id, volume) }
                appeared = diskProbe.appearanceTime(ofVolumeAt: volume.mountPath)
            case .missing:
                present = false
            }
            let before = syncDiskPresence.updateValue(present, forKey: pair.id)
            let current = syncPair(pair.id) ?? pair
            let closedMount = launchLook && present && Self.mountedWhileClosed(appeared: appeared, pair: current)
            if present { recordDiskMount(pair.id, appeared) }
            guard (before == false && present) || closedMount, current.isReady, activeSyncRun(pair.id) == nil else { continue }
            appLog.info(.transfer, closedMount ? "Folder sync: the pair's disk was connected while Descarcator was closed; one run is queued"
                                               : "Folder sync: the pair's disk was connected; one run is queued",
                        detail: "pair: \(pair.id.uuidString)")
            await enqueueSyncRun(pair.id)
        }
    }
}
