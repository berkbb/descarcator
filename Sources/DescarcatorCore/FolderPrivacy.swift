// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// macOS'un gizlilik korumasının (Sistem Ayarları › Gizlilik ve Güvenlik › Dosyalar ve Klasörler) engellediği indirme
/// klasörü (madde 447, Curatare'deki izin düzeni). Motorlar uygulamanın alt süreçleridir: macOS onların Masaüstü'ne,
/// Belgeler'e, İndirilenler'e, iCloud Drive'a ve çıkarılabilen ya da ağ birimlerine yazmasını Descarcator'ın iznine bağlar,
/// izin yoksa yazma "Operation not permitted" ile biter. Aynı iletiler POSIX izinlerinden de gelir; klasörün izinleri
/// kullanıcının yazmasına izin veriyorsa engelleyen macOS'tur. Motorun kum havuzunun kapsamadığı klasör bu değildir: onu
/// uygulama zaten "klasör izni bekleniyor" diye açıklar (`TransferNote.waitingForFolderAccess`).
public enum FolderPrivacy {
    /// macOS'un uygulama başına izin istediği yer.
    public enum Place: String, Sendable, Equatable, CaseIterable {
        case desktop, documents, downloads, iCloudDrive, removableVolume, networkVolume
    }

    /// Dosyalar ve Klasörler bölmesi (Curatare'nin Tam Disk Erişimi bağlantısıyla aynı biçim).
    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!

    /// Motorun hata iletisinin hata kısmı "izin verilmedi" mi. Yalnızca hata kısmı okunur, yollar okunmaz (madde 87): aria2'de
    /// son ", cause: " ayracından sonrası ("Failed to open the file <yol>, cause: Operation not permitted"; ayraç yoksa hiçbir
    /// şey), Transmission'da son "': " ayracından sonrası (yoksa ileti), rclone'da son ": " ayracından sonrası (yoksa ileti).
    public static func isPermissionError(message: String?, engine: EngineKind) -> Bool {
        guard let message else { return false }
        let separator = switch engine {
        case .aria2: ", cause: "
        case .transmission: "': "
        case .rclone: ": "
        }
        let part: Substring
        if let range = message.range(of: separator, options: .backwards) {
            part = message[range.upperBound...]
        } else {
            guard engine != .aria2 else { return false }
            part = message[...]
        }
        let text = part.lowercased()
        return text.contains("operation not permitted") || text.contains("permission denied")
    }

    /// Klasörün korunan yeri; nil: macOS'un ayrıca korumadığı bir yer. Yalnızca metin işlenir (`DiskVolumes.kernelPath`;
    /// ev klasörünün altındaki adlar büyük küçük harf ayrımı olmadan).
    /// - Parameters:
    ///   - home: Ev klasörü (testler sahtesini verir).
    ///   - mount: Klasörün bağlaması (bağlama tablosu okunamadıysa nil): başlangıç diski dışındaki yerel birim çıkarılabilen,
    ///     yerel olmayan ağ birimidir (Descarcator'ın kendi Finder birimleri sayılmaz, `DiskVolumes.isRemovableDestination`).
    public static func place(of folder: String, home: String, mount: MountEntry?) -> Place? {
        let key = DiskVolumes.kernelPath(folder).lowercased()
        let homeKey = DiskVolumes.kernelPath(home).lowercased()
        let roots: [(String, Place)] = [("Desktop", .desktop), ("Documents", .documents), ("Downloads", .downloads),
                                        ("Library/Mobile Documents", .iCloudDrive)]
        for (relative, place) in roots {
            let root = homeKey + "/" + relative.lowercased()
            if key == root || key.hasPrefix(root + "/") { return place }
        }
        guard let mount, DiskVolumes.isRemovableDestination(mount) else { return nil }
        return mount.isLocal ? .removableVolume : .networkVolume
    }

