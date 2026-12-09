// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import DescarcatorShared
import DiskArbitration
import IOKit
import Foundation

// MARK: - Boş alan (madde 67; Copiator'daki gibi)

/// Bir birimin boş ve toplam alanı (bayt).
public struct DiskCapacity: Equatable, Sendable {
    public var available: Int64
    public var total: Int64?

    public init(available: Int64, total: Int64? = nil) {
        self.available = available
        self.total = total
    }
}

/// İndirmeden önce ve indirme sürerken boş alan denetimi.
public enum DiskSpace {
    /// Sistemin ve öbür uygulamaların çalışması için bırakılan en büyük pay (1 GiB).
    public static let maxReserve: Int64 = 1 << 30

    /// Hedef birimde bırakılan pay: en çok 1 GiB, ama birimin %2'sinden fazla değil (Copiator'daki kural). Başlangıç diski
    /// ve büyük diskler tam payı alır (51 GB'tan büyükler); 16 GB'lık bir USB bellekte pay 320 MB'tır, bellek yalnızca
    /// pay yüzünden kullanılamaz hâle gelmez. Boyutu bilinmeyen birim tam payı alır.
    public static func reserve(forVolumeCapacity capacity: Int64?) -> Int64 {
        guard let capacity, capacity > 0 else { return maxReserve }
        return min(maxReserve, capacity / 50)
    }

    /// Kalan boyutu bilinmeyen indirmede (sunucu boyut bildirmedi, magnet bilgisi gelmedi) boş alanın inebileceği en alt
    /// sınır: payın yarısı.
    public static func floor(forVolumeCapacity capacity: Int64?) -> Int64 { reserve(forVolumeCapacity: capacity) / 2 }

    /// `needed` bayt, payı bozmadan sığar mı.
    public static func hasRoom(needed: Int64, available: Int64, reserve: Int64) -> Bool {
        needed <= max(0, available.saturatingAdding(-reserve))
    }

    /// Bağlama noktasındaki birimin boş alanı. "Önemli kullanım" için ayrılabilen alan önce okunur; 0 ya da yoksa
    /// `volumeAvailableCapacity` (doğrulandı, macOS 27.0.1: bağlı bir APFS disk görüntüsünde önemli kullanım değeri 0'dır).
    public static func capacity(atMountPath path: String) -> DiskCapacity? {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                             .volumeAvailableCapacityKey, .volumeTotalCapacityKey]) else { return nil }
        let total = values.volumeTotalCapacity.map(Int64.init)
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            return DiskCapacity(available: important, total: total)
        }
        guard let available = values.volumeAvailableCapacity else { return nil }
        return DiskCapacity(available: Int64(available), total: total)
    }
}

// MARK: - Hedef birim

/// İndirmenin klasörünün bulunduğu, çıkarılabilen birim. Adı aynı iki disk karışmasın diye birimin UUID'si de saklanır
/// (yerel birimlerde); bağlama noktası değişirse (aynı adlı başka bir disk takılıyken "Ad 1") bekleyen aktarım diskini
/// UUID'siyle bulur ve yeni yolda sürer (madde 73, `DiskVolumes.moved`).
public struct DiskVolume: Codable, Hashable, Sendable {
    /// Bağlama noktası (`/Volumes/USB`).
    public var mountPath: String
    /// Birimin adı (Finder'daki ad; yalnızca gösterilir ve günlüğün ayrıntısına yazılır).
    public var name: String
    /// `volumeUUIDString`; ağ birimlerinde ve eski kayıtlarda nil.
    public var uuid: String?

    public init(mountPath: String, name: String, uuid: String? = nil) {
        self.mountPath = mountPath
        self.name = name
        self.uuid = uuid
    }

    private enum CodingKeys: String, CodingKey { case mountPath, name, uuid }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mountPath = try container.decode(String.self, forKey: .mountPath)
        name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? (mountPath as NSString).lastPathComponent
        uuid = (try? container.decodeIfPresent(String.self, forKey: .uuid)).flatMap { $0?.isEmpty == false ? $0 : nil }
    }
}

/// Birimlerin bilgisi (testler sahtesini verir: bağlama tablosu, UUID ve boş alan).
public protocol DiskProbing: Sendable {
    /// Bağlama tablosu (`getfsstat(MNT_NOWAIT)`; ölü bir ağ bağlamasında da beklemez).
    func mounts() -> [MountEntry]
    /// Yerel bir birimin UUID'si ve adı (yalnızca yerel bağlamalarda sorulur).
    func identity(ofVolumeAt mountPath: String) -> (uuid: String?, name: String?)
    /// Yerel bir birimin boş alanı.
    func capacity(ofVolumeAt mountPath: String) -> DiskCapacity?
    /// Yerel bir birimin bütün diski ve çıkarılabilirliği (madde 80; bilinmiyorsa nil: disk çıkarılmaz).
    func ejectInfo(ofVolumeAt mountPath: String) -> VolumeEjectInfo?
}

/// Gerçek birimler.
public struct SystemDiskProbe: DiskProbing {
    public init() {}

