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
///
/// Çalışmanın oluşturduğu klasörler (2026-11-07): kenara konan dosyaların uzak klasörün içindeki üst klasörlerinden, geri
/// yüklenecek bir dosyanın üst klasörü olmayanlar (`createdFolders`; o dosya çalışmadan önce oradaydı). Böyle bir klasörde
/// çalışmanın değişmemiş yüklemelerinden başka dosya yoksa klasör bütün olarak kenara koyma klasöründe aynı yere taşınır
/// (`moveFolder`: rclone `sync/move`, `createEmptySrcDirs` ve `deleteEmptySrcDirs`; hedef boş olmalı): bu, dosyaları kenara
/// koyup boş kalan klasörü taşımakla aynıdır. Dosyalardan sonra taşınamaz: hedef klasör varken (kenara konan dosyalar
/// oradadır) rclone kaynak klasörü yerinde bırakır (ölçüldü, v1.75.2, `alias`). Taşınamayan ve boş kalan klasör yerinde
/// kalır ve sayılır; hiçbir klasör silinmez.
///
/// Kanıt (2026-11-07): klasör ancak çalışmadan önce sunucuda olmadığı biliniyorsa taşınır (`newFolders`). Çalışma başlarken
/// sunucu klasöründeki klasörler bir kez listelenir (`RcloneClient.serverFolders`); bisync'in listeleri yalnızca dosyaları
/// tutar (ölçüldü, v1.75.2: önceden boş olan klasör de yüklemelerin klasörleri de `.path2.lst`'te yoktur), kanıt olamaz.
/// Kanıtı olmayan (eski kayıt, okunamayan ya da sınırı aşan liste) klasör yerinde kalır ve boş kalırsa sayılır.
public struct SyncServerUndo: Codable, Equatable, Sendable {
    /// Çalışmanın sunucudaki yedek klasörünün adı (`FolderSync.stamp`; `<uzak klasör>/.descarcator-sync-backups/` altında).
    public var backup: String
    /// Çalışmanın sunucuya yazdığı dosyalar (uzak klasöre göre) ve boyutları; hepsi bilinmiyorsa nil.
    public var uploaded: [String: Int64]?
    /// Yüklemelerin üst klasörlerinden çalışmadan önce sunucuda olmayanlar (uzak klasöre göre); kanıt yoksa nil (eski kayıtlar).
    public var newFolders: [String]?

    public init(backup: String, uploaded: [String: Int64]? = nil, newFolders: [String]? = nil) {
        self.backup = backup
        self.uploaded = uploaded
        self.newFolders = newFolders
    }

    /// Yolun uzak klasörün içindeki üst klasörleri ("a/b/c.txt" → "a", "a/b").
    static func ancestors(_ path: String) -> [String] {
        let parts = path.split(separator: "/").map(String.init).dropLast()
        return parts.indices.map { parts[parts.startIndex...$0].joined(separator: "/") }
    }

    /// Yüklenen dosyaların, çalışmadan önceki klasör listesinde (`existing`) olmayan üst klasörleri; `SyncRunUndo.maxItems`
    /// aşılırsa nil (kanıt yok).
    public static func newFolders(uploaded: some Collection<String>, existing: Set<String>) -> [String]? {
        let folders = Set(uploaded.filter(isMovable).flatMap(ancestors)).subtracting(existing)
        return folders.count <= SyncRunUndo.maxItems ? folders.sorted() : nil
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
        /// Kenara konan, çalışmanın oluşturduğu klasörler (içlerindeki dosyalar `setAside`'da sayılır).
        public var foldersSetAside = 0
        /// Çalışmanın oluşturduğu, boş kalan ama taşınamayan klasörler: yerlerinde kalır.
        public var foldersKept = 0
    }

    /// Çalışmanın oluşturmuş olabileceği klasörler (uzak klasöre göre, en sığdan): kenara konacak dosyaların üst klasörleri;
    /// geri yüklenecek bir dosyanın üst klasörü çalışmadan önce vardı, alınmaz.
    public static func createdFolders(_ plan: Plan) -> [String] {
        let existed = Set(plan.restore.filter(isMovable).flatMap(ancestors))
        let folders = Set(plan.setAside.filter(isMovable).flatMap(ancestors)).subtracting(existed)
        return folders.sorted { ($0.split(separator: "/").count, $0) < ($1.split(separator: "/").count, $1) }
    }

