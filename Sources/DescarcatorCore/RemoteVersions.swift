// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Üzerine yazılan uzak öğenin önceki sürümünün yeri (Cyberduck'ın ve Mountain Duck'ın sürüm saklaması gibi): rclone
/// `--backup-dir` ve tarihli `--suffix`, çağrıya özgü `_config` ile verilir. Önceki sürüm, öğenin klasöründeki gizli
/// ".descarcator-versions" klasörüne "ad-v2026-10-25-121000-000.uzantı" adıyla taşınır (rclone'un S3 ve B2 sürüm adlarıyla
/// aynı biçim, UTC). Sunucuda taşınır; çoğu arka uçta veri yeniden gönderilmez.
public struct RemoteBackup: Codable, Equatable, Sendable {
    /// rclone yolu: "ad:klasör/.descarcator-versions" (klasörlerde sonuna klasörün adı eklenir).
    public var directory: String
    /// "-v2026-10-25-121000-000"
    public var suffix: String

    public static let folderName = ".descarcator-versions"

    public init(directory: String, suffix: String) {
        self.directory = directory
        self.suffix = suffix
    }

    /// `folder` klasöründeki `name` adlı öğenin üzerine yazılırken eski sürümün yeri. Dosyalarda rclone hedefin
    /// `remote:folder` köküne göre yolunu ("ad") ekler; klasörlerde (`sync/copy`) hedef klasörün içindeki yollar eklenir,
    /// bu yüzden yedek klasörüne klasörün adı da eklenir.
    public static func item(named name: String, isDirectory: Bool, in folder: String, on remote: RemoteConnection,
                            at date: Date = Date()) -> RemoteBackup {
        let base = RemotePath.join(folder, folderName)
        return RemoteBackup(directory: remote.fs + (isDirectory ? RemotePath.join(base, name) : base), suffix: suffix(for: date))
    }

    /// rclone'un sürüm biçimi: "-v2006-01-02-150405-000" (UTC, milisaniyeyle).
    public static func suffix(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "'-v'yyyy-MM-dd-HHmmss-SSS"
        return formatter.string(from: date)
    }

    /// Önceki sürümün adı: "index.php" + "-v…" → "index-v….php" (rclone `SuffixKeepExtension` gibi son uzantı korunur;
    /// uzantısız ve noktayla başlayan adlarda sona eklenir).
    public static func versionName(of name: String, suffix: String) -> String {
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty, !(name.hasPrefix(".") && !name.dropFirst().contains(".")) else { return name + suffix }
        return (name as NSString).deletingPathExtension + suffix + "." + ext
    }

    /// Bu yedeğin `folder` klasöründeki dosya için tam yolu (bağlantı adı olmadan): "public_html/.descarcator-versions/index-v….php".
    public func path(forFileNamed name: String, on remote: RemoteConnection) -> String {
        RemotePath.join(directory.hasPrefix(remote.fs) ? String(directory.dropFirst(remote.fs.count)) : directory,
                        Self.versionName(of: name, suffix: suffix))
    }

    /// Çağrının `_config` değerleri.
    public var config: [String: JSONValue] {
        ["BackupDir": .string(directory), "Suffix": .string(suffix), "SuffixKeepExtension": true]
    }
}

/// Bir uzak dosyanın önceki sürümü: Descarcator'ın sakladığı (".descarcator-versions") ya da arka ucun kendisinin tuttuğu
/// (S3 ve B2 sürümleri, rclone `versions` seçeneğiyle listelenir).
public struct RemoteVersion: Identifiable, Hashable, Sendable {
    public enum Source: String, Sendable {
        /// Descarcator üzerine yazarken sakladı.
        case descarcator
        /// Sunucu (S3 sürümlemesi, B2) tuttu.
        case server
    }

    /// Sürümün okunacağı rclone "fs" adı ("ad:" ya da "ad,versions=true:").
    public let fs: String
    /// Sürüm nesnesinin `fs`'e göre yolu.
    public let path: String
    public let size: Int64?
    /// Sürümün tarihi (adından).
    public let date: Date
    public let source: Source

    public var id: String { fs + path }
    public var name: String { RemotePath.lastComponent(path) }

    public init(fs: String, path: String, size: Int64?, date: Date, source: Source) {
        self.fs = fs
        self.path = path
        self.size = size
        self.date = date
        self.source = source
    }
}

public enum RemoteVersions {
    /// Sürümlerini arka ucun kendisi tutan bağlantı türleri (rclone `versions` seçeneği).
    public static func serverKeepsVersions(type: String) -> Bool { ["s3", "b2"].contains(type) }

