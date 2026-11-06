// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import Foundation

/// Hizmetler menüsünün iki girdisi. Finder hizmeti "Descarcator ile İndir" (madde 6): Finder'da seçilen `.torrent` dosyaları
/// (madde 125'ten beri `.metalink` ve `.meta4` dosyaları da) Hizmetler (ya da Hızlı Eylemler) menüsünden uygulamaya verilir.
/// Info.plist'teki `NSServices` girdisi yalnızca `org.bittorrent.torrent` ve `org.metalinker.metalink` dosyalarını gönderir;
/// yine de panodaki her şey denetlenir (hizmeti başka bir uygulama da çağırabilir): yalnızca bu türlerin sıradan dosyaları
/// alınır ve Finder'da çift tıklanmış ya da ⌘O ile açılmış gibi `AppModel.open` ile eklenir (ekleme penceresi, etiket ve
/// grup klasörü, karantina, "Eklenen torrent dosyalarını Çöp Sepeti'ne taşı"). "Bağlantıları Descarcator ile İndir" (madde 8): herhangi bir uygulamada seçilen metnin bağlantıları
/// (düz metin, RTF'nin bağlantı öznitelikleri, HTML'nin `href` değerleri) `IncomingLinks` ile denetlenir ve yalnızca Bağlantı
/// Ekle sayfasını doldurur; hiçbir şey eklenmez ya da başlatılmaz. Bu girdi yalnızca metin türleri ister (dosya ya da
/// `public.url` değil: Finder'ın dosya seçimleri onlara uyar), adı da torrent hizmetinden farklıdır. "Descarcator ile Yükle"
/// (madde 97): Finder'da seçilen dosya ve klasörler (`public.item`) yalnızca "Descarcator ile Yükle" sayfasını açar;
/// bağlantı ve sunucudaki klasör seçilip Buraya Yükle'ye basılana kadar hiçbir şey yüklenmez.
final class FinderServiceProvider: NSObject {
    /// Info.plist'teki `NSMessage` ile aynı ad (`downloadTorrentFiles:userData:error:`).
    static let message = "downloadTorrentFiles"
    /// Seçilen metnin bağlantıları (madde 8; `downloadLinks:userData:error:`).
    static let linksMessage = "downloadLinks"
    /// Seçilen dosya ve klasörleri yükleme (madde 97; `uploadFiles:userData:error:`).
    static let uploadMessage = "uploadFiles"

    private let model: () -> AppModel

    init(model: @escaping () -> AppModel = { AppModel.shared }) {
        self.model = model
    }

    /// Hizmetin işleyicisi. Hata iletisi uygulamanın dilindedir ve dosya yollarını içermez.
    @objc func downloadTorrentFiles(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        if let message = handle(pasteboard) { error.pointee = message as NSString }
    }

    /// - Returns: Hata iletisi; eklenecek dosya varsa nil.
    func handle(_ pasteboard: NSPasteboard) -> String? {
        let model = model()
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let files = ShortcutInput.serviceFiles(urls)
        guard !files.isEmpty else { return model.settings.t(.serviceNoTorrentFiles) }
        model.open(files)
        return nil
    }

    /// "Bağlantıları Descarcator ile İndir"in işleyicisi (madde 8). Hata iletisi uygulamanın dilindedir ve bağlantıları içermez.
    @objc func downloadLinks(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        if let message = handleLinks(pasteboard) { error.pointee = message as NSString }
    }

    /// - Returns: Hata iletisi; sayfaya konacak bağlantı varsa nil.
    func handleLinks(_ pasteboard: NSPasteboard) -> String? {
        let model = model()
        let batch = IncomingLinks.batch(Self.linkCandidates(in: pasteboard))
        guard !batch.isEmpty else {
            model.appLog.info(.transfer, "The Services menu sent no acceptable link (\(batch.leftOut) left out)")
            return model.settings.t(.serviceNoLinks)
        }
        model.receiveLinks(batch, from: .servicesMenu)
        return nil
    }

