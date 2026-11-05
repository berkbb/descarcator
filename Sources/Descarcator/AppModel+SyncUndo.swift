// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Madde 455: Son Çalışmayı Geri Al. Çiftin son başarılı çalışmasının Mac'te oluşturduğu öğeler, sayıları gösterilip
/// onaylanınca Çöp Sepeti'ne taşınır (Copiator 1.1.0 `RunUndo` fikri; bkz. `SyncRunUndo`). Sunucu tarafına ve çalışmanın
/// değiştirdiği dosyalara dokunulmaz; geri alma bir kez sunulur.
extension AppModel {
    /// Yalnızca son çalışma başarılıysa, aralığı ve oluşturduğu öğeler biliniyorsa ve çiftin çalışması yoksa.
    func canUndoLastSyncRun(_ pair: SyncPair) -> Bool {
        pair.lastRunUndo != nil && activeSyncRun(pair.id) == nil
    }

    func requestUndoLastSyncRun(_ id: UUID) {
        guard let pair = syncPair(id), let undo = pair.lastRunUndo, canUndoLastSyncRun(pair) else { return }
        let plan = undo.plan(root: pair.localURL)
        guard plan.count > 0 else {
            showToast(settings.t(.syncUndoNothing), systemImage: "arrow.uturn.backward")
            return
        }
        let message = pair.mode == .twoWay ? settings.t(.syncUndoMessageTwoWay, plan.count) : settings.t(.syncUndoMessageDownload, plan.count)
        alert = AlertItem(title: settings.t(.syncUndoTitle), message: message, actionTitle: settings.t(.syncTrashButton),
                          action: { [weak self] in self?.undoLastSyncRun(id, undo: undo, plan: plan) }, isDestructive: true)
    }

    /// Onaydan sonra: çift hâlâ aynı son çalışmayı gösteriyorsa ve çalışmıyorsa her öğe yeniden denetlenip taşınır.
    func undoLastSyncRun(_ id: UUID, undo: SyncRunUndo, plan: SyncRunUndo.Plan) {
        guard let pair = syncPair(id), pair.lastRunUndo == undo, activeSyncRun(id) == nil else { return }
        let outcome = undo.undo(plan, root: pair.localURL, trash: moveToTrash)
        updatePair(id) { $0.lastRunUndo = nil }
        appLog.info(.transfer, "Folder sync: the last run was undone on this Mac",
                    detail: "trashed: \(outcome.trashed), kept: \(outcome.kept), failed: \(outcome.failed)")
        if outcome.failed > 0 {
            showToast(settings.t(.toastTrashFailed, outcome.failed), systemImage: "exclamationmark.triangle")
        } else {
            showToast(settings.t(.syncUndoDone, outcome.trashed), systemImage: "trash")
        }
    }
}
