// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Yarıda kalan taşımalar (madde 523)

/// Torrent verisinin taşınması (`moveTorrentData`) yarıda kalabilir: hedef diskte yer biter, uygulamadan çıkılır, disk
/// çıkarılır. Transmission dosyaları tek tek taşır; taşınanlar hedefte, kalanlar eski klasörde durur (`MoveRules`).
/// - Kayıt doğruyu söyler: taşıma isteğinden önce hedef `TransferRecord.moveTarget`'a yazılır, taşıma bitince silinir; yarıda
///   kalan taşımada (ve yer beklenirken) kalır, `finalDirectory` de silinmez.
/// - Başka bir birime taşımadan önce eski klasörde duran veri hedefin boş alanıyla karşılaştırılır. Sığmıyorsa kullanıcının
///   istediği taşıma açık bir iletiyle reddedilir; kendiliğinden taşıma ve yarıda kalmış taşıma hedef diskte yer bekler
///   (`TransferStatus.waitingForDisk`; bekleme hedefin diskine bakar, yer açılınca taşıma yeniden denenir).
/// - Aynı hedefe yeniden taşıma torrentin kendi taşınmış yarısını tanır (`MoveRules.survey`); tanınmayan bir öğe varsa
///   hiçbir şey taşınmaz, yeniden adlandırılmaz ve Çöp Sepeti'ne gitmez.
extension AppModel {
    /// Taşımanın başlangıç denetimi.
    struct MoveStart {
        /// Hedefte torrentin kendi taşınmış yarısı var: ad çakışması sayılmaz, kalan veri yanına taşınır.
        var resumes: Bool
    }