    public func mounts() -> [MountEntry] { MountTable.entries() }

    public func identity(ofVolumeAt mountPath: String) -> (uuid: String?, name: String?) {
        let values = try? URL(fileURLWithPath: mountPath, isDirectory: true).resourceValues(forKeys: [.volumeUUIDStringKey, .volumeNameKey])
        return (values?.volumeUUIDString, values?.volumeName)
    }

    public func capacity(ofVolumeAt mountPath: String) -> DiskCapacity? { DiskSpace.capacity(atMountPath: mountPath) }

    /// Copiator'ın kuralı (`DiskEject.isEjectable`): kök dosya sistemi değil ve çıkarılabilir ya da sökülebilir ortam ya da
    /// harici disk. Bütün disk DiskArbitration'dan okunur (APFS'te kabın diski).
    public func ejectInfo(ofVolumeAt mountPath: String) -> VolumeEjectInfo? {
        let url = URL(fileURLWithPath: mountPath, isDirectory: true)
        guard let values = try? url.resourceValues(forKeys: [.volumeIsRootFileSystemKey, .volumeIsEjectableKey,
                                                             .volumeIsRemovableKey, .volumeIsInternalKey]) else { return nil }
        let ejectable = values.volumeIsRootFileSystem != true
            && (values.volumeIsEjectable == true || values.volumeIsRemovable == true || values.volumeIsInternal == false)
        var whole: String?
        var physical: String?
        if let session = DASessionCreate(kCFAllocatorDefault),
           let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL) {
            if let wholeDisk = DADiskCopyWholeDisk(disk), let name = DADiskGetBSDName(wholeDisk) { whole = String(cString: name) }
            physical = Self.physicalDisk(of: disk)
        }
        return VolumeEjectInfo(wholeDisk: whole, isEjectable: ejectable, physicalDisk: physical)
    }

    /// Madde 211: DiskArbitration'ın `DAAppearanceTime` değeri (diskin göründüğü an, `CFAbsoluteTime`).
    public func appearanceTime(ofVolumeAt mountPath: String) -> Date? {
        let url = URL(fileURLWithPath: mountPath, isDirectory: true)
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
              let description = DADiskCopyDescription(disk) as? [String: Any],
              let time = description["DAAppearanceTime"] as? Double else { return nil }
        return Date(timeIntervalSinceReferenceDate: time)
    }

    /// Madde 493: birimin ortamından IOKit hizmet düzleminde yukarı çıkılır; en üstteki bütün ortam ("Whole") fiziksel
    /// disktir (APFS'te kabın sentezlenmiş diskinin de üstündeki, kabı taşıyan bölümün diski).
    static func physicalDisk(of disk: DADisk) -> String? {
        let media = DADiskCopyIOMedia(disk)
        guard media != 0 else { return nil }
        var entry = media
        var found: String?
        for _ in 0..<64 {
            if IOObjectConformsTo(entry, "IOMedia") != 0,
               (IORegistryEntryCreateCFProperty(entry, "Whole" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool) == true,
               let name = IORegistryEntryCreateCFProperty(entry, "BSD Name" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String {
                found = name
            }
            var parent: io_registry_entry_t = 0
            let status = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent)
            IOObjectRelease(entry)
            guard status == KERN_SUCCESS, parent != 0 else { return found }
            entry = parent
        }
        IOObjectRelease(entry)
        return found
    }
}

/// Klasörlerin birimleri. Yollar dosya sistemine sorulmadan, bağlama tablosundaki bağlama noktalarıyla karşılaştırılır:
/// takılı olmayan bir diskin klasörüne ya da yanıt vermeyen bir ağ birimine dokunulmaz.
public enum DiskVolumes {
    /// Klasörün bulunduğu bağlama.
    public struct Location: Equatable, Sendable {
        public var mount: MountEntry
        /// Çıkarılabilen bir disk (başlangıç diski değil); yoksa nil.
        public var volume: DiskVolume?
    }

    /// Çekirdeğin yazdığı biçimde yol: `/tmp`, `/var` ve `/etc` `/private` altındadır; "." ve ".." çözülür. Yalnızca metin
    /// işlenir, dosya sistemine sorulmaz (`standardizingPath` "/private"ı silmek için `stat` yapar: yanıt vermeyen bir ağ
    /// biriminde askıda kalırdı).
    public static func kernelPath(_ path: String) -> String {
        var parts: [Substring] = []
        for component in path.split(separator: "/") {
            if component == "." { continue }
            if component == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(component)
        }
        if let first = parts.first, ["tmp", "var", "etc"].contains(first) { parts.insert("private", at: 0) }
        return MountPaths.key("/" + parts.joined(separator: "/"))
    }

