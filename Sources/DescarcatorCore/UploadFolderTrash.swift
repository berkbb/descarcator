// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

// MARK: - Doğrulanan klasör yüklemesinin kaynağı Çöp Sepeti'ne (madde 114)

/// Klasör yüklemesi başlarken alınan yerel ağaç izi: her dosyanın klasöre göre yolu, boyutu, değişiklik zamanı ve inode'u,
/// her alt klasörün yolu ve kök klasörün kimliği. Çöp Sepeti'ne taşımadan hemen önce yeniden alınır; ikisi aynı değilse
/// (bir dosya değişti, eklendi ya da kalktı) klasör yerinde kalır. Taşımayı engelleyen ilk sorun da yazılır; sorun
/// bulununca tarama durur. Bağlantılar izlenmez, korunan ve iCloud'da bekleyen yerlerin içine inilmez. `.DS_Store`
/// dosyaları ize girmez (Finder klasörü açınca yazar; `UploadFolderTrash.isRegenerable`).
public struct UploadTreeSnapshot: Equatable, Sendable {
    public struct FileStamp: Equatable, Sendable {
        public let size: Int64
        /// Değişiklik zamanı, nanosaniye.
        public let modified: Int64
        public let inode: UInt64
    }

    /// Klasörü Çöp Sepeti'ne taşımayı engelleyen sorun (yollar klasöre göre).
    public enum Problem: Equatable, Sendable {
        case symbolicLink(String)
        /// FIFO, soket ya da aygıt dosyası (madde 92).
        case specialFile(String)
        /// Kişisel veri klasörü ya da dosyası, ya da kişisel bir dosyanın ikinci adı (madde 90–91).
        case protectedItem(String)
        /// Yalnızca iCloud'da duran öğe (madde 449).
        case iCloudItem(String)
        /// Ev klasörü ya da onu içeren bir klasör, ev klasörünün sistem klasörleri, kökteki bir klasör ya da bir birimin kökü.
        case location
        /// Bir öğe okunamadı ya da öğe sayısı sınırı aştı: ağacın tamamı bilinmiyor.
        case incomplete
    }

    public var device: Int32 = 0
    public var inode: UInt64 = 0
    public var files: [String: FileStamp] = [:]
    public var folders: Set<String> = []
    public var problem: Problem?

    public init() {}

    /// Ev klasöründe Çöp Sepeti'ne hiç taşınmayan sistem klasörleri (büyük küçük harf ayrımsız).
    static let homeSystemFolders: Set<String> = [
        "applications", "desktop", "documents", "downloads", "library", "movies", "music", "pictures", "public",
    ]