    /// Taşıma isteğinden önce (madde 523): yarıda kalmış bir taşımanın hedefi, hedefteki kendi verisi ve boş alan.
    /// - Parameter startsAfter: Torrent taşımadan önce çalışıyordu: yer beklemesi bitince başlatılır (`DiskWait.moveStartsAfter`).
    /// - Returns: nil: taşınmaz (söylendi ya da torrent hedef diskte yer bekliyor).
    func checkMoveStart(_ id: TransferID, files: [TransferFile], from current: URL, to target: URL, automatic: Bool,
                        startsAfter: Bool = false) async -> MoveStart? {
        let targetPath = target.standardizedFileURL.path
        let recorded = records[id]?.moveTarget.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }
        // Yarıda kalmış taşıma başka bir klasöre sürdürülmez: veri üç klasöre bölünürdü.
        if let recorded, recorded.path != targetPath {
            let there = await Task.detached { MoveRules.survey(MoveRules.probe(files, from: current, to: recorded)) }.value
            if there.anyAtTarget {
                dropMoveWait(id)
                alert = AlertItem(title: settings.t(.moveDataTitle), message: settings.t(.moveDataPartial, OpenSafety.visibleName(recorded.path)))
                return nil
            }
        }
        let survey = await Task.detached { MoveRules.survey(MoveRules.probe(files, from: current, to: target)) }.value
        var resumes = false
        if recorded?.path == targetPath, survey.anyAtTarget {
            if let foreign = survey.foreign {
                // Kendi verisi olduğu bilinmeyen öğeye dokunulmaz; bekleyen taşıma yeniden denenmez.
                dropMoveWait(id)
                alert = AlertItem(title: settings.t(.moveDataTitle),
                                  message: settings.t(.moveDataPartialForeign, OpenSafety.visibleName(foreign), OpenSafety.visibleName(target.path)))
                return nil
            }
            resumes = true
        }
        // Başka bir birime taşıma kopyalamadır: eski klasörde duran veri hedefe sığmalıdır. Aynı birimde yeniden adlandırılır.
        let mounts = diskProbe.mounts()
        if MoveRules.crossesVolumes(from: current.path, to: targetPath, mounts: mounts),
           let mount = DiskVolumes.mount(containing: targetPath, in: mounts), mount.isLocal, !mount.isLocalNFS,
           let capacity = diskProbe.capacity(ofVolumeAt: mount.path), !MoveRules.fits(bytes: survey.bytesAtSource, capacity: capacity) {
            refuseMoveForSpace(id, to: target, needed: survey.bytesAtSource, available: capacity.available,
                               waits: automatic || records[id]?.diskWait != nil, startsAfter: startsAfter)
            return nil
        }
        return MoveStart(resumes: resumes)
    }

    /// Hedefe sığmayan taşıma: kullanıcının istediği taşıma iletiyle reddedilir; kendiliğinden taşıma ve bekleyen taşıma
    /// hedef diskte yer bekler.
    private func refuseMoveForSpace(_ id: TransferID, to target: URL, needed: Int64, available: Int64, waits: Bool, startsAfter: Bool) {
        if diskMounts.isEmpty { refreshDiskMounts() }
        let state = diskState(forFolder: target.standardizedFileURL.path, recorded: nil)
        guard waits, let state else {
            let name = state?.volume.name ?? target.lastPathComponent
            alert = AlertItem(title: settings.t(.moveDataTitle),
                              message: settings.t(.moveDataNoSpace, OpenSafety.visibleName(name), settings.bytes(needed), settings.bytes(available)))
            return
        }
        records[id]?.moveTarget = target.standardizedFileURL.path
        waitForMoveSpace(id, volume: state.volume, needed: needed, available: available, atFailure: nil, startsAfter: startsAfter)
        saveRecords(force: true)
    }

    /// Torrent hedef diskte yer bekler (bekliyorsa bekleme güncellenir).
    /// - Parameter atFailure: Motor "yer yok" dediğindeki boş alan (madde 137: boş alan bundan sonra artınca sürer); nil:
    ///   taşıma başlamadan reddedildi, gereken alan açılınca sürer.
    /// - Parameter startsAfter: Yeni taşıma beklemesinde torrent taşıma bitince başlatılır mı; süren taşıma beklemesininki kalır.
    private func waitForMoveSpace(_ id: TransferID, volume: DiskVolume, needed: Int64?, available: Int64?, atFailure: Int64?,
                                  startsAfter: Bool) {
        guard var wait = records[id]?.diskWait else {
            var wait = DiskWait(reason: .notEnoughSpace, volume: volume, needed: needed, available: available, since: clock(),
                                freeAtFailure: atFailure)
            wait.moveStartsAfter = startsAfter
            markWaiting(id, wait)
            return
        }
        wait.moveStartsAfter = wait.moveStartsAfter ?? startsAfter
        wait.reason = .notEnoughSpace
        wait.volume = volume
        wait.needed = needed
        wait.available = available
        wait.freeAtFailure = atFailure
        wait.freeToResume = nil
        records[id]?.diskWait = wait
        recordsDirty = true
    }

    /// Bekleyen taşıma yeniden denenmeyecek (hedefte tanınmayan öğe, yerle ilgisi olmayan hata): bekleme biter, torrent
    /// hatalı görünür (motor onu durdurmuştur); kullanıcı "Verileri Taşı…" ile yeniden dener.
    private func dropMoveWait(_ id: TransferID) {
        guard records[id]?.diskWait != nil, records[id]?.moveTarget != nil else { return }
        records[id]?.diskWait = nil
        records[id]?.status = .failed
        recordsDirty = true
    }

    /// Taşıma isteği gönderilmek üzere: hedef kayda yazılır ve hemen saklanır (çıkış ya da çökme taşımayı yarıda keserse
    /// kayıt verinin bir bölümünün nerede olabileceğini söyler).
    func noteMoveStarted(_ id: TransferID, to target: URL) {
        records[id]?.moveTarget = target.standardizedFileURL.path
        recordsDirty = true
        saveRecords(force: true)
    }

    /// Taşımanın hatadan sonraki durumu.
    enum MoveFailure: Equatable {
        /// Hiçbir şey taşınmadı; kayıtta taşıma kalmadı.
        case nothingMoved
        /// İstek gönderilemedi; önceki yarım taşıma ya da bekleme kayıtta duruyor.
        case pending
        /// Hedefte veri var: taşıma yarıda kaldı.
        case partial
        /// Hiçbir şey taşınmadı; torrent hedef diskte yer (ya da diski) bekliyor.
        case waits
    }

    /// Taşıma hata verdi (madde 523): hedefe bakılır ve kayıt verinin nerede olabileceğini söylemeyi sürdürür.
    /// - Parameter sent: Taşıma isteği gönderildiyse taşınan dosyalar (hedefteki adlarıyla) ve eski klasör; nil: gönderilmedi.
    /// - Parameter startsAfter: Torrent taşımadan önce çalışıyordu (bekleme bitince başlatılır).
    func moveFailed(_ id: TransferID, sent: (files: [TransferFile], from: URL)?, to target: URL, error: Error,
                    startsAfter: Bool = false) async -> MoveFailure {
        guard let sent else { return records[id]?.moveTarget == nil ? .nothingMoved : .pending }
        let survey = await Task.detached { MoveRules.survey(MoveRules.probe(sent.files, from: sent.from, to: target)) }.value
        var noSpace = false
        if let rpc = error as? RPCError, case .engine(let message) = rpc { noSpace = DiskProblem.transmission(message: message) == .noSpace }
        var waits = false
        if noSpace {
            // Bekleme hedefin diskine bakar; eski klasörde kalan veri kadar yer açılınca taşıma yeniden denenir.
            // Boş alan yeniden okunur (taşıma diski doldurdu).
            refreshDiskMounts()
            if let state = diskState(forFolder: target.standardizedFileURL.path, recorded: nil) {
                let free = state.capacity?.available
                waitForMoveSpace(id, volume: state.volume, needed: survey.bytesAtSource, available: free, atFailure: free,
                                 startsAfter: startsAfter)
                waits = true
            }
        } else if records[id]?.diskWait != nil {
            // Yerle ilgisi olmayan hata: hedefin diski takılı değilse torrent onu bekler, yoksa bekleme biter.
            if isOnMissingDisk(target) { waits = true } else { dropMoveWait(id) }
        }
        // Taşıma sürerken yenilemenin açtığı bekleme de (hedefin diski çıkarıldı) taşımanındır: sürünce taşıma yeniden denenir,
        // torrent eski klasörde başlatılmaz.
        if waits, records[id]?.diskWait != nil, records[id]?.diskWait?.moveStartsAfter == nil {
            records[id]?.diskWait?.moveStartsAfter = startsAfter
        }
        if !survey.anyAtTarget, !waits { records[id]?.moveTarget = nil }
        recordsDirty = true
        saveRecords(force: true)
        return survey.anyAtTarget ? .partial : (waits ? .waits : .nothingMoved)
    }

    /// Torrentin taşıması şu an sürüyor ya da torrent bir taşımanın beklemesinde: hata ve bekleme hedefin diskine göre
    /// yargılanır, bekleme sürünce taşıma yeniden denenir. Kayıtta kalmış eski bir `moveTarget` (yarıda kalan taşımadan sonra
    /// torrent eski klasöründe sürdürüldü) sonraki, taşımayla ilgisi olmayan hataları ve beklemeleri değiştirmez.
    func isInMove(_ record: TransferRecord) -> Bool {
        record.moveTarget != nil && (movingTransfers.contains(record.id) || record.diskWait?.moveStartsAfter != nil)
    }

    /// Hata veren aktarımın disk durumu (madde 523): verisi taşınan ya da taşımasını bekleyen torrentte hedefin diski.
    func moveDiskState(for record: TransferRecord) -> DiskWaitRules.VolumeState? {
        guard let target = record.moveTarget, isInMove(record) else { return diskState(for: record) }
        return diskState(forFolder: target, recorded: DiskVolumes.inferredVolume(for: target, mounts: diskMounts))
    }

    /// Hedef diskte yer bekleyen torrentin verisi taşındı: bekleme biter; torrent yalnızca taşımadan önce çalışıyorduysa
    /// hedefte başlatılır (motor onu yerel hatayla ya da bekleme için durdurmuştu; başlatma eski hatayı da siler).
    /// Duraklatılmış ya da gönderimi bitmiş torrent başlatılmaz (Transmission elle başlatılan, oranı dolmuş torrentin oran
    /// sınırını kaldırırdı). Beklemeyen torrente dokunulmaz.
    func finishMoveWait(_ id: TransferID) async {
        guard let wait = records[id]?.diskWait else { return }
        let client = await transmission.client
        var engineFailed = false
        if wait.moveStartsAfter != true, let client,
           let torrent = try? await client.torrents(fields: ["hashString", "error"], hashes: [id.native]).first {
            engineFailed = (torrent["error"]?.int ?? 0) != 0
        }
        guard endMoveWait(id, engineFailed: engineFailed) else { return }
        try? await client?.start([id.native])
    }

    /// Taşıma beklemesini bitirir. - Parameter engineFailed: Transmission torrenti hatalı bildiriyor (eski taşıma hatası:
    /// yalnızca başlatma siler). Başlatılmayan torrent o zaman hatalı kalır; hata yeni bir bekleme açmaz.
    /// - Returns: Torrent başlatılmalı (taşımadan önce çalışıyordu).
    private func endMoveWait(_ id: TransferID, engineFailed: Bool) -> Bool {
        guard let record = records[id], let wait = record.diskWait else { return false }
        let starts = wait.moveStartsAfter == true
        records[id]?.diskWait = nil
        records[id]?.status = starts ? .queued : (engineFailed ? .failed : .paused)
        records[id]?.note = nil
        recordsDirty = true
        logDiskResumed(record, wait)
        return starts
    }

    /// Transmission uygulamanın başlattığı taşımayı uygulamanın beklemesi dışında bitirdi (bekleme süresi doldu ya da çıkışta
    /// motor kopyalamayı bitirdi): motorun klasörü kayıttaki `moveTarget`'tır. Kayıt taşıma başarıyla bitmiş gibi hedefe
    /// alınır, taşımanın beklemesi biter. Yalnızca uygulamanın yazdığı hedef benimsenir: motorun bildirdiği başka bir klasör
    /// kayda yazılmaz (madde 520). Taşıma sürerken çağrılmaz (taşımanın kendi yolu kaydı günceller).
    /// - Parameters: folder: Motorun klasörü (`downloadDir`); localPath: motorun bildirdiği üst öğe; engineFailed: motor
    ///   torrenti hatalı bildiriyor.
    /// - Returns: Kayıt hedefe alındı.
    @discardableResult
    func adoptFinishedMove(_ id: TransferID, at folder: URL, localPath: URL?, engineFailed: Bool) -> Bool {
        guard id.engine == .transmission, let target = records[id]?.moveTarget,
              folder.standardizedFileURL.path == URL(fileURLWithPath: target, isDirectory: true).standardizedFileURL.path else { return false }
        records[id]?.directory = target
        if let localPath { records[id]?.localPath = localPath.path }
        // Taşınan öğe başka bir birimde yeni bir inode alır (madde 480).
        records[id]?.topItemInode = nil
        records[id]?.finalDirectory = nil
        records[id]?.moveTarget = nil
        recordsDirty = true
        appLog.info(.torrent, "A move of torrent data finished after the app stopped waiting for it; the record follows the move",
                    detail: "id: \(id.description)")
        if records[id]?.diskWait != nil, endMoveWait(id, engineFailed: engineFailed) {
            Task { try? await transmission.client?.start([id.native]) }
        }
        saveRecords(force: true)
        recheckBackupExclusion()
        return true
    }

    /// Hedef diskte yer (ya da hedefin diskini) bekleyen taşıma sürebilir: taşıma yeniden denenir. Bekleme taşıma bitince
    /// biter (`finishMoveWait`); taşınamazsa sürer.
    func resumeMove(_ id: TransferID, to target: URL) {
        guard !movingTransfers.contains(id), engineStates[.transmission]?.isRunning == true else { return }
        Task { await moveTorrentData(id, to: target, choice: .keepBoth, automatic: true) }
    }

    // MARK: Hedef klasörün diski (yarım indirme klasöründen taşıma)

    /// Hedef klasörün diski ilk görüldüğünde kayda yazılır (UUID'siyle): bitince aynı adla takılı başka bir diske taşınmaz.
    func rememberFinalVolume(_ id: TransferID) {
        guard let record = records[id], let final = record.finalDirectory, !diskMounts.isEmpty else { return }
        if let known = record.finalVolume {
            let point = DiskVolumes.kernelPath(known.mountPath)
            let path = DiskVolumes.kernelPath(final)
            if path == point || path.hasPrefix(point + "/") { return }
        }
        guard let volume = DiskVolumes.locate(final, mounts: diskMounts, probe: diskProbe)?.volume, !isEjecting(volume.mountPath),
              volume != record.finalVolume else { return }
        records[id]?.finalVolume = volume
        recordsDirty = true
    }

    /// Bitmiş torrentin taşınacağı klasör, seçilen diskin şu anki yerine göre. - Returns: nil: seçilen disk takılı değil;
    /// yerinde başka bir disk varsa bir kez söylenir. Veri yarım indirme klasöründe kalır.
    func finalFolderOnItsDisk(_ id: TransferID, _ target: URL) -> URL? {
        guard let record = records[id], let final = record.finalDirectory else { return target }
        switch MoveRules.finalFolder(final, on: record.finalVolume, mounts: diskMounts, probe: diskProbe) {
        case .folder(let path):
            toldOtherFinalDisk.remove(id)
            guard path != final else { return target }
            // Disk başka bir bağlama noktasında ("USB 1"): kayıt oraya taşınır.
            if record.moveTarget == final { records[id]?.moveTarget = path }
            records[id]?.finalDirectory = path
            recordsDirty = true
            return URL(fileURLWithPath: path, isDirectory: true)
        case .diskMissing:
            return nil
        case .otherDisk:
            if toldOtherFinalDisk.insert(id).inserted {
                appLog.warning(.torrent, "A finished torrent is not moved to its folder: another disk is connected at the chosen disk's mount path",
                               detail: "id: \(id.description)")
                alert = AlertItem(title: settings.t(.moveDataTitle),
                                  message: settings.t(.moveDataOtherDisk, OpenSafety.visibleName(record.name), OpenSafety.visibleName(final)))
            }
            return nil
        }
    }
}
