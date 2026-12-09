// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import Foundation

// MARK: - Bitince diski çıkar (madde 80) ve Mac'i uyut (madde 101)

/// İkisi de aynı soruyu sorar: "X'teki bütün işler bitti mi" (`WhenDone.verdict`). Her yenilemenin sonunda değerlendirilir;
/// tetik (`WhenDoneTrigger`) yalnızca iş görüldükten sonra hepsi bitince bir kez ateşler.
///
/// - Diski çıkar: Ayarlar › Genel'de seçilen disklerin (birim UUID'si) her biriminde aktarım (duraklatılmış da), gönderen
///   torrent, diski bekleyen aktarım (madde 67), eşitleme çalışması, sağlama denetimi, bitiş işi ya da Finder birimi
///   kalmayınca disk bir kez çıkarılır. Başlangıç diski ve dahili diskler hiç çıkarılmaz (`DiskEject.disk`). Çıkarma
///   başarısız olursa bir kez bildirilir; disk yeniden iş görmeden yeniden denenmez. Çıkarma Finder'ın `willUnmount`
///   bildirimini doğurur: madde 67'nin yolu o diskteki (artık bitmiş) aktarımları bekletir.
/// - Mac'i uyut: tek seferlik menü seçimi. Aktarımlar bitince 60 saniyelik geri sayım listenin üstünde gösterilir (pencere
///   önde değilse bildirilir); yeni iş geri sayımı durdurur (seçim kalır). Gönderen torrentler (seçilmedikçe) ve
///   eşitlemeler uyutmayı engeller; duraklatılan aktarımlar ve boştaki Finder birimleri engellemez. Uyutunca seçim kapanır.
extension AppModel {
    /// Değerlendirmeye giren işler (aktarım listesi, eşitleme çiftleri, doğrulamalar ve Finder birimleri).
    func whenDoneActivities() -> [WhenDone.Activity] {
        var list: [WhenDone.Activity] = []
        for transfer in transfers {
            let id = transfer.id
            let record = records[id]
            var paths = [transfer.directory?.path, transfer.localPath?.path].compactMap { $0 }
            // Eşitleme çalışması (madde 31): yerel klasörü çalışmada kayıtlıdır.
            let syncRun = record?.rclone?.sync
            if let syncRun { paths.append(syncRun.localPath) }
            let work: WhenDone.Work? = switch transfer.status {
            case .queued, .fetchingMetadata, .checking, .downloading, .uploading: syncRun == nil ? .transfer : .sync
            case .seeding: .seeding
            // Sonra Sürdür'ün (madde 517) başlatacağı duraklatılmış aktarım bekleyen iştir: Mac ondan önce uyutulmaz ya da
            // kapatılmaz, uygulamadan çıkılmaz (zamanlama yalnızca uygulama açıkken işler).
            // Madde 525: motoru çöktüğü ya da başlayamadığı için duraklatılmış gösterilen aktarım bitmemiştir ve kullanıcı onu
            // duraklatmamıştır: Mac ondan önce uyutulmaz ya da kapatılmaz, uygulamadan çıkılmaz (uyku engelini ise tutmaz).
            // Gönderen torrent gönderim sayılır (kullanıcı gönderirken uyutmayı seçtiyse engellemez).
            case .paused where transfer.noteKey == .engineNotRunning:
                record?.status == .seeding ? WhenDone.Work.seeding : WhenDone.Work.transfer
            case .paused:
                scheduledResume.map { $0.targets?.contains(id) ?? true } == true || resumingScheduled.contains(id) ? .transfer : .paused
            case .waitingForDisk: .diskWait
            case .completed, .failed, .stopped: nil
            }
            if let work { list.append(WhenDone.Activity(work, paths: paths, volumeUUID: transfer.diskWait?.volume.uuid)) }
            if verificationTasks[id] != nil || record?.verification == .running {
                list.append(WhenDone.Activity(.checksum, paths: paths))
            }
            if quarantineTasks[id] != nil || movingTransfers.contains(id) {
                list.append(WhenDone.Activity(.finishing, paths: paths))
            }
        }
        for volume in volumes where volume.state != .unmounting && !volume.isFailed {
            let paths = [volume.mountPoint.path, mountCacheDirectory.path]
            let uploading = volume.pendingUploads > 0 || volume.state == .waitingForUploads
            list.append(WhenDone.Activity(uploading ? .volumeUploads : .volume, paths: paths))
        }
        list += arhivarExtractionActivities()
        return list
    }

    // MARK: Arhivar'ın çıkarması (madde 493)

