// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import Foundation

// MARK: - Boş alan ve hedef diski bekleme (madde 67; Copiator'daki "disk bekleniyor")

/// Hedef disk çıkarılınca ya da dolunca indirme hata vermez, bekler (`TransferStatus.waitingForDisk`) ve disk geri gelince
/// ya da yer açılınca kendiliğinden sürer. Kapsam: aria2 indirmeleri, torrentler (inen ve gönderen) ve rclone'un yerel
/// klasöre indirmeleri; klasör eşitlemesinin çalışmaları yerel klasörün diskini bekler (madde 99, `AppModel+SyncDisk`).
/// Düz rclone yüklemeleri kaynaklarının diskini bekler (yalnızca disk yokken; boş alana bakılmaz, `AppModel+UploadDisk`).
/// Descarcator'ın kendi Finder birimleri (`rclone nfsmount`) kapsam dışıdır: kendi birimleri hiçbir zaman hedef disk
/// sayılmaz.
///
/// Algılama:
/// - Disk yok: bağlama tablosu (`getfsstat`, yenilemede ve açılışta) ve `NSWorkspace` bağlama bildirimleri. Birim, kayıtta
///   bağlama noktası, adı ve UUID'siyle tutulur (`TransferRecord.volume`); aynı adla takılmış başka bir disk o değildir.
///   "Çıkarılmak üzere" (`willUnmount`) bildirilen disk `ejectGrace` boyunca takılı değil sayılır: aktarımlar dosyalarını
///   kapatır, kullanıcının yeniden denediği çıkarma başarılı olur.
/// - Yer yok: başlamadan önce ve sürerken kalan boyut (`totalBytes - completedBytes`) birimin boş alanı ve payla
///   (`DiskSpace.reserve`) karşılaştırılır; boyut bilinmiyorsa payın yarısı alt sınırdır. Motorların kendi hataları da
///   (aria2 9, Transmission "No space left on device", rclone "no space left on device") hata değil beklemedir.
///
/// Bekleyen aktarım motorda duraklatılır (aria2 `forcePause`, Transmission `torrent-stop`, rclone işi durdurulur): motor
/// takılı olmayan diskin boş bağlama noktasına yazmaz. Sürerken aria2 `.aria2` denetim dosyasıyla kaldığı yerden sürer
/// (hatalı indirme aynı klasöre yeniden eklenir), Transmission önce doğrular (`torrent-verify`, sonra başlatma), rclone
/// yeniden sıraya girer.
extension AppModel {
    /// "Çıkarılmak üzere" bildirilen disk bu süre boyunca takılı değil sayılır.
    static let ejectGrace: TimeInterval = 60
    /// Bir disk sürdükten sonra bu süre içinde yeniden bekleyen aktarımlar bildirilmez (bir aç kapa döngüsü bildirim
    /// yağmuruna dönmesin).
    static let diskNotificationQuietPeriod: TimeInterval = 60

    // MARK: Birimler

    /// Bu yenilemenin bağlama tablosu (yenilemenin başında bir kez okunur) ve boş alanlar.
    func refreshDiskMounts() {
        let mounts = diskProbe.mounts()
        // Madde 493: Ayarlar'daki "bitince çıkar" listesi (gözlenen değer) yalnızca tablo değişince yenilenir.
        if mounts != diskMounts { diskListRevision &+= 1 }
        diskMounts = mounts
        // Madde 530: her noktanın çekirdek yolu tablo yenilenince bir kez hesaplanır (aynı noktada ilk bağlama kalır, bir
        // taramanın `first` sonucu gibi); klasörlerin bağlamaları bu tabloda yeniden aranır.
        diskMountPoints = Dictionary(mounts.map { (DiskVolumes.kernelPath($0.path), $0) }, uniquingKeysWith: { first, _ in first })
        diskFolderMounts = [:]
        diskCapacities = [:]
        let now = clock()
        ejectingVolumes = ejectingVolumes.filter { now.timeIntervalSince($0.value) < Self.ejectGrace }
    }

    /// Birimin boş alanı (bu yenilemede bir kez okunur; ağ birimlerinde nil).
    func capacity(ofVolumeAt mountPath: String) -> DiskCapacity? {
        let key = DiskVolumes.kernelPath(mountPath)
        if let cached = diskCapacities[key] { return cached }
        // Birim, bağlama tablosundaki kendi yoluyla sorulur.
        let entry = diskMounts.first { DiskVolumes.kernelPath($0.path) == key }
        let value = entry?.isLocal == false ? nil : diskProbe.capacity(ofVolumeAt: entry?.path ?? mountPath)
        diskCapacities[key] = .some(value)
        return value
    }

    /// Başlangıç diskinin adı (yer beklemelerinde gösterilir).
    var startupDiskName: String {
        if let name = startupDiskNameCache { return name }
        let name = diskProbe.identity(ofVolumeAt: "/").name ?? "/"
        startupDiskNameCache = name
        return name
    }

    /// Klasörü içeren bağlama (madde 530: bu bağlama tablosunda klasör başına bir kez aranır; `refreshDiskMounts` unutur).
    func diskMount(containing folder: String) -> MountEntry? {
        if let cached = diskFolderMounts[folder] { return cached }
        let mount = DiskVolumes.mount(containing: folder, in: diskMounts)
        diskFolderMounts[folder] = .some(mount)
        return mount
    }

    func isEjecting(_ mountPath: String) -> Bool { ejectingVolumes[DiskVolumes.kernelPath(mountPath)] != nil }

    static func isRemovable(_ volume: DiskVolume) -> Bool {
        let point = DiskVolumes.kernelPath(volume.mountPath)
        return point != "/" && !point.hasPrefix("/System/Volumes")
    }

    /// Aktarımın disk denetimine giren klasörü: indirmeler (torrentler dahil) ve rclone'un yerel klasöre indirmeleri;
    /// düz rclone yüklemelerinde kaynak öğenin kendisi (madde 67, yükleme kaynağı: yüklenen birimin kökü de kendi diskindedir).
    /// Klasör eşitlemesi ve bitmiş ya da durdurulmuş aktarımlar nil.
    func diskFolder(for record: TransferRecord) -> String? {
        guard record.rclone?.sync == nil, record.status != .stopped else { return nil }
        if record.status == .completed, record.id.engine != .transmission { return nil }
        if record.direction == .upload {
            guard record.id.engine == .rclone, let source = record.localPath ?? record.directory, !source.isEmpty else { return nil }
            if let mount = diskMount(containing: source), mount.isLocalNFS { return nil }
            return source
        }
        guard let directory = record.directory, !directory.isEmpty else { return nil }
        // Descarcator'ın kendi Finder birimleri hiçbir zaman hedef disk değildir.
        if let mount = diskMount(containing: directory), mount.isLocalNFS { return nil }
        return directory
    }

