// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import Foundation

/// Birden çok tarayıcı penceresi (madde 37): her pencerenin bir `BrowserSession`'ı vardır, model oturumları kaydeder.
/// Açık oturumlar (kenar çubuğundaki yeşil nokta) bütün oturumların birleşimidir; Bağlantıyı Kes bağlantıyı her
/// oturumda kapatır; pencere kapanınca oturumu biter (bekleyen sayfaları iptal edilir, Hızlı Bakış'ı kapanır); açılışta
/// yalnızca ana pencerenin tarayıcısı geri gelir.
extension AppModel {
    /// Ana pencerenin tarayıcısı ve açık tarayıcı pencereleri.
    var browserSessions: [BrowserSession] { [mainBrowser] + browserWindows.values.sorted { $0.id.uuidString < $1.id.uuidString } }

    func browserSession(_ id: UUID) -> BrowserSession? {
        id == mainBrowser.id ? mainBrowser : browserWindows[id]
    }

    /// Tarayıcının uyarısı: ana pencerenin tarayıcısında ana pencerenin uyarısı (`alert`, önceki gibi), tarayıcı penceresinde
    /// o pencerenin kendi uyarısı (uygulama günlüğüne de yazılır).
    func showAlert(_ alert: AlertItem, in session: BrowserSession) {
        if session.isMain {
            self.alert = alert
        } else {
            session.alert = alert
            logAlert(alert)
        }
    }

    /// Bu bağlantıyı (ve verilirse bu klasörü) gösteren her tarayıcıyı yeniden listeler.
    func reloadSessions(showing remote: String, folder: String? = nil) async {
        for session in browserSessions where session.browser?.remote.name == remote {
            if let folder, session.browser?.path != RemotePath.normalized(folder) { continue }
            await reloadBrowser(in: session)
        }
    }

    /// Yeni tarayıcı penceresi (Dosya › Yeni Tarayıcı Penceresi, bağlantının "Yeni Pencerede Aç" komutu). Bağlantı
    /// verilirse orada (klasör verilmezse başlangıç klasöründe) açılır; verilmezse pencere boş başlar ve bağlantı içinden seçilir.
    @discardableResult
    func openBrowserWindow(_ remote: String? = nil, path: String? = nil) -> BrowserSession {
        let session = registerBrowserWindow(nil)
        if let remote { selectRemote(remote, path: path, in: session) }
        appLog.info(.app, "Browser window opened (\(browserWindows.count) open)")
        openBrowserWindowScene?(session.id)
        return session
    }

    func registerBrowserWindowOpener(_ opener: @escaping (UUID) -> Void) {
        openBrowserWindowScene = opener
    }

    /// Pencerenin oturumu (yoksa, ör. değersiz açılan pencerede, boş bir oturum kaydedilir).
    @discardableResult
    func registerBrowserWindow(_ id: UUID?) -> BrowserSession {
        if let id, let existing = browserWindows[id] { return existing }
        let session = BrowserSession(id: id ?? UUID(), isMain: false, settings: settings)
        browserWindows[session.id] = session
        return session
    }

    /// Tarayıcı penceresi kapandı: oturumu biter. Bekleyen sayfalar (aynı ad sorusu, taşı, sürümler, paylaşım bağlantısı,
    /// yeni klasör ve dosya, uyarı) hiçbir şey yapmadan iptal edilir, arama ve özet hesaplaması durur, Hızlı Bakış'ı biter
    /// (indirmesi durur, önbelleği silinir); açık oturum işaretleri yeniden hesaplanır.
    func closeBrowserWindow(_ id: UUID) {
        guard let session = browserWindows.removeValue(forKey: id) else { return }
        session.isClosed = true
        endQuickLook(in: session)
        session.searchTask?.cancel()
        session.searchTask = nil
        session.checksumTask?.cancel()
        session.checksumTask = nil
        session.sameNameRequest = nil
        session.moveRequest = nil
        session.versionsRequest = nil
        session.shareLinkRequest = nil
        session.newFolderPrompt = false
        session.newFilePrompt = false
        session.alert = nil
        session.renamingEntry = nil
        appLog.info(.app, "Browser window closed (\(browserWindows.count) open)")
        Task { await updateSessions() }
    }
}
