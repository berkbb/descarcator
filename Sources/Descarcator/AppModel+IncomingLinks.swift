// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Bağlantıların hangi yoldan geldiği (yalnızca günlük satırları için; adres içermez).
enum LinkOrigin: Sendable {
    /// Hizmetler menüsü "Bağlantıları Descarcator ile İndir" (seçilen metin).
    case servicesMenu
    /// Chrome ve Edge eklentisi (`descarcator:` adresi).
    case browserExtension
    /// Descarcator'ı adıyla seçip ona bir http, https ya da ftp adresi açtıran bir uygulama (`application(_:open:)`, madde 140).
    case openedByAnotherApp

    var logName: String {
        switch self {
        case .servicesMenu: "the Services menu"
        case .browserExtension: "the browser extension"
        case .openedByAnotherApp: "another app that opened them with Descarcator"
        }
    }
}

/// Ayarlar › Genel › Tarayıcı eklentisi'nin durum satırı (madde 8).
enum BrowserExtensionState: Equatable {
    /// Klasör hazır (kopyalandı, yenilendi ya da zaten güncel).
    case ready(BrowserExtension.Outcome)
    /// Klasör hazırlanamadı (ileti kullanıcının dilinde değil, sistemin hatası).
    case failed(String)
    /// Bu kopyada eklenti yok (`swift run` ile çalışan bir derleme).
    case missing
}

// MARK: - Başka uygulamalardan gelen bağlantılar (madde 8)

/// Hizmetler menüsündeki "Bağlantıları Descarcator ile İndir", Chrome ve Edge eklentisinin `descarcator:` adresleri ve
/// Descarcator'ı adıyla seçen bir uygulamanın açtırdığı http, https ve ftp adresleri (madde 140) yalnızca
/// Bağlantı Ekle sayfasını doldurur: kullanıcı Ekle'ye basana kadar hiçbir şey eklenmez, başlatılmaz ve hiçbir sunucuya
/// bağlanılmaz (sayfa bağlantıları yalnızca sınıflandırır, klasör kuralını adresteki addan seçer). Ana pencere kapalıyken,
/// menü çubuğu kipinde ve uygulamayı hizmetin ya da adresin kendisi başlattığında da çalışır: açılış bitmeden gelenler bekler
/// ve açılışın sonunda tek bir sayfada gösterilir. Sayfa açıkken gelenler metnin sonuna eklenir (yinelenenler atlanır, yazılan
/// metin kalır); art arda gelenler tek sayfada birleşir. Günlüğe yalnızca sayılar yazılır, adres hiçbir zaman.
extension AppModel {
    /// Denetlenmiş bağlantıları (`IncomingLinks.batch`) Bağlantı Ekle sayfasına koyar ya da açılışın sonuna bekletir.
    func receiveLinks(_ batch: IncomingLinks.Batch, from origin: LinkOrigin) {
        guard !isQuitting else {
            appLog.info(.transfer, "Links from \(origin.logName) ignored: the app is quitting")
            return
        }
        appLog.info(.transfer, "Links received from \(origin.logName): \(batch.links.count) accepted, \(batch.leftOut) left out")
        guard !batch.isEmpty else { return }
        presentMainWindow()
        guard launchFinished else {
            // Motorlar başlarken (uygulamayı hizmet başlattıysa da) sayfa açılmaz: Ekle motorsuz çalışmazdı.
            var pending = pendingIncomingLinks ?? IncomingLinks.Batch()
            pending.merge(batch)
            pendingIncomingLinks = pending
            return
        }
        fillAddLinks(with: batch)
    }

    /// Açılışın sonunda: beklerken gelen bağlantılar tek bir sayfada. - Returns: Sayfa dolduruldu.
    @discardableResult
    func presentPendingIncomingLinks() -> Bool {
        guard let pending = pendingIncomingLinks else { return false }
        pendingIncomingLinks = nil
        guard !pending.isEmpty, !isQuitting else { return false }
        presentMainWindow()
        fillAddLinks(with: pending)
        return true
    }

