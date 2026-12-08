// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// MARK: - "Bitince" kararları (madde 80 ve 101; Copiator 3777f23 ve e5b8c09)

/// Bir kapsamdaki bütün işler bitti mi: "bitince diski çıkar" (madde 80) bir diskin birimlerine, "bitince Mac'i uyut"
/// (madde 101) bütün Mac'e sorar. Tek değerlendirici ikisinde de aynı işleri sayar; kapsam ve yok sayılan iş türleri
/// değişir. Yalnızca metin ve bağlama tablosu: hiçbir birime dokunulmaz.
public enum WhenDone {
    /// Kapsamı meşgul tutan iş.
    public enum Work: String, CaseIterable, Sendable {
        /// Veri taşıyan, sırasını bekleyen, denetlenen ya da torrent bilgisi alınan aktarım (indirme ve yükleme).
        case transfer
        /// Kullanıcının duraklattığı, bitmemiş aktarım.
        case paused
        /// Gönderen torrent.
        case seeding
        /// Diski bekleyen aktarım (madde 67).
        case diskWait
        /// Klasör eşitlemesinin çalışması (madde 31).
        case sync
        /// Bitince doğrulama ya da sağlama denetimi (madde 24, 69).
        case checksum
        /// Karantina, veri taşıma gibi bitiş işleri.
        case finishing
        /// Bağlı bir Finder birimi (madde 44).
        case volume
        /// Önbelleğinden yüklenmeyi bekleyen dosyaları olan Finder birimi.
        case volumeUploads
        /// Arhivar'a verilen "Buraya Çıkar" (madde 493): Arhivar ya da alt süreci arşivin diskinde dosya açık tuttukça.
        case extraction
    }

    /// Bir iş: türü, okuduğu ya da yazdığı yerel yollar ve beklediği diskin UUID'si.
    public struct Activity: Equatable, Sendable {
        public var work: Work
        public var paths: [String]
        public var volumeUUID: String?

        public init(_ work: Work, paths: [String], volumeUUID: String? = nil) {
            self.work = work
            self.paths = paths
            self.volumeUUID = volumeUUID
        }
    }

    /// Değerlendirmenin kapsamı.
    public enum Scope: Sendable {
        /// Bütün Mac (madde 101).
        case everything
        /// Bir diskin bütün birimleri (madde 80): bağlama noktaları, UUID'leri ve bu yenilemenin bağlama tablosu. Bir yol,
        /// onu içeren en uzun bağlama noktası bu birimlerden biriyse diskin üstündedir.
        case disk(mountPaths: [String], uuids: [String], mounts: [MountEntry])
    }

    public enum Verdict: Equatable, Sendable {
        case finished
        case busy(Work)
    }

    /// Uyutmada yok sayılanlar: duraklatılan aktarımlar ve boştaki Finder birimleri hiç bitmeyebilir; gönderen torrentler
    /// yalnızca kullanıcı seçtiyse.
    public static func sleepIgnored(allowSeeding: Bool) -> Set<Work> {
        allowSeeding ? [.paused, .volume, .seeding] : [.paused, .volume]
    }

    /// Kapsamdaki işlerden yok sayılmayan ilki; yoksa `finished`.
    public static func verdict(_ activities: [Activity], scope: Scope, ignoring: Set<Work> = []) -> Verdict {
        for activity in activities where !ignoring.contains(activity.work) {
            switch scope {
            case .everything:
                return .busy(activity.work)
            case .disk(let mountPaths, let uuids, let mounts):
                if isOnDisk(activity, mountPaths: mountPaths, uuids: uuids, mounts: mounts) { return .busy(activity.work) }
            }
        }
        return .finished
    }

    static func isOnDisk(_ activity: Activity, mountPaths: [String], uuids: [String], mounts: [MountEntry]) -> Bool {
        if let uuid = activity.volumeUUID, uuids.contains(where: { $0.caseInsensitiveCompare(uuid) == .orderedSame }) { return true }
        let points = Set(mountPaths.map(DiskVolumes.kernelPath))
        return activity.paths.contains { path in
            if let mount = DiskVolumes.mount(containing: path, in: mounts) { return points.contains(DiskVolumes.kernelPath(mount.path)) }
            // Bağlama tablosu boşsa yalnızca yol karşılaştırılır.
            let key = DiskVolumes.kernelPath(path)
            return points.contains { key == $0 || key.hasPrefix($0 + "/") }
        }
    }
}

