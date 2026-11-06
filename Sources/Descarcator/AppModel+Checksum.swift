// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Düz bağlantılarda beklenen özet (madde 69)

/// Özeti uymayan dosya Çöp Sepeti'ne taşınamadı: yeniden deneme onun üzerine yazacağı için yapılmadı.
enum ChecksumRetryError: Error, Equatable {
    case notMovedToTrash(String)
}

/// Bağlantıyla birlikte verilen özet. aria2 dosyayı indirince kendisi karşılaştırır (`checksum` seçeneği); uygulama
/// sonucu gösterir ve uymayan dosyayı korur:
/// - uyarsa aria2 indirmeyi "complete" yapar: `complete` doğrulamayı `expectedChecksumMatched` olarak yazar;
/// - uymazsa aria2 hata 32 verir (metinsiz), dosyayı ve `.aria2` denetim dosyasını yerinde bırakır: aktarım hatalıdır
///   (`TransferNote.checksumMismatch`), dosya karantinaya alınır ve açılmaz, bildirim olağan hata yoluyla gider. aria2
///   hatalı indirmeleri oturum dosyasına yazıp açılışta yeniden başlattığından (denetim dosyasıyla aynı dosyanın üzerine
///   baştan yazarak) sonucu, her hatalı aria2 sonucu gibi aria2'den silinir (madde 75); kayıt hatalı kalır.
/// - Yeniden Dene uymayan dosyayı (ve `.aria2` dosyasını) Çöp Sepeti'ne taşır, sonra aynı özetle yeniden ekler.
extension AppModel {
    /// Bu yenilemede özeti uymadığı görülen aria2 indirmesi (kayıt çağıranın; merge onu yazar).
    func checksumMismatched(_ record: inout TransferRecord, transfer: Transfer) {
        if let expected = record.expectedChecksum { record.verification = .expectedChecksumMismatch(expected.algorithm.rawValue) }
        // Uymayan dosya da indirilmiş bir dosyadır: karantinaya alınır. "İndirince aç" ve bildirimdeki Aç yalnızca bitmiş
        // indirmelerde çalışır (`complete`), bu dosya hiçbir zaman kendiliğinden açılmaz.
        if !record.quarantined, let path = transfer.localPath ?? record.localPath.map({ URL(fileURLWithPath: $0) }) {
            let origin = record.source
            let id = record.id
            quarantineTasks[id] = Task.detached(priority: .utility) { [weak self] in
                DownloadQuarantine.apply(to: path, agent: "Descarcator", origin: origin)
                await MainActor.run { _ = self?.quarantineTasks.removeValue(forKey: id) }
            }
            record.quarantined = true
        }
        // Sonuç, kayıt hatalı yazılınca aynı yenilemede aria2'den silinir (`forgetFailedAria2Results`, madde 75).
    }

    /// Yeniden denemeden önce: özeti uymayan dosya ve denetim dosyası Çöp Sepeti'ne. - Returns: Taşınan dosyanın adı
    /// (nil: taşınacak dosya yoktu ya da aktarımın özeti uymamıştı). - Throws: `ChecksumRetryError` (taşınamadı).
    func trashChecksumMismatch(_ transfer: Transfer, directory: URL) throws -> String? {
        try trashChecksumMismatchRecording(transfer, directory: directory)?.name
    }

    /// `trashChecksumMismatch` gibi; Çöp Sepeti'nde düştüğü yeri bilinen öğeler de verilir (madde 454: balonun Geri Al
    /// düğmesi onları geri koyar; yeniden indirilen dosya adı aldıysa uymayan dosya "ad 2" olarak konur).
    func trashChecksumMismatchRecording(_ transfer: Transfer, directory: URL) throws -> (name: String, items: [TrashedItem])? {
        let record = records[transfer.id]
        guard record?.note == .checksumMismatch || transfer.noteKey == .checksumMismatch,
              let path = record?.localPath.map({ URL(fileURLWithPath: $0) }) ?? transfer.localPath else { return nil }
        let trash = trashItem
        var items: [TrashedItem] = []
        do {
            let moved = try DownloadTrash.moveToTrash(path, engine: .aria2, inside: directory) { url in
                if let landed = try trash(url) {
                    items.append(TrashedItem(original: url.path, trashed: landed.path, inode: TrashPutBack.inode(of: landed.path)))
                }
            }
            return moved.contains(path) ? (path.lastPathComponent, items) : nil
        } catch {
            throw ChecksumRetryError.notMovedToTrash(path.lastPathComponent)
        }
    }
}