    /// Açık sayfanın metnine ekler ya da yeni bir sayfa açar (etiket ve klasör `open` ile aynı kurala göre).
    private func fillAddLinks(with batch: IncomingLinks.Batch) {
        if let request = addLinksRequest {
            let merged = appendToAddLinks(batch.links, request: request)
            request.draft.receivedFromOtherApp = true
            request.draft.leftOut += batch.leftOut
            appLog.info(.transfer, "Add Links window was open: \(merged.added) link(s) appended, \(merged.overLimit) over the limit")
            return
        }
        // Kenar çubuğunda bir etiket seçiliyse eklenenler o etiketi ve grubun klasörünü alır (madde 21); grubun klasörü yoksa
        // indirme klasörü kuralları (madde 71) varsayılan klasörün yerine geçebilir.
        let label = currentSidebarLabel
        let labelFolder = downloadFolder(forLabel: label)
        let request = AddLinksRequest(text: batch.links.joined(separator: "\n"), directory: labelFolder ?? settings.downloadDirectory,
                                      label: label, followsRules: labelFolder == nil)
        request.draft.receivedFromOtherApp = true
        request.draft.leftOut = batch.leftOut
        addLinksRequest = request
    }

    /// Açık Bağlantı Ekle sayfasının metnine ekler (madde 140, 147 ve 250): yazılanın ve gelenlerin yerine geçmez, sayfada
    /// zaten olanları atlar; sınır yüzünden eklenmeyenler alınmayan bağlantı olarak sayılır. - Returns: `IncomingLinks.appending`'in
    /// sayıları.
    @discardableResult
    func appendToAddLinks(_ lines: [String], request: AddLinksRequest) -> (added: Int, overLimit: Int) {
        let merged = IncomingLinks.appending(lines, to: request.draft.text)
        request.draft.text = merged.text
        request.draft.leftOut += merged.overLimit
        return (merged.added, merged.overLimit)
    }

    /// `application(_:open:)`'ın tek girişi (madde 140): Finder'ın, tarayıcının ya da başka bir uygulamanın Descarcator'a
    /// açtırdıkları. Dosyalar (Finder'dan açılan .torrent ve .metalink), geçerli `magnet:` bağlantıları (uygulamanın üstlendiği
    /// şema; ekleme penceresi ayarı sorulup sorulmayacağını seçer) ve `descarcator:` adresleri eskisi gibi `open`'a gider. Geri
    /// kalan her adres (http, https, ftp; uzak .torrent ve .metalink adresleri, `xt`'siz magnet dahil) Hizmetler menüsünden ve tarayıcı
    /// eklentisinden gelenler gibi `IncomingLinks`'ten geçer ve yalnızca Bağlantı Ekle sayfasını doldurur: uygulama bu şemaları
    /// üstlenmez, onları yalnızca Descarcator'ı adıyla seçen bir uygulama açabilir (`open -a Descarcator https://…`,
    /// `NSWorkspace.open(_:withApplicationAt:configuration:)`), kullanıcı Ekle'ye basana kadar hiçbir şey eklenmez, başlatılmaz
    /// ve hiçbir sunucuya bağlanılmaz. Pencereye bırakılanlar kullanıcının kendi eylemidir ve doğrudan `open`'a gider
    /// (`handleDrop`). Günlüğe yalnızca sayılar yazılır.
    func openFromOtherApp(_ urls: [URL]) {
        let links = urls.filter(Self.fillsAddLinksWhenOpened)
        let direct = urls.filter { !Self.fillsAddLinksWhenOpened($0) }
        if !direct.isEmpty { open(direct) }
        guard !links.isEmpty else { return }
        let batch = IncomingLinks.batch(links.map(\.absoluteString))
        guard !batch.isEmpty else {
            appLog.warning(.transfer, "Another app opened \(links.count) address(es) with Descarcator; none could be taken "
                           + "(\(batch.leftOut) left out)")
            refuseIncomingLinks(.toastOpenedLinksRefused)
            return
        }
        receiveLinks(batch, from: .openedByAnotherApp)
    }

    /// Başka bir uygulamanın açtırdığı adres yalnızca Bağlantı Ekle sayfasını doldurur mu: dosya, `descarcator:` ya da geçerli
    /// bir magnet bağlantısı değilse evet. `xt`'siz bir magnet (`magnet:?dn=ad`; madde 147) diğer adresler gibi
    /// `IncomingLinks`'ten geçer, orada alınmaz ve sayılır: `open` onu sayfanın metni yapardı ve açık bir sayfanın yerine geçerdi.
    static func fillsAddLinksWhenOpened(_ url: URL) -> Bool {
        guard !url.isFileURL, !BrowserLinkRequest.isBrowserLink(url) else { return false }
        guard url.scheme?.lowercased() == "magnet" else { return true }
        return LinkClassifier.classify(url.absoluteString)?.kind != .magnet
    }

