// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Doğrulanan yüklemenin kaynağı Çöp Sepeti'ne (madde 114)

/// "Yüklenen dosyaları doğrulanınca Çöp Sepeti'ne taşı" (varsayılan kapalı, açılırken onaylanır; Copiator
/// `SourceTrash.moveVerified`). Yalnızca ayar açıkken başlatılan dosya ve klasör yüklemelerinde (sembolik bağlar,
/// eşitleme ve düzenleme oturumları değil) ve yalnızca sunucudaki kopyanın özeti Mac'teki dosyanınkiyle aynı çıkınca
/// (`verifyFile`): boyut karşılaştırması yetmez, özet bildirmeyen sunucuda (FTP) dosya yerinde kalır ve bu söylenir.
/// Dosya doğrulama sürerken değiştiyse (boyut, değişiklik zamanı, inode) taşınmaz. Klasörde (2026-11-07) yükleme
/// başlarken ağaç izi alınır (`UploadTreeSnapshot`); `operations/check` izdeki her dosyayı sunucuda özetiyle aynı bulmalı,
/// sunucu her dosyanın o türden boş olmayan özetini bildirmeli (madde 528, `RcloneClient.uploadedHashes`), taşımadan hemen önce alınan iz ilkiyle aynı olmalı ve klasörde sembolik bağ, özel dosya, korunan ya da iCloud'da
/// bekleyen öğe olmamalıdır; ev klasörü, kökteki klasörler ve birim kökleri hiç taşınmaz (`UploadFolderTrash.decision`).
/// Hiçbir şey silinmez: yalnızca Çöp Sepeti, tek öğe olarak (`trashRecording`: balonun Geri Al'ı ve Aktarım Geçmişi'nin
/// Geri Koy'u; testler kendi klasörlerini verir).
extension AppModel {
    /// Sembolik bağ olmayan sıradan dosya (bağı izlemeden).
    static func isRegularFile(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeRegular
    }

    /// Dosyanın doğrulama öncesi ve sonrası karşılaştırılan izi.
    struct SourceStamp: Equatable {
        let size: Int64
        let modified: Date
        let inode: UInt64
    }