    /// Klasör Çöp Sepeti'ne taşınamayacak bir yerde mi: "/", kökteki bir klasör (`/Users`, `/Applications`, `/private`…),
    /// ev klasörlerinden biri ya da onları içeren bir klasör, ev klasörünün sistem klasörleri ya da bir birimin kökü
    /// (üst klasörüyle aynı aygıtta değil ya da macOS onu birim sayıyor). Yollar gerçek yollarıyla, büyük küçük harf ayrımsız karşılaştırılır; okunamayan
    /// yol da reddedilir.
    public static func isRefusedLocation(_ folder: URL, homes: [URL]) -> Bool {
        let path = EngineSandbox.resolved(folder).path
        let parent = (path as NSString).deletingLastPathComponent
        guard path != "/", parent != "/", !parent.isEmpty else { return true }
        let key = { (path: String) in EngineSandbox.key(path).lowercased() }
        for home in homes.map({ key(EngineSandbox.resolved($0).path) }) {
            if key(path) == home || home.hasPrefix(key(path) + "/") { return true }
            if key(parent) == home, homeSystemFolders.contains((path as NSString).lastPathComponent.lowercased()) { return true }
        }
        var info = stat()
        var above = stat()
        guard lstat(path, &info) == 0, lstat(parent, &above) == 0 else { return true }
        // Aygıt numarası her birim kökünü ayırmaz (macOS 27'de `/System/Volumes/Data` kökle aynı `st_dev`'i bildirdi):
        // birimin kendisi de sorulur.
        let isVolume = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isVolumeKey]))?.isVolume ?? true
        return info.st_dev != above.st_dev || isVolume
    }

    /// Klasörün izini alır (ana iş parçacığında çağrılmaz: büyük bir ağaç uzun sürer).
    /// - Parameters:
    ///   - links: Kişisel veri denetimi; kum havuzu kapalıyken de bütün kurallarla (korunan öğe tutan klasör taşınmaz).
    ///   - homes: Ev klasörleri (testlerin sahte ev klasörü ve kullanıcınınki).
    public static func take(_ folder: URL, links: PersonalDataLinks, homes: [URL], limit: Int = SourceCheck.defaultLimit)
        -> UploadTreeSnapshot {
        var snapshot = UploadTreeSnapshot()
        let base = folder.standardizedFileURL.path
        var info = stat()
        guard lstat(base, &info) == 0 else { return snapshot.refused(.incomplete) }
        switch info.st_mode & S_IFMT {
        case S_IFDIR: break
        case S_IFLNK: return snapshot.refused(.symbolicLink(folder.lastPathComponent))
        default: return snapshot.refused(.specialFile(folder.lastPathComponent))
        }
        if SourceCheck.isDataless(base, info) { return snapshot.refused(.iCloudItem(folder.lastPathComponent)) }
        if isRefusedLocation(folder, homes: homes) { return snapshot.refused(.location) }
        snapshot.device = info.st_dev
        snapshot.inode = UInt64(info.st_ino)
        // Korunan öğeler, kişisel dosyaların ikinci adları, özel dosyalar ve iCloud'da bekleyenler (madde 90–92, 449):
        // tarama onların içine inmez; bulunursa aşağıdaki tarama hiç yapılmaz.
        let check = SourceCheck.scan(folder, links: links, limit: limit)
        if let first = check.leftOut.first { return snapshot.refused(.protectedItem(first)) }
        if let first = check.specialFiles.first { return snapshot.refused(.specialFile(first)) }
        if let first = check.datalessItems.first { return snapshot.refused(.iCloudItem(first)) }
        if check.isTruncated { return snapshot.refused(.incomplete) }
        var pending = [""]
        var visited = 0
        while let current = pending.popLast() {
            guard let names = DirectoryEntries.names(atPath: current.isEmpty ? base : base + "/" + current) else {
                return snapshot.refused(.incomplete)
            }
            for name in names {
                visited += 1
                guard visited <= limit else { return snapshot.refused(.incomplete) }
                let child = current.isEmpty ? name : current + "/" + name
                let full = base + "/" + child
                var item = stat()
                guard lstat(full, &item) == 0 else { return snapshot.refused(.incomplete) }
                if SourceCheck.isDataless(full, item) { return snapshot.refused(.iCloudItem(child)) }
                switch item.st_mode & S_IFMT {
                case S_IFDIR:
                    snapshot.folders.insert(child)
                    pending.append(child)
                case S_IFREG:
                    // `.DS_Store` izlenmez: klasör Finder'da açılınca yazılır, kullanıcının verisi değildir (sunucuda da yoktur).
                    if UploadFolderTrash.isRegenerable(child) { continue }
                    let modified = Int64(item.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(item.st_mtimespec.tv_nsec)
                    snapshot.files[child] = FileStamp(size: Int64(item.st_size), modified: modified, inode: UInt64(item.st_ino))
                case S_IFLNK: return snapshot.refused(.symbolicLink(child))
                default: return snapshot.refused(.specialFile(child))
                }
            }
        }
        return snapshot
    }

    private func refused(_ problem: Problem) -> UploadTreeSnapshot {
        var copy = UploadTreeSnapshot()
        copy.problem = problem
        return copy
    }
}