    /// Kaydın birimi: kayıtlı birim (klasör hâlâ onun içindeyse), yoksa takılı olmayan `/Volumes/<ad>` için yoldan çıkarılan.
    func recordedVolume(_ record: TransferRecord, folder: String) -> DiskVolume? {
        if let volume = record.volume {
            let point = DiskVolumes.kernelPath(volume.mountPath)
            let path = DiskVolumes.kernelPath(folder)
            if path == point || path.hasPrefix(point + "/") { return volume }
        }
        return DiskVolumes.inferredVolume(for: folder, mounts: diskMounts)
    }

    /// Kaydedilmiş bir birimin şu anki durumu.
    /// - Parameter readsCapacity: false: boş alan okunmaz (`capacity` nil); yalnızca birimin takılı olup olmadığı sorulurken.
    func diskState(of volume: DiskVolume, readsCapacity: Bool = true) -> DiskWaitRules.VolumeState? {
        guard !diskMounts.isEmpty else { return nil }
        guard Self.isRemovable(volume) else {
            return .init(volume: volume, isMounted: true, capacity: readsCapacity ? capacity(ofVolumeAt: volume.mountPath) : nil,
                         isRemovable: false)
        }
        let entry = diskMountPoints[DiskVolumes.kernelPath(volume.mountPath)]
        let mounted = DiskVolumes.isMounted(volume, entry: entry, probe: diskProbe) && !isEjecting(volume.mountPath)
        return .init(volume: volume, isMounted: mounted, capacity: mounted && readsCapacity ? capacity(ofVolumeAt: volume.mountPath) : nil)
    }

    /// Klasörün birimi ve durumu; nil: bağlama tablosu okunamadı (hiçbir şey yapılmaz).
    /// - Parameter readsCapacity: false: boş alan okunmaz (`capacity` nil); yalnızca birimin takılı olup olmadığı sorulurken.
    func diskState(forFolder folder: String, recorded: DiskVolume?, readsCapacity: Bool = true) -> DiskWaitRules.VolumeState? {
        guard !diskMounts.isEmpty else { return nil }
        if let recorded { return diskState(of: recorded, readsCapacity: readsCapacity) }
        guard let location = diskMount(containing: folder).map({ DiskVolumes.locate(on: $0, probe: diskProbe) }) else { return nil }
        if let volume = location.volume {
            let mounted = !isEjecting(volume.mountPath)
            return .init(volume: volume, isMounted: mounted,
                         capacity: mounted && readsCapacity ? capacity(ofVolumeAt: location.mount.path) : nil)
        }
        let name = DiskVolumes.kernelPath(location.mount.path) == "/" ? startupDiskName : (location.mount.path as NSString).lastPathComponent
        return .init(volume: DiskVolume(mountPath: MountPaths.key(location.mount.path), name: name),
                     isMounted: true, capacity: readsCapacity ? capacity(ofVolumeAt: location.mount.path) : nil, isRemovable: false)
    }

    func diskState(for record: TransferRecord) -> DiskWaitRules.VolumeState? {
        guard let folder = diskFolder(for: record) else { return nil }
        return diskState(forFolder: folder, recorded: recordedVolume(record, folder: folder))
    }

    /// Klasörün diski takılı değil mi (eklemeden ve klasör oluşturmadan önce: takılı olmayan diskin bağlama noktasında sahte
    /// bir klasör oluşturulmaz).
    func isOnMissingDisk(_ folder: URL) -> Bool { missingDiskWait(for: folder) != nil }

    /// Klasörün diski takılı değilse onu bekleme (yoksa nil).
    func missingDiskWait(for folder: URL) -> DiskWait? {
        if diskMounts.isEmpty { refreshDiskMounts() }
        let path = folder.standardizedFileURL.path
        if let mount = DiskVolumes.mount(containing: path, in: diskMounts), mount.isLocalNFS { return nil }
        guard let state = diskState(forFolder: path, recorded: DiskVolumes.inferredVolume(for: path, mounts: diskMounts)),
              state.isRemovable, !state.isMounted else { return nil }
        return DiskWait(reason: .diskMissing, volume: state.volume, since: clock())
    }

    /// Başlamadan önce (sürdürme, ekleme, sıradaki rclone aktarımı): disk takılı değilse ya da yer yetmiyorsa bekleme.
    func diskWaitBeforeStart(_ record: TransferRecord) -> DiskWait? {
        guard let state = diskState(for: record) else { return nil }
        let verdict = DiskWaitRules.verdict(status: .queued, total: record.totalBytes, completed: record.completedBytes,
                                            problem: nil, failedNow: false, state: state, readsOnly: record.direction == .upload)
        guard case .wait(let reason, let needed, let available) = verdict else { return nil }
        return DiskWait(reason: reason, volume: state.volume, needed: needed, available: available, since: clock())
    }

    /// Bu yenilemede hata veren aktarım diski yüzünden mi durdu: disk takılı değil, ya da motor yer kalmadığını söyledi
    /// (ya da yazamadı ve yer gerçekten az). - Returns: bekleme; nil ise gerçek bir hatadır.
    func diskWaitForFailure(_ record: TransferRecord, problem: DiskProblem?, completed: Int64) -> DiskWait? {
        // Madde 523: verisi taşınan (ya da taşınması yarıda kalan) torrentin hatası hedefin diskine göre yargılanır.
        guard let state = moveDiskState(for: record) else { return nil }
        // Yüklemenin kaynağı (madde 67): yalnızca diskin yokluğu; "yer yok" sunucunun hatasıdır.
        let verdict = DiskWaitRules.verdict(status: .failed, total: record.totalBytes, completed: completed, problem: problem,
                                            failedNow: true, state: state, readsOnly: record.direction == .upload)
        guard case .wait(let reason, let needed, let available) = verdict else { return nil }
        // Motor "yer yok" dedi (madde 137): birimin o anki boş alanı saklanır, bekleme ancak boş alan artınca sürer.
        let atFailure = problem == .noSpace && reason == .notEnoughSpace ? available : nil
        var wait = DiskWait(reason: reason, volume: state.volume, needed: needed, available: available, since: clock(),
                            freeAtFailure: atFailure)
        // Madde 270: birim yeri bildirdiği hâlde yazılamadıysa satır beklenen artışı söyler.
        wait.freeToResume = DiskWaitRules.freeToResume(wait: wait, needed: needed, state: state)
        return wait
    }

