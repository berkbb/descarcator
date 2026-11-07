// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Madde 410: rclone düz (eşitleme dışı) bir dosya ya da klasör yüklemesinin ortasında öldü. rclone v1.75.2 sunucuya
/// `<ad>.<8 onaltılık>.partial` yazar; öldürülünce bu dosya kalır (yerel `rclone serve sftp` ile ölçüldü; klasör
/// yüklemesinde aktarılan her dosyanınki kendi klasöründe). Kayıt işaretlenir; yükleme sonra bitince (ya da bitmeden
/// kaldırılınca) hedef klasör bir kez listelenir (klasör yüklemesinde bir kez, özyinelemeli) ve yalnızca yüklemenin kendi
/// yarım dosyaları balonla ve satırın notuyla bildirilir. Hiçbir şey kendiliğinden silinmez: kaldırma, tarayıcının Sil'i
/// gibi kalıcı olduğunu söyleyen bir onaydan sonra ve yalnızca dosyaları bu Mac'te durmayan bağlantıda sunulur.
extension AppModel {
    /// Öldürülen yüklemenin yarım dosyalarının arandığı yer.
    struct KilledUploadPlace: Equatable, Sendable {
        var remote: String
        /// Listelenen sunucu klasörü: dosyanın klasörü ya da yüklenen klasörün kendisi.
        var folder: String
        /// Yüklenen dosyanın ya da klasörün sunucudaki adı.
        var name: String
        /// Klasör yüklemesi: yerel kaynak klasörü (gönderilen dosyalar onun ağacıdır); yarım dosya yolları `folder`'a göre.
        var source: String?
        /// Klasör yüklemesinin bağ seçeneği ve benzer adları: gönderilenler rclone'un sunucuya yazdığı yollarla okunur
        /// (`UploadTree`; izlenen bağların dosyaları, kodlanmış adlar).
        var links: SymlinkMode = .skip
        var portableNames = false

        var isDirectory: Bool { source != nil }
    }

    /// rclone öldüğünde süren düz yüklemeler, tek dosya ya da klasör (motor beklenmedik biçimde kapandı ya da açılışta
    /// önceki oturumdan süren kayıtlar; `noteKilledRcloneRuns`).
    func noteKilledUploads(_ ids: [TransferID]) {
        var marked = 0
        for id in ids {
            guard let record = records[id], record.direction == .upload, let spec = record.rclone, Self.uploadPlace(spec) != nil else { continue }
            records[id]?.rclone?.killed = true
            marked += 1
        }
        guard marked > 0 else { return }
        recordsDirty = true
        appLog.warning(.transfer, "rclone was killed during \(marked) upload(s); their server folders are checked once for rclone's .partial files after they finish")
    }

    /// Öldürülen yükleme bitti: hedef klasörün tek bir `operations/list`'i (dosyada yalnızca o klasör, klasör yüklemesinde
    /// özyinelemeli). Bayrak listeden önce kalkar (bir kez bakılır). - Returns: Bulunan yarım dosyalar (yoksa ya da liste
    /// okunamadıysa boş).
    @discardableResult
    func checkKilledUploadPartials(_ id: TransferID) async -> [String] {
        guard let spec = records[id]?.rclone, spec.killed == true, let place = Self.uploadPlace(spec) else { return [] }
        records[id]?.rclone?.killed = nil
        recordsDirty = true
        guard let found = await findUploadPartials(place), !found.isEmpty, records[id] != nil else { return [] }
        records[id]?.rclone?.serverPartials = found
        recordsDirty = true
        rebuildTransfers()
        reportServerPartials(place, count: found.count)
        return found
    }

    /// Bitmeden kaldırılan, rclone'un öldüğü yüklemenin yeri (kayıt kaldırılmadan önce okunur).
    func killedUploadPlaceOnRemoval(_ id: TransferID) -> KilledUploadPlace? {
        guard let record = records[id], record.direction == .upload, record.status != .completed, let spec = record.rclone,
              spec.killed == true else { return nil }
        return Self.uploadPlace(spec)
    }

    /// Kaldırılan yüklemenin aynı tek bakışı: bulunan yarım dosyalar bildirilir ve kaldırılmaları tarayıcının Sil onayıyla
    /// sunulur (kayıt artık yoktur; satırın menüsü kalmaz). - Returns: Bulunanlar.
    @discardableResult
    func checkRemovedKilledUpload(_ place: KilledUploadPlace) async -> [String] {
        guard let found = await findUploadPartials(place), !found.isEmpty else { return [] }
        reportServerPartials(place, count: found.count)
        if !remoteIsOnThisMac(place.remote) { offerServerPartialsRemoval(place, names: found, id: nil) }
        return found
    }

    /// Kaldırma yalnızca dosyaları bu Mac'te durmayan bağlantıda sunulur (Mac'teki veri kalıcı olarak silinmez).
    func canRemoveServerPartials(_ transfer: Transfer) -> Bool {
        guard transfer.serverPartials > 0, let spec = records[transfer.id]?.rclone, let place = Self.uploadPlace(spec) else { return false }
        return !remoteIsOnThisMac(place.remote)
    }

    /// Tarayıcının Sil'iyle aynı onay: bağlantının adıyla, kalıcı olduğunu söyler ve adları gösterir.
    func requestRemoveServerPartials(_ id: TransferID) {
        guard let transfer = transfers.first(where: { $0.id == id }) ?? records[id]?.transfer, canRemoveServerPartials(transfer),
              let spec = records[id]?.rclone, let names = spec.serverPartials, let place = Self.uploadPlace(spec) else { return }
        offerServerPartialsRemoval(place, names: names, id: id)
    }

