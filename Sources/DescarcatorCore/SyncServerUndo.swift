// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Madde 501: Son Çalışmayı Sunucuda Geri Al. Bir yükleme ya da iki yönlü çalışmanın sunucuda yaptığı geri alınır, yalnızca
/// rclone'un sunucu tarafı taşımalarıyla (`operations/movefile`, hedef önce `operations/stat` ile boş bulunmalı; ölçüldü:
/// movefile var olan hedefin üzerine yazar). Sunucuda hiçbir şey silinmez:
/// - çalışmanın yazdığı dosyalar çiftin sunucudaki yedek klasöründe yeni, tarihli bir klasöre (`setAsideFolder`) taşınır;
/// - çalışmanın değiştirdiği ya da kaldırdığı dosyalar (rclone'un `BackupDir`/`backupDir2` ile çalışmanın tarihli yedek
///   klasörüne taşıdıkları) oradan yerlerine geri taşınır.
///
/// Çalışmanın yüklediği dosyalar `core/transferred`'dan okunur: çalışma sürerken her yenilemede ve bitince
/// (`SyncTransferLog`), çünkü rclone o listede yalnızca son 100 bitmiş aktarımı (artı `transfers`) tutar (ölçüldü, v1.75.2:
/// 131 yüklemenin 104'ü). Biriken liste aktarım sayısını karşılamıyorsa `uploaded` nil olur ve yalnızca yedekten geri taşıma
/// sunulur. `--log-file` kullanılmaz (anayasa madde 4). Yön `srcFs`/`dstFs`'ten gelir (ölçüldü, v1.75.2, `sync/bisync` ve
/// `sync/copy`): Mac'ten sunucuya giden öğenin `dstFs`'i sunucu klasörüdür (`reportedFs`), sunucudan gelenin `srcFs`'i;
/// sunucu tarafı taşıması olmayan bağlantıda yedeğe kopya `dstFs`'i yedek klasörü olan bir "transferring" öğesidir.
public struct SyncServerUndo: Codable, Equatable, Sendable {
    /// Çalışmanın sunucudaki yedek klasörünün adı (`FolderSync.stamp`; `<uzak klasör>/.descarcator-sync-backups/` altında).
    public var backup: String
    /// Çalışmanın sunucuya yazdığı dosyalar (uzak klasöre göre) ve boyutları; hepsi bilinmiyorsa nil.
    public var uploaded: [String: Int64]?

    public init(backup: String, uploaded: [String: Int64]? = nil) {
        self.backup = backup
        self.uploaded = uploaded
    }

    /// `core/transferred` öğelerinden yüklenen dosyalar: `dstFs`'i sunucu klasörü olan hatasız "transferring" öğeleri,
    /// güvenli göreli yollarla. Hatasız "transferring" öğeleri (iki yön ve yedeğe kopyalar; rclone `transfers`'ı yalnızca
    /// başarılı aktarımlarla sayar) `expected` (`core/stats` `transfers`) kadar değilse (rclone eskileri attı), yönü
    /// bilinmeyen (`dstFs`'siz) bir öğe varsa ya da `SyncRunUndo.maxItems` aşıldıysa nil.
    /// - Parameter serverFs: Sunucu klasörünün rclone'un yazdığı biçimi (`reportedFs`).
    public static func uploads(transferred: [JSONValue], expected: Int, serverFs: String) -> [String: Int64]? {
        var files: [String: Int64] = [:]
        var transfers = 0
        for item in transferred where item["what"]?.string == "transferring" && (item["error"]?.string ?? "").isEmpty {
            transfers += 1
            guard let destination = item["dstFs"]?.string else { return nil }
            guard destination == serverFs, item["srcFs"]?.string != serverFs, let name = item["name"]?.string, isMovable(name)
            else { continue }
            files[name] = item["size"]?.int64 ?? -1
        }
        guard transfers >= expected, files.count <= SyncRunUndo.maxItems else { return nil }
        return files
    }

    /// rclone'un `core/transferred`'daki `srcFs`/`dstFs` biçimi (`fs.ConfigString`), `operations/fsinfo`'nun `Name` ve
    /// `Root`'undan: yerel dosya sistemi yalnızca yoludur (bir `alias` da yerel klasörüne çözülür; ölçüldü), öbürleri `ad:kök`.
    public static func reportedFs(name: String, root: String) -> String {
        name == "local" ? root : name + ":" + root
    }