    /// Yer beklemesinden az önce süren aktarım yine "yer yok" ile mi durdu (madde 137): öyleyse beklemez, açıklayıcı notla
    /// hata verir. Sürüş kaydı her hatada okunur ve silinir.
    func failsForSpaceAgain(_ id: TransferID, problem: DiskProblem?) -> Bool {
        let now = clock()
        guard let resumed = spaceResumedAt.removeValue(forKey: id),
              DiskWaitRules.failsAgain(problem: problem, resumedAt: resumed, now: now) else { return false }
        appLog.info(id.engine == .transmission ? .torrent : .transfer,
                    "No space again \(Int(now.timeIntervalSince(resumed))) s after resuming from a wait for free space: the transfer fails",
                    detail: "id: \(id.description)")
        return true
    }

    /// Kaydı bekleme durumuna alır (motora dokunmaz; motor zaten durdu ya da çağıran durdurur).
    func markWaiting(_ id: TransferID, _ wait: DiskWait) {
        records[id]?.status = .waitingForDisk
        records[id]?.diskWait = wait
        records[id]?.note = nil
        records[id]?.errorMessage = nil
        if Self.isRemovable(wait.volume), records[id]?.volume == nil { records[id]?.volume = wait.volume }
        recordsDirty = true
        if let record = records[id] { logDiskWait(record, wait) }
        enteredDiskWaits.append(id)
    }

    // MARK: Yenileme

    /// Yenilemede (birleştirmeden sonra): diski giden ya da dolan aktarımlar beklemeye alınır, diski gelen ya da yer bulan
    /// bekleyenler sürer; bekleme ve sürme bildirilir.
    func checkDisks(live: [TransferID: Transfer]) async {
        guard !isTerminating, !diskMounts.isEmpty else {
            announceDiskChanges(resumed: [])
            return
        }
        var claimed: [String: Int64] = [:]
        var resumed: [ResumedDiskWait] = []
        // Madde 530: yalnızca sıra anahtarları sıralanır (kayıtların kendisi büyük yapılardır; döngü kaydı yeniden okur).
        let ordered = records.values.map { (key: $0.queueKey, id: $0.id) }.sorted { ($0.key, $0.id) < ($1.key, $1.id) }
        // Madde 530: kaydın birimi ve klasörün durumu, (klasör, kayıtlı birim) başına bir kez (birim kimliği diskten okunur).
        // Yalnızca beklemesiz bir geçiş içinde geçerlidir: her bekleme noktasından önce boşaltılır (orada disk değişebilir).
        struct FolderKey: Hashable {
            let folder: String
            let volume: DiskVolume?
            let readsCapacity: Bool
        }
        var folderStates: [FolderKey: (recorded: DiskVolume?, state: DiskWaitRules.VolumeState?)] = [:]
        for (_, id) in ordered {
            guard let record = records[id], let folder = diskFolder(for: record) else { continue }
            if var wait = record.diskWait {
                folderStates = [:]
                // Madde 73: disk (UUID'si) başka bir bağlama noktasında takılı ("USB 1"): kayıt oraya taşınır, eski yolda
                // aynı adla takılı başka bir diske hiçbir şey yazılmaz.
                if let found = movedVolume(of: wait.volume) {
                    followMovedDisk(id, from: wait.volume, to: found)
                    wait = records[id]?.diskWait ?? wait
                }
                let state = diskState(of: wait.volume)
                let key = DiskVolumes.kernelPath(wait.volume.mountPath)
                let upload = record.direction == .upload
                // Madde 523: taşınmayı bekleyen torrentte gereken alan beklemede kayıtlıdır (eski klasörde duran veri), kalan
                // indirme değil.
                let verdict = DiskWaitRules.resumeVerdict(wait: wait, total: isInMove(record) ? nil : record.totalBytes,
                                                          completed: record.completedBytes,
                                                          state: state, claimed: claimed[key] ?? 0, readsOnly: upload)
                switch verdict {
                case .proceed:
                    // Pil beklemesinde (madde 445) disk gelse de aktarım bekler; güç gelince sonraki yenilemede sürer.
                    if batteryHold { continue }
                    // Yüklemenin kaynağı disk yokken değiştiyse (madde 67) yükleme sürmez, nedeni söylenir.
                    if upload, let current = records[id], await uploadSourceChanged(current) {
                        failUploadWithChangedSource(id, wait: wait)
                        continue
                    }
                    // Madde 523: hedef diskte yer bekleyen taşıma yeniden denenir; bekleme taşıma bitince biter (veri eski
                    // klasörde doğrulanıp başlatılmaz: taşınmış yarısı orada yoktur). Yalnızca taşımanın beklemesi (ya da
                    // süren taşıma): kayıtta kalmış eski hedef başka bir beklemeyi taşımaya çevirmez.
                    if id.engine == .transmission, let target = record.moveTarget, isInMove(record) {
                        resumeMove(id, to: URL(fileURLWithPath: target, isDirectory: true))
                        continue
                    }
                    // Motor aktarımı eski klasörde tutuyor (madde 73): önce yeni klasöre alınır; olmazsa bekleme sürer.
                    let moved = movedEngineFolder(id, wait: wait, live: live)
                    guard await prepareEngineFolder(id, moved: moved, live: live) else { continue }
                    // Yükleme kaynağının diskine yazmaz: yer ayırmaz.
                    if !upload, let needed = DiskWaitRules.needed(total: record.totalBytes, completed: record.completedBytes) {
                        claimed[key, default: 0] = claimed[key, default: 0].saturatingAdding(needed)
                    }
                    if await leaveDiskWait(id, live: live, moved: moved != nil) {
                        resumed.append(ResumedDiskWait(id: records[id]?.id ?? id, name: record.name, wait: wait))
                    }
                case .wait(let reason, let needed, let available):
                    // Motor bekleyen aktarımı yeniden başlattıysa (ör. açılışta oturum dosyasından) yeniden duraklatılır.
                    if let status = live[id]?.status, status.isActive || status == .seeding {
                        await pauseInEngine(id, status: status)
                    }
                    var updated = wait
                    updated.reason = reason
                    updated.needed = needed
                    if reason == .notEnoughSpace { updated.available = available }
                    updated.freeToResume = state.flatMap { DiskWaitRules.freeToResume(wait: updated, needed: needed, state: $0) }
                    if updated != wait {
                        records[id]?.diskWait = updated
                        recordsDirty = true
                    }
                }
                continue
            }
            // Ad denetimi bekleyen torrent hazırlık klasöründedir (hedef diske henüz yazmaz; denetim diski kendisi bekler).
            guard record.nameCheck == nil else { continue }
            let engineStatus = id.engine == .rclone ? record.status : live[id]?.status
            // Madde 530: boş alan (birim başına ~6 ms, ana aktörde) yalnızca kararı ona bağlı aktarım için okunur: aşağıdaki
            // karar (`problem: nil`, `failedNow: false`) boş alana yalnızca diske yazan durumlarda (`DiskWaitRules.writes`)
            // bakar; duraklatılmış, biten ya da gönderilen aktarımda yalnızca diskin takılı olup olmadığı sorulur.
            let readsCapacity = engineStatus.map(DiskWaitRules.writes) == true
            let key = FolderKey(folder: folder, volume: record.volume, readsCapacity: readsCapacity)
            let known = folderStates[key] ?? {
                let recorded = recordedVolume(record, folder: folder)
                return (recorded, diskState(forFolder: folder, recorded: recorded, readsCapacity: readsCapacity))
            }()
            folderStates[key] = known
            let recorded = known.recorded
            guard let state = known.state else { continue }
            // Disk ilk görüldüğünde kayda yazılır (çıkarılınca hangi diskin beklendiği bilinsin).
            if recorded == nil, state.isRemovable, state.isMounted, records[id]?.volume == nil {
                records[id]?.volume = state.volume
                recordsDirty = true
            }
            guard let status = engineStatus else { continue }
            let verdict = DiskWaitRules.verdict(status: status, total: record.totalBytes, completed: record.completedBytes,
                                                problem: nil, failedNow: false, state: state, readsOnly: record.direction == .upload)
            guard case .wait(let reason, let needed, let available) = verdict else { continue }
            folderStates = [:]
            await enterDiskWait(id, DiskWait(reason: reason, volume: state.volume, needed: needed, available: available, since: clock()),
                                engineStatus: status)
        }
        // Klasör eşitlemesinin çalışmaları (madde 99): diskleri çiftte kayıtlıdır.
        resumed += await checkSyncDisks()
        announceDiskChanges(resumed: resumed)
    }

