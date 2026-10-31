// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// Biten bir indirmenin bu Mac'teki öğesi (madde 66): Hızlı Bakış'ta gösterilen ve listeden Finder'a ya da başka bir
/// uygulamaya sürüklenen dosya ya da klasör. Tek kaynak `Transfer.localPath`'tir ("Finder'da Göster" de ona bakar):
/// aria2'de dosya (ya da çok dosyalı Metalink'in ortak klasörü), torrentte `downloadDir/name` (tek dosyalı torrentte
/// dosya, çok dosyalıda klasör), rclone indirmelerinde hedef. Öğeye hiç dokunulmaz: karantina işareti olduğu gibi kalır.
public enum TransferItemState: Equatable, Sendable {
    /// Gösterilebilir ve sürüklenebilir (standart dosya yolu).
    case available(URL)
    /// İndirme bitti ama öğe yerinde yok (taşındı ya da silindi): kullanıcıya kısaca söylenir.
    case missing
    /// Bu aktarımın gösterilecek bir öğesi yok: sürüyor, hata verdi, durduruldu, yükleme, yerel hedefi yok, öğe motorun
    /// yarım dosyası ya da sembolik bağlantı. Boşluk ve sürükleme bir şey yapmaz.
    case notEligible
}

public enum TransferItems {
    /// Motorların yarım dosya ve denetim dosyası uzantıları: aria2 `.aria2`, Transmission `.part`, rclone `.partial`.
    /// Bunlar hiçbir zaman gösterilmez ya da sürüklenmez.
    public static let controlFileExtensions: Set<String> = ["aria2", "part", "partial"]

    /// Durumdan (diske bakmadan) öğesi olabilecek aktarım: biten ya da gönderilen bir indirme, yerel öğesiyle. Menülerin
    /// etkinliği buna bakar; dosyanın gerçekten yerinde olup olmadığını `state(of:)` söyler.
    public static func isFinishedDownload(_ transfer: Transfer) -> Bool {
        transfer.direction == .download && transfer.status.isDone && transfer.localPath?.isFileURL == true
    }

    /// Aktarımın öğesi ve diskteki durumu (sembolik bağlantılar izlenmez).
    public static func state(of transfer: Transfer) -> TransferItemState {
        guard isFinishedDownload(transfer), let url = transfer.localPath?.standardizedFileURL else { return .notEligible }
        guard !isControlFile(url) else { return .notEligible }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return .missing }
        let type = info.st_mode & S_IFMT
        guard type == S_IFREG || type == S_IFDIR else { return .notEligible }
        // aria2'nin denetim dosyası duruyorsa dosya bitmemiştir (aria2 bitince siler).
        guard transfer.engine != .aria2 || access(url.path + ".aria2", F_OK) != 0 else { return .notEligible }
        return .available(url)
    }

    public static func isControlFile(_ url: URL) -> Bool {
        controlFileExtensions.contains(url.pathExtension.lowercased())
    }

    /// Aktarımların gösterilebilir öğeleri (verilen sırayla, aynı öğe bir kez) ve yerinde olmayan biten indirmeler.
    /// - Parameter state: Öğenin durumu (uygulama diskin şu anki yerine bakanı verir, madde 330).
    public static func resolve(_ transfers: [Transfer], state: (Transfer) -> TransferItemState = TransferItems.state(of:))
        -> (items: [URL], missing: [Transfer]) {
        var items: [URL] = []
        var missing: [Transfer] = []
        for transfer in transfers {
            switch state(transfer) {
            case .available(let url): if !items.contains(url) { items.append(url) }
            case .missing: missing.append(transfer)
            case .notEligible: break
            }
        }
        return (items, missing)
    }

    /// Bırakılan dosya listedeki bir indirmenin kendi öğesi mi (sembolik bağlantılar ve `/private` çözülerek). Listeden
    /// pencereye geri sürüklenen aktarım yeniden eklenmez.
    public static func isLocalItem(_ url: URL, of transfers: [Transfer]) -> Bool {
        guard url.isFileURL else { return false }
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return transfers.contains { transfer in
            guard transfer.direction == .download, let local = transfer.localPath, local.isFileURL else { return false }
            return local.standardizedFileURL.resolvingSymlinksInPath().path == path
        }
    }
}