    /// Onaydan sonra klasör yeniden listelenir: yalnızca onaylanan ve hâlâ yüklemenin yarım dosyası sayılan dosyalar silinir.
    func removeServerPartials(_ id: TransferID, names: [String]) async {
        guard let spec = records[id]?.rclone, let place = Self.uploadPlace(spec) else { return }
        await removeServerPartials(at: place, names: names, id: id)
    }

    /// Düz yüklemenin bağlantısı, listelenen klasörü ve sunucudaki adı. Tek dosya: `ad:klasör` + ad (`RcloneSpec.upload`);
    /// klasör: `ad:klasör/ad`, yerel kaynağıyla.
    static func uploadPlace(_ spec: RcloneSpec) -> KilledUploadPlace? {
        guard spec.sync == nil, let colon = spec.dstFs.firstIndex(of: ":"), colon > spec.dstFs.startIndex else { return nil }
        let remote = String(spec.dstFs[..<colon])
        let path = RemotePath.normalized(String(spec.dstFs[spec.dstFs.index(after: colon)...]))
        if spec.isDirectory {
            guard spec.dstRemote == nil, spec.srcRemote == nil, !path.isEmpty, spec.srcFs.hasPrefix("/") else { return nil }
            return KilledUploadPlace(remote: remote, folder: path, name: RemotePath.lastComponent(path), source: spec.srcFs,
                                     links: spec.symlinks ?? .skip, portableNames: spec.portableNames == true)
        }
        guard let name = spec.dstRemote, !name.isEmpty, !name.contains("/") else { return nil }
        return KilledUploadPlace(remote: remote, folder: path, name: name, source: nil)
    }

    // MARK: Yardımcılar

    /// Tek liste (klasör yüklemesinde özyinelemeli) ve yüklemenin kendi yarım dosyaları; klasörde gönderilen dosyalar yerel
    /// kaynak ağacından bir kez, sunucudaki yollarıyla okunur (`UploadTree.sentPaths`). - Returns: nil: liste okunamadı.
    private func findUploadPartials(_ place: KilledUploadPlace) async -> [String]? {
        guard let client = await rclone.client else { return nil }
        let remote = remotes.first { $0.name == place.remote } ?? RemoteConnection(name: place.remote, type: "")
        do {
            guard let source = place.source else {
                return RclonePartials.uploadLeftovers(of: place.name, in: try await client.list(remote, path: place.folder))
            }
            let links = place.links
            let portable = place.portableNames
            let sent = await Task.detached(priority: .utility) {
                UploadTree.sentPaths(under: source, links: links, portableNames: portable)
            }.value
            guard !sent.isEmpty else { return [] }
            return RclonePartials.folderUploadLeftovers(sent: sent, root: place.folder,
                                                        in: try await client.listRecursively(remote, path: place.folder))
        } catch {
            appLog.warning(.transfer, "Could not list the server folder of an upload that rclone was killed during",
                           detail: settings.engineError(error))
            return nil
        }
    }

    private func reportServerPartials(_ place: KilledUploadPlace, count: Int) {
        appLog.warning(.transfer, "\(count) rclone .partial file(s) of a killed upload stay on the server; nothing was deleted")
        showToast(settings.t(place.isDirectory ? .toastServerPartialsLeftInFolder : .toastServerPartialsLeft,
                             OpenSafety.visibleName(place.name), count), systemImage: "exclamationmark.triangle")
    }

    private func offerServerPartialsRemoval(_ place: KilledUploadPlace, names: [String], id: TransferID?) {
        alert = AlertItem(
            title: settings.t(.deleteRemoteTitle, names.count),
            message: settings.t(.deleteRemoteMessage, OpenSafety.visibleName(place.remote)) + "\n"
                + names.prefix(5).map(OpenSafety.visibleName).joined(separator: "\n"),
            actionTitle: settings.t(.deleteRemoteButton),
            action: { [weak self] in
                Task { await self?.removeServerPartials(at: place, names: names, id: id) }
            },
            isDestructive: true
        )
    }

    /// Yeniden liste: onaylanan adlardan yalnızca hâlâ yüklemenin yarım dosyası sayılanlar silinir; kayıt varsa kalanlar
    /// ona yazılır.
    private func removeServerPartials(at place: KilledUploadPlace, names: [String], id: TransferID?) async {
        guard !remoteIsOnThisMac(place.remote), let client = await rclone.client else { return }
        let remote = remotes.first { $0.name == place.remote } ?? RemoteConnection(name: place.remote, type: "")
        // Klasörde onaylanan yollar kendi dosyalarını adlandırır (yerel ağaç yeniden okunmaz).
        let confirmed = Set(names.compactMap(RclonePartials.basePath(of:)))
        func current() async throws -> [String] {
            place.isDirectory
                ? RclonePartials.folderUploadLeftovers(sent: confirmed, root: place.folder, in: try await client.listRecursively(remote, path: place.folder))
                : RclonePartials.uploadLeftovers(of: place.name, in: try await client.list(remote, path: place.folder))
        }
        var failures: [String] = []
        do {
            let present = Set(try await current())
            for name in names where present.contains(name) {
                do {
                    try await client.deleteFile(remote, path: RemotePath.join(place.folder, name))
                } catch {
                    failures.append(settings.engineError(error))
                }
            }
            let remaining = try await current()
            if let id, records[id] != nil { records[id]?.rclone?.serverPartials = remaining.isEmpty ? nil : remaining }
        } catch {
            failures.append(settings.engineError(error))
        }
        if id != nil {
            recordsDirty = true
            rebuildTransfers()
        }
        for session in browserSessions where session.browser?.remote.name == place.remote { await reloadBrowser(in: session) }
        if let first = failures.first { alert = AlertItem(title: settings.t(.errorTitle), message: first) }
    }
}