    /// Aktarımı motorda duraklatır ve bekleme durumuna alır.
    func enterDiskWait(_ id: TransferID, _ wait: DiskWait, engineStatus: TransferStatus) async {
        // Kayıt önce işaretlenir: motor beklenirken gelen bir işlem eski durumu görmesin.
        let job = records[id]?.rclone?.jobID
        markWaiting(id, wait)
        switch id.engine {
        case .aria2, .transmission:
            if engineStatus.isActive || engineStatus == .seeding { await pauseInEngine(id, status: engineStatus) }
        case .rclone:
            records[id]?.rclone?.jobID = nil
            rcloneProgress[id] = nil
            if let job { await stopRcloneJob(job, for: id) }
        }
    }

    /// Motorda duraklatır: aria2 `forcePause` (dosyaları kapanır; doğrulandı: sonra disk zorlanmadan çıkarılabilir),
    /// Transmission `torrent-stop`.
    func pauseInEngine(_ id: TransferID, status: TransferStatus) async {
        switch id.engine {
        case .aria2: try? await aria2.client?.pause(id.native)
        case .transmission: try? await transmission.client?.stop([id.native])
        case .rclone: break
        }
    }

    /// Bekleyen aktarım sürer: aria2 `unpause` (hatalıysa aynı klasöre yeniden eklenir, `.aria2` dosyasıyla sürer),
    /// Transmission disk gelince önce doğrular sonra başlatır, rclone sıraya girer.
    /// Madde 73: `moved` ise motor aktarımı diskin eski bağlama noktasında tutuyordu (Transmission yeni klasöre alındı,
    /// `prepareEngineFolder`): aria2 indirmesi bırakılır ve madde 151'deki gibi önce dosyaya bakılır (tam dosya biter, yarım
    /// dosya `.aria2` dosyasıyla yeni klasörde sürer); torrent her durumda doğrulanır. - Returns: Bekleme bitti mi.
    @discardableResult
    func leaveDiskWait(_ id: TransferID, live: [TransferID: Transfer], moved: Bool = false) async -> Bool {
        guard let record = records[id], let wait = record.diskWait else { return false }
        records[id]?.diskWait = nil
        records[id]?.note = nil
        recordsDirty = true
        logDiskResumed(record, wait)
        // Yer beklemesinden sürüş (madde 137): kısa süre içinde yine "yer yok" gerçek hatadır. Eski kayıtlar atılır.
        let now = clock()
        spaceResumedAt = spaceResumedAt.filter { now.timeIntervalSince($0.value) < DiskWaitRules.noSpaceRepeatWindow }
        if wait.reason == .notEnoughSpace { spaceResumedAt[id] = now }
        let transfer = live[id] ?? record.transfer
        switch id.engine {
        case .aria2:
            records[id]?.status = .queued
            if moved {
                // aria2 eski klasörü tutuyor: indirme bırakılır (dosyalarına dokunulmaz), yeni klasördeki dosyaya bakılır.
                try? await aria2.client?.remove(id.native)
                checkUnlistedAria2Download(id, retryIfUnfinished: true)
            } else if live[id]?.status == .paused {
                if await !mustWaitForFolderAccess(transfer) { try? await aria2.client?.unpause(id.native) }
            } else if live[id] == nil {
                // aria2 listelemiyor (madde 151): önce dosyaya bakılır (madde 59). Tam dosya olağan yoldan biter; bitmemişse
                // bağlantı yeniden eklenir (`.aria2` dosyasıyla aynı dosyaya sürer). Tam dosyanın yanına "ad.1.uzantı" inmez.
                checkUnlistedAria2Download(id, retryIfUnfinished: true)
            } else if live[id]?.status == .failed {
                var retry = transfer
                retry.status = .failed
                try? await retryAria2(retry)
            }
        case .transmission:
            // Adları henüz denetlenmemiş torrent: denetim (bir sonraki yenilemede) torrenti hedefe alır ve başlatır.
            if record.nameCheck != nil {
                records[id]?.status = .paused
                break
            }
            let verifies = wait.reason == .diskMissing || moved
            records[id]?.status = verifies ? .checking : .queued
            // Disk yeniden takıldı: Transmission yalnızca başlatılınca veriyi bulamaz ("No data found!"); önce doğrulanır.
            if verifies { try? await transmission.client?.verify([id.native]) }
            if await !mustWaitForFolderAccess(transfer) { try? await transmission.client?.start([id.native]) }
        case .rclone:
            records[id]?.status = .queued
            records[id]?.errorMessage = nil
        }
        return true
    }

    // MARK: Disk başka bir bağlama noktasında (madde 73)

    /// Bekleyen aktarımın diski (UUID'si) kaydedildiği yerde değil, başka bir bağlama noktasında takılı: aynı adlı başka bir
    /// disk takılıyken macOS onu "/Volumes/USB 1" diye bağlar. Çıkarılmak üzere olan nokta sayılmaz. - Returns: Yeni
    /// noktasıyla birim; yoksa nil (UUID'siz birim yalnızca kaydedildiği yerde aranır, madde 67'nin kuralı).
    func movedVolume(of volume: DiskVolume) -> DiskVolume? {
        guard Self.isRemovable(volume), !diskMounts.isEmpty,
              let found = DiskVolumes.moved(volume, mounts: diskMounts, probe: diskProbe), !isEjecting(found.mountPath) else { return nil }
        return found
    }