    /// Yedek klasörünün dışına çıkmayan, yedek klasörünün ya da işaret dosyasının kendisi olmayan göreli yol.
    public static func isMovable(_ path: String) -> Bool {
        SyncBackupBrowser.isSafeRelativePath(path) && path.split(separator: "/").first.map(String.init) != FolderSync.backupFolderName
            && path != FolderSync.markerName
    }

    /// Onaydan önce gösterilen sayılar ve taşınacak yollar.
    public struct Plan: Equatable, Sendable {
        /// Yedek klasörüne taşınacak, çalışmanın yazdığı dosyalar (yalnızca kaydı tam olan yüklemelerde).
        public var setAside: [String] = []
        /// Çalışmanın yedeğinden yerine geri taşınacak dosyalar. Yerlerinde bir dosya varsa önce o yedek klasörüne taşınır.
        public var restore: [String] = []
        public var isEmpty: Bool { setAside.isEmpty && restore.isEmpty }
    }

    /// - Parameter backupFiles: Çalışmanın yedek klasöründeki dosyalar, o klasöre göre (`operations/list`).
    public func plan(backupFiles: [String]) -> Plan {
        let restore = Set(backupFiles.filter(Self.isMovable))
        let written = (uploaded ?? [:]).keys.filter { Self.isMovable($0) && !restore.contains($0) }
        return Plan(setAside: written.sorted(), restore: restore.sorted())
    }

    public struct Outcome: Equatable, Sendable {
        /// Yedek klasörüne taşınan, çalışmanın yazdığı dosyalar.
        public var setAside = 0
        /// Yedekten yerine geri taşınanlar.
        public var restored = 0
        /// Çalışmadan sonra değiştiği, artık bulunmadığı ya da yeri dolu olduğu için dokunulmayanlar.
        public var kept = 0
        public var failed = 0
    }

    /// Yeni, tarihli kenara koyma klasörü (`<uzak klasör>/.descarcator-sync-backups/<şimdi>`): Yedeklere Göz At'ta görünür.
    public static func setAsideFolder(remotePath: String, date: Date = Date()) -> String {
        RemotePath.join(remotePath, FolderSync.backupFolderName + "/" + FolderSync.stamp(date))
    }

    /// Çalışmanın yedek klasörü (`<uzak klasör>/.descarcator-sync-backups/<yedek>`); ad tarih biçiminde değilse nil.
    public func backupFolder(remotePath: String) -> String? {
        guard !backup.contains("/"), Retention.date(of: backup, format: .syncBackup) != nil else { return nil }
        return RemotePath.join(remotePath, FolderSync.backupFolderName + "/" + backup)
    }
}

/// Bir çalışmanın `core/transferred` öğeleri, çalışma sürerken biriktirilir (rclone listede yalnızca son 100 bitmiş aktarımı
/// tutar). Yalnızca "transferring" öğeleri tutulur (iki yönlü çalışma her dosya için "listing file" öğesi de yazar; ölçüldü).
/// Aynı aktarım her okumada yeniden görünür: ad, boyut, iki taraf, iş ve başlama zamanı aynıysa bir öğedir; son görülen
/// hâli (hata, bitiş) kalır. En çok `limit` öğe; aşılırsa `overflowed` (liste güvenilmez).
public struct SyncTransferLog: Equatable, Sendable {
    public static let limit = SyncRunUndo.maxItems * 2
    /// rclone iş kimliği: yeniden başlayan çalışmanın (yeni iş) öğeleri öncekilerle karışmaz.
    public let job: Int
    private var entries: [String: JSONValue] = [:]
    private var order: [String] = []
    public private(set) var overflowed = false

    public init(job: Int) {
        self.job = job
    }

    public var items: [JSONValue] { order.compactMap { entries[$0] } }

