// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Bağlantı indirmesinin yarım verisini taşıma (madde 111)

/// "Verileri Taşı…" duraklatılmış, verisi gelmiş bir aria2 indirmesinde de çalışır: indirme aria2'den kaldırılır (duraklatılmış
/// indirme dosyaya yazmaz), dosya ve `.aria2` denetim dosyası birlikte seçilen klasöre taşınır ve bağlantı oraya aynı adla
/// duraklatılmış yeniden eklenir. `.aria2` dosyası yolu değil yalnızca parçaları tutar: sürdürülünce aria2 kaldığı yerden
/// sürer (`retryAria2` ile aynı yol). Hedefte aynı adlı bir öğe ya da denetim dosyası varsa hiçbir şey taşınmaz (hiçbir
/// dosyanın üzerine yazılmaz). Taşınamazsa indirme eski yerinde duraklatılmış yeniden eklenir. Metalink dosyaları adresle
/// yeniden eklenemez (madde 483), diski bekleyenler "Başka Klasöre İndir…" kullanır.
extension AppModel {
    func canMoveAria2Data(_ transfer: Transfer) -> Bool {
        guard transfer.engine == .aria2, transfer.status == .paused, transfer.direction == .download,
              let record = records[transfer.id], let source = record.source, record.localPath != nil,
              max(transfer.completedBytes, record.completedBytes) > 0, record.fromMetalink != true,
              !RemoteMetalink.isMetalinkURL(source), LinkClassifier.classify(source)?.kind == .web else { return false }
        return record.diskWait == nil && record.nameCheck == nil && !movingTransfers.contains(transfer.id)
            && !filePromiseTransfers.contains(transfer.id)
    }

    /// - Returns: Taşındı.
    @discardableResult
    func moveAria2Data(_ id: TransferID, to target: URL) async -> Bool {
        guard let transfer = transfer(id), canMoveAria2Data(transfer), let record = records[id], let path = record.localPath,
              movingTransfers.insert(id).inserted else { return false }
        defer { movingTransfers.remove(id) }
        let file = URL(fileURLWithPath: path)
        let control = URL(fileURLWithPath: path + ".aria2")
        let current = file.deletingLastPathComponent()
        let folder = target.standardizedFileURL
        let name = file.lastPathComponent
        let shown = OpenSafety.visibleName(name)
        guard current.standardizedFileURL.path != folder.path else { return false }
        // Yalnızca indirmenin kendi dosyaları: sıradan dosya ve yanında denetim dosyası (o olmadan aria2 baştan yazardı).
        guard Self.isPlainFile(file), Self.isPlainFile(control) else {
            alert = AlertItem(title: settings.t(.moveDataTitle), message: settings.t(.moveLinkDataFailed, shown))
            return false
        }
        let moved = folder.appendingPathComponent(name)
        let movedControl = URL(fileURLWithPath: moved.path + ".aria2")
        guard !TorrentNames.exists(moved), !TorrentNames.exists(movedControl) else {
            alert = AlertItem(title: settings.t(.moveDataConflictTitle, shown), message: settings.t(.moveLinkDataConflictMessage))
            return false
        }
        // Hedef klasöre kum havuzu izni (motor yalnızca boştayken yeniden başlar); istemci izinden sonra alınır.
        guard await prepareFolderAccess(folder, for: .aria2), let client = await aria2.client else {
            alert = AlertItem(title: settings.t(.moveDataTitle), message: settings.t(.moveLinkDataWaitingForAccess))
            return false
        }
        do {
            try await client.remove(id.native)
        } catch {
            showToast(settings.engineError(error), systemImage: "exclamationmark.triangle")
            return false
        }
        removedTransfers.insert(id)
        let movedBoth = await Task.detached { () -> Bool in
            let manager = FileManager.default
            // Önce veri, sonra denetim dosyası: taşıma yarıda kesilirse (çıkış, çökme; başka diske taşıma uzun bir
            // kopyadır) eski yerde denetim dosyası olmadan yarım bir dosya kalmaz. Öyle bir dosya tam boyutunda olabilir ve
            // sonraki açılışta bitmiş sayılırdı.
            do { try manager.moveItem(at: file, to: moved) } catch { return false }
            do { try manager.moveItem(at: control, to: movedControl) } catch {
                try? manager.moveItem(at: moved, to: file)
                return false
            }
            return true
        }.value
        let place = movedBoth ? (folder: folder, file: moved) : (folder: current, file: file)
        do {
            try await readdPausedAria2(record, in: place.folder, file: place.file, client: client)
        } catch {
            // Yeniden eklenemedi: kayıt dosyanın şimdiki yerini gösterir, "motorda yok" olur; Yeniden Dene oradan sürer.
            removedTransfers.remove(id)
            records[id]?.directory = place.folder.path
            records[id]?.localPath = place.file.path
            records[id]?.volume = nil
            records[id]?.topItemInode = nil
            records[id]?.status = .failed
            records[id]?.note = .missingInEngine
            recordsDirty = true
            showToast(settings.engineError(error), systemImage: "exclamationmark.triangle")
        }
        saveRecords(force: true)
        if movedBoth {
            appLog.info(.transfer, "Paused link download moved with its control file",
                        detail: "id: \(id.description)\nname: \(record.name)\nfolder: \(folder.path)")
            showToast(settings.t(.toastMovedData, OpenSafety.visibleName(folder.lastPathComponent)), systemImage: "folder")
        } else {
            alert = AlertItem(title: settings.t(.moveDataTitle), message: settings.t(.moveLinkDataFailed, shown))
        }
        await refresh()
        return movedBoth
    }

