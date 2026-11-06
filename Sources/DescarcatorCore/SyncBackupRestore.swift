// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// Madde 488: Son Çalışmayı Geri Al'ın ikinci adımı. Çalışmanın Mac'te değiştirdiği ya da kaldırdığı dosyaların önceki
/// sürümleri o çalışmanın tarihli yedeğindedir (madde 31, 104); onay verilince her biri yerine geri yüklenir. Yerdeki dosya
/// yalnızca çalışmanın yazdığı sürümse (durum değişim zamanı çalışmanın aralığında) önce Çöp Sepeti'ne taşınır; sonradan
/// değişen dosya kalır. Yedek hiç değiştirilmez (kopyalanır), kopya hiçbir adın üzerine yazmaz, hiçbir şey kalıcı olarak
/// silinmez.
///
/// Madde 494: geri yüklenen dosyanın değişme tarihi geri yükleme anına çekilir (`markRestored`). Eski tarihiyle kalsaydı
/// Sunucudan Mac'e çalışma onu sunucudaki daha yeni sürümle yeniden değiştirir (önce yedekler), Mac'ten sunucuya çalışma
/// da onu göndermezdi (`UpdateOlder`); yeni tarihle iki yönlü ve Mac'ten sunucuya çalışmalar onu gönderir, Sunucudan
/// Mac'e çalışma ona dokunmaz.
public enum SyncBackupRestore {
    public struct Outcome: Equatable, Sendable {
        public var restored = 0
        /// Çalışmadan sonra değişen ya da sıradan dosya olmayan, dokunulmayan yerler.
        public var kept = 0
        public var failed = 0
        /// Geri yüklemeden önce Çöp Sepeti'ne taşınan, çalışmanın yazdığı sürümler (düştüğü yer biliniyorsa).
        public var trashed: [TrashedItem] = []

        public init() {}
    }

    /// Yedekteki sıradan dosyalar, köke göre yollarıyla (bağlantılar izlenmez; en çok `SyncBackupBrowser.itemLimit`).
    public static func files(in backup: URL) -> [String] {
        DirectoryEntries.regularFiles(under: backup.standardizedFileURL.path, limit: SyncBackupBrowser.itemLimit)
            .map(\.path).filter(SyncBackupBrowser.isSafeRelativePath).sorted()
    }

    /// Geri yüklenen dosyanın değişme tarihi geri yükleme anı olur (madde 494).
    public static func markRestored(_ url: URL, at date: Date = Date()) {
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    /// - Parameters:
    ///   - window: Çalışmanın aralığı (payıyla); yerdeki dosya ancak durum değişim zamanı bunun içindeyse değiştirilir.
    ///   - trash: Öğeyi Çöp Sepeti'ne taşır ve düştüğü yolu verir (testler kullanıcının Çöp Sepeti'ne dokunmaz).
    public static func putBack(_ paths: [String], from backup: URL, root: URL, window: ClosedRange<Date>, now: Date = Date(),
                               trash: (URL) throws -> URL?) -> Outcome {
        let base = DownloadTrash.resolved(root)
        var outcome = Outcome()
        for path in paths {
            let source = backup.appendingPathComponent(path, isDirectory: false)
            let target = base.appendingPathComponent(path, isDirectory: false)
            var info = stat()
            guard SyncBackupBrowser.isSafeRelativePath(path), lstat(source.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  isInside(target, base: base) else {
                outcome.failed += 1
                continue
            }
            if lstat(target.path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFREG, window.contains(SyncRunUndo.date(info.st_ctimespec)) else {
                    outcome.kept += 1
                    continue
                }
                do {
                    if let landed = try trash(target) {
                        outcome.trashed.append(TrashedItem(original: target.path, trashed: landed.path, inode: TrashPutBack.inode(of: landed.path)))
                    }
                } catch {
                    outcome.failed += 1
                    continue
                }
            }
            do {
                // Çalışmanın kaldırdığı klasör kökün içinde yeniden oluşturulur (kökün kendisi var olmalıdır: çağıran denetler).
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: source, to: target)
                markRestored(target, at: now)
                outcome.restored += 1
            } catch {
                outcome.failed += 1
            }
        }
        return outcome
    }

    /// Hedefin var olan en yakın üst klasörü gerçek yoluyla kökün içinde mi (bağlantılı bir klasör dışarı yazdıramaz).
    static func isInside(_ target: URL, base: URL) -> Bool {
        var folder = target.deletingLastPathComponent()
        var info = stat()
        while lstat(folder.path, &info) != 0, folder.path != "/" { folder = folder.deletingLastPathComponent() }
        let real = DownloadTrash.resolved(folder).path
        return real == base.path || real.hasPrefix(base.path + "/")
    }
}
