// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Çalışma alanı ve geçmiş (madde 41, 52)

extension AppModel {
    /// Tarayıcıda bir klasör listelendi: geçmiş ve (yalnızca ana pencerede; madde 37) son bağlantı güncellenir. Tarayıcı
    /// pencereleri çıkarken kaydedilir (madde 161, `browserWindowPlaces`).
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

    /// Açılışta son bağlantı ve klasör tarayıcıda yeniden açılır (Cyberduck'taki "çalışma alanını kaydet"), sonra çıkarken
    /// açık olan tarayıcı pencereleri (madde 161). Klasör listelenemezse başlangıç klasörüne dönülür.
    func restoreWorkspace() {
        restoreMainBrowser()
        restoreBrowserWindows()
    }

    private func restoreMainBrowser() {
        guard settings.reopenLastConnection, mainBrowser.browser == nil, let name = settings.lastConnection,
              remotes.contains(where: { $0.name == name }) else { return }
        let path = RemotePath.normalized(settings.lastConnectionPath ?? settings.startFolder(for: name))
        mainBrowser.restoringPath = (name, path)
        selectRemote(name, path: path)
        if settings.lastConnectionShown { sidebarSelection = .remote(name) }
    }

    /// Madde 161: kaydedilen tarayıcı pencereleri, açıldıkları sırayla ve aynı ayarla (Son bağlantıyı yeniden aç) yeniden
    /// açılır. Bağlantısı artık olmayan atlanır; pencere açılamıyorsa (sahne yok) hiçbiri açılmaz, oturum yetim kalmaz.
    func restoreBrowserWindows() {
        guard settings.reopenLastConnection, browserWindows.isEmpty, openBrowserWindowScene != nil else { return }
        let places = settings.lastBrowserWindows.filter { place in remotes.contains { $0.name == place.remote } }
        for place in places.prefix(BrowserWindowPlace.maxRestored) {
            openBrowserWindow(place.remote, path: RemotePath.normalized(place.path), restoring: true)
        }
        if !places.isEmpty { appLog.info(.app, "Workspace: \(min(places.count, BrowserWindowPlace.maxRestored)) browser window(s) reopened") }
    }

    /// Bağlantı gösteren tarayıcı pencereleri, açıldıkları sırayla (çıkarken kaydedilir; boş pencereler kaydedilmez).
    var browserWindowPlaces: [BrowserWindowPlace] {
        browserWindows.values.sorted { $0.opened < $1.opened }.compactMap { session in
            session.browser.map { BrowserWindowPlace(remote: $0.remote.name, path: $0.path) }
        }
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

/// Bir tarayıcı penceresinin bağlantısı ve klasörü (madde 161; `AppSettings.lastBrowserWindows`).
struct BrowserWindowPlace: Equatable {
    /// Açılışta en çok bu kadar pencere yeniden açılır.
    static let maxRestored = 20

    let remote: String
    let path: String

    var propertyList: [String: String] { ["remote": remote, "path": path] }

    /// Okunamayan girişler atlanır (eski ya da bozuk değer hiçbir şeyi bozmaz).
    static func list(propertyList: [Any]?) -> [BrowserWindowPlace] {
        (propertyList ?? []).compactMap { item in
            guard let entry = item as? [String: String], let remote = entry["remote"], !remote.isEmpty,
                  let path = entry["path"] else { return nil }
            return BrowserWindowPlace(remote: remote, path: path)
        }
    }
}