    /// Yolu içeren bağlama (en uzun bağlama noktası).
    public static func mount(containing path: String, in mounts: [MountEntry]) -> MountEntry? {
        let key = kernelPath(path)
        // Madde 530: her bağlama noktasının çekirdek yolu bir kez hesaplanır; eşit uzunlukta ilk bağlama kalır.
        var best: (entry: MountEntry, length: Int)?
        for entry in mounts {
            let point = kernelPath(entry.path)
            guard point == "/" || key == point || key.hasPrefix(point + "/") else { continue }
            let length = point.count
            if best.map({ length > $0.length }) ?? true { best = (entry, length) }
        }
        return best?.entry
    }

    /// Takılıp çıkarılabilen hedef disk mi: başlangıç diski (`/` ve `/System/Volumes/…`), Descarcator'ın kendi Finder
    /// birimleri (rclone'un yerel NFS sunucusu) ve sanal dosya sistemleri değil.
    public static func isRemovableDestination(_ entry: MountEntry) -> Bool {
        let point = kernelPath(entry.path)
        guard point != "/", !point.hasPrefix("/System/Volumes/"), point != "/System/Volumes", !entry.isLocalNFS else { return false }
        return !["devfs", "autofs", "nullfs", "lifs"].contains(entry.type)
    }

    /// Klasörün birimi. - Returns: nil: bağlama tablosu boş (okunamadı).
    public static func locate(_ folder: String, mounts: [MountEntry], probe: any DiskProbing) -> Location? {
        guard let mount = mount(containing: folder, in: mounts) else { return nil }
        return locate(on: mount, probe: probe)
    }

    /// Bağlaması bilinen klasörün birimi (madde 530: `AppModel` klasörün bağlamasını bağlama tablosu başına bir kez arar).
    public static func locate(on mount: MountEntry, probe: any DiskProbing) -> Location {
        guard isRemovableDestination(mount) else { return Location(mount: mount, volume: nil) }
        let identity = mount.isLocal ? probe.identity(ofVolumeAt: mount.path) : (uuid: nil, name: nil)
        let name = identity.name.flatMap { $0.isEmpty ? nil : $0 } ?? (mount.path as NSString).lastPathComponent
        return Location(mount: mount, volume: DiskVolume(mountPath: MountPaths.key(mount.path), name: name, uuid: identity.uuid))
    }

    /// Madde 67'den önce yazılmış kayıtlarda birim bilinmez: `/Volumes/<ad>/…` altındaki bir klasörün diski takılı değilse
    /// birim yoldan çıkarılır (UUID'siz).
    public static func inferredVolume(for folder: String, mounts: [MountEntry]) -> DiskVolume? {
        let components = (kernelPath(folder) as NSString).pathComponents
        guard components.count >= 3, components[0] == "/", components[1] == "Volumes" else { return nil }
        let point = "/Volumes/" + components[2]
        guard !mounts.contains(where: { kernelPath($0.path) == point }) else { return nil }
        return DiskVolume(mountPath: point, name: components[2])
    }

    /// UUID'si verilen yerel, çıkarılabilen birimin bağlaması (madde 99): önce kaydedildiği yerde, sonra başka bir bağlama
    /// noktasında aranır (aynı adlı başka bir disk takılıyken "Ad 1"). Yalnızca yerel bağlamaların UUID'si sorulur.
    public static func mount(ofVolume uuid: String, preferring path: String?, mounts: [MountEntry], probe: any DiskProbing) -> MountEntry? {
        let preferred = path.map(kernelPath)
        let candidates = mounts.filter { $0.isLocal && isRemovableDestination($0) }
            .sorted { (kernelPath($0.path) == preferred ? 0 : 1) < (kernelPath($1.path) == preferred ? 0 : 1) }
        return candidates.first { probe.identity(ofVolumeAt: $0.path).uuid?.caseInsensitiveCompare(uuid) == .orderedSame }
    }

    /// UUID'si bilinen birim kaydedildiği yerde değil, başka bir bağlama noktasında takılı mı (madde 73: aynı adlı başka
    /// bir disk takılıyken macOS onu "/Volumes/Ad 1" diye bağlar). - Returns: Yeni noktası (ve Finder'daki adı) ile birim;
    /// kaydedildiği yerde ya da hiç takılı değilse nil. Kaydedildiği yerde aynı adla takılı başka bir disk o değildir.
    public static func moved(_ volume: DiskVolume, mounts: [MountEntry], probe: any DiskProbing) -> DiskVolume? {
        guard let uuid = volume.uuid, let entry = mount(ofVolume: uuid, preferring: volume.mountPath, mounts: mounts, probe: probe),
              kernelPath(entry.path) != kernelPath(volume.mountPath) else { return nil }
        var found = volume
        found.mountPath = MountPaths.key(entry.path)
        if let name = probe.identity(ofVolumeAt: entry.path).name, !name.isEmpty { found.name = name }
        return found
    }

