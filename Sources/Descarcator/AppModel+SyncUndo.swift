// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// `trashItem`'ı ana iş parçacığının dışındaki işe taşır (madde 488). Varsayılan `FileManager.trashItem` iş parçacığı
/// güvenlidir; testlerin sahte Çöp Sepetleri yalnızca bu tek işten çağrılır.
nonisolated struct DetachedTrash: @unchecked Sendable {
    let move: (URL) throws -> URL?
}

/// Madde 455: Son Çalışmayı Geri Al. Çiftin son başarılı çalışmasının Mac'te oluşturduğu öğeler, sayıları gösterilip
/// onaylanınca Çöp Sepeti'ne taşınır (Copiator 1.1.0 `RunUndo` fikri; bkz. `SyncRunUndo`). Madde 488: plan ve taşıma ana
/// iş parçacığının dışında yapılır (binlerce öğe uygulamayı saniyelerce durdururdu); çalışmanın değiştirdiği ya da
/// kaldırdığı dosyaların önceki sürümleri o çalışmanın Mac'teki yedeğindeyse, ayrı bir onayla yerlerine geri yüklenir
/// (`SyncBackupRestore`, madde 104'ün geri yüklemesi gibi). Sunucu tarafına dokunulmaz; geri alma bir kez sunulur.
extension AppModel {
    /// Yalnızca son çalışma başarılıysa, aralığı ve oluşturduğu öğeler biliniyorsa ve çiftin çalışması yoksa.
    func canUndoLastSyncRun(_ pair: SyncPair) -> Bool {
        pair.lastRunUndo != nil && !isSyncPairBusy(pair.id)
    }

    /// Son çalışmanın Mac'teki yedeği (madde 488): yalnızca bu çiftin yedek klasöründe, tarih biçimine uyan düz bir ad.
    func lastRunBackup(_ pair: SyncPair, _ undo: SyncRunUndo) -> URL? {
        guard let name = undo.backup, !name.contains("/"), SyncBackupBrowser.isSafeRelativePath(name),
              Retention.date(of: name, format: .syncBackup) != nil else { return nil }
        return syncBackups(pair.id).appendingPathComponent(name, isDirectory: true)
    }

    func requestUndoLastSyncRun(_ id: UUID) {
        guard let pair = syncPair(id), let undo = pair.lastRunUndo, canUndoLastSyncRun(pair) else { return }
        let root = pair.localURL
        let backup = lastRunBackup(pair, undo)
        Task { [weak self] in
            let (plan, backedUp) = await Task.detached(priority: .userInitiated) {
                (undo.plan(root: root), backup.map(SyncBackupRestore.files(in:)) ?? [])
            }.value
            guard let self, let pair = syncPair(id), pair.lastRunUndo == undo else { return }
            guard plan.count > 0 else {
                if let backup, !backedUp.isEmpty {
                    offerSyncBackupPutBack(id, undo: undo, backup: backup, files: backedUp)
                } else {
                    showToast(settings.t(.syncUndoNothing), systemImage: "arrow.uturn.backward")
                }
                return
            }
            let message = pair.mode == .twoWay ? settings.t(.syncUndoMessageTwoWay, plan.count) : settings.t(.syncUndoMessageDownload, plan.count)
            alert = AlertItem(title: settings.t(.syncUndoTitle), message: message, actionTitle: settings.t(.syncTrashButton),
                              action: { [weak self] in self?.undoLastSyncRun(id, undo: undo, plan: plan) }, isDestructive: true)
        }
    }

