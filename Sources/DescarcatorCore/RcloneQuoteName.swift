// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

// MARK: - rclone'un kaçış karakteri yerel adlarda (2026-11-07)

/// `‛` (U+201B) rclone'un kendi kodlama tırnağıdır. Ölçüldü (rclone v1.75.2, testin klasörü, 2026-11-07): `x‛y.txt` adlı
/// yerel dosya `lsf`'de `x‛‛y.txt` olarak listelenir ve yüklenemez: klasör yüklemesi "failed to open source object: lstat
/// …/x‛‛y.txt: no such file or directory", tek dosya "error reading source root directory: directory not found" verir.
/// `--local-encoding` varsayılanı (`Slash,InvalidUtf8,Dot`), `None`, `Slash,Dot` ve `Slash` aynı hatayı verir; yalnızca
/// `Raw` dosyayı kopyalar, ama o seçenek her yerel klasörün öbür adlarını da değiştirir (`／`, `．` ve geçersiz UTF-8
/// artık çözülmez). Bu yüzden böyle bir öğe yüklenmeden önce reddedilir ve adı söylenir; klasör yüklemesi yarıda kalmaz.
public enum RcloneQuoteName {
    /// rclone'un tırnak karakteri.
    public static let quote: Unicode.Scalar = "\u{201B}"

    public static func contains(_ name: String) -> Bool { name.unicodeScalars.contains(quote) }

    /// Öğenin kendisinin ya da (klasörse) içindeki bir öğenin adı `‛` içeriyorsa onun öğenin adıyla başlayan yolu
    /// ("klasör/alt/x‛y.txt"); yoksa nil. `readdir` ile (madde 85), en çok `limit` öğe okunur. Bağlar yalnızca
    /// `followLinks` ile izlenir (yüklemenin "Bağları izle" seçimi; rclone `copy_links` bağlı klasörün içindekileri bağın
    /// yolunda gönderir, 2026-11-07'de ölçüldü: `linked/l‛‛m.txt` bulunamaz); bağın kendi adı her zaman denetlenir.
    public static func firstPath(in item: URL, followLinks: Bool = false, limit: Int = LocalFolderSnapshot.maxFiles) -> String? {
        let top = item.lastPathComponent
        if contains(top) { return top }
        return walk(item, followLinks: followLinks, limit: limit, stopAtFirst: true).first.map { top + "/" + $0.path }
    }

    /// Eşitlenen klasörün içinde adı `‛` içeren öğelerin köke göre yolları (böyle bir klasörün içine inilmez: kuralı
    /// bütününü dışlar), sıralı. Madde 31'in Mac'ten sunucuya ve iki yönlü çiftleri için (2026-11-07).
    public static func paths(in folder: URL, followLinks: Bool = false, limit: Int = LocalFolderSnapshot.maxFiles) -> [Found] {
        walk(folder, followLinks: followLinks, limit: limit, stopAtFirst: false).sorted { $0.path < $1.path }
    }

    /// Bulunan öğe: köke göre yol (diskteki adlarla) ve klasör mü.
    public struct Found: Codable, Equatable, Hashable, Sendable {
        public var path: String
        public var isDirectory: Bool

        public init(path: String, isDirectory: Bool) {
            self.path = path
            self.isDirectory = isDirectory
        }
    }

    /// rclone'un bu öğeyi atlaması için köke bağlı dışlama kuralı. rclone v1.75.2 yerel `x‛y.txt`'i `x‛‛y.txt` diye
    /// listeler ve kural bu adla eşleşir (ölçüldü, `alias` bağlantıları, 2026-11-07: `/x‛y.txt` eşleşmez ve kopya "errno -1"
    /// ile biter; `/x‛‛y.txt`, `/sub/q‛‛r.txt` ve klasör için `/d‛‛ir/**` ile `copy`, `copy -L` ve `bisync --resync` 0 ile
    /// biter, öbür dosyalar eşitlenir). - Parameter standardNames: Kodlamalı yerel taraf (madde 420, `PortableEncoding`).
    public static func excludeRule(_ item: Found, standardNames: Bool = false) -> String {
        let path = standardNames ? PortableEncoding.standardPath(item.path) : item.path
        let rclonePath = path.replacingOccurrences(of: String(Character(quote)), with: String(Character(quote)) + String(Character(quote)))
        return RclonePartials.excludeRule(rclonePath) + (item.isDirectory ? "/**" : "")
    }

    /// `readdir` yürüyüşü; izlenen bağlar için ziyaret edilen klasörler (aygıt ve inode) tutulur, döngü olmaz.
    private static func walk(_ root: URL, followLinks: Bool, limit: Int, stopAtFirst: Bool) -> [Found] {
        var rootInfo = stat()
        let rootIsFolder = (followLinks ? stat(root.path, &rootInfo) : lstat(root.path, &rootInfo)) == 0
            && rootInfo.st_mode & S_IFMT == S_IFDIR
        guard rootIsFolder else { return [] }
        var visited: Set<[UInt64]> = [[UInt64(UInt32(bitPattern: rootInfo.st_dev)), UInt64(rootInfo.st_ino)]]
        var found: [Found] = []
        var seen = 0
        var folders = [""]
        while let relative = folders.popLast(), seen < limit {
            let folder = relative.isEmpty ? root.path : root.path + "/" + relative
            for name in DirectoryEntries.names(atPath: folder) ?? [] where seen < limit {
                seen += 1
                let path = relative.isEmpty ? name : relative + "/" + name
                var entry = stat()
                guard lstat(root.path + "/" + path, &entry) == 0 else { continue }
                if entry.st_mode & S_IFMT == S_IFLNK, followLinks {
                    var target = stat()
                    if stat(root.path + "/" + path, &target) == 0 { entry = target }
                }
                let isFolder = entry.st_mode & S_IFMT == S_IFDIR
                if contains(name) {
                    found.append(Found(path: path, isDirectory: isFolder))
                    if stopAtFirst { return found }
                    continue
                }
                if isFolder, visited.insert([UInt64(UInt32(bitPattern: entry.st_dev)), UInt64(entry.st_ino)]).inserted {
                    folders.append(path)
                }
            }
        }
        return found
    }
}