    /// Yol `mountPath` bağlama noktasından yenisine taşınır (madde 73, madde 99); yol o noktada ya da altında değilse nil.
    /// Yalnızca metin işlenir. Noktadan sonraki bölüm kendi yazımını korur ("İndirilenler" NFC kalır); yol "." ya da ".."
    /// taşıyorsa çekirdeğin biçimi kullanılır.
    public static func rebase(_ path: String, from mountPath: String, to newMountPath: String) -> String? {
        let point = kernelPath(mountPath)
        let key = kernelPath(path)
        guard key == point || key.hasPrefix(point + "/") else { return nil }
        let count = point.split(separator: "/").count
        let raw = path.split(separator: "/")
        let rest: [Substring]
        if !raw.contains("."), !raw.contains(".."), raw.count >= count, kernelPath("/" + raw.prefix(count).joined(separator: "/")) == point {
            rest = Array(raw.dropFirst(count))
        } else {
            rest = Array(key.split(separator: "/").dropFirst(count))
        }
        var base = newMountPath
        while base.count > 1, base.hasSuffix("/") { base.removeLast() }
        return rest.isEmpty ? base : base + "/" + rest.joined(separator: "/")
    }

    /// Biten bir öğenin yolu, kaydedildiği diskin şu anki yerine göre (madde 330).
    public enum ItemPlace: Equatable, Sendable {
        /// Yol olduğu gibi kullanılır: birim ya da UUID'si bilinmiyor, yol birimin içinde değil, bağlama tablosu okunamadı ya
        /// da disk kaydedildiği yerde takılı (oradaki birimin UUID'si okunamıyorsa da: madde 67'nin kuralı).
        case unchanged
        /// Disk (UUID'si) başka bir bağlama noktasında takılı ("USB 1"): öğenin oradaki yolu.
        case moved(String)
        /// Disk hiçbir yerde takılı değil; eski yolda aynı adla takılı başka bir disk olabilir: öğe yok sayılır.
        case diskMissing
    }

    /// Biten indirmenin ya da geçmiş kaydının öğesi şimdi nerede (madde 330): kayıttaki yol değişmez, yalnızca açılırken,
    /// gösterilirken, önizlenirken ya da sürüklenirken diskin şu anki yerine taşınır. Eski yolda aynı adla takılı başka bir
    /// disk hiçbir zaman o değildir (UUID'si karşılaştırılır). Yalnızca metin ve bağlama tablosu; öğeye dokunulmaz.
    public static func place(of path: String, on volume: DiskVolume?, mounts: [MountEntry], probe: any DiskProbing) -> ItemPlace {
        guard let volume, volume.uuid != nil, !mounts.isEmpty else { return .unchanged }
        let point = kernelPath(volume.mountPath)
        let key = kernelPath(path)
        guard point != "/", key == point || key.hasPrefix(point + "/") else { return .unchanged }
        if isMounted(volume, mounts: mounts, probe: probe) { return .unchanged }
        guard let found = moved(volume, mounts: mounts, probe: probe),
              let rebased = rebase(path, from: volume.mountPath, to: found.mountPath) else { return .diskMissing }
        return .moved(rebased)
    }

    /// Birim şu an kaydedildiği yerde, aynı UUID ile bağlı mı.
    public static func isMounted(_ volume: DiskVolume, mounts: [MountEntry], probe: any DiskProbing) -> Bool {
        let point = kernelPath(volume.mountPath)
        return isMounted(volume, entry: mounts.first(where: { kernelPath($0.path) == point }), probe: probe)
    }

    /// Birim, noktasındaki bağlamayla (`kernelPath`'i birimin noktasına eşit ilk bağlama; madde 530: çağıran tablodan bir
    /// kez çıkarır) kaydedildiği yerde, aynı UUID ile bağlı mı.
    public static func isMounted(_ volume: DiskVolume, entry: MountEntry?, probe: any DiskProbing) -> Bool {
        guard let entry else { return false }
        guard let uuid = volume.uuid, entry.isLocal else { return true }
        // Aynı adla takılmış başka bir disk o diske yazılmasın: UUID'ler karşılaştırılır (bilinmiyorsa kabul edilir).
        guard let current = probe.identity(ofVolumeAt: entry.path).uuid else { return true }
        return current.caseInsensitiveCompare(uuid) == .orderedSame
    }
}

// MARK: - Disk bekleme

/// Motorun bildirdiği disk sorunu (motor biçiminden bağımsız; `Aria2Mapper`, `TransmissionMapper`, rclone hatası).
public enum DiskProblem: String, Sendable, Equatable {
    /// Disk doldu (aria2 hata kodu 9, `ENOSPC`).
    case noSpace
    /// Yazılamadı ya da veri bulunamadı (aria2 16, 17, 18; Transmission "No data found!", G/Ç hatası): diskin çıkarılması
    /// ya da dolması olabilir, birime bakılarak karar verilir.
    case writeFailed

    /// aria2 1.37.0'ın `errorCode` değerinden (doğrulandı, `disk-cache=0`: disk dolunca 9 "Failed to write into the file
    /// <yol>, cause: No space left on device"; disk zorla çıkarılınca 17 "No URI available."; klasör oluşturulamayınca 18
    /// "Download aborted."). İletiye değil koda bakılır.
    public static func aria2(errorCode: String?) -> DiskProblem? {
        switch errorCode {
        case "9": .noSpace
        case "15", "16", "17", "18": .writeFailed
        default: nil
        }
    }