    static func sourceStamp(_ url: URL) -> SourceStamp? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.int64Value, let modified = attributes[.modificationDate] as? Date,
              let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value else { return nil }
        return SourceStamp(size: size, modified: modified, inode: inode)
    }

    /// Bitişte (`complete`): yükleme bir kez doğrulanır; kayıt çağıranındır.
    func startUploadTrashIfVerified(_ record: inout TransferRecord) {
        guard record.direction == .upload, record.trashSourceAfterUpload == true, record.rclone != nil, record.rclone?.sync == nil,
              record.verification == nil, verificationTasks[record.id] == nil else { return }
        record.verificationAttempts += 1
        record.verification = .running
        let id = record.id
        verificationTasks[id] = Task { [weak self] in await self?.verifyUploadAndTrash(id) }
    }

    private func verifyUploadAndTrash(_ id: TransferID) async {
        defer { verificationTasks[id] = nil }
        guard let record = records[id], let spec = record.rclone, let path = record.localPath else { return }
        guard !spec.isDirectory else {
            await verifyFolderUploadAndTrash(id, spec: spec, source: URL(fileURLWithPath: path))
            return
        }
        guard let name = spec.dstRemote else { return }
        let source = URL(fileURLWithPath: path)
        let before = Self.sourceStamp(source)
        let result: TransferVerification
        do {
            guard before != nil else { throw CocoaError(.fileNoSuchFile) }
            guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
            // Sunucudaki klasör "ad:klasör" ya da kök "ad:"; dosya onun içindedir.
            let folder = spec.dstFs.hasSuffix(":") || spec.dstFs.hasSuffix("/") ? spec.dstFs : spec.dstFs + "/"
            result = try await client.verifyFile(sourceFs: folder, path: name, local: source)
        } catch is CancellationError {
            return
        } catch {
            result = .failed(settings.engineError(error))
        }
        guard records[id] != nil else { return }
        records[id]?.trashSourceAfterUpload = nil
        records[id]?.verification = result
        let shown = OpenSafety.visibleName(source.lastPathComponent)
        // Özet aynı ve dosya doğrulama sürerken değişmedi (değiştiyse doğrulanan içerik bu değildir): yalnızca Çöp Sepeti.
        if case .checksumMatched = result, let before, Self.sourceStamp(source) == before {
            trashVerifiedUpload(source, id: id, shown: shown, kind: "file")
        } else {
            showToast(settings.t(.toastUploadKept, shown), systemImage: "exclamationmark.shield")
        }
        finishUploadTrash()
    }

    private func finishUploadTrash() {
        recordsDirty = true
        rebuildTransfers(live: Dictionary(uniqueKeysWithValues: transfers.map { ($0.id, $0) }))
        saveRecords(force: true)
    }

    /// Doğrulanan kaynak tek öğe olarak Çöp Sepeti'ne: düştüğü yer balonun Geri Al'ına ve yüklemenin geçmiş kaydına
    /// (Geri Koy) yazılır. Günlüğe ad ya da yol yazılmaz.
    private func trashVerifiedUpload(_ source: URL, id: TransferID, shown: String, kind: String) {
        do {
            let items = try trashRecording(source)
            appLog.info(.transfer, "An uploaded \(kind) matched the server's checksums and was moved to the Trash",
                        detail: "id: \(id.description)")
            if !items.isEmpty, settings.keepTransferHistory, let record = records[id],
               let index = TransferHistory.runIndex(of: id, startedAt: record.addedAt, in: transferHistory) {
                transferHistory[index].trashedItems = Self.joined(transferHistory[index].trashedItems, items)
                historyDirty = true
                saveHistory(force: true)
            }
            showToast(settings.t(.toastUploadTrashed, shown), systemImage: "trash", putBack: items)
        } catch {
            showToast(settings.t(.toastTrashFailed, 1), systemImage: "exclamationmark.triangle")
        }
    }

    // MARK: Klasör yüklemesi

    /// Klasör yüklemesi başlarken ağaç izi arka planda alınır; doğrulama onu bekler. Kum havuzu kapalıyken de kişisel veri
    /// kurallarının hepsiyle: korunan öğe tutan klasör taşınmaz.
    func recordUploadTree(_ folder: URL, for id: TransferID) {
        // Kaldırılan yüklemelerin izleri bırakılır.
        uploadTreeSnapshots = uploadTreeSnapshots.filter { records[$0.key] != nil }
        let links = personalDataLinks()
        let homes = [sandboxHome, FileManager.default.homeDirectoryForCurrentUser]
        uploadTreeSnapshots[id] = Task.detached { UploadTreeSnapshot.take(folder, links: links, homes: homes) }
    }

    private func verifyFolderUploadAndTrash(_ id: TransferID, spec: RcloneSpec, source: URL) async {
        let before = await uploadTreeSnapshots.removeValue(forKey: id)?.value
        var check: RcloneCheckResult?
        var serverHashes: [String: String]?
        var result: TransferVerification
        do {
            guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
            let found = UploadFolderTrash.relevant(try await client.checkUploadedFolder(local: source, destination: spec.dstFs))
            check = found
            result = found.verification
            // Madde 528: denetim boş sunucu özetini "aynı" sayar; klasör başka bir nedenle kalmıyorsa her dosyanın sunucuda
            // özeti olduğu tek bir listeyle denetlenir. Özet eksikse satır tek dosyadaki gibi yalnızca boyutların
            // tuttuğunu söyler; liste alınamazsa hatayı.
            if let before, UploadFolderTrash.refusal(before: before, check: found) == nil, let type = found.hashType {
                let hashes = try await client.uploadedHashes(destination: spec.dstFs, type: type)
                serverHashes = hashes
                if UploadFolderTrash.unhashedCount(before, serverHashes: hashes) > 0 { result = .sizesMatched }
            }
        } catch is CancellationError {
            return
        } catch {
            result = .failed(settings.engineError(error))
        }
        // Taşımadan hemen önce ikinci iz: ilkinden bu yana bir şey değiştiyse ya da eklendiyse taşınmaz.
        let links = personalDataLinks()
        let homes = [sandboxHome, FileManager.default.homeDirectoryForCurrentUser]
        let after = await Task.detached { UploadTreeSnapshot.take(source, links: links, homes: homes) }.value
        guard records[id] != nil else { return }
        records[id]?.trashSourceAfterUpload = nil
        records[id]?.verification = result
        let shown = OpenSafety.visibleName(source.lastPathComponent)
        switch UploadFolderTrash.decision(before: before, after: after, check: check, serverHashes: serverHashes) {
        case .trash:
            trashVerifiedUpload(source, id: id, shown: shown, kind: "folder")
        case .keep(let reason):
            appLog.info(.transfer, "An uploaded folder stays in place (\(Self.logCode(reason)))", detail: "id: \(id.description)")
            showToast(keptMessage(reason, shown: shown), systemImage: "exclamationmark.shield")
        }
        finishUploadTrash()
    }

    /// Klasörün neden yerinde kaldığı (iç yol da görüntülenmeden önce `OpenSafety.visibleName`).
    func keptMessage(_ reason: UploadFolderTrash.Reason, shown: String) -> String {
        let inner = { (path: String) in OpenSafety.visibleName(path) }
        switch reason {
        case .problem(.symbolicLink(let path)): return settings.t(.toastUploadKeptLink, shown, inner(path))
        case .problem(.specialFile(let path)): return settings.t(.toastUploadKeptSpecial, shown, inner(path))
        case .problem(.protectedItem(let path)): return settings.t(.toastUploadKeptProtected, shown, inner(path))
        case .problem(.iCloudItem(let path)): return settings.t(.toastUploadKeptICloud, shown, inner(path))
        case .problem(.location): return settings.t(.toastUploadKeptLocation, shown)
        case .problem(.incomplete), .notRecorded: return settings.t(.toastUploadKeptUnrecorded, shown)
        case .changed: return settings.t(.toastUploadKeptChanged, shown)
        case .missing(let count): return settings.t(.toastUploadKeptMissing, shown, count)
        case .unverified: return settings.t(.toastUploadKept, shown)
        }
    }

    /// Günlük için yolsuz neden.
    static func logCode(_ reason: UploadFolderTrash.Reason) -> String {
        switch reason {
        case .problem(.symbolicLink): "symbolic link"
        case .problem(.specialFile): "special file"
        case .problem(.protectedItem): "protected item"
        case .problem(.iCloudItem): "iCloud item"
        case .problem(.location): "refused location"
        case .problem(.incomplete): "tree not fully readable"
        case .notRecorded: "no snapshot from the start"
        case .changed: "changed since the upload started"
        case .missing(let count): "\(count) file(s) not on the server"
        case .unverified: "not verified by checksum"
        }
    }
}
