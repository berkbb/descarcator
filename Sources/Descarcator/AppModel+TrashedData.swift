// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Verisi Çöp Sepeti'ne taşınan torrent (madde 448)

/// Kullanıcı gönderen bir torrentin verisini Çöp Sepeti'ne taşıyınca Transmission onu bulamaz ("No data found!" ya da
/// doğrulamadan sonra "Paused torrent as no data was found!") ve torrent hata verirdi ("Aktarım başarısız" bildirimiyle).
/// Disk takılıyken ve en üstteki öğe bu kullanıcının Çöp Sepeti'nde (ad ve dosya boyutlarıyla) bulununca torrent hata
/// vermez: Transmission'dan verisi silinmeden kaldırılır, kayıt `dataInTrash` notuyla "durduruldu" olur, hata bildirimi
/// gönderilmez; satır Çöp Sepeti'nde Göster ve Listeden Kaldır sunar. Hiçbir şey Çöp Sepeti'nden çıkarılmaz (madde 454).
/// Disk takılı değilse madde 67'nin disk beklemesi geçerlidir; veri ne yerinde ne Çöp Sepeti'ndeyse eskisi gibi hatadır.
extension AppModel {
    /// Bu yenilemede "veri yok" hatası veren torrent Çöp Sepeti'ne bakılmayı hak ediyor mu: diski takılı (ya da başlangıç
    /// diski) bir indirme, ad denetimini geçmiş, yolu biliniyor.
    func mayHaveTrashedData(_ record: TransferRecord) -> Bool {
        guard record.id.engine == .transmission, record.direction == .download, record.nameCheck == nil,
              TrashedData.isMissingData(transmissionMessage: record.errorMessage),
              let path = record.localPath, !path.isEmpty,
              let state = diskState(for: record) else { return false }
        return !state.isRemovable || state.isMounted
    }

    /// Birleştirmeden sonra: bekleyen her torrentin dosya listesi Transmission'dan okunur ve en üstteki öğe Çöp Sepeti'nde
    /// aranır (ayrı bir görevde; ana iş parçacığı diske dokunmaz). Bulunan durur, bulunmayan için hata bildirilir.
    func checkTrashedTorrentData() async {
        guard !trashChecks.isEmpty else { return }
        let ids = trashChecks.sorted { $0.description < $1.description }
        trashChecks = []
        var files: [TransferID: [TransferFile]] = [:]
        if let client = await transmission.client,
           let torrents = try? await client.torrents(fields: TransmissionClient.listFields + ["files", "fileStats"],
                                                     hashes: ids.map(\.native)) {
            for transfer in torrents.compactMap(TransmissionMapper.transfer) { files[transfer.id] = transfer.files }
        }
        for id in ids {
            guard let record = records[id], record.status == .failed, !removedTransfers.contains(id) else { continue }
            if let wanted = files[id], await trashedItem(of: record, files: wanted) != nil {
                await stopForTrashedData(id)
            } else {
                notifyFailure(record, diskProblem: DiskProblem.transmission(message: record.errorMessage))
            }
        }
    }

    /// Kaydın öğesinin gidebileceği Çöp Sepeti klasörleri (öğenin birimine göre; bu kullanıcınınkiler).
    func trashFolders(for record: TransferRecord) -> [String] {
        guard let path = record.localPath else { return [] }
        let mount = DiskVolumes.mount(containing: path, in: diskMounts)?.path ?? "/"
        return TrashedData.trashFolders(mountPoint: mount, home: trashHome.path, uid: getuid())
    }

    /// En üstteki öğenin Çöp Sepeti'ndeki yolu: istenen dosyalar aynı göreli yollarda ve boyutlarda (yoksa nil).
    func trashedItem(of record: TransferRecord, files: [TransferFile]) async -> String? {
        guard let path = record.localPath else { return nil }
        let name = (path as NSString).lastPathComponent
        let folders = trashFolders(for: record)
        let wanted = files.filter(\.isWanted).map { TrashedData.File(path: $0.path, length: $0.length) }
        return await Task.detached(priority: .utility) { TrashedData.locate(name: name, files: wanted, in: folders) }.value
    }

    /// Torrent durur: kayıt notuyla "durduruldu", geçmişte durduruldu; Transmission'dan `delete-local-data: false` ile
    /// kaldırılır (Durdur gibi), veriye dokunulmaz.
    func stopForTrashedData(_ id: TransferID) async {
        records[id]?.status = .stopped
        records[id]?.note = .dataInTrash
        records[id]?.errorMessage = nil
        recordsDirty = true
        appLog.info(.torrent, "The torrent's data is in the Trash: it stops instead of failing", detail: "id: \(id.description)")
        if let record = records[id] { recordHistory(record, result: .stopped) }
        try? await transmission.client?.remove([id.native])
        saveRecords(force: true)
    }

    /// Çöp Sepeti'nde Göster: öğe Finder'da seçili gösterilir; Çöp Sepeti boşaltıldıysa ya da öğe geri konduysa kısa
    /// bildirim söyler.
    func revealInTrash(_ id: TransferID) {
        guard let record = records[id], let path = record.localPath else { return }
        if diskMounts.isEmpty { refreshDiskMounts() }
        if let item = TrashedData.item(named: (path as NSString).lastPathComponent, in: trashFolders(for: record)) {
            revealInFinder(URL(fileURLWithPath: item))
        } else if let transfer = transfer(id) {
            reportMissingItems([transfer])
        }
    }
}