/// "Bitince" tetiği: kapsamda iş görüldükten sonra hepsi bitince bir kez ateşler. Hiç iş görülmeden (ör. seçim boşta
/// açıldı) ateşlemez; yeni iş başlayınca yeniden kurulur.
public struct WhenDoneTrigger: Equatable, Sendable {
    public private(set) var sawWork = false

    public init() {}

    /// - Returns: true: iş vardı ve şimdi bitti (bir kez).
    public mutating func update(finished: Bool) -> Bool {
        guard finished else {
            sawWork = true
            return false
        }
        defer { sawWork = false }
        return sawWork
    }
}

// MARK: - Bitince diski çıkar (madde 80)

/// Bir birimin çıkarılabilirliği (`DiskProbing.ejectInfo`).
public struct VolumeEjectInfo: Equatable, Sendable {
    /// Birimin bütün diskinin BSD adı ("disk4"); aynı diskteki birimler aynı adı taşır.
    public var wholeDisk: String?
    /// Çıkarılabilen (çıkarılabilir ya da sökülebilir ortam ya da harici disk) ve kök dosya sistemi değil.
    public var isEjectable: Bool
    /// Madde 493: fiziksel diskin BSD adı (APFS'te kabın değil, kabı taşıyan bölümün diski: "disk4s2" → "disk4"). Aynı
    /// fiziksel diskin başka bölümlerindeki birimler de onunla birlikte çıkarılır. Bilinmiyorsa nil (`wholeDisk` geçer).
    public var physicalDisk: String?

    public init(wholeDisk: String?, isEjectable: Bool, physicalDisk: String? = nil) {
        self.wholeDisk = wholeDisk
        self.isEjectable = isEjectable
        self.physicalDisk = physicalDisk
    }

    /// Birlikte çıkarılan birimlerin ortak anahtarı: fiziksel disk, bilinmiyorsa bütün disk.
    public var ejectKey: String? { physicalDisk ?? wholeDisk }
}

public extension DiskProbing {
    /// Bilinmiyorsa nil: disk hiç çıkarılmaz.
    func ejectInfo(ofVolumeAt mountPath: String) -> VolumeEjectInfo? { nil }
    /// Madde 211: birimin diskinin göründüğü (takıldığı) an; bilinmiyorsa nil.
    func appearanceTime(ofVolumeAt mountPath: String) -> Date? { nil }
}

public enum DiskEject {
    /// Çıkarılacak disk: fiziksel diskin (bilinmiyorsa bütün diskin) adı ve o diskin şu an bağlı her birimi (madde 493:
    /// başka bölümlerdekiler ve başka APFS kaplarındakiler de).
    public struct Disk: Equatable, Sendable {
        public var wholeDisk: String
        public var volumes: [DiskVolume]
    }

    public enum Refusal: Error, Equatable, Sendable {
        /// Birim bağlı değil.
        case notMounted
        /// Başlangıç diski, dahili ya da çıkarılamayan disk (ya da aynı diskte böyle bir birim var).
        case notEjectable
        /// Diskin kimliği okunamadı.
        case unknown
    }

