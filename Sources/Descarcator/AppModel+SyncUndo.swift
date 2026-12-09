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

/// Madde 501: Son Çalışmayı Sunucuda Geri Al. Yükleme ve iki yönlü çalışmanın sunucuda yaptığı, yalnızca rclone'un sunucu
/// tarafı taşımalarıyla geri alınır (`SyncServerUndo`): yazdığı dosyalar çiftin sunucudaki yedek klasöründe yeni, tarihli bir
/// klasöre, değiştirdiği ya da kaldırdığı dosyalar çalışmanın yedeğinden yerlerine. Neyin nereye taşınacağı sayılarıyla
/// onaydan önce gösterilir; hiçbir şey silinmez, taşınamayan dosya yerinde kalır ve sayılır. Bir kez sunulur. Çalışmanın
/// oluşturduğu ve yalnızca onun yüklemelerini tutan klasörler de kenara konur; taşınamayan boş klasör kalır ve sayılır.
extension AppModel {
    func canUndoLastSyncRunOnServer(_ pair: SyncPair) -> Bool {
        pair.lastRunServerUndo != nil && !isSyncPairBusy(pair.id)
    }

    private func syncConnection(_ pair: SyncPair) -> RemoteConnection {
        remotes.first { $0.name == pair.remote } ?? RemoteConnection(name: pair.remote, type: "")
    }

    /// Çalışmanın sunucudaki yedek klasöründeki dosyalar (bir `stat` ve bir özyinelemeli `operations/list`) ve plan.
    func serverUndoPlan(_ pair: SyncPair, _ undo: SyncServerUndo) async throws -> SyncServerUndo.Plan {
        // Kum havuzu için süren bir yeniden başlatma beklenir (motor birkaç saniyede yeniden açılır; yoksa "durdu" denirdi).
        for _ in 0..<300 where sandboxRestarts.contains(.rclone) { try? await Task.sleep(for: .milliseconds(100)) }
        guard let client = await rclone.client else { throw RPCError.engine(settings.t(.engineStopped, "rclone")) }
        guard let folder = undo.backupFolder(remotePath: pair.remotePath),
              try await client.stat(syncConnection(pair), path: folder)?.isDirectory == true else { return undo.plan(backupFiles: []) }
        let files = try await client.listRecursively(syncConnection(pair), path: folder).compactMap { entry -> String? in
            let path = RemotePath.normalized(entry.path)
            guard !entry.isDirectory, path.hasPrefix(folder + "/") else { return nil }
            return String(path.dropFirst(folder.count + 1))
        }
        return undo.plan(backupFiles: files)
    }

    func requestUndoLastSyncRunOnServer(_ id: UUID) {
        guard let pair = syncPair(id), let undo = pair.lastRunServerUndo, canUndoLastSyncRunOnServer(pair) else { return }
        Task { [weak self] in
            guard let self else { return }
            let plan: SyncServerUndo.Plan
            do {
                plan = try await serverUndoPlan(pair, undo)
            } catch {
                alert = AlertItem(title: settings.t(.errorTitle), message: settings.t(.syncUndoServerUnreadable))
                return
            }
            guard let pair = syncPair(id), pair.lastRunServerUndo == undo else { return }
            guard !plan.isEmpty else {
                showToast(settings.t(.syncUndoServerNothing), systemImage: "arrow.uturn.backward")
                return
            }
            let setAside = SyncServerUndo.setAsideFolder(remotePath: pair.remotePath, date: clock())
            let from = pair.remote + ":" + (undo.backupFolder(remotePath: pair.remotePath) ?? "")
            let into = pair.remote + ":" + setAside
            // İki yönlü çalışmanın yüklemeleri biriken liste tamsa kayıtlıdır (madde 501): yoksa yalnızca yedekten geri taşıma.
            let message = pair.mode != .twoWay ? settings.t(.syncUndoServerMessageUpload, plan.setAside.count, into, plan.restore.count, from)
                : undo.uploaded == nil ? settings.t(.syncUndoServerMessageTwoWay, plan.restore.count, from, into)
                : settings.t(.syncUndoServerMessageTwoWayUploads, plan.setAside.count, into, plan.restore.count, from)
            alert = AlertItem(title: settings.t(.syncUndoServerTitle), message: message, actionTitle: settings.t(.syncUndoServerButton),
                              action: { [weak self] in self?.undoLastSyncRunOnServer(id, undo: undo, plan: plan, setAside: setAside) })
        }
    }

    /// Onaydan sonra: çift hâlâ aynı son çalışmayı gösteriyorsa ve çalışmıyorsa her dosya yeniden denetlenip taşınır.
    func undoLastSyncRunOnServer(_ id: UUID, undo: SyncServerUndo, plan: SyncServerUndo.Plan, setAside: String) {
        guard let pair = syncPair(id), pair.lastRunServerUndo == undo, !isSyncPairBusy(id) else { return }
        updatePair(id) { $0.lastRunServerUndo = nil }
        syncUndoHolds.insert(id)
        let remote = syncConnection(pair)
        Task {
            guard let client = await rclone.client else {
                syncUndoHolds.remove(id)
                alert = AlertItem(title: settings.t(.errorTitle), message: settings.t(.engineStopped, "rclone"))
                return
            }
            let outcome = await undo.undo(plan, remotePath: pair.remotePath, setAside: setAside,
                                          mover: RcloneServerMover(client: client, remote: remote))
            syncUndoHolds.remove(id)
            appLog.info(.transfer, "Folder sync: the last run was undone on the server",
                        detail: "set aside: \(outcome.setAside), restored: \(outcome.restored), kept: \(outcome.kept), failed: \(outcome.failed), "
                            + "folders set aside: \(outcome.foldersSetAside), folders kept: \(outcome.foldersKept)")
            if outcome.failed > 0 {
                showToast(settings.t(.syncUndoServerFailed, outcome.failed), systemImage: "exclamationmark.triangle")
            } else if outcome.foldersSetAside + outcome.foldersKept > 0 {
                // Çalışmanın oluşturduğu klasörler kenara kondu ya da (taşınamadıysa) boş olarak yerlerinde kaldı.
                showToast(settings.t(.syncUndoServerDoneFolders, outcome.setAside, outcome.restored, outcome.kept, outcome.foldersSetAside,
                                     outcome.foldersKept), systemImage: "arrow.uturn.backward")
            } else {
                showToast(settings.t(.syncUndoServerDone, outcome.setAside, outcome.restored, outcome.kept), systemImage: "arrow.uturn.backward")
            }
        }
    }
}
