// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Synchronization

// MARK: - Eşitleme yedeklerine göz atma (madde 104)

/// Bir çiftin Mac'teki tarihli yedek klasörleri (`<destek>/SyncBackups/<çift>/<FolderSync.stamp>`): listeleme (en yeni
/// önce), bütün yedeklerde ada göre arama, bir dosyanın sürümleri ve iki yedeğin karşılaştırması. Yedekler yalnızca okunur;
/// dosyaların içeriği okunmaz (boyut ve değiştirilme tarihi `lstat`'tan). Klasörler `readdir` ile yürünür
/// (`DirectoryEntries`: FileManager `._*` dosyalarını gizler), bağlantılar izlenmez ve sayılmaz, okunan öğe sayısı
/// sınırlıdır. Bu Mac'teki yedekler yalnızca; sunucudakiler (`.descarcator-sync-backups`) sonraki bir adımdır.
public enum SyncBackupBrowser {
    /// Bir yedekten okunan en çok dosya (aramada ve karşılaştırmada her yedek için).
    public static let itemLimit = 20_000
    /// Bir listede gösterilen en çok satır (yedeğin dosyaları, arama sonuçları, karşılaştırmanın her bölümü).
    public static let resultLimit = 1_000
    /// Okunan en çok tarihli klasör (en yeniler).
    public static let backupLimit = 1_000

    /// Tarihli bir yedek klasörü. Yalnızca uygulamanın tam tarih biçimli adları (`Retention.NameFormat.syncBackup`) sayılır.
    public struct Backup: Equatable, Hashable, Identifiable, Sendable {
        public var name: String
        public var date: Date
        public var url: URL
        public var id: String { name }

        public init(name: String, date: Date, url: URL) {
            self.name = name
            self.date = date
            self.url = url
        }
    }

    /// Bir yedekteki dosya: eşitlenen klasörün köküne göre yolu, boyutu ve tarihi.
    public struct Version: Equatable, Identifiable, Sendable {
        public var backup: Backup
        public var relativePath: String
        public var size: Int64
        public var modified: Date?
        public var id: String { backup.name + "/" + relativePath }
        public var name: String { (relativePath as NSString).lastPathComponent }
        public var url: URL { backup.url.appendingPathComponent(relativePath, isDirectory: false) }
    }

    /// Bir yedeğin dosyaları, yola göre sıralı. - `isTruncated`: sınıra ulaşıldı, daha fazla dosya olabilir.
    public struct Listing: Equatable, Sendable {
        public var files: [Version]
        public var isTruncated: Bool
    }

    /// Arama sonucu: bir yol ve onu içeren yedeklerdeki sürümleri, en yeni önce.
    public struct Hit: Equatable, Identifiable, Sendable {
        public var relativePath: String
        public var versions: [Version]
        public var id: String { relativePath }
        public var name: String { (relativePath as NSString).lastPathComponent }
    }

    public struct Results: Equatable, Sendable {
        public var hits: [Hit]
        public var isTruncated: Bool
    }

    /// İki yedek arasındaki bir dosya farkı (yenideki boyut ve tarih; kaldırılanda eskideki).
    public struct Change: Equatable, Identifiable, Sendable {
        public var relativePath: String
        public var size: Int64
        public var modified: Date?
        public var id: String { relativePath }
    }

    public struct Difference: Equatable, Sendable {
        public var added: [Change] = []
        public var changed: [Change] = []
        public var removed: [Change] = []
        /// Toplam sayılar (listeler `limit` ile kısaltılır).
        public var addedCount = 0
        public var changedCount = 0
        public var removedCount = 0
        public var isTruncated = false
        public var isEmpty: Bool { addedCount == 0 && changedCount == 0 && removedCount == 0 }
    }

    /// Çiftin yedek klasöründeki tarihli klasörler, en yeni önce (aynı tarihlerde ada göre). Bağlantılar ve biçime
    /// uymayan adlar sayılmaz; klasör yoksa boş.
    public static func backups(in folder: URL, timeZone: TimeZone = .current) -> [Backup] {
        guard isDirectory(folder.path) else { return [] }
        let found = (DirectoryEntries.names(atPath: folder.path) ?? []).compactMap { name -> Backup? in
            guard let date = Retention.date(of: name, format: .syncBackup, timeZone: timeZone) else { return nil }
            let url = folder.appendingPathComponent(name, isDirectory: true)
            return isDirectory(url.path) ? Backup(name: name, date: date, url: url) : nil
        }
        return Array(found.sorted { $0.date != $1.date ? $0.date > $1.date : $0.name > $1.name }.prefix(backupLimit))
    }

    /// Yedeğin dosyaları, yola göre sıralı; en çok `limit`.
    public static func files(in backup: Backup, limit: Int = resultLimit, isCancelled: () -> Bool = { false }) -> Listing {
        let walked = DirectoryEntries.regularFiles(under: backup.url.path, limit: itemLimit, isCancelled: isCancelled)
        let sorted = walked.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return Listing(files: sorted.prefix(limit).map { version(backup, $0.path, $0.info) },
                       isTruncated: walked.count > limit || walked.count >= itemLimit)
    }