    /// Kayıt diskin yeni bağlama noktasına alınır: klasörü, dosya yolu, bitince taşınacağı klasör (madde 22), rclone
    /// indirmesinin yerel klasörü, birimi ve beklemesi, geçmişteki bu çalışmanın klasörü ve yolu. Motora dokunulmaz (bekleme
    /// bitince alınır, `prepareEngineFolder`); eski yolda hiçbir şey oluşturulmaz.
    func followMovedDisk(_ id: TransferID, from old: DiskVolume, to found: DiskVolume) {
        guard var record = records[id] else { return }
        func moved(_ path: String?) -> String? { path.map { DiskVolumes.rebase($0, from: old.mountPath, to: found.mountPath) ?? $0 } }
        let before = record.directory
        record.directory = moved(record.directory)
        record.localPath = moved(record.localPath)
        record.finalDirectory = moved(record.finalDirectory)
        record.moveTarget = moved(record.moveTarget)
        if record.direction == .download, var spec = record.rclone, spec.sync == nil {
            spec.dstFs = moved(spec.dstFs) ?? spec.dstFs
            record.rclone = spec
        }
        // Düz yüklemenin kaynağı (madde 67): işin yerel kaynak klasörü ve kaydın kaynağı da.
        if record.direction == .upload, var spec = record.rclone, spec.sync == nil {
            spec.srcFs = moved(spec.srcFs) ?? spec.srcFs
            record.rclone = spec
            record.source = moved(record.source)
        }
        record.volume = found
        record.diskWait?.volume = found
        records[id] = record
        recordsDirty = true
        let key = id.description
        for index in transferHistory.indices where transferHistory[index].transferID == key && transferHistory[index].removedAt == nil {
            transferHistory[index].folder = moved(transferHistory[index].folder)
            transferHistory[index].path = moved(transferHistory[index].path)
            if transferHistory[index].volume != nil { transferHistory[index].volume = found }
            historyDirty = true
        }
        appLog.info(id.engine == .transmission ? .torrent : .transfer,
                    "Transfer waiting for its disk: the disk is connected under another mount path; the transfer follows it",
                    detail: "id: \(id.description)\nname: \(record.name)\nfrom: \(before ?? "")\nto: \(record.directory ?? "")")
    }

    // MARK: Biten indirmenin diski başka bir bağlama noktasında (madde 330)

    /// Aktarımın öğesi ve klasörü, kaydın diskinin (UUID'siyle) şu anki yerinde: disk aynı adlı başka bir disk takılıyken
    /// "USB 1" olarak bağlandıysa yollar oraya taşınır; kayıt değişmez. Bağlama tablosu tıklama anında okunur. Kaydın diski
    /// UUID'siz ya da bilinmiyorsa aktarım olduğu gibi döner (madde 67'den önceki davranış).
    /// - Returns: nil: disk hiçbir yerde takılı değil; eski yolda aynı adla takılı başka bir diskin öğesi açılmaz, Finder'da
    ///   gösterilmez, önizlenmez ya da sürüklenmez.
    func onCurrentDisk(_ transfer: Transfer, mounts: [MountEntry]? = nil) -> Transfer? {
        guard let volume = records[transfer.id]?.volume, volume.uuid != nil, Self.isRemovable(volume) else { return transfer }
        let mounts = mounts ?? diskProbe.mounts()
        var located = transfer
        for keyPath in [\Transfer.localPath, \Transfer.directory] {
            guard let url = transfer[keyPath: keyPath], url.isFileURL else { continue }
            switch DiskVolumes.place(of: url.path, on: volume, mounts: mounts, probe: diskProbe) {
            case .unchanged: continue
            case .moved(let path): located[keyPath: keyPath] = URL(fileURLWithPath: path, isDirectory: url.hasDirectoryPath)
            case .diskMissing: return nil
            }
        }
        return located
    }

    /// Biten indirmenin öğesi (`TransferItems.state`), diskinin şu anki yerinde (madde 330); diski takılı değilse yerinde yok.
    /// Madde 520 (e): açma, Hızlı Bakış, sürükleme ve arşiv çıkarma buradan geçer: aria2 indirmesinin öğesi ancak üst klasörü
    /// gerçek yoluyla kaydın klasörünün içindeyse gösterilir (klasöre konan bir bağlantı dışarıyı gösteremez).
    func itemState(of transfer: Transfer, mounts: [MountEntry]? = nil) -> TransferItemState {
        guard TransferItems.isFinishedDownload(transfer) else { return .notEligible }
        guard let located = onCurrentDisk(onActionFolder(transfer), mounts: mounts) else { return .missing }
        let state = TransferItems.state(of: located)
        if case .available(let url) = state, !staysInsideActionFolder(url, of: transfer, located: located) { return .notEligible }
        return state
    }

    /// Biten indirmenin diski (UUID'li, çıkarılabilir) hiçbir yerde takılı değilse o disk (madde 400: kısa bildirim diskin
    /// adını söyler); takılıysa, UUID'siz ya da bilinmiyorsa nil.
    func disconnectedDisk(of transfer: Transfer) -> DiskVolume? {
        guard let volume = records[transfer.id]?.volume, volume.uuid != nil, Self.isRemovable(volume),
              onCurrentDisk(transfer) == nil else { return nil }
        return volume
    }

    /// Geçmiş kaydının diski hiçbir yerde takılı değilse o disk (madde 400).
    func disconnectedDisk(of entry: TransferHistoryEntry) -> DiskVolume? {
        guard entry.path != nil, let volume = entry.volume, volume.uuid != nil, Self.isRemovable(volume),
              currentPath(of: entry) == nil else { return nil }
        return volume
    }

    /// Geçmiş kaydının yolu, diskinin şu anki yerinde (madde 330). - Returns: nil: kaydın diski hiçbir yerde takılı değil.
    func currentPath(of entry: TransferHistoryEntry) -> String? {
        guard let path = entry.path else { return nil }
        guard let volume = entry.volume, volume.uuid != nil, Self.isRemovable(volume) else { return path }
        switch DiskVolumes.place(of: path, on: volume, mounts: diskProbe.mounts(), probe: diskProbe) {
        case .unchanged: return path
        case .moved(let moved): return moved
        case .diskMissing: return nil
        }
    }