    public mutating func add(_ transferred: [JSONValue]) {
        for item in transferred where item["what"]?.string == "transferring" {
            let key = ["what", "name", "size", "srcFs", "dstFs", "group", "started_at"]
                .map { item[$0].map { "\($0)" } ?? "-" }.joined(separator: "\u{1}")
            if entries[key] == nil {
                guard order.count < Self.limit else {
                    overflowed = true
                    continue
                }
                order.append(key)
            }
            entries[key] = item
        }
    }
}

/// Sunucu tarafı taşımaların soyutlaması (testler gerçek rclone'la `alias` bağlantısı kullanır).
public protocol SyncServerMover: Sendable {
    /// Öğenin boyutu; yoksa nil, klasörse -2.
    func size(at path: String) async throws -> Int64?
    /// Hedef boş değilse hata atar; hiçbir şeyin üzerine yazmaz.
    func move(from source: String, to destination: String) async throws
}

extension SyncServerUndo {
    /// Onaylanan plan uygulanır; her öğe yeniden denetlenir. Önce çalışmanın yazdığı dosyalar (boyutu kayıttakinden farklıysa
    /// kalır) ve geri gelecek dosyaların yerindeki sürümler kenara, sonra yedekteki sürümler yerlerine. Hiçbir şey silinmez.
    /// - Parameters: remotePath: Çiftin uzak klasörü; setAside: `setAsideFolder` yolu.
    public func undo(_ plan: Plan, remotePath: String, setAside folder: String, mover: some SyncServerMover) async -> Outcome {
        var outcome = Outcome()
        guard let backup = backupFolder(remotePath: remotePath) else {
            outcome.kept = plan.setAside.count + plan.restore.count
            return outcome
        }
        for path in plan.setAside where Self.isMovable(path) {
            do {
                // Artık bulunmayan ya da çalışmadan sonra değişen dosya kalır.
                guard try await setAsideIfUnchanged(path, remotePath: remotePath, folder: folder, mover: mover) else {
                    outcome.kept += 1
                    continue
                }
                outcome.setAside += 1
            } catch {
                outcome.failed += 1
            }
        }
        for path in plan.restore where Self.isMovable(path) {
            let source = RemotePath.join(backup, path)
            let destination = RemotePath.join(remotePath, path)
            do {
                guard let size = try await mover.size(at: source), size != -2 else {
                    outcome.kept += 1
                    continue
                }
                // Yerindeki sürüm (çalışmanın yazdığı) önce kenara; değiştiyse ya da klasörse ikisi de kalır.
                if try await mover.size(at: destination) != nil {
                    guard try await setAsideIfUnchanged(path, remotePath: remotePath, folder: folder, mover: mover) else {
                        outcome.kept += 1
                        continue
                    }
                    outcome.setAside += 1
                }
                try await mover.move(from: source, to: destination)
                outcome.restored += 1
            } catch {
                outcome.failed += 1
            }
        }
        return outcome
    }

    /// Dosya varsa, klasör değilse ve boyutu kayıttakiyle aynıysa (kayıt yoksa denetlenmez) kenara koyma klasörüne taşınır.
    private func setAsideIfUnchanged(_ path: String, remotePath: String, folder: String, mover: some SyncServerMover) async throws -> Bool {
        let current = RemotePath.join(remotePath, path)
        guard let size = try await mover.size(at: current), size != -2 else { return false }
        if let recorded = uploaded?[path], recorded >= 0, recorded != size { return false }
        try await mover.move(from: current, to: RemotePath.join(folder, path))
        return true
    }
}

/// rclone'la sunucu tarafı taşıma: `operations/stat` (eksik üst klasörde de `item: null`, ölçüldü) ve `RcloneClient.move`
/// (hedef boş değilse `RemoteFileError.exists`, sonra `operations/movefile`; eksik üst klasörleri rclone oluşturur).
public struct RcloneServerMover: SyncServerMover {
    let client: RcloneClient
    let remote: RemoteConnection

    public init(client: RcloneClient, remote: RemoteConnection) {
        self.client = client
        self.remote = remote
    }

    public func size(at path: String) async throws -> Int64? {
        guard let entry = try await client.stat(remote, path: path) else { return nil }
        return entry.isDirectory ? -2 : entry.size ?? -1
    }

    public func move(from source: String, to destination: String) async throws {
        try await client.move(remote, from: source, to: destination, isDirectory: false)
    }
}