    /// Eski sürümleri de listeleyen "fs" adı ("ad,versions=true:"). Bağlantı adları virgül ya da iki nokta içeremez.
    public static func versionsFs(of remote: RemoteConnection) -> String { "\(remote.name),versions=true:" }

    private static let pattern = try! NSRegularExpression(pattern: #"^(.*)-v(\d{4})-(\d{2})-(\d{2})-(\d{2})(\d{2})(\d{2})-(\d{3})(.*)$"#)

    /// `candidate`, `name` adlı dosyanın bir sürümüyse tarihi: "rapor-v2026-10-25-121000-000.pdf" → 2026-10-25 12:10:00 UTC.
    /// Uzantı bölünmesi rclone'a göre değişebilir ("arsiv.tar-v….gz" ya da "arsiv-v….tar.gz"): sürüm ekinin önü ve
    /// arkası birleşince ad elde edilmelidir.
    public static func date(of candidate: String, versionOf name: String) -> Date? {
        let range = NSRange(candidate.startIndex..., in: candidate)
        guard let match = pattern.firstMatch(in: candidate, range: range) else { return nil }
        func group(_ index: Int) -> String { Range(match.range(at: index), in: candidate).map { String(candidate[$0]) } ?? "" }
        guard group(1) + group(9) == name, !group(1).isEmpty else { return nil }
        var components = DateComponents()
        components.timeZone = TimeZone(identifier: "UTC")
        components.year = Int(group(2))
        components.month = Int(group(3))
        components.day = Int(group(4))
        components.hour = Int(group(5))
        components.minute = Int(group(6))
        components.second = Int(group(7))
        components.nanosecond = (Int(group(8)) ?? 0) * 1_000_000
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: components), calendar.component(.month, from: date) == components.month else { return nil }
        return date
    }

    /// Listeden `name` adlı dosyanın sürümleri, en yeniden en eskiye.
    public static func versions(in entries: [RemoteEntry], of name: String, fs: String, source: RemoteVersion.Source) -> [RemoteVersion] {
        entries.compactMap { entry in
            guard !entry.isDirectory, let date = date(of: entry.name, versionOf: name) else { return nil }
            return RemoteVersion(fs: fs, path: entry.path, size: entry.size, date: date, source: source)
        }
        .sorted { $0.date > $1.date }
    }
}

extension RcloneClient {
    /// Dosyanın önceki sürümleri: klasördeki ".descarcator-versions" ve (S3, B2) sunucunun tuttuğu sürümler, en yeniden
    /// en eskiye. Sürüm klasörü yoksa ya da sunucu sürüm listelemiyorsa o kaynak boş sayılır; ikisi de okunamazsa hata.
    public func versions(of path: String, on remote: RemoteConnection) async throws -> [RemoteVersion] {
        let path = RemotePath.normalized(path)
        let name = RemotePath.lastComponent(path)
        let folder = RemotePath.parent(path)
        var found: [RemoteVersion] = []
        var failure: Error?
        var succeeded = false
        do {
            let backups = RemotePath.join(folder, RemoteBackup.folderName)
            if try await stat(remote, path: backups)?.isDirectory == true {
                found += RemoteVersions.versions(in: try await list(remote, path: backups), of: name, fs: remote.fs, source: .descarcator)
            }
            succeeded = true
        } catch {
            failure = error
        }
        if RemoteVersions.serverKeepsVersions(type: remote.type) {
            do {
                let fs = RemoteVersions.versionsFs(of: remote)
                let result = try await call("operations/list", ["fs": .string(fs), "remote": .string(folder),
                                                                "opt": ["filesOnly": true]], timeout: 120)
                let entries = (result["list"]?.array ?? []).compactMap(Self.entry)
                found += RemoteVersions.versions(in: entries, of: name, fs: fs, source: .server)
                succeeded = true
            } catch {
                failure = failure ?? error
            }
        }
        if !succeeded, let failure { throw failure }
        return found.sorted { $0.date > $1.date }
    }

    /// Sürümü dosyanın yerine geri yükler (sunucuda kopyalayarak). Şimdiki dosya `backup` verilmişse önceki sürüm olarak
    /// saklanır; aynı boyutlu sürüm de yazılır (`IgnoreTimes`).
    public func restore(_ version: RemoteVersion, to path: String, on remote: RemoteConnection, backup: RemoteBackup?) async throws {
        let path = RemotePath.normalized(path)
        var config: [String: JSONValue] = ["IgnoreTimes": true]
        backup?.config.forEach { config[$0.key] = $0.value }
        try await runJob("operations/copyfile", [
            "srcFs": .string(version.fs), "srcRemote": .string(version.path),
            "dstFs": .string(remote.fs + RemotePath.parent(path)), "dstRemote": .string(RemotePath.lastComponent(path)),
            "_config": .object(config),
        ])
    }
}
