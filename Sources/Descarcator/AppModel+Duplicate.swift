// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Çoğalt (madde 111)

/// Bir bağlantı indirmesini ya da bir eşitleme çiftini doldurulmuş bir sayfaya çoğaltır (Copiator Duplicate…): hiçbir şey
/// kendiliğinden eklenmez ya da başlamaz; kullanıcı sayfada değiştirip Ekle'ye ya da Kaydet'e basar.
extension AppModel {
    /// Bağlantısıyla yeniden eklenebilen indirme: aria2'nin http, https ya da ftp bağlantısı (bir Metalink belgesinin
    /// dosyası değil, madde 483).
    func canDuplicate(_ transfer: Transfer) -> Bool {
        guard transfer.engine == .aria2, transfer.direction == .download, let record = records[transfer.id], record.fromMetalink != true,
              let source = record.source, let scheme = URL(string: source)?.scheme?.lowercased() else { return false }
        return ["http", "https", "ftp"].contains(scheme)
    }

    /// Bağlantı Ekle sayfası bağlantıyla, indirmenin klasörüyle ve ilk etiketiyle açılır; sayfa açıksa bağlantı metnin sonuna
    /// eklenir (yazılan metnin yerine geçmez).
    func duplicateTransfer(_ id: TransferID) {
        guard let transfer = transfer(id), canDuplicate(transfer), let record = records[id], let source = record.source else { return }
        presentMainWindow()
        if let request = addLinksRequest {
            appendToAddLinks([source], request: request)
            return
        }
        let folder = record.directory.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? settings.downloadDirectory
        addLinksRequest = AddLinksRequest(text: source, directory: folder, label: record.labels.first)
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