    /// Onaydan sonra: çift hâlâ aynı son çalışmayı gösteriyorsa ve çalışmıyorsa her öğe yeniden denetlenip taşınır
    /// (ana iş parçacığının dışında). Yedekte dosya varsa ardından geri yüklemeleri sorulur.
    func undoLastSyncRun(_ id: UUID, undo: SyncRunUndo, plan: SyncRunUndo.Plan) {
        guard let pair = syncPair(id), pair.lastRunUndo == undo, !isSyncPairBusy(id) else { return }
        // Bir kez: iş sürerken ikinci bir geri alma sunulmaz. Madde 501: iş sürerken çift tutulur (zamanlanmış çalışma da
        // başlamaz).
        updatePair(id) { $0.lastRunUndo = nil }
        syncUndoHolds.insert(id)
        let root = pair.localURL
        let trash = DetachedTrash(move: trashItem)
        let backup = lastRunBackup(pair, undo)
        Task {
            let (outcome, backedUp) = await Task.detached(priority: .userInitiated) {
                (undo.undo(plan, root: root, trash: { _ = try trash.move($0) }), backup.map(SyncBackupRestore.files(in:)) ?? [])
            }.value
            syncUndoHolds.remove(id)
            appLog.info(.transfer, "Folder sync: the last run was undone on this Mac",
                        detail: "trashed: \(outcome.trashed), kept: \(outcome.kept), failed: \(outcome.failed)")
            if outcome.failed > 0 {
                showToast(settings.t(.toastTrashFailed, outcome.failed), systemImage: "exclamationmark.triangle")
            } else {
                showToast(settings.t(.syncUndoDone, outcome.trashed), systemImage: "trash")
            }
            if let backup, !backedUp.isEmpty { offerSyncBackupPutBack(id, undo: undo, backup: backup, files: backedUp) }
        }
    }

    /// Madde 488: çalışmanın yedeğindeki dosyaların yerlerine geri yüklenmesi sorulur.
    private func offerSyncBackupPutBack(_ id: UUID, undo: SyncRunUndo, backup: URL, files: [String]) {
        alert = AlertItem(title: settings.t(.syncUndoPutBackTitle), message: settings.t(.syncUndoPutBackMessage, files.count),
                          actionTitle: settings.t(.syncUndoPutBackButton),
                          action: { [weak self] in self?.putBackSyncRunBackup(id, undo: undo, backup: backup, files: files) })
    }

    /// Onaydan sonra: çiftin klasörü yerindeyse ve çift çalışmıyorsa dosyalar ana iş parçacığının dışında geri yüklenir.
    func putBackSyncRunBackup(_ id: UUID, undo: SyncRunUndo, backup: URL, files: [String]) {
        guard let pair = syncPair(id), !isSyncPairBusy(id) else { return }
        // Takılı olmayan diskin ya da taşınmış klasörün yolu başlangıç diskinde oluşturulmaz (madde 67, 454).
        var isDirectory: ObjCBool = false
        if case .missing = syncDiskState(pair) {
            alert = AlertItem(title: settings.t(.errorTitle), message: settings.t(.syncBackupsFolderMissing))
            return
        }
        guard FileManager.default.fileExists(atPath: pair.localPath, isDirectory: &isDirectory), isDirectory.boolValue else {
            alert = AlertItem(title: settings.t(.errorTitle), message: settings.t(.syncBackupsFolderMissing))
            return
        }
        updatePair(id) { if $0.lastRunUndo == undo { $0.lastRunUndo = nil } }
        syncUndoHolds.insert(id)
        let root = pair.localURL
        let window = undo.window()
        let trash = DetachedTrash(move: trashItem)
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                SyncBackupRestore.putBack(files, from: backup, root: root, window: window, trash: trash.move)
            }.value
            syncUndoHolds.remove(id)
            appLog.info(.transfer, "Folder sync: files the last run replaced were put back from its backup",
                        detail: "restored: \(outcome.restored), kept: \(outcome.kept), failed: \(outcome.failed)")
            if outcome.failed > 0 {
                showToast(settings.t(.syncUndoPutBackFailed, outcome.failed), systemImage: "exclamationmark.triangle")
            } else {
                showToast(settings.t(.syncUndoPutBackDone, outcome.restored), systemImage: "arrow.uturn.backward")
            }
        }
    }
}
