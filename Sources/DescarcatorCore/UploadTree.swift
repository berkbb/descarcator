// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// Düz klasör yüklemesinin rclone'a gönderdiği dosyalar, yerel kaynaktan bir kez okunur (madde 410'un gönderilenler
/// listesi, madde 67'nin klasör izi). Yollar rclone'un sunucuya yazdığı, yüklenen klasöre göre yollardır. Ölçüldü (rclone
/// v1.75.2, yerel `rclone serve sftp`, testin klasörü, 2026-11-07): atlamada (`skip`) bağlar gönderilmez; bağ olarak
/// (`links`) her bağ, klasörü gösteren de, `<ad>.rclonelink` dosyasıdır; izlemede (`follow`) dosyayı gösteren bağ kendi
/// adıyla, klasörü gösteren bağın içi bağın yolunun altına yazılır (`sub/ld/inner.txt`). Benzer adlarla okunan kaynakta
/// (`portableNames`, `:local,encoding=…:`) `a：b.txt` sunucuda `a:b.txt`, `sub/q？.txt` `sub/q?.txt` olur
/// (`PortableEncoding.standardPath`); kodlamasız yüklemede `a：b.txt` aynı kalır.
public enum UploadTree {
    public struct Entry: Equatable, Sendable {
        /// Sunucuda, yüklenen klasöre göre yol.
        public let path: String
        public let size: Int64
        /// Değişiklik zamanı (1970'ten bu yana saniye, kesirli).
        public let modified: Double
    }

    /// Kökün altında gönderilen dosyalar (`readdir`, madde 85; en çok `limit` dosya). Adı dışlama desenlerinden birine
    /// uyan öğelere bakılmaz (`SymlinkMode.count` gibi). İzlemede bağ döngüsüne ikinci kez inilmez (döngülü klasör zaten
    /// başlamaz, `SymlinkMode.loop`); kırık bağ atlanır. - Returns: Kök bir klasör değilse nil.
    public static func read(_ root: String, links: SymlinkMode, portableNames: Bool, excluding patterns: [String] = [],
                            limit: Int = LocalFolderSnapshot.maxFiles) -> [Entry]? {
        var rootInfo = stat()
        guard stat(root, &rootInfo) == 0, rootInfo.st_mode & S_IFMT == S_IFDIR else { return nil }
        let excluded = SymlinkMode.nameFilter(patterns)
        var entries: [Entry] = []
        func add(_ path: String, _ info: stat) {
            let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
            entries.append(Entry(path: portableNames ? PortableEncoding.standardPath(path) : path, size: Int64(info.st_size),
                                 modified: modified))
        }
        var folders: [(relative: String, ancestors: Set<FolderKey>)] = [("", [FolderKey(rootInfo)])]
        while let (relative, ancestors) = folders.popLast(), entries.count < limit {
            let folder = relative.isEmpty ? root : root + "/" + relative
            for name in DirectoryEntries.names(atPath: folder) ?? [] where entries.count < limit && !excluded(name) {
                let path = relative.isEmpty ? name : relative + "/" + name
                var info = stat()
                guard lstat(root + "/" + path, &info) == 0 else { continue }
                switch info.st_mode & S_IFMT {
                case S_IFREG:
                    add(path, info)
                case S_IFDIR:
                    folders.append((path, ancestors.union([FolderKey(info)])))
                case S_IFLNK:
                    switch links {
                    case .skip:
                        continue
                    case .links:
                        add(path + ".rclonelink", info)
                    case .follow:
                        var target = stat()
                        guard stat(root + "/" + path, &target) == 0 else { continue }
                        switch target.st_mode & S_IFMT {
                        case S_IFREG: add(path, target)
                        case S_IFDIR where !ancestors.contains(FolderKey(target)):
                            folders.append((path, ancestors.union([FolderKey(target)])))
                        default: continue
                        }
                    }
                default:
                    continue
                }
            }
        }
        return entries
    }

    /// Madde 410: öldürülen klasör yüklemesinin gönderdiği dosyaların sunucudaki yolları (`RclonePartials.folderUploadLeftovers`).
    public static func sentPaths(under root: String, links: SymlinkMode, portableNames: Bool,
                                 limit: Int = LocalFolderSnapshot.maxFiles) -> Set<String> {
        Set((read(root, links: links, portableNames: portableNames, limit: limit) ?? []).map(\.path))
    }

    /// Bir klasörün kimliği (aygıt ve inode).
    struct FolderKey: Hashable {
        let device: Int32
        let inode: UInt64
        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
        }
    }
}