    /// Bağlantı `folder`'a dosyanın adıyla duraklatılmış yeniden eklenir; kayıt yeni kimlikte sürer (ad, etiketler, ilerleme,
    /// zaman çizelgesi, geçmiş ve hız sınırı korunur). - Returns: Yeni kimlik.
    /// - Parameter file: nil: dosyası henüz yok; ad `output`'tan (o da nil ise aria2 adı bağlantıdan alır).
    @discardableResult
    func readdPausedAria2(_ record: TransferRecord, in folder: URL, file: URL?, output: String? = nil,
                          client: Aria2Client) async throws -> TransferID {
        guard let source = record.source else { throw RPCError.invalidResponse }
        let gid = try await client.addURIs([source], directory: folder, paused: true, checksum: record.expectedChecksum,
                                           output: file?.lastPathComponent ?? output, referer: record.referer)
        var moved = record
        moved.id = TransferID(engine: .aria2, native: gid)
        moved.directory = folder.path
        moved.localPath = file?.path
        moved.volume = nil
        moved.topItemInode = nil
        moved.status = .paused
        // aria2 duraklatılmış yeniden eklenen indirmenin baytını sürülene kadar 0 bildirir: satır o zamana kadar yarım dosyanın
        // diskteki baytını gösterir (`merge`, `rebuildTransfers`).
        if let file, let bytes = Self.partialBytesOnDisk(file, total: record.totalBytes) {
            moved.completedBytes = bytes
            pausedBytesOnDisk.insert(moved.id)
        }
        records[record.id] = nil
        if selection.remove(record.id) != nil { selection.insert(moved.id) }
        rekeySchedules(from: record.id, to: moved.id)
        rekeyHistory(from: record.id, to: moved.id)
        insertRecord(moved)
        if record.speedLimitKB != nil {
            try? await client.changeOptions(gid, Aria2Configuration.itemLimitOptions(kilobytes: record.speedLimitKB))
        }
        return moved.id
    }

    /// Madde 111: aria2 yeniden açılışta oturumundan gelen duraklatılmış indirmenin baytını da sürülene kadar 0 bildirir ve
    /// `pausedBytesOnDisk` yalnızca bellektedir. Açılışta duraklatılmış her aria2 kaydının yarım dosyası yeniden ölçülür
    /// (kayıttaki eski bayta güvenilmez; yalnızca yanında aria2'nin `.aria2` denetim dosyası varsa: dosya aria2'nin yarım
    /// dosyasıdır, aynı adlı başka bir dosya değil) ve aria2 kendi baytını bildirene kadar o gösterilir (`merge`,
    /// `rebuildTransfers`). Ölçüm arka plandadır: ölü bir ağ biriminde `lstat` açılışı bekletmesin (madde 443).
    func remeasurePausedAria2Bytes() {
        let candidates: [(TransferID, String, Int64?)] = records.compactMap { id, record in
            guard id.engine == .aria2, record.status == .paused, record.diskWait == nil, let path = record.localPath else { return nil }
            return (id, path, record.totalBytes)
        }
        guard !candidates.isEmpty else { return }
        Task { [weak self] in
            let measured = await Task.detached(priority: .utility) {
                candidates.compactMap { id, path, total in AppModel.aria2PartialBytesOnDisk(path, total: total).map { (id, $0) } }
            }.value
            guard let self, !self.isTerminating else { return }
            self.applyPausedBytesOnDisk(measured)
        }
    }

    /// Ölçülen baytlar kayda ve satıra işlenir; bu arada sürülen, kaldırılan ya da diski beklemeye geçen kayıt atlanır.
    func applyPausedBytesOnDisk(_ measured: [(TransferID, Int64)]) {
        var shown = Dictionary(uniqueKeysWithValues: transfers.map { ($0.id, $0) })
        var changed = false
        for (id, bytes) in measured {
            guard let record = records[id], record.status == .paused, record.diskWait == nil, !removedTransfers.contains(id) else { continue }
            records[id]?.completedBytes = bytes
            pausedBytesOnDisk.insert(id)
            shown[id]?.completedBytes = bytes
            if shown[id]?.totalBytes == nil { shown[id]?.totalBytes = record.totalBytes }
            changed = true
        }
        guard changed else { return }
        recordsDirty = true
        rebuildTransfers(live: shown)
    }

    /// Duraklatılmış aria2 indirmesinin diskteki baytı, yalnızca yanında `.aria2` denetim dosyası varsa; yoksa nil.
    nonisolated static func aria2PartialBytesOnDisk(_ path: String, total: Int64?) -> Int64? {
        var control = stat()
        guard lstat(path + ".aria2", &control) == 0, control.st_mode & S_IFMT == S_IFREG else { return nil }
        return partialBytesOnDisk(URL(fileURLWithPath: path), total: total)
    }

    /// Yarım dosyanın diskteki baytı (`lstat`; `file-allocation=none`: boyut yazılan en uzak yerdir, birden çok parçayla
    /// inen seyrek dosyada ayrılmış bloklar daha azdır). Bilinen toplamı aşmaz; sıradan dosya değilse nil.
    nonisolated static func partialBytesOnDisk(_ url: URL, total: Int64?) -> Int64? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let bytes = min(Int64(info.st_size), Int64(info.st_blocks) * 512)
        return total.map { min(bytes, $0) } ?? bytes
    }
}
