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
    /// ("klasör/alt/x‛y.txt"); yoksa nil. `readdir` ile (madde 85), bağlar izlenmez (bağın adı denetlenir), en çok `limit`
    /// öğe okunur.
    public static func firstPath(in item: URL, limit: Int = LocalFolderSnapshot.maxFiles) -> String? {
        let top = item.lastPathComponent
        if contains(top) { return top }
        var info = stat()
        guard lstat(item.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        var seen = 0
        var folders = [""]
        while let relative = folders.popLast(), seen < limit {
            let folder = relative.isEmpty ? item.path : item.path + "/" + relative
            for name in DirectoryEntries.names(atPath: folder) ?? [] where seen < limit {
                seen += 1
                let path = relative.isEmpty ? name : relative + "/" + name
                if contains(name) { return top + "/" + path }
                var entry = stat()
                if lstat(item.path + "/" + path, &entry) == 0, entry.st_mode & S_IFMT == S_IFDIR { folders.append(path) }
            }
        }
        return nil
    }
}