    /// Motor (aria2 ya da Transmission) aktarımı kaydın klasöründen başka bir klasörde, diskin eski bağlama noktasında
    /// tutuyor mu (madde 73). - Returns: Kaydın yeni klasörü; yoksa nil.
    func movedEngineFolder(_ id: TransferID, wait: DiskWait, live: [TransferID: Transfer]) -> URL? {
        guard id.engine != .rclone, let record = records[id], record.nameCheck == nil, let directory = record.directory,
              let held = live[id]?.directory?.path else { return nil }
        func inside(_ path: String) -> Bool {
            let point = DiskVolumes.kernelPath(wait.volume.mountPath)
            let key = DiskVolumes.kernelPath(path)
            return key == point || key.hasPrefix(point + "/")
        }
        guard DiskVolumes.kernelPath(held) != DiskVolumes.kernelPath(directory), !inside(held), inside(directory) else { return nil }
        return URL(fileURLWithPath: directory, isDirectory: true)
    }

    /// Bekleme bitmeden önce motorun klasörü: yeni klasöre kum havuzu izni (motor boştaysa yeniden başlatılır), torrent
    /// yeni klasöre gösterilir (`torrent-set-location`, `move: false`: veri zaten oradadır, hiçbir şey taşınmaz; doğrulama ve
    /// başlatma `leaveDiskWait`'te). aria2'nin yeniden ekleyeceği indirme de (listelemediği, madde 151) izin alır.
    /// - Returns: false: bekleme sürer (motor meşgul ya da yer değiştirilemedi; sonraki yenilemede yeniden denenir). Yer
    ///   değiştirilemeyen torrent hiçbir zaman başlatılmaz: eski yolda aynı adla başka bir disk olabilir.
    func prepareEngineFolder(_ id: TransferID, moved: URL?, live: [TransferID: Transfer]) async -> Bool {
        let readds = id.engine == .aria2 && live[id] == nil
        guard id.engine != .rclone, moved != nil || readds, let directory = records[id]?.directory else { return true }
        let folder = moved ?? URL(fileURLWithPath: directory, isDirectory: true)
        guard await prepareFolderAccess(folder, for: id.engine) else { return false }
        guard let moved, id.engine == .transmission else { return true }
        guard let client = await transmission.client else { return false }
        do {
            try await client.setLocation([id.native], to: moved, move: false)
            return true
        } catch {
            appLog.warning(.torrent, "A torrent waiting for its disk could not be pointed at the disk's new mount path; it keeps waiting",
                           detail: "id: \(id.description)\n\(error.localizedDescription)")
            return false
        }
    }

    /// Kullanıcı bekleyen aktarımı duraklattı ya da Tümünü Duraklat dedi: aktarım kendiliğinden sürmez. Motor zaten
    /// durmuştu; motorun disk hatası duraklatılmış gösterilir (`TransferNote.pausedWhileWaitingForDisk`).
    func holdDiskWait(_ id: TransferID) {
        guard let record = records[id], record.diskWait != nil else { return }
        records[id]?.diskWait = nil
        records[id]?.status = .paused
        records[id]?.note = .pausedWhileWaitingForDisk
        recordsDirty = true
        appLog.info(id.engine == .transmission ? .torrent : .transfer, "Transfer waiting for its disk paused by the user: \(id.engine.rawValue)",
                    detail: "id: \(id.description)\nname: \(record.name)")
    }

    // MARK: Bildirimler

    /// Bu yenilemede beklemeye geçen ve süren aktarımlar bildirilir: birim ve neden başına tek bildirim. Bekleme başına bir
    /// bildirim gider (kayıtta `notified`); bildirilmemiş bekleme sürünce de bildirilmez.
    func announceDiskChanges(resumed: [ResumedDiskWait]) {
        let entered = enteredDiskWaits
        enteredDiskWaits = []
        let now = clock()
        let groups = Dictionary(grouping: entered.compactMap { id in records[id]?.diskWait.map { (id, $0) } }) {
            "\(DiskVolumes.kernelPath($0.1.volume.mountPath))\n\($0.1.reason.rawValue)"
        }
        for (_, members) in groups.sorted(by: { $0.key < $1.key }) {
            let fresh = members.filter { !$0.1.notified }
            guard let (firstID, wait) = fresh.first else { continue }
            let key = DiskVolumes.kernelPath(wait.volume.mountPath)
            // Az önce süren diskte yeniden bekleme (aç kapa): bildirilmez.
            if let last = diskResumedAt[key], now.timeIntervalSince(last) < Self.diskNotificationQuietPeriod { continue }
            for (id, _) in fresh { records[id]?.diskWait?.notified = true }
            recordsDirty = true
            let name = OpenSafety.visibleName(wait.volume.name)
            let title = wait.reason == .diskMissing ? settings.t(.diskWaitMissing, name) : settings.t(.notifyNoSpaceTitle, name)
            let body = fresh.count == 1 ? OpenSafety.visibleName(records[firstID]?.name ?? "") : settings.t(.notifyDiskTransfers, fresh.count)
            notify(title: title, body: body, id: firstID)
        }
        let byVolume = Dictionary(grouping: resumed) { DiskVolumes.kernelPath($0.wait.volume.mountPath) }
        for (key, members) in byVolume.sorted(by: { $0.key < $1.key }) {
            diskResumedAt[key] = now
            let notified = members.filter(\.wait.notified)
            guard let first = notified.first else { continue }
            let name = OpenSafety.visibleName(first.wait.volume.name)
            let body = notified.count == 1 ? OpenSafety.visibleName(first.name) : settings.t(.notifyDiskTransfers, notified.count)
            notify(title: settings.t(.notifyDiskResumedTitle, name), body: body, id: first.id)
        }
    }

    /// Bu yenilemede süren bir bekleme (bildirim için).
    struct ResumedDiskWait {
        let id: TransferID
        let name: String
        let wait: DiskWait
    }

    // MARK: Bağlama bildirimleri