    /// Transmission'ın yerel hatasından (`error` 3). Yalnızca hata kısmı okunur, dosya adları hiç okunmaz (madde 87: adı "No
    /// space left on device.bin" olan bir dosya diski dolu gösterirdi): adı tırnak içinde veren iletilerde son "': "
    /// ayracından sonrası ("Couldn't get '<dosya>': Permission denied (13)" → "Permission denied (13)"; adın kendisinde
    /// "': " olsa da son ayraç hatanın başıdır, `strerror` metni tırnak taşımaz), adı vermeyen sabit iletilerde iletinin
    /// tamamı. Transmission 4.1.4'te doğrulandı: disk dolunca "No space left on device"; indirirken disk çıkarılınca
    /// "Couldn't get '<dosya>': Permission denied (13)" ya da "Input/output error"; disk geri gelip yalnızca başlatılınca "No
    /// data found! Ensure your drives are connected…"; gönderirken disk çıkarılıp doğrulanınca "Paused torrent as no data was
    /// found! …".
    public static func transmission(message: String?) -> DiskProblem? {
        guard let message else { return nil }
        return classify(message.range(of: "': ", options: .backwards).map { String(message[$0.upperBound...]) } ?? message)
    }

    /// rclone'un iş hatasından: yalnızca son ": " ayracından sonrası (madde 87; önündeki yol dosya ve klasör adlarını taşır,
    /// Go'nun `PathError` biçimi "<işlem> <yol>: <hata>"). rclone v1.75.2'de doğrulandı: disk dolunca "write
    /// /Volumes/<ad>/<klasör>/<dosya>.<crc32>.partial: no space left on device", disk takılı değilken "mkdir /Volumes/<ad>:
    /// permission denied". Ayraç yoksa iletinin tamamı.
    public static func rclone(message: String?) -> DiskProblem? {
        guard let message else { return nil }
        return classify(message.range(of: ": ", options: .backwards).map { String(message[$0.upperBound...]) } ?? message)
    }

    /// Geçmişteki hata türü için motorun iletisinden (madde 72, 87). aria2'nin iletisi okunmaz: disk sorunu yalnızca hata
    /// kodundadır (`aria2(errorCode:)`), iletisi yolları ve bağlantıları taşır.
    public static func from(message: String?, engine: EngineKind) -> DiskProblem? {
        switch engine {
        case .aria2: nil
        case .transmission: transmission(message: message)
        case .rclone: rclone(message: message)
        }
    }

    /// Hata kısmının `strerror` iletisi (ve Transmission'ın sabit iletileri).
    static func classify(_ part: String) -> DiskProblem? {
        let text = part.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return nil }
        if text.contains("no space left on device") || text.contains("not enough disk space") || text.contains("disk quota exceeded") {
            return .noSpace
        }
        let markers = ["no data found", "no data was found", "no such file or directory", "input/output error", "read-only file system",
                       "operation not permitted", "permission denied", "device not configured", "not a directory"]
        return markers.contains { text.contains($0) } ? .writeFailed : nil
    }
}

/// Diski bekleyen aktarımın nedeni (kayıtta saklanır, `TransferStatus.waitingForDisk`).
public struct DiskWait: Codable, Equatable, Sendable {
    public enum Reason: String, Codable, Sendable {
        /// Hedef disk takılı değil (çıkarıldı ya da kablosu çekildi).
        case diskMissing
        /// Diskte yer yok.
        case notEnoughSpace

