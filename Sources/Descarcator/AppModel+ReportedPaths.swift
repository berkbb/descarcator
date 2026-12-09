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
    /// Motorun bildirdiği yolun içinde kalması gereken klasör: kaydın klasörü; kaydı henüz olmayan Metalink indirmesinde
    /// bağlantının kaydınınki (`following`). nil: kaydın klasörü yok (klasörsüz eski kayıt, kaydı olmayan indirme).
    func recordFolder(of record: TransferRecord?, engine: EngineKind, following parent: String?) -> String? {
        if let folder = record?.directory, !folder.isEmpty { return folder }
        if let parent, !parent.isEmpty, let folder = records[TransferID(engine: engine, native: parent)]?.directory, !folder.isEmpty {
            return folder
        }
        return nil
    }

    /// Kaydın klasörü olmayan indirmede: motorun bildirdiği klasöre (`dir`) kum havuzu yazdırıyor mu. Klasör gerçek yoluna
    /// çözülür (motor yolu kendisine verilen yazımla bildirir: `/var/…`; kum havuzu gerçek yolu bilir: `/private/var/…`)
    /// ve yanıt o kum havuzu için bildirilen yazım başına bir kez hesaplanır (dosya sistemine her yenilemede sorulmaz).
    func sandboxMayWrite(reportedFolder folder: String, engine: EngineKind, in active: EngineSandbox) -> Bool {
        var known = reportedFolderVerdicts[engine].flatMap { $0.sandbox == active ? $0.allowed : nil } ?? [:]
        if let verdict = known[folder] { return verdict }
        let verdict = active.allowsWriting(into: EngineSandbox.resolved(URL(fileURLWithPath: folder, isDirectory: true)))
        known[folder] = verdict
        reportedFolderVerdicts[engine] = (active, known)
        return verdict
    }

    /// Eşlenen aktarımın yolu sınırlanır: klasörünün dışındaysa yol bildirilmemiş sayılır (bir kez App Log'a yazılır,
    /// yolsuz).
    /// - Kaydın klasörü varsa yol onun içinde olmalıdır (dosya sistemine sorulmaz).
    /// - Yoksa (klasörsüz eski kayıt, kaydı olmayan indirme) motorun bildirdiği klasör, şu anki kum havuzunun yazdırdığı
    ///   bir klasör olmalı ve yol onun içinde kalmalıdır.
    /// - Sınırlanmaz: yükleme, torrent; kum havuzu yoksa klasörsüz indirme (kum havuzsuz motor zaten her yere yazabilir,
    ///   önceki davranış kalır).
    func confineReportedPath(_ transfer: inout Transfer, following parent: String? = nil) {
        guard let path = transfer.localPath, transfer.engine != .transmission else { return }
        // Kayıt bir kez okunur (her yenilemede her aria2 satırı için çalışır).
        let record = records[transfer.id]
        guard (record?.direction ?? .download) == .download else { return }
        let inside: Bool
        if let folder = recordFolder(of: record, engine: transfer.engine, following: parent) {
            inside = ReportedPath.confined(path, to: [folder]) != nil
        } else if let active = activeSandboxes[transfer.engine] {
            if let folder = transfer.directory?.path, ReportedPath.isInside(path.path, folder: folder) {
                inside = sandboxMayWrite(reportedFolder: folder, engine: transfer.engine, in: active)
            } else {
                inside = false
            }
        } else {
            return
        }
        guard !inside else { return }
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
