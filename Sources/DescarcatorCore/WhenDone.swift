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

    public init(wholeDisk: String?, isEjectable: Bool) {
        self.wholeDisk = wholeDisk
        self.isEjectable = isEjectable
    }
}

public extension DiskProbing {
    /// Bilinmiyorsa nil: disk hiç çıkarılmaz.
    func ejectInfo(ofVolumeAt mountPath: String) -> VolumeEjectInfo? { nil }
}

public enum DiskEject {
    /// Çıkarılacak disk: bütün diskin adı ve o diskin şu an bağlı her birimi.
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
        guard let info = probe.ejectInfo(ofVolumeAt: entry.path), let whole = info.wholeDisk else { return .failure(.unknown) }
        guard info.isEjectable else { return .failure(.notEjectable) }
        var volumes: [DiskVolume] = []
        for mount in mounts where mount.isLocal {
            guard probe.ejectInfo(ofVolumeAt: mount.path)?.wholeDisk == whole else { continue }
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