/// Madde 114: yüklenen klasör Çöp Sepeti'ne taşınır mı. Yalnızca yükleme başlarken alınan iz sorunsuzsa, taşımadan hemen
/// önce alınan izle aynıysa (hiçbir dosya değişmedi, eklenmedi, kalkmadı) ve `operations/check` ortak bir özetle
/// (`hashType`; yalnızca boyutlar yetmez) izdeki her dosyayı sunucuda aynı bulduysa ve sunucu her dosya için o türden boş
/// olmayan bir özet bildirdiyse (madde 528). Yalnızca `.DS_Store` sunucuda olmasa da
/// olur: Finder'ın görünüm ayarıdır, yükleme süzgeci onu hep dışarıda bırakır (`TransferExclusions.defaultPatterns`).
public enum UploadFolderTrash {
    public enum Reason: Equatable, Sendable {
        case problem(UploadTreeSnapshot.Problem)
        /// Yükleme başlarken iz alınmadı (uygulama bu arada yeniden açıldı).
        case notRecorded
        /// Yükleme başladıktan sonra bir şey değişti ya da eklendi.
        case changed
        /// Sunucuda bulunmayan dosyalar.
        case missing(Int)
        /// Özetle doğrulanamadı: farklı dosyalar, hatalar, ortak özet yok ya da denetim yapılamadı.
        case unverified
    }

    public enum Decision: Equatable, Sendable {
        case trash
        case keep(Reason)
    }

    static func isRegenerable(_ path: String) -> Bool {
        (path as NSString).lastPathComponent.lowercased() == ".ds_store"
    }

    /// Denetimin `.DS_Store` dışındaki sonucu: satırın doğrulaması da kararla aynı şeyi söyler (sunucuda olmayan bir
    /// `.DS_Store` "bozuk dosya" sayılmaz).
    public static func relevant(_ check: RcloneCheckResult) -> RcloneCheckResult {
        RcloneCheckResult(hashType: check.hashType, differ: check.differ.filter { !isRegenerable($0) },
                          missingOnDestination: check.missingOnDestination.filter { !isRegenerable($0) }, errors: check.errors,
                          matched: check.matched)
    }

    /// Madde 528: `operations/check` bir tarafı boş özeti boyutlar tutunca "aynı" sayar (Swift ya da S3 uyumlu
    /// sunucularda parçalı nesneler, bazı WebDAV sunucuları): klasör ancak izdeki her dosyanın sunucuda denetimin türünden
    /// boş olmayan bir özeti varsa taşınır (`serverHashes`: `RcloneClient.uploadedHashes`; nil: okunamadı ya da okunmadı).
    public static func decision(before: UploadTreeSnapshot?, after: UploadTreeSnapshot, check: RcloneCheckResult?,
                                serverHashes: [String: String]?) -> Decision {
        guard let before else { return .keep(.notRecorded) }
        if let problem = before.problem ?? after.problem { return .keep(.problem(problem)) }
        guard before == after else { return .keep(.changed) }
        if let reason = refusal(before: before, check: check) { return .keep(reason) }
        guard let serverHashes, unhashedCount(before, serverHashes: serverHashes) == 0 else { return .keep(.unverified) }
        return .trash
    }

    /// Madde 528: sunucudaki özetler okunmadan verilebilen ret (ucuz denetimler önce; liste özetleri sunucuda yeniden
    /// hesaplatabilir): iz yok ya da sorunlu, denetim ortak bir özetle doğrulamadı ya da sunucuda dosya eksik. nil: karar
    /// sunucudaki özetlere kalır.
    public static func refusal(before: UploadTreeSnapshot?, check: RcloneCheckResult?) -> Reason? {
        guard let before else { return .notRecorded }
        if let problem = before.problem { return .problem(problem) }
        guard let check, check.hashType != nil, check.differ.allSatisfy(isRegenerable), check.errors.isEmpty else {
            return .unverified
        }
        let matched = Set(check.matched.map(nameKey))
        var missing = Set(before.files.keys.filter { !matched.contains(nameKey($0)) }.map(nameKey))
        missing.formUnion(check.missingOnDestination.filter { !isRegenerable($0) }.map(nameKey))
        return missing.isEmpty ? nil : .missing(missing.count)
    }

    /// Madde 528: izdeki dosyalardan sunucuda özeti boş olanların ya da listede hiç bulunmayanların sayısı.
    public static func unhashedCount(_ snapshot: UploadTreeSnapshot, serverHashes: [String: String]) -> Int {
        let hashed = Set(serverHashes.filter { !$0.value.isEmpty }.keys.map(nameKey))
        return snapshot.files.keys.filter { !hashed.contains(nameKey($0)) }.count
    }

    /// rclone adları bileşik biçimde verebilir; iki taraf da aynı biçime çevrilir.
    static func nameKey(_ path: String) -> String { path.precomposedStringWithCanonicalMapping }
}