    /// Adında `query` geçen dosyalar (harf, aksan ve Türkçe I/ı farkı gözetilmez; yalnızca ad, yol değil), yola göre
    /// sıralı, en çok `limit` yol. Her yol için onu içeren yedeklerdeki sürümler en yeni önce.
    /// - Parameter backups: En yeni önce (`backups(in:)`).
    /// - Parameter portableNames: Madde 502: çift FAT/exFAT'te benzer adlarla eşitleniyor; ad rclone'daki (sunucudaki)
    ///   adıyla aranır (`a:b` `a：b.txt`yi bulur). Sonuçlar diskteki yollardır.
    public static func search(_ query: String, in backups: [Backup], limit: Int = resultLimit, portableNames: Bool = false,
                              isCancelled: () -> Bool = { false }) -> Results {
        let needle = fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.isEmpty else { return Results(hits: [], isTruncated: false) }
        var hits: [String: Hit] = [:]
        var truncated = false
        for backup in backups {
            if isCancelled() { break }
            let walked = DirectoryEntries.regularFiles(under: backup.url.path, limit: itemLimit, isCancelled: isCancelled)
            if walked.count >= itemLimit { truncated = true }
            for (path, info) in walked {
                let name = (path as NSString).lastPathComponent
                guard fold(portableNames ? PortableEncoding.standardName(name) : name).contains(needle) else { continue }
                if hits[path] != nil {
                    hits[path]?.versions.append(version(backup, path, info))
                } else if hits.count < limit {
                    hits[path] = Hit(relativePath: path, versions: [version(backup, path, info)])
                } else {
                    truncated = true
                }
            }
        }
        let sorted = hits.values.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        return Results(hits: sorted, isTruncated: truncated)
    }

    /// Dosyanın bütün yedeklerdeki sürümleri, en yeni önce. Yalnızca sıradan dosyalar (bağlantı ve klasör değil); yol
    /// kökün dışına çıkamaz ("..", "." ve boş bileşen reddedilir).
    public static func versions(of relativePath: String, in backups: [Backup]) -> [Version] {
        guard isSafeRelativePath(relativePath) else { return [] }
        return backups.compactMap { backup in
            var info = stat()
            guard lstat(backup.url.path + "/" + relativePath, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            return version(backup, relativePath, info)
        }
    }

    /// `older` ile `newer` arasında eklenen, değişen ve kaldırılan dosyalar. Boyutu ve tarihi (nanosaniyesiyle) aynı olan
    /// dosya değişmemiş sayılır; içerik okunmaz.
    public static func compare(_ older: Backup, _ newer: Backup, limit: Int = resultLimit,
                               isCancelled: () -> Bool = { false }) -> Difference {
        let oldFiles = DirectoryEntries.regularFiles(under: older.url.path, limit: itemLimit, isCancelled: isCancelled)
        let newFiles = DirectoryEntries.regularFiles(under: newer.url.path, limit: itemLimit, isCancelled: isCancelled)
        var before = Dictionary(oldFiles.map { ($0.path, $0.info) }, uniquingKeysWith: { first, _ in first })
        var added: [Change] = []
        var changed: [Change] = []
        for (path, info) in newFiles {
            guard let old = before.removeValue(forKey: path) else {
                added.append(change(path, info))
                continue
            }
            if old.st_size == info.st_size && old.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec
                && old.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec { continue }
            changed.append(change(path, info))
        }
        let removed = before.map { change($0.key, $0.value) }
        func ordered(_ list: [Change]) -> [Change] {
            Array(list.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }.prefix(limit))
        }
        var difference = Difference()
        difference.addedCount = added.count
        difference.changedCount = changed.count
        difference.removedCount = removed.count
        difference.added = ordered(added)
        difference.changed = ordered(changed)
        difference.removed = ordered(removed)
        difference.isTruncated = oldFiles.count >= itemLimit || newFiles.count >= itemLimit
        return difference
    }

    /// Aramanın karşılaştırma biçimi: büyük küçük harf ve aksan duyarsız, dilden bağımsız; Türkçe "ı" "i" sayılır ("İ"
    /// aksan duyarsızlıkla zaten "i" olur). "ş" "s" ile, "Ö" "o" ile bulunur.
    public static func fold(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "ı", with: "i")
    }

    /// Kökün içinde kalan göreli yol: boş değil, "/" ile başlamaz, "." ve ".." bileşeni yok.
    public static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/") else { return false }
        return !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    private static func version(_ backup: Backup, _ path: String, _ info: stat) -> Version {
        Version(backup: backup, relativePath: path, size: Int64(info.st_size), modified: modified(info))
    }

    private static func change(_ path: String, _ info: stat) -> Change {
        Change(relativePath: path, size: Int64(info.st_size), modified: modified(info))
    }

    private static func modified(_ info: stat) -> Date {
        Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
    }

    private static func isDirectory(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }
}

/// Arka planda süren bir okumanın iptal işareti: çağıran görev iptal edilince (sorgu ya da seçim değişti, sayfa kapandı)
/// yürüyüş bir sonraki klasörde durur.
public final class CancelFlag: Sendable {
    private let state = Atomic<Bool>(false)
    public init() {}
    public var isCancelled: Bool { state.load(ordering: .relaxed) }
    public func cancel() { state.store(true, ordering: .relaxed) }

    /// İşi ana iş parçacığının dışında çalıştırır; çağıran görev iptal edilince işe verilen `isCancelled` true olur.
    public static func run<T: Sendable>(_ work: @escaping @Sendable (_ isCancelled: @escaping @Sendable () -> Bool) -> T) async -> T {
        let flag = CancelFlag()
        return await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) { work { flag.isCancelled } }.value
        } onCancel: {
            flag.cancel()
        }
    }
}
