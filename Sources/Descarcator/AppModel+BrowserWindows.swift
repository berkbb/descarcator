// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Birden çok tarayıcı penceresi (madde 37): her pencerenin bir `BrowserSession`'ı vardır, model oturumları kaydeder.
/// Açık oturumlar (kenar çubuğundaki yeşil nokta) bütün oturumların birleşimidir; Bağlantıyı Kes bağlantıyı her
/// oturumda kapatır; pencere kapanınca oturumu biter (bekleyen sayfaları iptal edilir, Hızlı Bakış'ı kapanır); madde
/// 161'den beri çıkarken açık olan pencereler açılışta ana pencereden sonra geri gelir (`restoreBrowserWindows`).
extension AppModel {
    /// Ana pencerenin tarayıcısı ve açık tarayıcı pencereleri.
    var browserSessions: [BrowserSession] { [mainBrowser] + browserWindows.values.sorted { $0.id.uuidString < $1.id.uuidString } }

    func browserSession(_ id: UUID) -> BrowserSession? {
        id == mainBrowser.id ? mainBrowser : browserWindows[id]
    }

    /// Tarayıcının uyarısı: ana pencerenin tarayıcısında ana pencerenin uyarısı (`alert`, önceki gibi), tarayıcı penceresinde
    /// o pencerenin kendi uyarısı (uygulama günlüğüne de yazılır). Pencere bu arada kapandıysa ana pencerenin uyarısı (madde
    /// 158: bağlama ve kaldırma soruları ve hataları sonradan gelir).
    func showAlert(_ alert: AlertItem, in session: BrowserSession) {
        if session.isMain || session.isClosed {
            self.alert = alert
        } else {
            session.alert = alert
            logAlert(alert)
        }
    }

    /// Bu bağlantıyı (ve verilirse bu klasörü) gösteren her tarayıcıyı yeniden listeler.
    /// - Parameter except: Kendini zaten yeniden listeleyen (işlemi yapan) tarayıcı.
    func reloadSessions(showing remote: String, folder: String? = nil, except: BrowserSession? = nil) async {
        for session in browserSessions where session.browser?.remote.name == remote && session !== except {
            if let folder, session.browser?.path != RemotePath.normalized(folder) { continue }
            await reloadBrowser(in: session)
        }
    }

    /// Ad değiştirme, silme, çoğaltma, yeni klasör ve yeni dosyadan sonra (madde 160): işlemi yapan tarayıcı ve bu
    /// bağlantının değişen klasörlerinden birini gösteren öbür tarayıcılar (ana pencere ya da başka pencereler) yeniden listelenir.
    func reloadAfterChange(in session: BrowserSession, remote: String, folders: some Sequence<String>) async {
        await reloadBrowser(in: session)
        for folder in Set(folders.map(RemotePath.normalized)) {
            await reloadSessions(showing: remote, folder: folder, except: session)
        }
    }

    /// Yeni tarayıcı penceresi (Dosya › Yeni Tarayıcı Penceresi, bağlantının "Yeni Pencerede Aç" komutu). Bağlantı
    /// verilirse orada (klasör verilmezse başlangıç klasöründe) açılır; verilmezse pencere boş başlar ve bağlantı içinden seçilir.
    /// - Parameter restoring: Açılışta geri yükleniyor (madde 161): klasör listelenemezse başlangıç klasörüne dönülür.
    @discardableResult
    func openBrowserWindow(_ remote: String? = nil, path: String? = nil, restoring: Bool = false) -> BrowserSession {
        let session = registerBrowserWindow(nil)
        if restoring, let remote, let path { session.restoringPath = (remote, path) }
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
        let question = session.sameNameRequest
        session.sameNameRequest = nil
        if let question, question.direction == .upload { sheetReleasedShortcutFiles(question.items) }
        session.moveRequest = nil
        session.versionsRequest = nil
        session.shareLinkRequest = nil
        session.newFolderPrompt = false
        session.newFilePrompt = false
        session.alert = nil
        session.toastTask?.cancel()
        session.toastTask = nil
        session.toast = nil
        session.renamingEntry = nil
        appLog.info(.app, "Browser window closed (\(browserWindows.count) open)")
        Task { await updateSessions() }
    }
}
