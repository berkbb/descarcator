// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Klasör yüklemelerinde ve eşitlemelerinde yerel sembolik bağlar (madde 103). rclone v1.75.2'de ölçüldü (2026-11-06):
/// varsayılanda her bağ "Can't follow symlink without -L/--copy-links" uyarısıyla atlanır. `_config` `CopyLinks` ana bir
/// ayar değildir (hiçbir şey değişmez); `_config` `Links` tek seferlik `rclone rc --loopback`'te bağları taşır ama `rcd`
/// yerel klasörün Fs'ini önbellekte tutar ve ayar yalnızca Fs oluşturulurken okunur (aynı klasörün sonraki işi bağları
/// yine atladı). Bu yüzden seçenek yerel yolun bağlantı dizesindedir: `:local,links:<yol>` bağları bağ olarak taşır
/// (sunucuda `<ad>.rclonelink` dosyası, Mac'e inerken yeniden bağ), `:local,copy_links:<yol>` izler (bağın gösterdiği
/// dosya ya da klasör kopyalanır); ayrı bir dize ayrı bir önbellek kaydıdır. Seçenek yalnızca yerel klasörün kaynak olduğu
/// işlerde uygulanır (klasör yüklemeleri, Mac'ten sunucuya eşitleme): kökü bir bağ olan yolda `:local,links:` "need
/// \".rclonelink\" suffix" ile başlamaz (iki yönlü eşitlemenin kısa bağı) ve izlemek Mac'e yazarken bağların gösterdiği
/// yerlere yazardı.
public enum SymlinkMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Atlanır (rclone'un varsayılanı); atlanan bağların sayısı sonuçta gösterilir.
    case skip
    /// Bağ olarak yüklenir (rclone `--links`).
    case links
    /// İzlenir: bağın gösterdiği öğe kopyalanır (rclone `--copy-links`).
    case follow

    public var id: String { rawValue }

    /// Bilinmeyen değer (daha yeni bir sürümün kaydı) atlama sayılır: kayıt okunamaz hâle gelmez.
    public init(from decoder: Decoder) throws {
        self = SymlinkMode(rawValue: (try? decoder.singleValueContainer().decode(String.self)) ?? "") ?? .skip
    }

    /// rclone'a verilen yerel yol: bağ olarak `:local,links:<yol>`, izlemede `:local,copy_links:<yol>`; atlamada ve yerel
    /// olmayan yollarda olduğu gibi.
    public func localFs(_ path: String) -> String {
        guard path.hasPrefix("/") else { return path }
        switch self {
        case .skip: return path
        case .links: return ":local,links:" + path
        case .follow: return ":local,copy_links:" + path
        }
    }

    /// Kökün altındaki sembolik bağların sayısı (`readdir`, bağlar izlenmez; madde 85). Adı dışlama desenlerinden birine
    /// uyan öğeler ve klasörler sayılmaz (yalnızca "/" içermeyen desenler, `fnmatch` ile; rclone'un `{a,b}` yazımı
    /// yaklaşık değerlendirilir). En çok `limit` öğe okunur.
    public static func count(under root: String, excluding patterns: [String] = [], limit: Int = LocalFolderSnapshot.maxFiles) -> Int {
        let names = patterns.compactMap { pattern -> String? in
            let trimmed = pattern.hasSuffix("/") ? String(pattern.dropLast()) : pattern
            return trimmed.isEmpty || trimmed.contains("/") ? nil : trimmed
        }
        func excluded(_ name: String) -> Bool { names.contains { fnmatch($0, name, 0) == 0 } }
        var links = 0
        var seen = 0
        var folders = [""]
        while let relative = folders.popLast(), seen < limit {
            let folder = relative.isEmpty ? root : root + "/" + relative
            for name in DirectoryEntries.names(atPath: folder) ?? [] where seen < limit && !excluded(name) {
                seen += 1
                let path = relative.isEmpty ? name : relative + "/" + name
                var info = stat()
                guard lstat(root + "/" + path, &info) == 0 else { continue }
                switch info.st_mode & S_IFMT {
                case S_IFLNK: links += 1
                case S_IFDIR: folders.append(path)
                default: continue
                }
            }
        }
        return links
    }
}
