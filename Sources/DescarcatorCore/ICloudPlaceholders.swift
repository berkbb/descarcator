// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// Yalnızca iCloud'da duran (dataless) dosyaları motordan önce uygulamanın indirtmesi (madde 449). Dosyalar hiç açılmaz:
/// `FileManager.startDownloadingUbiquitousItem` indirmeyi başlatır ve hemen döner, uygulama yalnızca `lstat` ile
/// bayrağın kalkmasını bekler. Süre dolunca hâlâ iCloud'da olanlar motora verilmez (dışarıda kalır ya da reddedilir).
/// Gerçek iCloud davranışı elle denenir: testler dataless bayrağını `SourceCheck` kapısıyla verir.
public enum ICloudPlaceholders {
    /// Bir istekte indirmesi başlatılan en çok öğe (geri kalanı iCloud'da kalır, dışarıda bırakılır).
    public static let maxItems = 10_000
    /// En uzun bekleme.
    public static let waitLimit: Duration = .seconds(600)
    static let pollInterval: Duration = .milliseconds(500)

    /// Öğe yalnızca iCloud'da mı (`SF_DATALESS`; bağlantı izlenmez, öğe açılmaz).
    public static func isDataless(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        return SourceCheck.isDataless(path, info)
    }

    /// İndirmeleri başlatır (en çok `maxItems`).
    /// - Returns: Başlatılamayanların sayısı (iCloud'da olmayan ya da sınırı aşan öğeler).
    @discardableResult
    public static func startDownloading(_ paths: [String]) -> Int {
        var failed = max(0, paths.count - maxItems)
        for path in paths.prefix(maxItems) {
            do {
                try FileManager.default.startDownloadingUbiquitousItem(at: URL(fileURLWithPath: path))
            } catch {
                failed += 1
            }
        }
        return failed
    }

    /// Öğeler yerel olana, süre dolana ya da görev iptal edilene kadar bekler.
    /// - Returns: Hâlâ iCloud'da olanlar.
    public static func waitUntilLocal(_ paths: [String], limit: Duration = waitLimit) async -> [String] {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: limit)
        var pending = paths
        while true {
            pending = pending.filter(isDataless)
            if pending.isEmpty || clock.now >= deadline || Task.isCancelled { return pending }
            try? await Task.sleep(for: pollInterval)
        }
    }

    /// `bytes` bayt, birimin payını (`DiskSpace.reserve`) bozmadan sığar mı. Boş alan okunamazsa false (indirme önerilmez).
    public static func fits(_ bytes: Int64, near folder: URL) -> Bool {
        guard let capacity = DiskSpace.capacity(atMountPath: folder.path) else { return false }
        return DiskSpace.hasRoom(needed: bytes, available: capacity.available,
                                 reserve: DiskSpace.reserve(forVolumeCapacity: capacity.total))
    }
}
