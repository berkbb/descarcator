// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Yarım indirmeler için ayrı klasör (madde 22)

/// Yarım indirme klasörünü uygulama yönetir; Transmission'ın kendi `incomplete-dir`'i hep kapalıdır. Transmission 4.1.4
/// (kaynak ve `TorrentLiveTests.transmissionIncompleteDirTouchesSameNamedFiles`) eklenen her torrentin dosyalarını yarım
/// klasörde de arar (`tr_torrent::find_file`): hazırlık klasörüyle duraklatılmış eklenen torrent orada kullanıcının aynı
/// adlı dosyasını doğrulayıp ".part" yapardı; bitince de verileri `rename(2)` ile hedefe taşır ve hedefte o arada oluşan
/// aynı adlı bir dosyanın üzerine yazardı. Bunun yerine:
/// - Torrent eklenirken adları hem yarım klasörde hem hedefte denetlenir ("ikisini de tut" ikisinde de boş bir ad seçer) ve
///   torrent `torrent-set-location` (`move: false`) ile yarım klasöre alınır; kayıt hedefi `finalDirectory`'de tutar.
/// - İndirme bitince (`isDone`) adlar hedefte yeniden denetlenir ve veri `moveTorrentData` ile taşınır (ad kullanılıyorsa
///   ikisini de tut, söylenir); karantina ve "bitti" bildirimi ancak taşındıktan sonra, hedefteki öğeye uygulanır.
/// - Klasör ayarı yalnızca kullanıcı seçince açılır; hiçbir zaman ~/Downloads'a ya da başka bir yere kendiliğinden
///   ayarlanmaz (reflexion episode 8). Klasör Transmission'ın kum havuzu izinlerine eklenir (`requiredWritableFolders`).
/// aria2 bağlantıları için yarım klasör yoktur: aria2 yarım dosyayı `.aria2` denetim dosyasıyla kendi adında yazar ve
/// bitince taşımaz; taşımak aria2'nin ad değiştirme kurallarını (`auto-file-renaming`) ikinci kez uygulamayı gerektirirdi.
extension AppModel {
    /// Bitip yarım klasörde bekleyen torrentleri hedeflerine taşır (her yenilemede; taşıma sürerken yeniden başlatılmaz).
    func moveFinishedFromIncompleteFolder(live: [TransferID: Transfer]) {
        for (id, record) in records where record.finalDirectory != nil && record.nameCheck == nil && !movingTransfers.contains(id) {
            // Madde 523: hedefin diski ilk görüldüğünde kayda yazılır.
            rememberFinalVolume(id)
            guard let transfer = live[id], transfer.status.isDone, record.diskWait == nil, let final = record.finalDirectory else { continue }
            // Madde 523: hedefin yerinde aynı adla başka bir disk takılıysa oraya taşınmaz (seçilen disk başka bir bağlama
            // noktasındaysa oradaki klasöre taşınır).
            guard let target = finalFolderOnItsDisk(id, URL(fileURLWithPath: final, isDirectory: true)) else { continue }
            // Hedefin diski takılı değil (madde 67): veri yarım klasörde kalır, disk gelince taşınır.
            if isOnMissingDisk(target) { continue }
            Task { await moveTorrentData(id, to: target, choice: .keepBoth, automatic: true) }
        }
    }

    /// Ayarlar'dan: yarım indirme klasörünü seçer (kum havuzu izni hemen istenir; motor meşgulse boşalınca verilir). Klasör
    /// izin istenirken oluşturulur, sonra Time Machine dışında tutulur; bırakılan klasörün işareti kaldırılır (madde 458).
    @discardableResult
    func setIncompleteFolder(_ url: URL?) -> Task<Void, Never> {
        let previous = settings.incompleteDirectory
        settings.incompleteDirectoryPath = url?.standardizedFileURL.path
        return Task {
            if let url { _ = await prepareFolderAccess(url, for: .transmission) }
            await applyBackupExclusions(released: previous)
        }
    }
}