    /// Birimin diski ve diskin her birimi. Başlangıç diski, sistem birimleri, Descarcator'ın kendi Finder birimleri, ağ
    /// birimleri ve dahili diskler hiçbir zaman çıkarılmaz; aynı diskte böyle bir birim varsa disk de çıkarılmaz.
    public static func disk(of volume: DiskVolume, mounts: [MountEntry], probe: any DiskProbing) -> Result<Disk, Refusal> {
        guard let entry = mounts.first(where: { DiskVolumes.kernelPath($0.path) == DiskVolumes.kernelPath(volume.mountPath) }),
              DiskVolumes.isMounted(volume, mounts: mounts, probe: probe) else { return .failure(.notMounted) }
        guard entry.isLocal, DiskVolumes.isRemovableDestination(entry) else { return .failure(.notEjectable) }
        guard let info = probe.ejectInfo(ofVolumeAt: entry.path), let whole = info.ejectKey else { return .failure(.unknown) }
        guard info.isEjectable else { return .failure(.notEjectable) }
        var volumes: [DiskVolume] = []
        for mount in mounts where mount.isLocal {
            guard probe.ejectInfo(ofVolumeAt: mount.path)?.ejectKey == whole else { continue }
            // Başlangıç diskinin ya da dahili bir diskin birimi: disk çıkarılmaz.
            guard DiskVolumes.isRemovableDestination(mount), probe.ejectInfo(ofVolumeAt: mount.path)?.isEjectable == true else {
                return .failure(.notEjectable)
            }
            let identity = probe.identity(ofVolumeAt: mount.path)
            let name = identity.name.flatMap { $0.isEmpty ? nil : $0 } ?? (mount.path as NSString).lastPathComponent
            volumes.append(DiskVolume(mountPath: MountPaths.key(mount.path), name: name, uuid: identity.uuid))
        }
        return volumes.isEmpty ? .failure(.unknown) : .success(Disk(wholeDisk: whole, volumes: volumes))
    }
}

// MARK: - Bitince Mac'i uyut (madde 101)

public enum MacSleep {
    /// `pmset sleepnow`: yönetici izni gerektirmez; ana iş parçacığının dışında çalışır. Uyku engeli (`SleepGuard`) bu
    /// isteği engellemez: yalnızca boşta uykuyu erteler.
    public static func sleepNow() async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
                process.arguments = ["sleepnow"]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    process.waitUntilExit()
                    continuation.resume(returning: process.terminationStatus == 0)
                } catch {
                    continuation.resume(returning: false)
                }
            }
        }
    }
}

// MARK: - Bitince Mac'i kapat ya da uygulamadan çık (madde 516)

/// Tek seferlik "aktarımlar bitince" işlemi: Mac'i uyut (madde 101), Mac'i kapat ya da Descarcator'dan çık (madde 516).
public enum WhenDoneAction: String, CaseIterable, Sendable {
    case sleep
    case shutDown
    case quit
}

public enum MacShutDown {
    /// loginwindow'a "kapat" Apple olayını (`kAEShutDown`) gönderir: yönetici izni gerektirmez, öbür uygulamalar
    /// kaydedilmemiş belgeleri için kapanışı durdurabilir. macOS ilk kullanımda Otomasyon iznini sorabilir
    /// (`NSAppleEventsUsageDescription`); izin verilmezse false döner. Ana iş parçacığının dışında çalışır.
    public static func shutDownNow() async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.loginwindow")
                let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: shutDownEventID,
                                                   targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID),
                                                   transactionID: AETransactionID(kAnyTransactionID))
                do {
                    _ = try event.sendEvent(options: [.noReply], timeout: 10)
                    continuation.resume(returning: true)
                } catch {
                    continuation.resume(returning: false)
                }
            }
        }
    }

    /// `kAEShutDown` ('shut').
    static let shutDownEventID: AEEventID = 0x7368_7574
}

// MARK: - Arhivar'ın çıkarması (madde 493)

/// Başka bir uygulamanın açık dosyaları (`proc_pidinfo`, aynı kullanıcının süreçleri; yönetici izni gerekmez). Arhivar
/// "Buraya Çıkar"ı kendi sürecinde ya da bir alt süreçte yapar: ikisinin de açık dosyalarına bakılır.
public enum OpenFiles {
    /// Sürecin ve doğrudan alt süreçlerinin açık dosyalarının yolları (okunamayan süreç atlanır).
    public static func paths(ofProcessAndChildren pid: pid_t) -> [String] {
        var pids = [pid]
        let childCount = proc_listchildpids(pid, nil, 0)
        if childCount > 0 {
            var children = [pid_t](repeating: 0, count: Int(childCount) + 8)
            let got = children.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
            if got > 0 { pids += children.prefix(Int(got)).filter { $0 > 0 } }
        }
        return pids.flatMap(paths(of:))
    }

    static func paths(of pid: pid_t) -> [String] {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 16)
        let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard got > 0 else { return [] }
        var result: [String] = []
        for fd in fds.prefix(Int(got) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { continue }
            let path = withUnsafeBytes(of: &info.pvip.vip_path) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            if !path.isEmpty { result.append(path) }
        }
        return result
    }
}
