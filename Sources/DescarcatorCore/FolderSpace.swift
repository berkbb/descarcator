// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// Ekleme sayfalarında seçilen klasörün diski ve boş alanı (madde 83; Copiator'ın hedef özeti). Klasör henüz yoksa
/// (kural klasörü, tarih alt klasörü) en yakın var olan üst klasörün diski okunur. Okuma diske dokunur: ana aktörün
/// dışında çağrılır; takılı olmayan bir diskin klasörü için uygulama okumayı hiç başlatmaz (boş bağlama noktasının
/// üstü başlangıç diskidir, yanlış bir boş alan gösterirdi).
public struct FolderSpace: Equatable, Sendable {
    /// Diskin gösterilen adı ("Macintosh HD").
    public var volumeName: String
    public var capacity: DiskCapacity

    public init(volumeName: String, capacity: DiskCapacity) {
        self.volumeName = volumeName
        self.capacity = capacity
    }

    /// Madde 67'nin payı: sistem için boş bırakılan alan.
    public var reserve: Int64 { DiskSpace.reserve(forVolumeCapacity: capacity.total) }

    /// `needed` bayt payı bozmadan sığar mı; boyut bilinmiyorsa (nil) sığar sayılır.
    public func fits(_ needed: Int64?) -> Bool {
        guard let needed else { return true }
        return DiskSpace.hasRoom(needed: needed, available: capacity.available, reserve: reserve)
    }

    /// Klasörün (ya da var olan en yakın üst klasörünün) diski. Sembolik bağlantılar izlenmez: yalnızca `lstat` ile bir
    /// klasör olduğu görülen yol okunur. Okunamazsa nil.
    public static func read(folder path: String) -> FolderSpace? {
        guard path.hasPrefix("/") else { return nil }
        var current = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        while true {
            var info = stat()
            if lstat(current.path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFDIR else { return nil }
                break
            }
            guard current.path != "/" else { return nil }
            current = current.deletingLastPathComponent()
        }
        let keys: Set<URLResourceKey> = [.volumeLocalizedNameKey, .volumeNameKey, .volumeAvailableCapacityForImportantUsageKey,
                                         .volumeAvailableCapacityKey, .volumeTotalCapacityKey]
        guard let values = try? current.resourceValues(forKeys: keys) else { return nil }
        let total = values.volumeTotalCapacity.map(Int64.init)
        let available: Int64
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            available = important
        } else if let plain = values.volumeAvailableCapacity {
            available = Int64(plain)
        } else {
            return nil
        }
        let name = values.volumeLocalizedName ?? values.volumeName ?? "/"
        return FolderSpace(volumeName: name, capacity: DiskCapacity(available: available, total: total))
    }
}