    /// `createdFolders`'tan çalışmanın oluşturduğu kanıtlananlar (`newFolders`) taşınabilir; kanıt yoksa hepsi `unproven`
    /// olur (yerinde kalır, boş kalırsa sayılır). Kanıt varken listede olmayan klasör çalışmadan önce vardı: kalır, sayılmaz.
    public func provenFolders(_ plan: Plan) -> (created: [String], unproven: [String]) {
        let candidates = Self.createdFolders(plan)
        guard let newFolders else { return ([], candidates) }
        let proven = Set(newFolders)
        return (candidates.filter(proven.contains), [])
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
    /// Klasörün altındaki dosyalar (klasöre göre yol → boyut, özyinelemeli; alt klasörler sayılmaz).
    func files(under folder: String) async throws -> [String: Int64]
    /// Klasör taşıması; hedef boş değilse hata atar. Hiçbir şey silinmez.
    func moveFolder(from source: String, to destination: String) async throws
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
        var (moved, unsure) = await setAsideCreatedFolders(plan, remotePath: remotePath, folder: folder, mover: mover, outcome: &outcome)
        // Kanıtı olmayan klasörler taşınmaz: dosyaları kenara konduktan sonra boş kalırlarsa yerinde kalır ve sayılır.
        unsure += provenFolders(plan).unproven
        for path in plan.setAside where Self.isMovable(path) && !moved.contains(where: { path.hasPrefix($0 + "/") }) {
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
        // Taşınamayan klasörler: dosyaları kenara konduktan sonra boş kalanlar yerinde kalır ve sayılır.
        var counted: [String] = []
        for created in unsure.sorted(by: { ($0.split(separator: "/").count, $0) < ($1.split(separator: "/").count, $1) })
            where !counted.contains(where: { created.hasPrefix($0 + "/") }) {
            let current = RemotePath.join(remotePath, created)
            guard (try? await mover.size(at: current)) == -2, (try? await mover.files(under: current))?.isEmpty == true else { continue }
            counted.append(created)
            outcome.foldersKept += 1
        }
        return outcome
    }

    /// Çalışmanın oluşturduğu, yalnızca onun değişmemiş yüklemelerini tutan klasörler bütün olarak kenara konur (en sığdan;
    /// taşınan klasörün içindekilere yeniden bakılmaz). - Returns: taşınanlar ve taşınamayıp sonra yeniden bakılacaklar.
    private func setAsideCreatedFolders(_ plan: Plan, remotePath: String, folder: String, mover: some SyncServerMover,
                                        outcome: inout Outcome) async -> (moved: [String], unsure: [String]) {
        let planned = Set(plan.setAside)
        var moved: [String] = []
        var unsure: [String] = []
        for created in provenFolders(plan).created where !moved.contains(where: { created.hasPrefix($0 + "/") }) {
            let current = RemotePath.join(remotePath, created)
            let target = RemotePath.join(folder, created)
            do {
                let files = try await mover.files(under: current)
                // Başka bir dosya (çalışmadan önce vardı ya da sonra kondu) ya da sonradan değişen bir yükleme: klasör kalır.
                guard files.allSatisfy({ file in
                    let path = created + "/" + file.key
                    guard planned.contains(path) else { return false }
                    let recorded = uploaded?[path] ?? -1
                    return recorded < 0 || recorded == file.value
                }) else { continue }
                guard try await mover.size(at: target) == nil else {
                    unsure.append(created)
                    continue
                }
                try await mover.moveFolder(from: current, to: target)
                moved.append(created)
                outcome.setAside += files.count
                // Klasör taşımasını desteklemeyen arka uçta rclone boş kaynak klasörü bırakabilir: yerinde kalır, sayılır.
                if try await mover.size(at: current) == nil { outcome.foldersSetAside += 1 } else { outcome.foldersKept += 1 }
            } catch {
                unsure.append(created)
            }
        }
        return (moved, unsure)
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

    /// Bir özyinelemeli `operations/list`.
    public func files(under folder: String) async throws -> [String: Int64] {
        let folder = RemotePath.normalized(folder)
        var files: [String: Int64] = [:]
        for entry in try await client.listRecursively(remote, path: folder) where !entry.isDirectory {
            let path = RemotePath.normalized(entry.path)
            guard path.hasPrefix(folder + "/") else { continue }
            files[String(path.dropFirst(folder.count + 1))] = entry.size ?? -1
        }
        return files
    }

    /// `RcloneClient.move` klasörde: `sync/move`, `createEmptySrcDirs` ve `deleteEmptySrcDirs` ile (hedef önce boş bulunmalı).
    public func moveFolder(from source: String, to destination: String) async throws {
        try await client.move(remote, from: source, to: destination, isDirectory: true)
    }
}

extension RcloneClient {
    /// Madde 501: çalışma başlamadan sunucu klasöründeki klasörler (uzak klasöre göre; `.descarcator-sync-backups` süzgeçle
    /// dışarıda, içine inilmez): tek bir özyinelemeli `operations/list` (`dirsOnly`; ölçüldü, v1.75.2 `alias`: 300 klasör
    /// 50 ms). Klasör yoksa boş küme; `SyncRunUndo.maxItems`'tan çok klasör varsa nil (kanıt yok).
    public func serverFolders(of run: SyncRun) async throws -> Set<String>? {
        let (_, status) = try await runJobStatus("operations/list", [
            "fs": .string(run.remoteFs), "remote": .string(""),
            "opt": ["recurse": true, "dirsOnly": true, "noModTime": true, "noMimeType": true],
            "_filter": ["FilterRule": [.string("- /" + FolderSync.backupFolderName + "/**")]],
        ], poll: .milliseconds(200))
        guard status.success else {
            if (status.error ?? "").contains("directory not found") { return [] }
            throw RPCError.engine(status.error ?? "")
        }
        let list = status.output?["list"]?.array ?? []
        guard list.count <= SyncRunUndo.maxItems else { return nil }
        return Set(list.compactMap { $0["Path"]?.string.map(RemotePath.normalized) }
            .filter { !$0.isEmpty && $0 != FolderSync.backupFolderName && !$0.hasPrefix(FolderSync.backupFolderName + "/") })
    }
}
