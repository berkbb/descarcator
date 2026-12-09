// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// Madde 455: bir eşitleme çiftinin son başarılı çalışmasını Mac tarafında geri alma. Fikir Copiator 1.1.0'ın
/// `RunUndo`'sundan uyarlandı (d0af249, `RunUndo.swift`): yalnızca çalışmanın eklediği öğeler Çöp Sepeti'ne taşınır ve
/// karar durum değişim zamanıyla (ctime) verilir, çünkü motor (burada rclone) değişme zamanını kaynaktan kopyalar ve
/// macOS oluşma zamanını da ona geri çeker. Çalışmanın değiştirdiği dosyalar (öncekiler yedek klasöründedir) ve sunucu
/// tarafı geri alınmaz; hiçbir şey kalıcı olarak silinmez.
///
/// Aday öğeler, çalışmadan önceki ve sonraki klasör hâlinin farkıdır (`LocalFolderSnapshot`; yalnızca Mac'e dosya
/// yazan yönlerde alınır). Bir öğe ancak durum değişim zamanı çalışmanın aralığındaysa ve değişme zamanı çalışmanın
/// bitişinden sonra değilse taşınır: çalışmadan önce var olan ya da bittikten sonra değişen, adı değişen ya da yerine
/// başka bir öğe konan her şey kalır. Aralığın sonu, uygulamanın gelen dosyaları karantinaya almasından sonradır
/// (karantina bir genişletilmiş öznitelik yazar ve durum değişim zamanını ilerletir).
public struct SyncRunUndo: Codable, Equatable, Sendable {
    /// Çalışmanın başı (kaydın sıraya girdiği an; klasörün önceki hâli bundan önce ya da sonra alınır).
    public var start: Date
    /// Çalışmanın sonu (gelen dosyaların karantinasından sonra).
    public var end: Date
    /// Çalışmanın oluşturduğu sıradan dosyalar, yerel klasöre göre.
    public var files: [String]
    /// Çalışmanın oluşturduğu klasörler, yerel klasöre göre.
    public var folders: [String]
    /// Madde 488: çalışmanın Mac'teki tarihli yedeğinin adı (`FolderSync.stamp`), yedekte dosya varsa. Geri almadan sonra
    /// çalışmanın değiştirdiği ya da kaldırdığı dosyaların geri yüklenmesi sunulur. Eski kayıtlarda nil.
    public var backup: String?

    /// Kaydedilen en çok öğe; fazlası varsa geri alma sunulmaz (yarım bir geri alma yanıltıcı olurdu; Copiator'la aynı).
    public static let maxItems = 5_000
    /// Tarih payı: `sync-pairs.json`'daki tarihler saniyeye yuvarlanır, bazı dosya sistemleri de saniyeyi yuvarlar.
    public static let tolerance: TimeInterval = 2

    public init(start: Date, end: Date, files: [String], folders: [String] = [], backup: String? = nil) {
        self.start = start
        self.end = end
        self.files = files
        self.folders = folders
        self.backup = backup
    }

    /// Çalışmanın aralığı, payıyla.
    public func window(tolerance: TimeInterval = SyncRunUndo.tolerance) -> ClosedRange<Date> {
        start.addingTimeInterval(-tolerance)...end.addingTimeInterval(tolerance)
    }

    /// Çalışmadan önceki ve sonraki hâlden: önce olmayan yollar. Adı ya da yeri değişen dosya (aynı inode, boyut ve
    /// zaman; ör. iki yönlüde çakışan yerel dosyanın yeni adı) ve işaret dosyası sayılmaz. Hiçbir şey eklenmediyse ya da
    /// `maxItems` aşıldıysa nil. - Parameter backup: Dosya içeren yedeğin adı (madde 488): çalışma hiçbir şey eklemediyse
    /// de yedeğin geri yüklenmesi sunulur.
    /// - Parameter received: Madde 526: rclone'un bu çalışmada Mac'e yazdığını bildirdiği dosyalar (`received(transferred:…)`;
    ///   bilinmiyorsa boş). Yalnızca bunlar ve üst klasörleri aday olur: çalışma sırada, duraklatılmış ya da diskini
    ///   beklerken kullanıcının klasöre koyduğu dosya farkta görünse de geri alınmaz.
    /// - Parameter standardNames: Yerel taraf Windows'a uygun benzer adlarla yazıldı (madde 420): diskteki ad rclone'un
    ///   bildirdiği adla `PortableEncoding.standardPath` üzerinden karşılaştırılır.
    public static func capture(before: LocalFolderSnapshot, after: LocalFolderSnapshot, start: Date, end: Date,
                               backup: String? = nil, received: Set<String>, standardNames: Bool = false) -> SyncRunUndo? {
        let known = Set(before.files.values.map { "\($0.inode):\($0.size):\($0.modified)" })
        let files = after.files.compactMap { path, stamp -> String? in
            guard before.files[path] == nil, !known.contains("\(stamp.inode):\(stamp.size):\(stamp.modified)"),
                  (path as NSString).lastPathComponent != FolderSync.markerName,
                  received.contains(standardNames ? PortableEncoding.standardPath(path) : path) else { return nil }
            return path
        }.sorted()
        let parents = Set(files.flatMap(SyncServerUndo.ancestors))
        let folders = after.folders.subtracting(before.folders).filter(parents.contains).sorted()
        guard !files.isEmpty || !folders.isEmpty || backup != nil, files.count + folders.count <= maxItems else { return nil }
        return SyncRunUndo(start: start, end: end, files: files, folders: folders, backup: backup)
    }

