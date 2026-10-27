// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import DescarcatorCore
import Foundation

/// Finder hizmeti "Descarcator ile İndir" (madde 6): Finder'da seçilen `.torrent` dosyaları Hizmetler (ya da Hızlı
/// Eylemler) menüsünden uygulamaya verilir. Info.plist'teki `NSServices` girdisi yalnızca `org.bittorrent.torrent`
/// dosyalarını gönderir; yine de panodaki her şey denetlenir (hizmeti başka bir uygulama da çağırabilir): yalnızca sıradan
/// `.torrent` dosyaları alınır ve Finder'da çift tıklanmış ya da ⌘O ile açılmış gibi `AppModel.open` ile eklenir (ekleme
/// penceresi, etiket ve grup klasörü, karantina, "Eklenen torrent dosyalarını Çöp Sepeti'ne taşı").
final class FinderServiceProvider: NSObject {
    /// Info.plist'teki `NSMessage` ile aynı ad (`downloadTorrentFiles:userData:error:`).
    static let message = "downloadTorrentFiles"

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
        let torrents = ShortcutInput.torrentFiles(urls)
        guard !torrents.isEmpty else { return model.settings.t(.serviceNoTorrentFiles) }
        model.open(torrents)
        return nil
    }
}