        /// Bilinmeyen değerler disk beklemesi sayılır: disk takılıysa aktarım hemen sürer.
        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Reason(rawValue: raw) ?? .diskMissing
        }
    }

    public var reason: Reason
    public var volume: DiskVolume
    /// Kalan indirmenin gerektirdiği alan (bayt; bilinmiyorsa nil) ve son okunan boş alan.
    public var needed: Int64?
    public var available: Int64?
    public var since: Date
    /// Bekleme bildirildi (bekleme başına bir bildirim; sürünce bir tane daha).
    public var notified: Bool
    /// Motor "yer yok" dediğinde birimin bildirdiği boş alan (madde 137; bilinmiyorsa ya da bekleme motorun hatasından
    /// gelmediyse nil). Bekleme ancak boş alan bundan anlamlı ölçüde artınca sürer (`DiskWaitRules.resumeVerdict`): kota,
    /// silinebilir APFS alanı ya da kendi sınırı olan bir ağ birimi yer bildirip yazdırmayınca döngü olmaz.
    public var freeAtFailure: Int64?
    /// Birim yer bildirdiği hâlde bekleyen aktarımın (madde 270) sürmesi için boş alanın ulaşması gereken değer
    /// (`DiskWaitRules.freeToResume`); boş alan zaten yetmiyorsa ya da bekleme motorun hatasından gelmediyse nil. Yalnızca
    /// gösterilir: satır "… daha gerekiyor" der, ipucu diskin yazmayı reddettiğini söyler.
    public var freeToResume: Int64?
    /// Madde 523: bekleme bir torrent taşımasınındır (`AppModel.moveTorrentData`; nil: taşıma beklemesi değil). Bekleme
    /// hedefin diskine bakar ve sürünce taşıma yeniden denenir. true: taşıma bitince torrent başlatılır (taşımadan önce
    /// çalışıyordu); false: duraklatılmış ya da gönderimi bitmiş torrent öyle kalır.
    public var moveStartsAfter: Bool?

    public init(reason: Reason, volume: DiskVolume, needed: Int64? = nil, available: Int64? = nil, since: Date = Date(),
                notified: Bool = false, freeAtFailure: Int64? = nil, freeToResume: Int64? = nil) {
        self.reason = reason
        self.volume = volume
        self.needed = needed
        self.available = available
        self.since = since
        self.notified = notified
        self.freeAtFailure = freeAtFailure
        self.freeToResume = freeToResume
    }

    /// Satırın "… daha gerekiyor" değeri (madde 270): yalnızca birim yer bildirdiği hâlde beklerken.
    public var growthStillNeeded: Int64? {
        guard reason == .notEnoughSpace, freeAtFailure != nil, let target = freeToResume, let available, target > available else { return nil }
        return target - available
    }

    private enum CodingKeys: String, CodingKey {
        case reason, volume, needed, available, since, notified, freeAtFailure, freeToResume, moveStartsAfter
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        reason = (try? container.decodeIfPresent(Reason.self, forKey: .reason)) ?? .diskMissing
        volume = try container.decode(DiskVolume.self, forKey: .volume)
        needed = (try? container.decodeIfPresent(Int64.self, forKey: .needed)).flatMap { $0.map { max(0, $0) } }
        available = (try? container.decodeIfPresent(Int64.self, forKey: .available)).flatMap { $0.map { max(0, $0) } }
        since = (try? container.decodeIfPresent(Date.self, forKey: .since)) ?? Date(timeIntervalSince1970: 0)
        notified = (try? container.decodeIfPresent(Bool.self, forKey: .notified)) ?? false
        freeAtFailure = (try? container.decodeIfPresent(Int64.self, forKey: .freeAtFailure)).flatMap { $0.map { max(0, $0) } }
        freeToResume = (try? container.decodeIfPresent(Int64.self, forKey: .freeToResume)).flatMap { $0.map { max(0, $0) } }
        moveStartsAfter = (try? container.decodeIfPresent(Bool.self, forKey: .moveStartsAfter)) ?? nil
    }
}

/// Disk bekleme kuralları (arayüzden ve motorlardan bağımsız, test edilebilir).
public enum DiskWaitRules {
    /// Aktarımın klasörünün bu yenilemedeki durumu.
    public struct VolumeState: Equatable, Sendable {
        public var volume: DiskVolume
        /// Takılı (ve çıkarılmak üzere değil).
        public var isMounted: Bool
        /// Boş alan (ağ birimlerinde ve takılı olmayan diskte nil).
        public var capacity: DiskCapacity?
        /// Çıkarılabilen bir disk mi (başlangıç diski hiçbir zaman "takılı değil" olmaz).
        public var isRemovable: Bool

        public init(volume: DiskVolume, isMounted: Bool, capacity: DiskCapacity?, isRemovable: Bool = true) {
            self.volume = volume
            self.isMounted = isMounted
            self.capacity = capacity
            self.isRemovable = isRemovable
        }

        public var reserve: Int64 { DiskSpace.reserve(forVolumeCapacity: capacity?.total) }
        public var floor: Int64 { DiskSpace.floor(forVolumeCapacity: capacity?.total) }
    }

    public enum Verdict: Equatable, Sendable {
        /// Sürer (ya da başlar).
        case proceed
        /// Bekler.
        case wait(DiskWait.Reason, needed: Int64?, available: Int64?)
    }

    /// İndirmenin geri kalanı için gereken alan; toplam bilinmiyorsa nil. Torrentlerde `sizeWhenDone - haveValid`
    /// (`totalBytes - completedBytes`), aria2'de (`file-allocation=none`, dosya önceden ayrılmaz) ve rclone'da da aynı.
    public static func needed(total: Int64?, completed: Int64) -> Int64? {
        guard let total, total > 0 else { return nil }
        return max(0, total.saturatingAdding(-max(0, completed)))
    }

    /// Diski kullanan durum: takılı olmayan diskte beklemeye geçer (gönderen torrent de; kaynağı çıkarılabilen diskteki düz
    /// yükleme de, madde 67; duraklatılan, biten ve hatalı aktarımlara dokunulmaz).
    public static func usesDisk(_ status: TransferStatus) -> Bool {
        switch status {
        case .queued, .fetchingMetadata, .checking, .downloading, .uploading, .seeding: true
        case .paused, .completed, .failed, .stopped, .waitingForDisk: false
        }
    }

    /// Diske yazan (ya da birazdan yazacak) durum: boş alan denetlenir.
    public static func writes(_ status: TransferStatus) -> Bool { status == .queued || status == .downloading }