    /// `NSWorkspace` bağlama bildirimleri: disk takılınca ya da çıkarılınca hemen yenilenir; çıkarılmak üzere olan
    /// diskteki aktarımlar hemen duraklatılır (dosyalarını kapatırlar, çıkarma başarılı olur).
    func observeVolumes() {
        guard volumeObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        func observe(_ name: Notification.Name, _ handler: @escaping @MainActor (String) -> Void) {
            volumeObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                guard let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
                let path = url.path
                MainActor.assumeIsolated { handler(path) }
            })
        }
        observe(NSWorkspace.willUnmountNotification) { [weak self] path in self?.volumeWillUnmount(path) }
        observe(NSWorkspace.didUnmountNotification) { [weak self] path in self?.volumeDidChange(path) }
        observe(NSWorkspace.didMountNotification) { [weak self] path in self?.volumeDidChange(path) }
        // Madde 73: Finder'ın dışındaki çıkarmalar (`diskutil`, `hdiutil`, başka uygulamalar) yalnızca DiskArbitration'ın
        // ayırma onayından geçer. Yalnızca gerçek pakette kaydedilir (sınamalar `approveUnmount`'ı kendileri çağırır).
        if WorkspaceArchiveHandoff.isAppBundle, unmountApproval == nil {
            unmountApproval = UnmountApproval { [weak self] path in
                AppModel.waitForUnmountDecision(path, model: self)
            }
            unmountApproval?.start()
            updateUnmountWatch()
        }
    }

    func stopObservingVolumes() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in volumeObservers { center.removeObserver(observer) }
        volumeObservers = []
        unmountApproval?.stop()
        unmountApproval = nil
    }

    // MARK: Her çıkarmadan önce (madde 73)

    /// Ayırma onayı en çok bu kadar bekler; aktarımlar bu sürede dosyalarını kapatmadıysa itiraz edilir.
    nonisolated static let unmountApprovalWait: TimeInterval = 5

    /// Dosya açık tutan aktarım durumları (sırada bekleyen ve duraklatılan aktarım dosya açık tutmaz).
    static let holdsFilesOpen: Set<TransferStatus> = [.downloading, .uploading, .seeding, .checking, .fetchingMetadata]

    /// DiskArbitration kuyruğunda: kararı ana aktörden sınırlı süre bekler (ana iş parçacığı hiç beklemez).
    nonisolated static func waitForUnmountDecision(_ path: String, model: AppModel?) -> Bool {
        guard let model else { return true }
        final class Box: @unchecked Sendable { var approved = true }
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)
        Task { @MainActor in
            box.approved = await model.approveUnmount(path)
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + unmountApprovalWait + 1) == .success else { return false }
        return box.approved
    }

    /// Bir araç diski ayırmak üzere: o diskteki aktarımlar Finder'ın çıkarmasındaki gibi bekler (motorda duraklatılır,
    /// dosyalarını kapatırlar). - Returns: true: dosya açık tutan aktarım kalmadı (onay); false: süre doldu (itiraz).
    func approveUnmount(_ path: String) async -> Bool {
        guard holdsFilesOpen(onMountPath: path) else { return true }
        volumeWillUnmount(path)
        let deadline = ContinuousClock.now + .seconds(Self.unmountApprovalWait)
        while true {
            await refresh()
            guard holdsFilesOpen(onMountPath: path) else {
                appLog.info(.volume, "A disk is being detached; its transfers closed their files")
                return true
            }
            guard ContinuousClock.now < deadline else {
                appLog.warning(.volume, "A disk is being detached while its transfers still hold files open; the unmount was refused")
                return false
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Bağlama noktasında dosya açık tutan aktarım var mı.
    func holdsFilesOpen(onMountPath path: String) -> Bool {
        let scope = WhenDone.Scope.disk(mountPaths: [path], uuids: [], mounts: diskMounts)
        let busy = transfers.filter { Self.holdsFilesOpen.contains($0.status) }.map { transfer in
            WhenDone.Activity(.transfer, paths: [transfer.directory?.path, transfer.localPath?.path,
                                                 records[transfer.id]?.rclone?.sync?.localPath].compactMap { $0 })
        }
        return WhenDone.verdict(busy, scope: scope) != .finished
    }

    /// Yenilemenin sonunda: onaydan önce sorulan bağlama noktaları (dosya açık tutan aktarımların yerel diskleri).
    func updateUnmountWatch() {
        guard let unmountApproval else { return }
        var points: Set<String> = []
        for transfer in transfers where Self.holdsFilesOpen.contains(transfer.status) {
            let paths = [transfer.directory?.path, transfer.localPath?.path, records[transfer.id]?.rclone?.sync?.localPath].compactMap { $0 }
            for path in paths {
                guard let mount = DiskVolumes.mount(containing: path, in: diskMounts), mount.isLocal, mount.path != "/" else { continue }
                points.insert(mount.path)
            }
        }
        unmountApproval.watch(points, reason: settings.t(.unmountRefusedReason))
    }

    /// Disk çıkarılmak üzere: o diskteki aktarımlar hemen duraklatılır ve bekler.
    func volumeWillUnmount(_ path: String) {
        ejectingVolumes[DiskVolumes.kernelPath(path)] = clock()
        appLog.info(.volume, "A disk is about to be ejected; its transfers wait for it", detail: path)
        Task { await refresh() }
    }

    /// Disk takıldı ya da çıkarıldı: hemen yenilenir.
    func volumeDidChange(_ path: String) {
        ejectingVolumes[DiskVolumes.kernelPath(path)] = nil
        Task { await refresh() }
    }

    // MARK: Başka klasöre indirme

    /// "Başka Klasöre İndir…": diski gelmeyecek bekleyen aktarım seçilen klasörde (baştan) sürer. Eski diskteki yarım veriye
    /// dokunulmaz. Torrentte seçilen klasörde aynı adlı bir öğe varsa üzerine yazılmaz, başka bir klasör istenir.
    func canDownloadElsewhere(_ transfer: Transfer) -> Bool {
        // Madde 111: sırada bekleyen ya da duraklatılan bağlantı ve sunucu indirmesi de, henüz veri gelmemişse (eski klasörde
        // yarım veri kalmasın; torrentlerde Veriyi Taşı… vardır). Sürükleme aktarımları (madde 457) taşınmaz.
        // Kaynağının diskini bekleyen yükleme (madde 67) başka klasöre indirilmez.
        let movable = (transfer.status == .waitingForDisk && transfer.direction == .download)
            || ((transfer.status == .queued || transfer.status == .paused) && transfer.direction == .download
                && transfer.engine != .transmission && transfer.completedBytes == 0 && (records[transfer.id]?.completedBytes ?? 0) == 0
                && !filePromiseTransfers.contains(transfer.id))
            // Madde 421: FAT32'ye sığmadığı için durdurulan torrent saklanan .torrent dosyasıyla yeniden eklenir.
            || hasKeptTooLargeTorrent(transfer)
        // Klasör eşitlemesinin çalışması (madde 99) çiftin klasörüne bağlıdır: başka klasöre taşınmaz, kaldırılır.
        return movable && records[transfer.id]?.nameCheck == nil && records[transfer.id]?.rclone?.sync == nil
            && !movingTransfers.contains(transfer.id)
            // Madde 523: verisi taşınmayı bekleyen torrent baştan indirilmez (verisi tamdır; yer açılınca taşınır).
            && !(records[transfer.id].map { isInMove($0) } ?? false)
            // Bir Metalink bağlantısının dosyası (madde 470, 482) adresle yeniden eklenemez: aria2 belgeyi kendisi açardı.
            && !(transfer.engine == .aria2 && (RemoteMetalink.isMetalinkURL(records[transfer.id]?.source ?? "")
                                               || records[transfer.id]?.fromMetalink == true))
    }

    func requestDownloadElsewhere(_ id: TransferID, to folder: URL) {
        Task { await downloadElsewhere(id, to: folder) }
    }

    /// - Returns: Taşındı mı (testler için).
    @discardableResult
    func downloadElsewhere(_ id: TransferID, to folder: URL) async -> Bool {
        guard let transfer = transfer(id), canDownloadElsewhere(transfer), let record = records[id] else { return false }
        refreshDiskMounts()
        guard !isOnMissingDisk(folder) else {
            alert = AlertItem(title: settings.t(.errorTitle), message: settings.t(.downloadElsewhereMissingMessage))
            return false
        }
        let name = OpenSafety.visibleName(record.name)
        // Madde 111: kullanıcının duraklattığı indirme yeni klasörde de duraklatılmış kalır.
        let staysPaused = transfer.status == .paused
        do {
            switch id.engine {
            case .aria2:
                guard let oldClient = await aria2.client, let source = record.source else { return false }
                try? await oldClient.remove(id.native)
                // Madde 507: yeni klasörün kum havuzu izni eklemeden önce istenir. Önceden bağlantı duraklatılmış eklenip
                // sonra aria2 izin için yeniden başlatılıyordu; durdurmadan önceki `saveSession` yük altında zaman aşımına
                // uğrayınca yeni aria2 GID'i bilmiyor, `unpause` "GID … is not found" diyordu. Eski kayıt bu arada
                // kaldırılmış sayılır: motorda yok diye denetlenmez, sıradaysa motoru meşgul göstermez.
                removedTransfers.insert(id)
                var folderReady = true
                if !staysPaused { folderReady = await prepareFolderAccess(folder, for: .aria2) }
                let gid: String
                let client: Aria2Client
                do {
                    guard let current = await aria2.client else { throw EngineError.notFound(.aria2) }
                    client = current
                    // Beklenen özet (madde 69) yeni klasörde de denetlenir.
                    gid = try await client.addURIs([source], directory: folder, paused: true, checksum: record.expectedChecksum,
                                                   output: portableAria2Output(for: source, in: folder,
                                                                               serverName: await serverFileNames(for: [(source, folder)], referer: record.referer)[source]),
                                                   referer: record.referer)
                } catch {
                    removedTransfers.remove(id)
                    throw error
                }
                var moved = record
                moved.id = TransferID(engine: .aria2, native: gid)
                moved.directory = folder.path
                moved.localPath = nil
                moved.volume = nil
                moved.completedBytes = 0
                moved.status = .paused
                moved.diskWait = nil
                // Zaman çizelgesi (madde 107) yeni kimlikte sürer.
                moved.noteEvent(.restarted)
                removedTransfers.insert(id)
                records[id] = nil
                if selection.remove(id) != nil { selection.insert(moved.id) }
                rekeySchedules(from: id, to: moved.id)
                rekeyHistory(from: id, to: moved.id)
                insertRecord(moved)
                if !staysPaused {
                    if folderReady, !waitsForFolderAccess(moved) {
                        // Ekleme ile sürdürme arasında yeniden başlatma yoktur; istemci yine de en yenisidir (madde 69).
                        try await (await aria2.client ?? client).unpause(gid)
                        records[moved.id]?.status = .queued
                    } else {
                        // Motor meşgul: indirme duraklatılmış kalır, motor boşalınca `reconcileSandboxGrants` sürdürür.
                        records[moved.id]?.note = .waitingForFolderAccess
                    }
                }
            case .transmission where hasKeptTooLargeTorrent(transfer):
                // Madde 421: torrent Transmission'da yok; saklanan .torrent dosyasıyla seçilen klasöre yeniden eklenir. Ad,
                // FAT32 ve klasör izni denetimleri eklemenin kendisindedir; sığmazsa yine durdurulur ve söylenir.
                guard try await readdKeptTooLargeTorrent(id, to: folder) else { return false }
            case .transmission:
                guard let client = await transmission.client,
                      let torrent = try await client.torrents(fields: ["hashString", "files"], hashes: [id.native]).first else { return false }
                let paths = TransmissionMapper.detail(from: torrent).files.map(\.path)
                if let conflict = TorrentNames.conflict(paths: paths, in: folder, reserved: torrentNamesInUse(in: [folder], except: id)) {
                    alert = AlertItem(title: settings.t(.downloadElsewhereConflictTitle),
                                      message: settings.t(.downloadElsewhereConflictMessage, OpenSafety.visibleName(conflict.name)))
                    return false
                }
                guard await prepareFolderAccess(folder, for: .transmission), let client = await transmission.client else {
                    alert = AlertItem(title: settings.t(.moveDataTitle), message: settings.t(.moveDataWaitingForAccess))
                    return false
                }
                try await client.setLocation([id.native], to: folder)
                records[id]?.directory = folder.path
                records[id]?.finalDirectory = nil
                // Madde 523: yarıda kalmış bir taşımanın hedefi artık bu torrentin değildir (oradaki yarıya dokunulmaz).
                records[id]?.moveTarget = nil
                records[id]?.volume = nil
                records[id]?.diskWait = nil
                records[id]?.status = .checking
                records[id]?.noteEvent(.restarted)
                try await client.verify([id.native])
                try await client.start([id.native])
            case .rclone:
                guard var spec = record.rclone else { return false }
                // Madde 111: bu klasöre inecek başka bitmemiş indirmelerin adları da kullanılmaz (biri ötekinin üzerine yazmasın).
                let reserved = unfinishedDownloadNames(in: folder, except: id)
                let target = UniqueName.available(for: record.localPath.map { ($0 as NSString).lastPathComponent } ?? record.name, in: folder,
                                                  excluding: reserved)
                if spec.isDirectory {
                    spec.dstFs = target.path
                } else {
                    spec.dstFs = target.deletingLastPathComponent().path
                    spec.dstRemote = target.lastPathComponent
                }
                spec.jobID = nil
                records[id]?.rclone = spec
                records[id]?.directory = folder.path
                records[id]?.localPath = target.path
                records[id]?.volume = nil
                records[id]?.diskWait = nil
                records[id]?.completedBytes = 0
                records[id]?.status = staysPaused ? .paused : .queued
                records[id]?.noteEvent(.restarted)
            }
            recordsDirty = true
            saveRecords(force: true)
            appLog.info(id.engine == .transmission ? .torrent : .transfer, "Transfer moved to another folder before finishing: \(id.engine.rawValue)",
                        detail: "id: \(id.description)\nname: \(record.name)\nfolder: \(folder.path)")
            showToast(settings.t(.toastDownloadElsewhere, name), systemImage: "folder")
            await refresh()
            return true
        } catch {
            showToast(settings.engineError(error), systemImage: "exclamationmark.triangle")
            return false
        }
    }
}
