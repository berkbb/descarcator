// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Madde 505: sunucudan Mac'e yazan rclone çalışmalarının önceki klasör hâli (`syncSnapshots`) diske de yazılır
/// (`RunBeforeStates`). Uygulama kapanıp açılınca (ya da iki yönlü çalışma sonra Sürdür ile) yeniden başlayan çalışma
/// o kaydı okur: çıkıştan önce gelen dosyalar o an karantinaya alınır ve bitişteki karantina da onları kapsar. Hatayla
/// biten, durdurulan ya da bitmeden kaldırılan çalışma da aynı geçişi yapar (`quarantineEndedRun`). Önceden
/// duran dosyalara hiç dokunulmaz. Klasör yürüyüşleri sınırlıdır (`LocalFolderSnapshot.maxFiles`) ve ana iş
/// parçacığının dışında çalışır.
extension AppModel {
    var runBeforeStates: RunBeforeStates {
        RunBeforeStates(directory: supportDirectory.appendingPathComponent("run-before-states", isDirectory: true))
    }

    /// Sunucu klasör indirmesi (eşitleme değil): önceki hâli klasörün kendisinden alınır.
    nonisolated static func isFolderDownload(_ record: TransferRecord) -> Bool {
        record.direction == .download && record.rclone?.isDirectory == true && record.rclone?.sync == nil && record.localPath != nil
    }

    /// Klasörün hâli ana iş parçacığının dışında alınır, belleğe ve diske yazılır.
    func recordBeforeState(_ id: TransferID, root: URL) async {
        let store = runBeforeStates
        let snapshot = await Task.detached(priority: .utility) {
            let snapshot = LocalFolderSnapshot.take(root)
            store.save(snapshot, for: id)
            return snapshot
        }.value
        syncSnapshots[id] = snapshot
    }

    /// Bellekteki ve diskteki hâl unutulur.
    func forgetBeforeState(_ id: TransferID) {
        syncSnapshots[id] = nil
        let store = runBeforeStates
        Task.detached(priority: .utility) { store.remove(for: id) }
    }

    /// Yeniden başlayan çalışma: bellekte hâli yoksa diskteki okunur. Bulunursa önceki oturumda gelen dosyalar hemen
    /// karantinaya alınır. - Returns: Bellekte artık bir hâl var.
    func restoreBeforeState(_ id: TransferID, sync: Bool, origin: String?) async -> Bool {
        if syncSnapshots[id] != nil { return true }
        let store = runBeforeStates
        guard let before = await Task.detached(priority: .utility, operation: { store.load(for: id) }).value else { return false }
        // Beklerken başka bir yol (ör. disk geri geldi) yeni bir hâl almış olabilir: o geçerlidir.
        if syncSnapshots[id] != nil { return true }
        syncSnapshots[id] = before
        appLog.info(.transfer, "Resumed run: files received before it stopped are quarantined now")
        let task = Task.detached(priority: .utility) {
            let after = LocalFolderSnapshot.take(before.root)
            for item in Self.receivedItems(before: before, after: after, sync: sync) {
                _ = DownloadQuarantine.apply(to: item, agent: "Descarcator", origin: origin)
            }
        }
        // Bitişteki karantina bu görevi bekler ve yerine geçer; bu görev yalnızca hâlâ kayıtlıysa silinir.
        quarantineTasks[id] = task
        Task { [weak self] in
            await task.value
            if self?.quarantineTasks[id] == task { self?.quarantineTasks[id] = nil }
        }
        return true
    }

    /// `complete()`'e hiç varmayan çalışma (hatayla biten, durdurulan ya da bitmeden listeden kaldırılan sunucu klasör
    /// indirmesi; durdurulan ya da kaldırılan indirme ya da iki yönlü eşitleme çalışması) da önceki hâline göre
    /// getirdiklerini karantinaya alır: bellekteki hâl, yoksa diskteki (ör. çıkıştan sonra hiç sürdürülmeden kaldırılan).
    /// Önceden duran dosyalara dokunulmaz; yürüyüş sınırlıdır ve ana iş parçacığının dışındadır.
    /// - Parameter keep: Hâl unutulmaz: hatalı indirme Yeniden Dene ile aynı çalışmayı sürdürür (hâli silinseydi bitişteki
    ///   karantina önceden duran dosyalar dahil bütün klasörü işaretlerdi). Kayıt kaldırılınca hâl silinir.
    /// - Returns: Karantina görevi (veri Çöp Sepeti'ne taşınmadan önce beklenir); önceki hâli olmayan aktarımda nil.
    @discardableResult
    func quarantineEndedRun(_ id: TransferID, keep: Bool = false) -> Task<Void, Never>? {
        guard let record = records[id], record.status != .completed else { return nil }
        let sync: Bool
        let origin: String?
        if let run = record.rclone?.sync {
            guard run.mode != .upload else { return nil }
            sync = true
            origin = run.remoteFs
        } else if Self.isFolderDownload(record) {
            sync = false
            origin = record.source
        } else {
            return nil
        }
        let memory = keep ? syncSnapshots[id] : syncSnapshots.removeValue(forKey: id)
        let previous = quarantineTasks[id]
        let store = runBeforeStates
        let task = Task.detached(priority: .utility) {
            await previous?.value
            guard let before = memory ?? store.load(for: id) else { return }
            let after = LocalFolderSnapshot.take(before.root)
            for item in Self.receivedItems(before: before, after: after, sync: sync) {
                _ = DownloadQuarantine.apply(to: item, agent: "Descarcator", origin: origin)
            }
            if !keep { store.remove(for: id) }
        }
        quarantineTasks[id] = task
        Task { [weak self] in
            await task.value
            if self?.quarantineTasks[id] == task { self?.quarantineTasks[id] = nil }
        }
        return task
    }

    /// Önceki hâle göre karantinaya alınacaklar. Eşitleme: yeni ya da değişen dosyalar (işaret dosyası hariç); klasör
    /// indirmesi: `receivedItems` (yoktu ya da boştuysa klasörün tamamı).
    nonisolated static func receivedItems(before: LocalFolderSnapshot, after: LocalFolderSnapshot, sync: Bool) -> [URL] {
        sync ? before.changedFiles(in: after).filter { $0.lastPathComponent != FolderSync.markerName } : before.receivedItems(in: after)
    }

    /// Açılışta: kaydı olmayan ya da biten aktarımların önceki hâlleri silinir (ana iş parçacığının dışında).
    func pruneBeforeStates() {
        let keep = Set(records.values.filter { $0.id.engine == .rclone && $0.status != .completed }.map(\.id))
        let store = runBeforeStates
        Task.detached(priority: .utility) { store.prune(keeping: keep) }
    }
}