    /// Verildikten sonra bu süre boyunca çıkarma sürüyor sayılır (Arhivar arşivi henüz açmamış olabilir).
    static let extractionGrace: TimeInterval = 30
    /// Bundan eski bir verme diski hiç tutmaz (Arhivar açık kalsa da).
    static let extractionHoldLimit: TimeInterval = 6 * 3600

    /// Arhivar'a "Buraya Çıkar" ile verilen arşivler.
    struct ArhivarExtraction: Equatable {
        var paths: [String]
        var since: Date
    }

    func noteArhivarExtraction(_ urls: [URL]) {
        let paths = urls.flatMap { [$0.path, $0.deletingLastPathComponent().path] }
        arhivarExtractions.append(ArhivarExtraction(paths: paths, since: clock()))
    }

    /// Süren çıkarmalar: verildikten sonraki kısa süre ya da Arhivar'ın (veya alt sürecinin) arşivin diskinde açık dosyası
    /// varken. Bitenler listeden düşer.
    func arhivarExtractionActivities() -> [WhenDone.Activity] {
        guard !arhivarExtractions.isEmpty else { return [] }
        let now = clock()
        var open: [String]?
        var held: [ArhivarExtraction] = []
        for extraction in arhivarExtractions where now.timeIntervalSince(extraction.since) < Self.extractionHoldLimit {
            if now.timeIntervalSince(extraction.since) < Self.extractionGrace {
                held.append(extraction)
                continue
            }
            let files = open ?? arhivarOpenFiles()
            open = files
            let mounts = extraction.paths.compactMap { DiskVolumes.mount(containing: $0, in: diskMounts)?.path }
            guard !mounts.isEmpty else { continue }
            let scope = WhenDone.Scope.disk(mountPaths: mounts, uuids: [], mounts: diskMounts)
            if WhenDone.verdict([WhenDone.Activity(.extraction, paths: files)], scope: scope) != .finished { held.append(extraction) }
        }
        arhivarExtractions = held
        return held.map { WhenDone.Activity(.extraction, paths: $0.paths) }
    }

    /// Çalışan Arhivar'ların ve alt süreçlerinin açık dosyaları.
    nonisolated static func arhivarOpenFiles() -> [String] {
        ArchiveApps.arhivarBundleIdentifiers.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            .flatMap { OpenFiles.paths(ofProcessAndChildren: $0.processIdentifier) }
    }

    /// Yenilemenin sonunda: seçilen diskler ve uyutma seçimi.
    func evaluateWhenDone() {
        guard !isTerminating, whenDoneAction != nil || !settings.ejectWhenDoneDisks.isEmpty else { return }
        let activities = whenDoneActivities()
        evaluateEjects(activities)
        evaluateSleep(activities)
    }

    // MARK: Diski çıkar

    /// Ayarlar'daki "Bitince çıkar" satırları: takılı, çıkarılabilen diskler ve seçilmiş ama takılı olmayanlar (ada göre).
    struct EjectChoice: Identifiable, Equatable {
        let uuid: String
        let name: String
        let isAttached: Bool
        var id: String { uuid.lowercased() }
    }

