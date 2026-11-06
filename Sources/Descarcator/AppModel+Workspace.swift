// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Çalışma alanı ve geçmiş (madde 41, 52)

extension AppModel {
    /// Tarayıcıda bir klasör listelendi: geçmiş ve (yalnızca ana pencerede; madde 37) son bağlantı güncellenir. Açılışta
    /// yalnızca ana pencerenin tarayıcısı geri gelir; tarayıcı pencereleri geri yüklenmez.
    func browserOpened(_ remote: String, path: String, in session: BrowserSession? = nil) {
        if (session ?? mainBrowser).isMain {
            if settings.lastConnection != remote { settings.lastConnection = remote }
            if settings.lastConnectionPath != path { settings.lastConnectionPath = path }
        }
        settings.connectionHistory.record(remote: remote, path: path)
    }

    /// Kenar çubuğunda seçim değişti: açılışta tarayıcının mı aktarımların mı gösterileceği.
    func sidebarSelectionChanged() {
        let showedServer = settings.lastConnectionShown
        if settings.lastConnectionShown != isBrowsingRemote { settings.lastConnectionShown = isBrowsingRemote }
        // Tarayıcıya geçilince aktarım listesinin Hızlı Bakış'ı kapanır (madde 66); aktarımlara dönülünce tarayıcınınki
        // (indirmesi durur, önbelleği silinir; madde 89: önizleme gösterilen görünümündür, panel tektir).
        if isBrowsingRemote { endTransferQuickLook() } else { endQuickLook() }
        // Madde 486: sunucu gösterilirken istenmeyen parça çubukları ve ayrıntılar, listeye dönülünce beklemeden okunur.
        if showedServer, !isBrowsingRemote, isMainWindowVisible { refreshNow() }
    }

    /// Açılışta son bağlantı ve klasör tarayıcıda yeniden açılır (Cyberduck'taki "çalışma alanını kaydet"). Klasör
    /// listelenemezse başlangıç klasörüne dönülür.
    func restoreWorkspace() {
        guard settings.reopenLastConnection, mainBrowser.browser == nil, let name = settings.lastConnection,
              remotes.contains(where: { $0.name == name }) else { return }
        let path = RemotePath.normalized(settings.lastConnectionPath ?? settings.startFolder(for: name))
        mainBrowser.restoringPath = (name, path)
        selectRemote(name, path: path)
        if settings.lastConnectionShown { sidebarSelection = .remote(name) }
    }

    /// Geçmişteki, hâlâ var olan bağlantıların girişleri (en yenisi başta).
    var recentConnections: [ConnectionHistory.Entry] {
        settings.connectionHistory.entries.filter { entry in remotes.contains { $0.name == entry.remote } }
    }

    func openHistoryEntry(_ entry: ConnectionHistory.Entry) {
        openRemote(entry.remote, path: entry.path)
    }

    func removeHistoryEntry(_ entry: ConnectionHistory.Entry) {
        settings.connectionHistory.remove(entry.id)
    }

    func clearHistory() {
        settings.connectionHistory = ConnectionHistory()
    }
}