    /// "Descarcator ile Yükle"nin işleyicisi (madde 97). Hata iletisi uygulamanın dilindedir ve yolları içermez.
    @objc func uploadFiles(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        if let message = handleUpload(pasteboard) { error.pointee = message as NSString }
    }

    /// Panodaki var olan dosya ve klasörler (sembolik bağlar ve dosya olmayan adresler değil) sayfaya gider.
    /// - Returns: Hata iletisi; yüklenecek öğe varsa nil.
    func handleUpload(_ pasteboard: NSPasteboard) -> String? {
        let model = model()
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let items = AppModel.uploadableItems(urls)
        guard !items.isEmpty else { return model.settings.t(.serviceNoUploadItems) }
        model.receiveUploadItems(items)
        return nil
    }

    /// Panonun her öğesindeki adaylar: önce RTF'nin bağlantı öznitelikleri (seçilen "Buradan indirin" gibi bir bağlantı
    /// metninin adresi yalnızca zengin biçimlerdedir), sonra HTML'nin `href` değerleri, sonra adresler ve düz metin. RTF
    /// AppKit'in RTF okuyucusuyla açılır; HTML hiçbir zaman `NSAttributedString`'in HTML okuyucusuyla açılmaz (WebKit'i çalıştırır,
    /// uzak kaynak yükleyebilir), sınırlı tarayıcıyla okunur. Her biçimin yalnızca ilk `IncomingLinks.maxInputBytes`'ı okunur.
    static func linkCandidates(in pasteboard: NSPasteboard) -> [String] {
        var rich: [String] = []
        var html: [String] = []
        var text: [String] = []
        for item in pasteboard.pasteboardItems ?? [] {
            if let data = item.data(forType: .rtf), data.count <= IncomingLinks.maxInputBytes,
               let attributed = NSAttributedString(rtf: data, documentAttributes: nil) {
                rich += IncomingLinks.candidates(inAttributedString: attributed)
                text += IncomingLinks.candidates(inText: attributed.string)
            }
            if let data = item.data(forType: .html) { html += IncomingLinks.candidates(inHTML: decoded(data)) }
            if let data = item.data(forType: .URL) { text += IncomingLinks.candidates(inText: decoded(data)) }
            if let data = item.data(forType: .string) { text += IncomingLinks.candidates(inText: decoded(data)) }
        }
        return rich + html + text
    }

    /// Panodaki metin: UTF-8 (UTF-16 bayt sırası işaretiyle başlıyorsa UTF-16), en çok `IncomingLinks.maxInputBytes`.
    static func decoded(_ data: Data) -> String {
        let prefix = data.prefix(IncomingLinks.maxInputBytes)
        if prefix.starts(with: [0xFF, 0xFE]) || prefix.starts(with: [0xFE, 0xFF]),
           let text = String(data: prefix.prefix(prefix.count & ~1), encoding: .utf16) {
            return text
        }
        return String(decoding: prefix, as: UTF8.self)
    }
}

/// Hizmetler menüsünün girdileri açılışta yenilenir (madde 96): Launch Services hizmetleri uygulama kurulunca ya da ilk
/// açılınca kaydeder ve `pbs` önbellekte tutar; yeni bir sürümün girdileri (ör. "Bağlantıları Descarcator ile İndir")
/// oturumu kapatıp açmadan görünsün diye `NSUpdateDynamicServices()` bir kez çağrılır (Arhivar gibi). Yalnızca gerçek pakette:
/// testler ve `swift run` sistemin hizmet listesine hiçbir zaman dokunmaz (uygulama günlüğünün dosyası gibi).
enum DynamicServices {
    /// - Returns: Yenileme istendi mi.
    @discardableResult
    static func refreshAtLaunch(bundleIdentifier: String? = Bundle.main.bundleIdentifier,
                                update: () -> Void = { NSUpdateDynamicServices() }) -> Bool {
        guard bundleIdentifier == AppInfo.bundleIdentifier else { return false }
        update()
        return true
    }
}
