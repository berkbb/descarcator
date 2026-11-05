// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Time Machine dışlaması (madde 458)

/// Yarım indirme klasörü (madde 22) Time Machine dışında tutulur: yarım torrent verisi saatlik yedekleri şişirir ve bitince
/// zaten taşınır. Mac'teki eşitleme yedekleri (`<destek>/SyncBackups`) Ayarlar'daki seçenekle aynı biçimde tutulur. İşaret
/// yapışkandır (`BackupExclusion`); klasör seçilince ya da oluşturulunca ve her açılışta yeniden yazılır. Klasörler ana
/// aktörde seçilir, dosya sistemine ana aktörün dışında dokunulur. Kullanıcının klasörlerine (varsayılan indirme klasörü,
/// ev klasörü ve standart klasörleri, bir diskin kökü) hiç dokunulmaz; indirmelerin saklandığı bir klasör yarım klasörün
/// kendisi ya da içindeyse işaret kaldırılır (`BackupExclusion.verdict`).
extension AppModel {
    /// İndirmelerin saklandığı klasörler: kuralların, eşitleme çiftlerinin ve listedeki aktarımların (yarım klasördekilerin
    /// bitince taşınacağı) klasörleri.
    var backupDataFolders: [URL] {
        var paths = settings.folderRules.map(\.folder)
        paths += syncPairs.map(\.localPath)
        paths += records.values.compactMap { $0.finalDirectory ?? $0.directory }
        return Set(paths.filter { $0.hasPrefix("/") }).sorted().map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// - Parameter released: Ayarlar'da bırakılan önceki yarım klasör: işaretini uygulama yazdığı için kaldırılır
    ///   (kullanıcının klasörlerine yine dokunulmaz).
    func applyBackupExclusions(released: URL? = nil) async {
        let incomplete = settings.incompleteDirectory
        let users = [settings.downloadDirectory]
        let data = backupDataFolders
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let syncBackups = syncBackupsDirectory
        let syncBackupsExcluded = settings.syncBackupsOutOfTimeMachine
        await Task.detached(priority: .utility) {
            if let released, released.standardizedFileURL.path != incomplete?.standardizedFileURL.path,
               BackupExclusion.verdict(for: released, userFolders: users, dataFolders: data, home: home) != .leave {
                BackupExclusion.set(false, on: released)
            }
            if let incomplete {
                switch BackupExclusion.verdict(for: incomplete, userFolders: users, dataFolders: data, home: home) {
                case .exclude: BackupExclusion.set(true, on: incomplete)
                case .include: BackupExclusion.set(false, on: incomplete)
                case .leave: break
                }
            }
            // Uygulamanın kendi klasörü: seçenek ne diyorsa o (yoksa ilk eşitlemede oluşturulup işaretlenir).
            if FileManager.default.fileExists(atPath: syncBackups.path) {
                BackupExclusion.set(syncBackupsExcluded, on: syncBackups)
            }
        }.value
    }

    /// Ayarlar'dan: eşitleme yedekleri Time Machine dışında tutulsun mu.
    @discardableResult
    func setSyncBackupsOutOfTimeMachine(_ excluded: Bool) -> Task<Void, Never> {
        settings.syncBackupsOutOfTimeMachine = excluded
        return Task { await applyBackupExclusions() }
    }
}
