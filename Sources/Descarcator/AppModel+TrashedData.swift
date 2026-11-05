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
            if let wanted = files[id], let match = await trashedItem(of: record, files: wanted) {
                await stopForTrashedData(id, match: match)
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

    /// En üstteki öğenin Çöp Sepeti'ndeki yolu: istenen dosyalar aynı göreli yollarda ve boyutlarda, adı numaralı da
    /// olabilir, inode kaydedildiyse o inode'la (madde 480–481); bütün veri yoksa bir kısmı (yoksa nil).
    func trashedItem(of record: TransferRecord, files: [TransferFile]) async -> TrashedData.Match? {
        guard let path = record.localPath else { return nil }
        let name = (path as NSString).lastPathComponent
        let folders = trashFolders(for: record)
        let wanted = files.filter(\.isWanted).map { TrashedData.File(path: $0.path, length: $0.length) }
        let inode = record.topItemInode
        let volumePath = (path as NSString).deletingLastPathComponent
        return await Task.detached(priority: .utility) {
            TrashedData.locate(name: name, files: wanted, inode: inode, volumePath: volumePath, in: folders)
        }.value
    }

    /// Torrent durur: kayıt notuyla (verisi ya da bir kısmı Çöp Sepeti'nde) "durduruldu", geçmişte durduruldu;
    /// Transmission'dan `delete-local-data: false` ile kaldırılır (Durdur gibi), veriye dokunulmaz.
    func stopForTrashedData(_ id: TransferID, match: TrashedData.Match) async {
        records[id]?.status = .stopped
        records[id]?.note = match.isPartial ? .dataPartlyInTrash : .dataInTrash
        records[id]?.trashedName = (match.path as NSString).lastPathComponent
        records[id]?.errorMessage = nil
        recordsDirty = true
        appLog.info(.torrent, match.isPartial ? "Part of the torrent's data is in the Trash: it stops instead of failing"
                        : "The torrent's data is in the Trash: it stops instead of failing", detail: "id: \(id.description)")
        if let record = records[id] { recordHistory(record, result: .stopped) }
        try? await transmission.client?.remove([id.native])
        saveRecords(force: true)
    }

    /// Bitişte en üstteki öğenin inode'u kaydedilir (madde 480; ana iş parçacığı diske dokunmaz). Yalnızca kalıcı
    /// kimlikli birimlerde: FAT'ta inode öğenin dizin girdisinden türer ve `fsgetpath` desteklenmez (ölçüldü), orada
    /// eşleşme eskisi gibi ad ve boyutladır. Kayıt beklerken yolu değiştiyse yazılmaz.
    func recordTopItemInode(_ record: inout TransferRecord) {
        guard record.id.engine == .transmission, record.direction == .download, let path = record.localPath, !path.isEmpty else { return }
        record.topItemInode = nil
        let id = record.id
        Task.detached(priority: .utility) { [weak self] in
            let url = URL(fileURLWithPath: path)
            var info = stat()
            guard lstat(path, &info) == 0,
                  (try? url.resourceValues(forKeys: [.volumeSupportsPersistentIDsKey]))?.volumeSupportsPersistentIDs == true
            else { return }
            let inode = UInt64(info.st_ino)
            await self?.storeTopItemInode(inode, for: id, path: path)
        }
    }

    func storeTopItemInode(_ inode: UInt64, for id: TransferID, path: String) {
        guard records[id]?.localPath == path, records[id]?.topItemInode != inode else { return }
        records[id]?.topItemInode = inode
        recordsDirty = true
    }

    /// Çöp Sepeti'nde Göster: öğe (durdurulurken bulunan adıyla) Finder'da seçili gösterilir; Çöp Sepeti boşaltıldıysa ya
    /// da öğe geri konduysa kısa bildirim söyler.
    func revealInTrash(_ id: TransferID) {
        guard let record = records[id], let path = record.localPath else { return }
        if diskMounts.isEmpty { refreshDiskMounts() }
        let name = record.trashedName ?? (path as NSString).lastPathComponent
        if let item = TrashedData.item(named: name, in: trashFolders(for: record)) {
            revealInFinder(URL(fileURLWithPath: item))
        } else if let transfer = transfer(id) {
            reportMissingItems([transfer])
        }
    }
}
