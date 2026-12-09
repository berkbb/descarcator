// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Çoğalt (madde 111)

/// Bir bağlantı indirmesini ya da bir eşitleme çiftini doldurulmuş bir sayfaya çoğaltır (Copiator Duplicate…): hiçbir şey
/// kendiliğinden eklenmez ya da başlamaz; kullanıcı sayfada değiştirip Ekle'ye ya da Kaydet'e basar. Kendi sayfası olmayan
/// sunucu indirmesi aynı klasöre boş bir adla duraklatılmış yeniden sıraya girer; o da kendiliğinden başlamaz.
extension AppModel {
    /// Bağlantısıyla yeniden eklenebilen indirme: aria2'nin http, https ya da ftp bağlantısı (bir Metalink belgesinin
    /// dosyası değil, madde 483) ya da sunucu indirmesi.
    func canDuplicate(_ transfer: Transfer) -> Bool {
        if canDuplicateServerDownload(transfer) { return true }
        guard transfer.engine == .aria2, transfer.direction == .download, let record = records[transfer.id], record.fromMetalink != true,
              let source = record.source, let scheme = URL(string: source)?.scheme?.lowercased() else { return false }
        return ["http", "https", "ftp"].contains(scheme)
    }

    /// Bağlantı Ekle sayfası bağlantıyla, indirmenin klasörüyle ve ilk etiketiyle açılır; sayfa açıksa bağlantı metnin sonuna
    /// eklenir (yazılan metnin yerine geçmez). Sunucu indirmesi `duplicateServerDownload` ile çoğaltılır.
    func duplicateTransfer(_ id: TransferID) {
        if let transfer = transfer(id), canDuplicateServerDownload(transfer) {
            duplicateServerDownload(id)
            return
        }
        guard let transfer = transfer(id), canDuplicate(transfer), let record = records[id], let source = record.source else { return }
        presentMainWindow()
        if let request = addLinksRequest {
            appendToAddLinks([source], request: request)
            return
        }
        let folder = record.directory.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? settings.downloadDirectory
        addLinksRequest = AddLinksRequest(text: source, directory: folder, label: record.labels.first, referer: record.referer ?? "")
    }

    /// Madde 111: rclone'un sunucudan indirdiği dosya ya da klasör (eşitleme çalışması ya da sürükleme aktarımı değil).
    func canDuplicateServerDownload(_ transfer: Transfer) -> Bool {
        guard transfer.engine == .rclone, transfer.direction == .download, let record = records[transfer.id], let spec = record.rclone,
              spec.sync == nil, Self.serverDownloadFolder(record) != nil, !filePromiseTransfers.contains(transfer.id) else { return false }
        return Self.serverSource(of: spec) != nil
    }

    /// Aynı sunucu öğesi aynı yerel klasöre boş bir adla (`UniqueName`; o klasöre inecek bitmemiş indirmelerin adları da
    /// alınmaz) yeniden eklenir, duraklatılmış: sunucu indirmesinin ekleme yolu (`RcloneSpec.download`,
    /// `insertServerDownload`). Hiçbir şey kendiliğinden başlamaz. - Returns: Yeni kayıt (testler için).
    @discardableResult
    func duplicateServerDownload(_ id: TransferID) -> TransferID? {
        guard let transfer = transfer(id), canDuplicateServerDownload(transfer), let record = records[id], let spec = record.rclone,
              let source = Self.serverSource(of: spec, size: record.totalBytes),
              let folder = Self.serverDownloadFolder(record) else { return nil }
        let reserved = unfinishedDownloadNames(in: folder)
        let (entry, remote) = (source.entry, source.remote)
        let name = record.localPath.map { ($0 as NSString).lastPathComponent } ?? localDownloadName(entry.name, in: folder)
        let (copy, target) = RcloneSpec.download(entry, from: remote, to: folder, excluding: reserved, name: name)
        let added = insertServerDownload(entry, from: remote, directory: folder, target: target, spec: copy, status: .paused,
                                         labels: record.labels)
        showToast(settings.t(.toastDuplicated, 1), systemImage: "plus.square.on.square")
        return added
    }

    /// Bu klasöre inecek bitmemiş indirmelerin adları (biri ötekinin üzerine yazmasın; madde 111).
    func unfinishedDownloadNames(in folder: URL, except id: TransferID? = nil) -> Set<String> {
        Set(records.values.filter { $0.id != id && $0.direction == .download && !$0.status.isFinished }
            .compactMap(\.localPath).map { URL(fileURLWithPath: $0) }
            .filter { $0.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path }
            .map(\.lastPathComponent))
    }

    /// İndirmenin yerel klasörü: öğesinin klasörü, yoksa kaydın klasörü.
    static func serverDownloadFolder(_ record: TransferRecord) -> URL? {
        if let path = record.localPath { return URL(fileURLWithPath: path).deletingLastPathComponent() }
        return record.directory.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// İşin sunucu tarafı (`RcloneSpec.into`'nun tersi): klasörde `ad:yol`, dosyada `ad:` + yol.
    static func serverSource(of spec: RcloneSpec, size: Int64? = nil) -> (entry: RemoteEntry, remote: RemoteConnection)? {
        guard let colon = spec.srcFs.firstIndex(of: ":"), colon > spec.srcFs.startIndex, !spec.srcFs.hasPrefix("/") else { return nil }
        let base = String(spec.srcFs[spec.srcFs.index(after: colon)...])
        let path = spec.isDirectory ? RemotePath.normalized(base) : RemotePath.join(base, spec.srcRemote ?? "")
        guard !path.isEmpty, spec.isDirectory == (spec.srcRemote == nil) else { return nil }
        let entry = RemoteEntry(path: path, name: RemotePath.lastComponent(path), size: spec.isDirectory ? nil : size, modified: nil,
                                isDirectory: spec.isDirectory)
        return (entry, RemoteConnection(name: String(spec.srcFs[..<colon]), type: ""))
    }

    /// Eşitleme çifti yeni bir çift olarak sayfada açılır: klasörler, yön ve seçenekler aynı; çalışma geçmişi, taban çizgisi
    /// ve onay yoktur (ilk çalışma yeniden karşılaştırılır), kimlik yenidir.
    func beginDuplicateSyncPair(_ id: UUID) {
        guard let pair = syncPair(id) else { return }
        var copy = SyncPair(localPath: pair.localPath, remote: pair.remote, remotePath: pair.remotePath, mode: pair.mode,
                            intervalMinutes: pair.intervalMinutes, maxDeletePercent: pair.maxDeletePercent,
                            runWhenDiskConnected: pair.runWhenDiskConnected)
        copy.minSizeBytes = pair.minSizeBytes
        copy.maxSizeBytes = pair.maxSizeBytes
        copy.symlinks = pair.symlinks
        copy.includeKinds = pair.includeKinds
        copy.includeExtensions = pair.includeExtensions
        presentMainWindow()
        syncPairRequest = SyncPairRequest(draft: copy, isNew: true)
    }
}