    /// Tarayıcı eklentisinin adresi (`descarcator://add?url=…`): geçersiz ya da hiçbir bağlantısı alınmayan adreste hiçbir
    /// şey eklenmez, ana pencerede kısa bir bildirim görünür.
    func openBrowserLink(_ url: URL) {
        switch BrowserLinkRequest.parse(url) {
        case .success(let batch) where !batch.isEmpty:
            receiveLinks(batch, from: .browserExtension)
        case .success(let batch):
            appLog.warning(.transfer, "The browser extension sent no acceptable link (\(batch.leftOut) left out)")
            refuseIncomingLinks(.toastBrowserLinksRefused)
        case .failure(let failure):
            appLog.warning(.transfer, "A descarcator: address was refused (\(failure))")
            refuseIncomingLinks(.toastBrowserLinksRefused)
        }
    }

    private func refuseIncomingLinks(_ message: LKey) {
        guard !isQuitting else { return }
        presentMainWindow()
        showToast(settings.t(message), systemImage: "hand.raised")
    }

    // MARK: Tarayıcı eklentisi

    /// Tarayıcının paketlenmemiş eklentiyi yüklediği kalıcı klasör: `<destek>/Browser Extension`.
    var browserExtensionFolder: URL {
        supportDirectory.appendingPathComponent(BrowserExtension.installFolderName, isDirectory: true)
    }

    /// Firefox'un geçici eklenti olarak yüklediği klasör: `<destek>/Browser Extension (Firefox)`.
    var firefoxExtensionFolder: URL {
        supportDirectory.appendingPathComponent(BrowserExtension.firefoxInstallFolderName, isDirectory: true)
    }

    /// Ayarlar › Genel › Eklenti Klasörünü Göster: klasörü kopyalar ya da yeniler ve Finder'da gösterir.
    func showBrowserExtension() {
        browserExtensionState = showExtension(from: bundledBrowserExtension, at: browserExtensionFolder, name: "browser extension")
    }

    /// Ayarlar › Genel › Firefox Eklenti Klasörünü Göster.
    func showFirefoxExtension() {
        firefoxExtensionState = showExtension(from: bundledFirefoxExtension, at: firefoxExtensionFolder, name: "Firefox extension")
    }

    private func showExtension(from source: URL?, at folder: URL, name: String) -> BrowserExtensionState {
        guard let source, BrowserExtension.isComplete(source) else {
            appLog.warning(.app, "The \(name) is not in this copy of Descarcator")
            return .missing
        }
        do {
            let outcome = try BrowserExtension.install(from: source, to: folder)
            appLog.info(.app, "The \(name) folder was shown: \(outcome.logDescription)")
            revealInFinder(folder)
            return .ready(outcome)
        } catch {
            let (kind, detail) = AppLog.describe(error)
            appLog.error(.app, "The \(name) folder could not be prepared: \(kind)", detail: detail)
            return .failed(error.localizedDescription)
        }
    }

    /// Açılışta: var olan daha eski ya da eksik bir kopya paketteki sürümle yenilenir (kopya yoksa hiçbir şey yazılmaz).
    func refreshBrowserExtensionIfStale() {
        if let state = refreshedExtension(from: bundledBrowserExtension, at: browserExtensionFolder, name: "browser extension") {
            browserExtensionState = state
        }
        if let state = refreshedExtension(from: bundledFirefoxExtension, at: firefoxExtensionFolder, name: "Firefox extension") {
            firefoxExtensionState = state
        }
    }

    private func refreshedExtension(from source: URL?, at folder: URL, name: String) -> BrowserExtensionState? {
        guard let source else { return nil }
        do {
            guard let outcome = try BrowserExtension.refreshIfStale(from: source, at: folder) else { return nil }
            appLog.info(.app, "The \(name) folder: \(outcome.logDescription) at launch")
            return .ready(outcome)
        } catch {
            let (kind, detail) = AppLog.describe(error)
            appLog.warning(.app, "The \(name) folder could not be refreshed: \(kind)", detail: detail)
            return nil
        }
    }
}
