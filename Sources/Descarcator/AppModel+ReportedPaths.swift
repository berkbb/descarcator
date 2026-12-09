// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Motorun bildirdiği yollar (madde 520, e)

/// Uygulama kum havuzunda değildir ve bir aktarımın yoluyla (`localPath`) iş yapar: Çöp Sepeti'ne taşıma, açma, Finder'da
/// gösterme, Hızlı Bakış, sürükleme, karantina, arşiv çıkarma, verileri taşıma. Ele geçirilmiş bir motor istediği yolu
/// bildirebilir; bu yüzden:
/// - aria2'nin her yanıtı `mappedAria2`'den geçer (yenileme, ön geçişler, çıkışın son okuması): bildirdiği yol uygulamanın o
///   indirme için seçtiği klasörün (kaydın klasörü) dışındaysa aktarım yolsuz eşlenir, Transmission'ın klasörden çıkan
///   torrent adlarında olduğu gibi. Kayıt da böyle bir yolu tutmaz (`TransferRecord.keepsLocalPath`: birleştirme ve eski
///   kayıtların okunması).
/// - rclone'un aktarım yolu motordan gelmez: uygulama hedefi seçtiği klasörde arındırılmış adla kurar (`UniqueName`); kayıt
///   okunurken yine aynı kuralla denetlenir.
/// - Klasöre konan sembolik bağlantı (`<klasör>/x -> ~/Documents`) sözcük denetiminden geçer: yıkıcı ve çalıştıran eylemler
///   (Çöp Sepeti, açma, çıkarma, Hızlı Bakış, sürükleme, "İndirince aç") eylem anında üst klasörü gerçek yoluna çözer ve
///   kaydın klasörünün içinde ister (`ReportedPath.staysInsideResolved`, `DownloadTrash.check`).
extension AppModel {
    /// Motorun bildirdiği yolun içinde kalması gereken klasörler: kaydın klasörü; kaydı henüz olmayan Metalink indirmesinde
    /// bağlantının kaydınınki (`following`); klasörsüz eski kayıtta ve kaydı olmayan indirmede motorun şu anki kum
    /// havuzunun yazabildiği klasörler (`sandboxWriteVerdicts`, gerçek yollar). nil: sınırlanmaz (yükleme, torrent; kum
    /// havuzu bilgisi yok: kum havuzsuz motor zaten her yere yazabilir, bugünkü davranış kalır).
    func reportedPathFolders(for id: TransferID, following parent: String? = nil) -> [String]? {
        guard id.engine != .transmission else { return nil }
        // Kayıt bir kez okunur (her yenilemede her aria2 satırı için çalışır).
        let record = records[id]
        guard (record?.direction ?? .download) == .download else { return nil }
        if let folder = record?.directory, !folder.isEmpty { return [folder] }
        if let parent, !parent.isEmpty, let folder = records[TransferID(engine: id.engine, native: parent)]?.directory, !folder.isEmpty {
            return [folder]
        }
        guard let active = activeSandboxes[id.engine], let verdicts = sandboxWriteVerdicts[id.engine], verdicts.sandbox == active else {
            return nil
        }
        var writable = verdicts.allowed.compactMap { $0.value ? $0.key : nil }
        // Motor yolu kendisine verilen yazımla bildirir (gerçek yol değil): klasörlerin uygulamadaki yazımı da sayılır.
        if let spelled = sandboxWritableSpellings[id.engine], spelled.sandbox == active { writable += spelled.folders }
        return writable.isEmpty ? nil : writable
    }

    /// Eşlenen aktarımın yolu sınırlanır: klasörlerinin dışındaysa yol bildirilmemiş sayılır (bir kez App Log'a yazılır,
    /// yolsuz). Dosya sistemine sorulmaz.
    func confineReportedPath(_ transfer: inout Transfer, following parent: String? = nil) {
        guard let path = transfer.localPath, let folders = reportedPathFolders(for: transfer.id, following: parent),
              ReportedPath.confined(path, to: folders) == nil else { return }
        transfer.localPath = nil
        if refusedReportedPaths.insert(transfer.id).inserted {
            appLog.warning(.engine, "\(transfer.engine.displayName) reported a path outside the transfer's folder; the app does not use it",
                           detail: "id: \(transfer.id.description)")
        }
    }

    /// Eylemlerin dayandığı klasör: aria2 ve rclone indirmesinde kaydın klasörü (uygulamanın verdiği). aria2'nin bildirdiği
    /// `dir` yalnızca gösterilir (rclone satırlarının klasörü zaten kayıttandır). nil: torrent, yükleme ya da klasörsüz kayıt.
    func actionFolder(of transfer: Transfer) -> URL? {
        guard transfer.engine != .transmission, transfer.direction == .download,
              let folder = records[transfer.id]?.directory, !folder.isEmpty else { return nil }
        return URL(fileURLWithPath: folder, isDirectory: true)
    }

    /// Aktarım, klasörü eylemlerin klasörüyle (`actionFolder`); diskinin şu anki yerine (`onCurrentDisk`) bundan sonra taşınır.
    func onActionFolder(_ transfer: Transfer) -> Transfer {
        guard let folder = actionFolder(of: transfer) else { return transfer }
        var anchored = transfer
        anchored.directory = folder
        return anchored
    }

    /// Eylem anında: `onActionFolder` ve `onCurrentDisk` ile bulunan aktarımın öğesi, üst klasörü gerçek yoluyla hâlâ
    /// klasörünün içinde mi (klasöre konan bir bağlantı dışarıyı gösteremez). Klasörü eylemlerin klasörü olmayan aktarım
    /// (torrent, rclone, klasörsüz kayıt) olduğu gibi kalır.
    func staysInsideActionFolder(_ item: URL, of listed: Transfer, located: Transfer) -> Bool {
        guard actionFolder(of: listed) != nil else { return true }
        guard let folder = located.directory else { return false }
        return ReportedPath.staysInsideResolved(item, folder: folder)
    }
}
