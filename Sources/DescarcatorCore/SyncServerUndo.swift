// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Madde 501: Son Çalışmayı Sunucuda Geri Al. Bir yükleme ya da iki yönlü çalışmanın sunucuda yaptığı geri alınır, yalnızca
/// rclone'un sunucu tarafı taşımalarıyla (`operations/movefile`, hedef önce `operations/stat` ile boş bulunmalı; ölçüldü:
/// movefile var olan hedefin üzerine yazar). Sunucuda hiçbir şey silinmez:
/// - çalışmanın yazdığı dosyalar çiftin sunucudaki yedek klasöründe yeni, tarihli bir klasöre (`setAsideFolder`) taşınır;
/// - çalışmanın değiştirdiği ya da kaldırdığı dosyalar (rclone'un `BackupDir`/`backupDir2` ile çalışmanın tarihli yedek
///   klasörüne taşıdıkları) oradan yerlerine geri taşınır.
///
/// Çalışmanın yüklediği dosyalar çalışma bitince `core/transferred`'dan okunur. rclone o listede yalnızca son 100 bitmiş
/// aktarımı (artı `transfers`) tutar (ölçüldü, v1.75.2: 131 yüklemenin 104'ü); liste aktarım sayısını karşılamıyorsa
/// `uploaded` nil olur ve yalnızca yedekten geri taşıma sunulur. `--log-file` kullanılmaz (anayasa madde 4). İki yönlü
/// çalışmalarda kaydın yönü ölçülmedi: `uploaded` nil, yalnızca yedekten geri taşıma.
public struct SyncServerUndo: Codable, Equatable, Sendable {
    /// Çalışmanın sunucudaki yedek klasörünün adı (`FolderSync.stamp`; `<uzak klasör>/.descarcator-sync-backups/` altında).
    public var backup: String
    /// Çalışmanın sunucuya yazdığı dosyalar (uzak klasöre göre) ve boyutları; hepsi bilinmiyorsa nil.
    public var uploaded: [String: Int64]?

    public init(backup: String, uploaded: [String: Int64]? = nil) {
        self.backup = backup
        self.uploaded = uploaded
    }

    /// `core/transferred` öğelerinden yüklenen dosyalar: hatasız "transferring" öğeleri, güvenli göreli yollarla. Listede
    /// `expected` (`core/stats` `transfers`) kadar öğe yoksa (rclone eskileri attı) ya da `SyncRunUndo.maxItems` aşıldıysa nil.
    public static func uploads(transferred: [JSONValue], expected: Int) -> [String: Int64]? {
        var files: [String: Int64] = [:]
        for item in transferred {
            guard item["what"]?.string == "transferring", (item["error"]?.string ?? "").isEmpty,
                  let name = item["name"]?.string, isMovable(name) else { continue }
            files[name] = item["size"]?.int64 ?? -1
        }
        guard files.count >= expected, files.count <= SyncRunUndo.maxItems else { return nil }
        return files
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