    /// Karar: hata "izin verilmedi", klasör korunan bir yerde, POSIX izinleri yazmaya izin veriyor ve motorun kum havuzu
    /// klasörü kapsıyor. POSIX izinleri okunamadıysa (nil) ya da yazmaya izin vermiyorsa gerçek bir izin sorunudur.
    public static func isBlockedByMacOS(permissionError: Bool, place: Place?, posixAllowsWriting: Bool?, sandboxDenies: Bool) -> Bool {
        permissionError && place != nil && posixAllowsWriting == true && !sandboxDenies
    }

    /// POSIX izinleri (sahip, grup, öbürleri; değiştirilemez bayrağı; salt okunur birim) kullanıcının klasöre yazmasına izin
    /// veriyor mu. Klasör yoksa ya da macOS içine bakmayı engelliyorsa (EPERM) en yakın üst klasöre bakılır (motor onu
    /// oluşturacaktır). - Returns: nil: okunamadı.
    public static func posixAllowsWriting(_ path: String) -> Bool? {
        var current = DiskVolumes.kernelPath(path)
        while true {
            var info = stat()
            if stat(current, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFDIR else { return false }
                if info.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) != 0 { return false }
                var volume = statfs()
                if statfs(current, &volume) == 0, volume.f_flags & UInt32(MNT_RDONLY) != 0 { return false }
                return allows(mode: info.st_mode, owner: info.st_uid, group: info.st_gid)
            }
            let code = errno
            if code == EACCES { return false }
            guard code == ENOENT || code == EPERM, current != "/" else { return nil }
            current = (current as NSString).deletingLastPathComponent
        }
    }

    /// Klasörün var olan en yakın hâli (kendisi ya da en yakın üst klasörü; macOS içine bakmayı engelliyorsa, EPERM, onun da
    /// üstü). aria2'nin klasörü oluşturamadığı hata 18 neden taşımaz (madde 474): uygulama yazma denemesini buraya yapar.
    /// - Returns: nil: klasör değil ya da okunamadı.
    public static func nearestExistingFolder(_ path: String) -> String? {
        var current = DiskVolumes.kernelPath(path)
        while true {
            var info = stat()
            if stat(current, &info) == 0 { return info.st_mode & S_IFMT == S_IFDIR ? current : nil }
            let code = errno
            guard code == ENOENT || code == EPERM, current != "/" else { return nil }
            current = (current as NSString).deletingLastPathComponent
        }
    }

    /// Kullanıcının (etkin kimlik ve grupları) klasöre yazma ve içine girme izni; ACL'lere bakılmaz.
    static func allows(mode: mode_t, owner: uid_t, group: gid_t, user: uid_t = geteuid(), groups: [gid_t] = currentGroups()) -> Bool {
        if user == 0 { return true }
        if owner == user { return mode & S_IWUSR != 0 && mode & S_IXUSR != 0 }
        if groups.contains(group) { return mode & S_IWGRP != 0 && mode & S_IXGRP != 0 }
        return mode & S_IWOTH != 0 && mode & S_IXOTH != 0
    }

    static func currentGroups() -> [gid_t] {
        var groups = [gid_t](repeating: 0, count: Int(NGROUPS_MAX))
        let count = getgroups(Int32(groups.count), &groups)
        return [getegid()] + (count > 0 ? Array(groups.prefix(Int(count))) : [])
    }

    /// Uygulama klasöre şimdi yazabiliyor mu: benzersiz adlı gizli bir dosya oluşturulur (`O_EXCL`: hiçbir öğenin üzerine
    /// yazılmaz, bağlantı izlenmez) ve hemen silinir. Yalnızca macOS'un engellediği bir klasöre uygulamaya dönülünce bakılır.
    public static func canCreateFile(in folder: URL) -> Bool {
        let probe = folder.appendingPathComponent(".descarcator-access-check-\(UUID().uuidString)").path
        let descriptor = open(probe, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return false }
        close(descriptor)
        unlink(probe)
        return true
    }
}
