// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Time Machine dışlaması (madde 458): macOS'un yapışkan "yedekten dışla" işareti (`isExcludedFromBackup`, klasörün
/// `com.apple.metadata:com_apple_backup_excludeItem` özniteliği) klasörün kendisine yazılır; klasör taşınsa da kalır,
/// yönetici izni ve `tmutil` gerekmez, içindekiler de yedeklenmez (Copiator 55e4abc `TimeMachineExclusion`). Yalnızca
/// uygulamanın kendi klasörleri işaretlenir: yarım indirme klasörü (madde 22) ve isteğe bağlı olarak eşitleme yedekleri.
public enum BackupExclusion {
    /// Kullanıcının seçtiği bir klasör için karar.
    public enum Verdict: Equatable, Sendable {
        /// Uygulamanın klasörü: işaretlenir.
        case exclude
        /// İndirmelerin saklandığı bir klasör bu klasördür ya da içindedir: uygulamanın işareti kaldırılır (Time Machine
        /// o indirmeleri yedeklesin).
        case include
        /// Kullanıcının klasörü (kök, bir diskin kökü, ev klasörü ve standart klasörleri, varsayılan indirme klasörü) ya
        /// da var olmayan bir klasör: hiç dokunulmaz.
        case leave
    }

    /// Ev klasöründe hiç dokunulmayan standart klasörler.
    static let standardHomeFolders = ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public"]

    /// İşareti yazar ya da kaldırır. - Returns: İşaret istenen durumda mı (klasör yoksa false).
    @discardableResult
    public static func set(_ excluded: Bool, on folder: URL) -> Bool {
        var url = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = excluded
        guard (try? url.setResourceValues(values)) != nil else { return false }
        return isExcluded(folder) == excluded
    }

    public static func isExcluded(_ folder: URL) -> Bool {
        var url = folder
        url.removeAllCachedResourceValues()
        return (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) == true
    }

    /// - Parameters:
    ///   - userFolders: Kendisine hiç dokunulmayan klasörler (varsayılan indirme klasörü); onları içeren klasör `include`.
    ///   - dataFolders: İndirmelerin saklandığı klasörler (kuralların, eşitleme çiftlerinin, aktarımların klasörleri): bu
    ///     klasör onlardan biriyse ya da onları içeriyorsa `include`.
    ///   - home: Ev klasörü; kendisi, onu içeren bir klasör ve standart klasörleri `leave`.
    public static func verdict(for folder: URL, userFolders: [URL], dataFolders: [URL], home: URL) -> Verdict {
        let mounts = EngineSandbox.localNFSMounts()
        func key(_ url: URL) -> String { EngineSandbox.resolved(url, avoiding: mounts).path }
        let path = key(folder)
        var isDirectory: ObjCBool = false
        guard path != "/", FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return .leave }
        if (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isVolumeKey]).isVolume) == true { return .leave }
        let homePath = key(home)
        if homePath == path || homePath.hasPrefix(path + "/") { return .leave }
        if standardHomeFolders.contains(where: { key(home.appendingPathComponent($0, isDirectory: true)) == path }) { return .leave }
        let users = userFolders.map(key)
        if users.contains(path) { return .leave }
        let holdsData = (users + dataFolders.map(key)).contains { $0 == path || $0.hasPrefix(path + "/") }
        return holdsData ? .include : .exclude
    }
}