    /// Madde 526: `core/transferred` öğelerinden (`SyncTransferLog`) rclone'un Mac'e yazdığı dosyalar: `srcFs`'i sunucu
    /// klasörü olan, `dstFs`'i sunucu klasörü ya da onun içindeki bir klasör (sunucu tarafı taşıması olmayan bağlantıda
    /// sunucudaki yedeğe kopya) olmayan hatasız "transferring" öğeleri, güvenli göreli yollarla (`SyncServerUndo.uploads`'un
    /// ölçülen biçimi). Hatasız "transferring" öğeleri `expected` (`core/stats` `transfers`) kadar değilse ya da yönü
    /// bilinmeyen (`srcFs` ya da `dstFs`'siz) bir öğe varsa liste eksiktir: nil.
    /// - Parameter serverFs: Sunucu klasörünün rclone'un yazdığı biçimi (`SyncServerUndo.reportedFs`).
    public static func received(transferred: [JSONValue], expected: Int, serverFs: String) -> Set<String>? {
        let inside = serverFs.hasSuffix(":") || serverFs.hasSuffix("/") ? serverFs : serverFs + "/"
        var files = Set<String>()
        var transfers = 0
        for item in transferred where item["what"]?.string == "transferring" && (item["error"]?.string ?? "").isEmpty {
            transfers += 1
            guard let source = item["srcFs"]?.string, let destination = item["dstFs"]?.string else { return nil }
            guard source == serverFs, destination != serverFs, !destination.hasPrefix(inside), let name = item["name"]?.string,
                  isRelative(name) else { continue }
            files.insert(name)
        }
        guard transfers >= expected else { return nil }
        return files
    }

    /// Şimdi Çöp Sepeti'ne taşınacak öğeler (onaydan önce sayısı gösterilir).
    public struct Plan: Equatable, Sendable {
        public var files: [String] = []
        /// En derinden başlayarak.
        public var folders: [String] = []
        public var count: Int { files.count + folders.count }
    }

    public struct Outcome: Equatable, Sendable {
        public var trashed = 0
        /// Onaydan sonra değiştiği ya da artık bulunmadığı için dokunulmayan öğeler.
        public var kept = 0
        public var failed = 0
    }

    /// Kökün içindeki, listedeki sıradan dosyalardan durum değişim zamanı aralıkta olan ve değişme zamanı bitişten sonra
    /// olmayanlar; listedeki klasörlerden de durum değişim zamanı aralıkta olan ve içinde yalnızca taşınacak öğeler
    /// bulunanlar. Bağlantılar izlenmez; kökün dışını gösteren yollar alınmaz.
    public func plan(root: URL, tolerance: TimeInterval = SyncRunUndo.tolerance) -> Plan {
        let base = DownloadTrash.resolved(root)
        let earliest = start.addingTimeInterval(-tolerance)
        let latest = end.addingTimeInterval(tolerance)
        var plan = Plan()
        var planned = Set<String>()
        for path in files where Self.isRelative(path) {
            let url = base.appendingPathComponent(path)
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  (try? DownloadTrash.check(url, inside: base)) != nil else { continue }
            let changed = Self.date(info.st_ctimespec)
            guard changed >= earliest, changed <= latest, Self.date(info.st_mtimespec) <= latest else { continue }
            plan.files.append(path)
            planned.insert(path)
        }
        for folder in folders.filter(Self.isRelative).sorted(by: { Self.depth($0) > Self.depth($1) }) {
            let url = base.appendingPathComponent(folder)
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  (try? DownloadTrash.check(url, inside: base)) != nil else { continue }
            let changed = Self.date(info.st_ctimespec)
            guard changed >= earliest, changed <= latest, let names = DirectoryEntries.names(atPath: url.path),
                  names.allSatisfy({ planned.contains(folder + "/" + $0) }) else { continue }
            plan.folders.append(folder)
            planned.insert(folder)
        }
        return plan
    }

    /// Onaylanan plan uygulanır. Her öğe yeniden denetlenir (onaydan sonra değişen kalır): önce dosyalar, sonra boş kalan
    /// klasörler en derinden. - Parameter trash: Öğeyi Çöp Sepeti'ne taşır (testler kullanıcının Çöp Sepeti'ne dokunmaz).
    public func undo(_ confirmed: Plan, root: URL, tolerance: TimeInterval = SyncRunUndo.tolerance, trash: (URL) throws -> Void) -> Outcome {
        let base = DownloadTrash.resolved(root)
        let current = plan(root: root, tolerance: tolerance)
        let files = Set(current.files)
        let folders = Set(current.folders)
        var outcome = Outcome()
        for path in confirmed.files {
            guard files.contains(path) else {
                outcome.kept += 1
                continue
            }
            do {
                try trash(base.appendingPathComponent(path))
                outcome.trashed += 1
            } catch {
                outcome.failed += 1
            }
        }
        for folder in confirmed.folders.sorted(by: { Self.depth($0) > Self.depth($1) }) {
            let url = base.appendingPathComponent(folder)
            var info = stat()
            guard folders.contains(folder), lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  DirectoryEntries.names(atPath: url.path)?.isEmpty == true else {
                outcome.kept += 1
                continue
            }
            do {
                try trash(url)
                outcome.trashed += 1
            } catch {
                outcome.failed += 1
            }
        }
        return outcome
    }

    /// Boş bileşen (mutlak yol ya da "//"), "." ve ".." içeren yol kabul edilmez.
    static func isRelative(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return !path.isEmpty && !components.contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    static func depth(_ path: String) -> Int { path.split(separator: "/").count }

    static func date(_ time: timespec) -> Date {
        Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000)
    }
}