    func ejectChoices() -> [EjectChoice] {
        var choices: [String: EjectChoice] = [:]
        let mounts = diskMounts.isEmpty ? diskProbe.mounts() : diskMounts
        for mount in mounts where mount.isLocal && DiskVolumes.isRemovableDestination(mount) {
            guard diskProbe.ejectInfo(ofVolumeAt: mount.path)?.isEjectable == true,
                  let uuid = diskProbe.identity(ofVolumeAt: mount.path).uuid else { continue }
            let name = diskProbe.identity(ofVolumeAt: mount.path).name.flatMap { $0.isEmpty ? nil : $0 }
                ?? (mount.path as NSString).lastPathComponent
            choices[uuid.lowercased()] = EjectChoice(uuid: uuid, name: name, isAttached: true)
        }
        for (uuid, name) in settings.ejectWhenDoneDisks where choices[uuid.lowercased()] == nil {
            choices[uuid.lowercased()] = EjectChoice(uuid: uuid, name: name, isAttached: false)
        }
        return choices.values.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    func ejectsWhenDone(_ choice: EjectChoice) -> Bool {
        settings.ejectWhenDoneDisks.keys.contains { $0.caseInsensitiveCompare(choice.uuid) == .orderedSame }
    }

    func setEjectWhenDone(_ choice: EjectChoice, _ on: Bool) {
        var disks = settings.ejectWhenDoneDisks.filter { $0.key.caseInsensitiveCompare(choice.uuid) != .orderedSame }
        if on { disks[choice.uuid] = choice.name }
        settings.ejectWhenDoneDisks = disks
        ejectTriggers[choice.id] = nil
        // Seçildiği anda diskte iş varsa tetik kurulur; boştaki disk yeni iş görmeden çıkarılmaz.
        if on { evaluateEjects(whenDoneActivities()) }
    }

    func evaluateEjects(_ activities: [WhenDone.Activity]) {
        let chosen = settings.ejectWhenDoneDisks
        ejectTriggers = ejectTriggers.filter { key, _ in chosen.keys.contains { $0.lowercased() == key } }
        guard !chosen.isEmpty, !diskMounts.isEmpty else { return }
        var handled: Set<String> = []
        for (uuid, name) in chosen.sorted(by: { $0.key < $1.key }) {
            let key = uuid.lowercased()
            // Boşta (hiç iş yok, tetik kurulmamış) diske sorulmaz: her yenilemede birimler okunmasın.
            if activities.isEmpty, ejectTriggers[key]?.sawWork != true { continue }
            guard let entry = DiskVolumes.mount(ofVolume: uuid, preferring: nil, mounts: diskMounts, probe: diskProbe),
                  !isEjecting(entry.path) else {
                ejectTriggers[key] = nil
                continue
            }
            let volume = DiskVolume(mountPath: MountPaths.key(entry.path), name: name, uuid: uuid)
            guard case .success(let disk) = DiskEject.disk(of: volume, mounts: diskMounts, probe: diskProbe) else {
                ejectTriggers[key] = nil
                continue
            }
            guard !ejectsInFlight.contains(disk.wholeDisk), !handled.contains(disk.wholeDisk) else { continue }
            let scope = WhenDone.Scope.disk(mountPaths: disk.volumes.map(\.mountPath), uuids: disk.volumes.compactMap(\.uuid),
                                            mounts: diskMounts)
            var trigger = ejectTriggers[key] ?? WhenDoneTrigger()
            // Madde 493: "Önce göndermeyi durdur" açıkken gönderen torrentler diski tutmaz; diğer işler bitince durdurulur.
            let ignoring: Set<WhenDone.Work> = settings.ejectStopsSeeding ? [.seeding] : []
            let fire = trigger.update(finished: WhenDone.verdict(activities, scope: scope, ignoring: ignoring) == .finished)
            ejectTriggers[key] = trigger
            guard fire else { continue }
            handled.insert(disk.wholeDisk)
            let seeding: Set<TransferID> = settings.ejectStopsSeeding ? Set(transfers.filter { transfer in
                let paths = [transfer.directory?.path, transfer.localPath?.path].compactMap { $0 }
                return transfer.status == .seeding && WhenDone.verdict([WhenDone.Activity(.seeding, paths: paths)], scope: scope) != .finished
            }.map(\.id)) : []
            eject(disk, chosen: volume, stopping: seeding)
        }
    }

    private func eject(_ disk: DiskEject.Disk, chosen volume: DiskVolume, stopping seeding: Set<TransferID>) {
        ejectsInFlight.insert(disk.wholeDisk)
        appLog.info(.volume, "Ejecting a disk whose transfers finished (\(disk.volumes.count) volumes)", detail: volume.mountPath)
        let ejector = diskEjector
        let url = URL(fileURLWithPath: volume.mountPath, isDirectory: true)
        ejectTask = Task { [weak self] in
            if !seeding.isEmpty, let self {
                // Gönderim durdurulur (Transmission dosyaları kapatır), sonra disk çıkarılır.
                self.appLog.info(.volume, "Stopping \(seeding.count) seeding torrents before ejecting their disk")
                await self.pauseNow(seeding)
            }
            let error = await ejector(url)
            self?.didEject(disk, volume: volume, error: error)
        }
    }

    private func didEject(_ disk: DiskEject.Disk, volume: DiskVolume, error: String?) {
        ejectsInFlight.remove(disk.wholeDisk)
        let name = OpenSafety.visibleName(volume.name)
        guard let error else {
            appLog.info(.volume, "Disk ejected after its transfers finished")
            showToast(settings.t(.toastDiskEjected, name), systemImage: "eject")
            return
        }
        // Bir kez bildirilir: tetik sıfırlandı, disk yeniden iş görmeden yeniden denenmez.
        appLog.warning(.volume, "A disk whose transfers finished could not be ejected", detail: error)
        let body = settings.t(.notifyEjectFailedBody, name, OpenSafety.visibleName(error))
        showToast(body, systemImage: "exclamationmark.triangle")
        notifyWhenDone(title: settings.t(.notifyEjectFailedTitle), body: body)
    }

    /// `NSWorkspace.unmountAndEjectDevice`: diskin bütün birimlerini ayırır ve diski çıkarır (Finder'ın Çıkar komutu gibi).
    /// Ana iş parçacığının dışında çalışır.
    nonisolated static func unmountAndEject(_ url: URL) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try NSWorkspace.shared.unmountAndEjectDevice(at: url)
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(returning: error.localizedDescription)
                }
            }
        }
    }

    // MARK: Mac'i uyut

    /// Uyutmayı engelleyen işler var mı (gönderim, kullanıcı seçtiyse yok sayılır).
    func sleepVerdict(_ activities: [WhenDone.Activity]? = nil) -> WhenDone.Verdict {
        WhenDone.verdict(activities ?? whenDoneActivities(), scope: .everything,
                         ignoring: WhenDone.sleepIgnored(allowSeeding: settings.sleepWhileSeeding))
    }

    func sleepChoiceChanged() {
        let wasCounting = sleepCountdown != nil
        cancelSleepCountdown()
        sleepTrigger = WhenDoneTrigger()
        if let action = whenDoneAction {
            appLog.info(.app, "When transfers finish: \(action.rawValue) chosen")
            let activities = whenDoneActivities()
            if wasCounting, sleepVerdict(activities) == .finished {
                // Geri sayım sürerken başka işlem seçildi: iş görülüp bitmişti, sayım yeni işlemle baştan başlar (yoksa seçim
                // kurulu görünür ama yeni iş başlayıp bitene kadar hiçbir şey olmazdı).
                startSleepCountdown()
            } else {
                // Seçildiği anda iş varsa tetik kurulur; hiçbir şey sürmüyorsa yeni iş başlayıp bitince uyutulur.
                evaluateSleep(activities)
            }
        }
    }

    func evaluateSleep(_ activities: [WhenDone.Activity]) {
        guard whenDoneAction != nil else { return }
        let finished = sleepVerdict(activities) == .finished
        if sleepCountdown != nil {
            if !finished { stopSleepCountdownForNewWork() }
            return
        }
        guard sleepTrigger.update(finished: finished) else { return }
        startSleepCountdown()
    }

    private func startSleepCountdown() {
        guard let action = whenDoneAction else { return }
        let seconds = sleepCountdownSeconds
        sleepCountdown = seconds
        appLog.info(.app, "Transfers finished; \(action.rawValue) after a \(seconds) s countdown")
        if !(isMainWindowVisible && isAppActive()) {
            notifyWhenDone(title: settings.t(action.notifyTitleKey), body: settings.t(action.notifyBodyKey, seconds), always: true)
        }
        let tick = sleepTick
        sleepTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: tick)
                guard !Task.isCancelled, let self, let left = self.sleepCountdown else { return }
                guard self.sleepVerdict() == .finished else {
                    self.stopSleepCountdownForNewWork()
                    return
                }
                if left <= 1 {
                    await self.sleepNow()
                    return
                }
                self.sleepCountdown = left - 1
            }
        }
    }

    /// Yeni iş başladı: geri sayım durur, seçim kalır; iş bitince geri sayım baştan başlar.
    private func stopSleepCountdownForNewWork() {
        cancelSleepCountdown()
        sleepTrigger = WhenDoneTrigger()
        _ = sleepTrigger.update(finished: false)
        appLog.info(.app, "New work started; the sleep countdown stopped")
    }

    func cancelSleepCountdown() {
        sleepTask?.cancel()
        sleepTask = nil
        if sleepCountdown != nil { sleepCountdown = nil }
    }

    /// Geri sayımı beklemeden seçilen işlemi yapar ("Şimdi Uyut", "Şimdi Kapat", "Şimdi Çık" ya da sayımın sonu); seçim
    /// kapanır. Arada yeni iş başladıysa hiçbir şey yapmaz.
    /// - Returns: işlem yapıldı (Mac uyutuldu ya da kapatılması istendi, uygulamadan çıkış başladı).
    @discardableResult
    func sleepNow() async -> Bool {
        guard let action = whenDoneAction, !isTerminating else { return false }
        guard sleepVerdict() == .finished else {
            stopSleepCountdownForNewWork()
            return false
        }
        cancelSleepCountdown()
        whenDoneAction = nil
        switch action {
        case .sleep:
            appLog.info(.app, "Putting the Mac to sleep because the transfers finished")
            let slept = await macSleeper()
            if !slept {
                appLog.warning(.app, "pmset sleepnow failed")
                showToast(settings.t(.toastSleepFailed), systemImage: "moon.zzz")
            }
            return slept
        case .shutDown:
            appLog.info(.app, "Shutting the Mac down because the transfers finished")
            let asked = await macShutDown()
            if !asked {
                appLog.warning(.app, "The shut down request was refused")
                showToast(settings.t(.toastShutDownFailed), systemImage: "power")
            }
            return asked
        case .quit:
            appLog.info(.app, "Quitting because the transfers finished")
            appQuitter()
            return true
        }
    }
}