    /// Beklemeyen bir aktarım şimdi beklemeli mi.
    /// - Parameters:
    ///   - problem: Motorun bildirdiği disk sorunu (yalnızca hatalı aktarımlarda).
    ///   - failedNow: Aktarım bu yenilemede hata verdi (önceden hatalı olanlar, başka bir nedenle hata vermiş olabilir).
    ///   - state: Birimin durumu; nil: bilinmiyor (bağlama tablosu okunamadı), hiçbir şey yapılmaz.
    ///   - readsOnly: Disk yalnızca okunur (yüklemenin kaynağı): yalnızca diskin yokluğu bekletir; boş alan ve motorun
    ///     "yer yok" hatası (sunucunun hatasıdır) bekletmez.
    public static func verdict(status: TransferStatus, total: Int64?, completed: Int64, problem: DiskProblem?, failedNow: Bool,
                               state: VolumeState?, readsOnly: Bool = false) -> Verdict {
        guard let state else { return .proceed }
        let needed = needed(total: total, completed: completed)
        let available = state.capacity?.available
        let failedForDisk = status == .failed && (problem != nil || failedNow)
        if state.isRemovable, !state.isMounted {
            return usesDisk(status) || failedForDisk ? .wait(.diskMissing, needed: needed, available: nil) : .proceed
        }
        if readsOnly { return .proceed }
        // Takılı birim: yalnızca boş alan.
        if status == .failed {
            guard problem != nil else { return .proceed }
            // Motor yer kalmadığını söyledi; ya da yazamadı ve yer gerçekten az.
            if problem == .noSpace || isLow(needed: needed, state: state) { return .wait(.notEnoughSpace, needed: needed, available: available) }
            return .proceed
        }
        guard writes(status) else { return .proceed }
        return isLow(needed: needed, state: state) ? .wait(.notEnoughSpace, needed: needed, available: available) : .proceed
    }

    /// Boş alan yetmiyor mu: kalan boyut biliniyorsa payla birlikte, bilinmiyorsa alt sınırla karşılaştırılır.
    static func isLow(needed: Int64?, state: VolumeState, claimed: Int64 = 0) -> Bool {
        guard let available = state.capacity?.available else { return false }
        let free = available.saturatingAdding(-claimed)
        if let needed { return !DiskSpace.hasRoom(needed: needed, available: free, reserve: state.reserve) }
        return free < state.floor
    }

    /// Bekleyen bir aktarım sürebilir mi.
    /// - Parameter claimed: Bu yenilemede aynı birimde sürdürülen öbür bekleyenlerin gereken alanı (ikisi birden aynı yere
    ///   sığmaya kalkmasın).
    /// - Parameter readsOnly: Disk yalnızca okunur (yüklemenin kaynağı): takılıysa sürer, boş alana bakılmaz.
    public static func resumeVerdict(wait: DiskWait, total: Int64?, completed: Int64, state: VolumeState?, claimed: Int64 = 0,
                                     readsOnly: Bool = false) -> Verdict {
        guard let state else { return .wait(wait.reason, needed: wait.needed, available: wait.available) }
        let needed = needed(total: total, completed: completed) ?? wait.needed
        if state.isRemovable, !state.isMounted { return .wait(.diskMissing, needed: needed, available: nil) }
        if readsOnly { return .proceed }
        guard let capacity = state.capacity else { return .proceed }
        // Motor yer bildiren bir birimde "yer yok" dedi (madde 137): birim aynı yeri bildirdikçe sürmek yine aynı hatayla
        // biterdi (sahte bir durumda 60 sn'de 258 bekleme ve sürme). Boş alan hatadan bu yana kalan boyut kadar (en az alt
        // sınır kadar) artmalıdır; gerçekten dolu bir diskte (hatada boş alan payın yarısından az) bu, aşağıdaki kuralla
        // zaten sağlanır.
        if let atFailure = wait.freeAtFailure,
           capacity.available.saturatingAdding(-claimed) < atFailure.saturatingAdding(growthNeeded(needed: needed, state: state)) {
            return .wait(.notEnoughSpace, needed: needed, available: capacity.available)
        }
        if let needed {
            return DiskSpace.hasRoom(needed: needed, available: capacity.available.saturatingAdding(-claimed), reserve: state.reserve)
                ? .proceed : .wait(.notEnoughSpace, needed: needed, available: capacity.available)
        }
        // Boyutu bilinmeyen indirme: yer yüzünden bekliyorsa tam pay kadar boş alan, disk yüzünden bekliyorsa alt sınır.
        let required = wait.reason == .notEnoughSpace ? state.reserve : state.floor
        return capacity.available.saturatingAdding(-claimed) >= required
            ? .proceed : .wait(.notEnoughSpace, needed: nil, available: capacity.available)
    }

    /// Motorun "yer yok" hatasından sonra boş alanın artması gereken miktar (madde 137): kalan boyut, ama en az alt sınır
    /// (payın yarısı; birkaç MB'lık oynamalar sürdürmez).
    public static func growthNeeded(needed: Int64?, state: VolumeState) -> Int64 {
        max(needed ?? 0, state.floor)
    }

