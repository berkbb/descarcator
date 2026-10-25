// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import Foundation

// MARK: - Çalışma alanı (madde 41)

extension AppModel {
    /// Tarayıcıda bir klasör listelendi: son bağlantı güncellenir.
    func browserOpened(_ remote: String, path: String) {
        if settings.lastConnection != remote { settings.lastConnection = remote }
        if settings.lastConnectionPath != path { settings.lastConnectionPath = path }
    }

    /// Kenar çubuğunda seçim değişti: açılışta tarayıcının mı aktarımların mı gösterileceği.
    func sidebarSelectionChanged() {
        if settings.lastConnectionShown != isBrowsingRemote { settings.lastConnectionShown = isBrowsingRemote }
    }

    /// Açılışta son bağlantı ve klasör tarayıcıda yeniden açılır (Cyberduck'taki "çalışma alanını kaydet"). Klasör
    /// listelenemezse başlangıç klasörüne dönülür.
    func restoreWorkspace() {
        guard settings.reopenLastConnection, browser == nil, let name = settings.lastConnection,
              remotes.contains(where: { $0.name == name }) else { return }
        let path = RemotePath.normalized(settings.lastConnectionPath ?? settings.startFolder(for: name))
        restoringPath = (name, path)
        selectRemote(name, path: path)
        if settings.lastConnectionShown { sidebarSelection = .remote(name) }
    }
}
