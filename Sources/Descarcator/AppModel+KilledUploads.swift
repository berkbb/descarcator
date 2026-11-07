// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Madde 410: rclone düz (eşitleme dışı) bir dosya yüklemesinin ortasında öldü. rclone v1.75.2 sunucuya
/// `<ad>.<8 onaltılık>.partial` yazar; öldürülünce bu dosya kalır (yerel `rclone serve sftp` ile ölçüldü). Kayıt işaretlenir;
/// yükleme sonra bitince hedef klasör bir kez listelenir ve yalnızca yüklemenin kendi yarım dosyaları balonla ve satırın
/// notuyla bildirilir. Hiçbir şey kendiliğinden silinmez: kaldırma, tarayıcının Sil'i gibi kalıcı olduğunu söyleyen bir
/// onaydan sonra ve yalnızca dosyaları bu Mac'te durmayan bağlantıda sunulur.
extension AppModel {
    /// rclone öldüğünde süren düz tek dosya yüklemeleri (motor beklenmedik biçimde kapandı ya da açılışta önceki oturumdan
    /// süren kayıtlar; `noteKilledRcloneRuns`).
    func noteKilledUploads(_ ids: [TransferID]) {
        var marked = 0
        for id in ids {
            guard let record = records[id], record.direction == .upload, let spec = record.rclone, spec.sync == nil,
                  !spec.isDirectory, spec.dstRemote?.isEmpty == false else { continue }
            records[id]?.rclone?.killed = true
            marked += 1
        }
        guard marked > 0 else { return }
        recordsDirty = true
        appLog.warning(.transfer, "rclone was killed during \(marked) upload(s); their server folders are checked once for rclone's .partial files after they finish")
    }

    /// Öldürülen yükleme bitti: hedef klasörün tek bir `operations/list`'i (yalnızca o klasör). Bayrak listeden önce kalkar
    /// (bir kez bakılır). - Returns: Bulunan yarım dosyalar (yoksa ya da liste okunamadıysa boş).
    @discardableResult
    func checkKilledUploadPartials(_ id: TransferID) async -> [String] {
        guard let spec = records[id]?.rclone, spec.killed == true, let place = Self.uploadFolder(spec) else { return [] }
        records[id]?.rclone?.killed = nil
        recordsDirty = true
        let remote = remotes.first { $0.name == place.remote } ?? RemoteConnection(name: place.remote, type: "")
        guard let client = await rclone.client else { return [] }
        let entries: [RemoteEntry]
        do {
            entries = try await client.list(remote, path: place.folder)
        } catch {
            appLog.warning(.transfer, "Could not list the server folder of a finished upload that rclone was killed during",
                           detail: settings.engineError(error))
            return []
        }
        let found = RclonePartials.uploadLeftovers(of: place.name, in: entries)
        guard !found.isEmpty, records[id] != nil else { return [] }
        records[id]?.rclone?.serverPartials = found
        recordsDirty = true
        rebuildTransfers()
        appLog.warning(.transfer, "\(found.count) rclone .partial file(s) of a killed upload stay on the server; nothing was deleted")
        showToast(settings.t(.toastServerPartialsLeft, OpenSafety.visibleName(place.name), found.count), systemImage: "exclamationmark.triangle")
        return found
    }

    /// Kaldırma yalnızca dosyaları bu Mac'te durmayan bağlantıda sunulur (Mac'teki veri kalıcı olarak silinmez).
    func canRemoveServerPartials(_ transfer: Transfer) -> Bool {
        guard transfer.serverPartials > 0, let spec = records[transfer.id]?.rclone, let place = Self.uploadFolder(spec) else { return false }
        return !remoteIsOnThisMac(place.remote)
    }

    /// Tarayıcının Sil'iyle aynı onay: bağlantının adıyla, kalıcı olduğunu söyler ve adları gösterir.
    func requestRemoveServerPartials(_ id: TransferID) {
        guard let transfer = transfers.first(where: { $0.id == id }) ?? records[id]?.transfer, canRemoveServerPartials(transfer),
              let spec = records[id]?.rclone, let names = spec.serverPartials, let place = Self.uploadFolder(spec) else { return }
        alert = AlertItem(
            title: settings.t(.deleteRemoteTitle, names.count),
            message: settings.t(.deleteRemoteMessage, OpenSafety.visibleName(place.remote)) + "\n"
                + names.prefix(5).map(OpenSafety.visibleName).joined(separator: "\n"),
            actionTitle: settings.t(.deleteRemoteButton),
            action: { [weak self] in
                Task { await self?.removeServerPartials(id, names: names) }
            },
            isDestructive: true
        )
    }

    /// Onaydan sonra klasör yeniden listelenir: yalnızca onaylanan ve hâlâ yüklemenin yarım dosyası sayılan dosyalar silinir.
    func removeServerPartials(_ id: TransferID, names: [String]) async {
        guard let spec = records[id]?.rclone, let place = Self.uploadFolder(spec), !remoteIsOnThisMac(place.remote),
              let client = await rclone.client else { return }
        let remote = remotes.first { $0.name == place.remote } ?? RemoteConnection(name: place.remote, type: "")
        var failures: [String] = []
        do {
            let current = Set(RclonePartials.uploadLeftovers(of: place.name, in: try await client.list(remote, path: place.folder)))
            for name in names where current.contains(name) {
                do {
                    try await client.deleteFile(remote, path: RemotePath.join(place.folder, name))
                } catch {
                    failures.append(settings.engineError(error))
                }
            }
            let remaining = RclonePartials.uploadLeftovers(of: place.name, in: try await client.list(remote, path: place.folder))
            records[id]?.rclone?.serverPartials = remaining.isEmpty ? nil : remaining
        } catch {
            failures.append(settings.engineError(error))
        }
        recordsDirty = true
        rebuildTransfers()
        for session in browserSessions where session.browser?.remote.name == place.remote { await reloadBrowser(in: session) }
        if let first = failures.first { alert = AlertItem(title: settings.t(.errorTitle), message: first) }
    }

    /// Düz tek dosya yüklemesinin bağlantısı, klasörü ve sunucudaki adı (`RcloneSpec.upload`: `ad:klasör` + ad).
    static func uploadFolder(_ spec: RcloneSpec) -> (remote: String, folder: String, name: String)? {
        guard spec.sync == nil, !spec.isDirectory, let name = spec.dstRemote, !name.isEmpty, !name.contains("/"),
              let colon = spec.dstFs.firstIndex(of: ":"), colon > spec.dstFs.startIndex else { return nil }
        return (String(spec.dstFs[..<colon]), RemotePath.normalized(String(spec.dstFs[spec.dstFs.index(after: colon)...])), name)
    }
}