    /// Motorun "yer yok" hatasından gelen bekleme yalnızca bu artışı bekliyorsa (madde 270: birim kalan boyutu ve payı
    /// bildiriyor, ama hatadan bu yana yeterince artmadı) sürmesi için boş alanın ulaşması gereken değer; yer zaten
    /// yetmiyorsa (gerçekten dolu disk: satır her zamanki "gereken, boş" metnini gösterir) ya da artış sağlandıysa nil.
    public static func freeToResume(wait: DiskWait, needed: Int64?, state: VolumeState) -> Int64? {
        guard wait.reason == .notEnoughSpace, let atFailure = wait.freeAtFailure, let available = state.capacity?.available else { return nil }
        let hasRoom = needed.map { DiskSpace.hasRoom(needed: $0, available: available, reserve: state.reserve) } ?? (available >= state.reserve)
        let target = atFailure.saturatingAdding(growthNeeded(needed: needed, state: state))
        return hasRoom && available < target ? target : nil
    }

    /// Yer beklemesinden süren aktarımda motor bu süre içinde yine "yer yok" derse (madde 137) bu gerçek bir hatadır.
    public static let noSpaceRepeatWindow: TimeInterval = 300

    /// Yer beklemesinden (birim yer bildirdiği için) süren aktarım kısa süre içinde yine "yer yok" ile mi durdu: birimin
    /// bildirdiği boş alan yazılamıyor (kota, silinebilir APFS alanı, kendi sınırı olan bir ağ birimi); aktarım beklemez,
    /// açıklayıcı bir notla hata verir (`TransferNote.noSpaceDespiteFreeSpace`), bekleme ve sürme döngüye girmez.
    /// - Parameter resumedAt: Aktarımın son kez yer beklemesinden sürdüğü an (yoksa nil).
    public static func failsAgain(problem: DiskProblem?, resumedAt: Date?, now: Date) -> Bool {
        guard problem == .noSpace, let resumedAt else { return false }
        let elapsed = now.timeIntervalSince(resumedAt)
        return elapsed >= 0 && elapsed < noSpaceRepeatWindow
    }
}

/// Düz tek dosya yüklemesinin kaynağı, rclone işi başlarken (madde 67, yükleme kaynağı): disk çıkarılıp geri gelince
/// yükleme yalnızca dosya aynıysa (boyut ve değişiklik zamanı) sürer. Değişiklik zamanı saniye olarak saklanır: kayıt
/// dosyasının ISO 8601 tarihleri saniyenin kesirini atardı. Inode karşılaştırılmaz (FAT ve exFAT'te yeniden takınca
/// değişebilir).
///
/// Klasör yüklemesinin izi (`readFolder`): gönderilen dosyaların sayısı (`files`), toplam boyutu ve en yeni değişiklik
/// zamanı; ağaç `UploadTree.read` ile bir kez, yüklemenin bağ seçeneği ve dışlama desenleriyle okunur (Finder'ın
/// `.DS_Store`'u varsayılan desenlerle dışarıdadır). `files` isteğe bağlıdır: eski kayıtlar ve tek dosyalar onsuz okunur.
public struct UploadSourceStamp: Codable, Equatable, Sendable {
    public var size: Int64
    /// `st_mtime` (1970'ten bu yana saniye); klasörde en yeni dosyanınki.
    public var modified: Double
    /// Klasör yüklemesinde gönderilen dosya sayısı; tek dosyada nil.
    public var files: Int?

    public init(size: Int64, modified: Double, files: Int? = nil) {
        self.size = size
        self.modified = modified
        self.files = files
    }

    /// Klasör yüklemesinin kaynağının izi (en çok `limit` dosya, `LocalFolderSnapshot` gibi); klasör değilse nil.
    public static func readFolder(_ path: String, links: SymlinkMode, excluding patterns: [String] = [],
                                  limit: Int = LocalFolderSnapshot.maxFiles) -> UploadSourceStamp? {
        guard let entries = UploadTree.read(path, links: links, portableNames: false, excluding: patterns, limit: limit) else { return nil }
        var size: Int64 = 0
        var newest: Double = 0
        for entry in entries {
            size = size.saturatingAdding(entry.size)
            newest = max(newest, entry.modified)
        }
        return UploadSourceStamp(size: size, modified: newest, files: entries.count)
    }

    /// Sıradan dosyanın izi (sembolik bağ izlenmez); okunamazsa, dosya değilse nil.
    public static func read(_ path: String) -> UploadSourceStamp? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.int64Value,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        return UploadSourceStamp(size: size, modified: modified.timeIntervalSince1970)
    }

    /// Aynı dosya (ya da klasör) mı: boyut ve dosya sayısı aynı, değişiklik zamanı 1 ms içinde (JSON'dan dönen sayının
    /// yuvarlanması değişiklik sayılmaz).
    public func matches(_ other: UploadSourceStamp?) -> Bool {
        guard let other else { return false }
        return size == other.size && files == other.files && abs(modified - other.modified) < 0.001
    }
}
