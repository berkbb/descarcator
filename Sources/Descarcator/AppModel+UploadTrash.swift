// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Doğrulanan yüklemenin kaynağı Çöp Sepeti'ne (madde 114)

/// "Yüklenen dosyaları doğrulanınca Çöp Sepeti'ne taşı" (varsayılan kapalı, açılırken onaylanır; Copiator
/// `SourceTrash.moveVerified`). Yalnızca ayar açıkken başlatılan tek dosya yüklemelerinde (klasörler, sembolik bağlar,
/// eşitleme ve düzenleme oturumları değil) ve yalnızca sunucudaki kopyanın özeti Mac'teki dosyanınkiyle aynı çıkınca
/// (`verifyFile`): boyut karşılaştırması yetmez, özet bildirmeyen sunucuda (FTP) dosya yerinde kalır ve bu söylenir.
/// Dosya doğrulama sürerken değiştiyse (boyut, değişiklik zamanı, inode) taşınmaz. Hiçbir şey silinmez: yalnızca Çöp
/// Sepeti (`trashItem`, testler kendi klasörlerini verir).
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
        guard record.direction == .upload, record.trashSourceAfterUpload == true, record.rclone?.sync == nil,
              record.rclone?.isDirectory == false, record.verification == nil, verificationTasks[record.id] == nil else { return }
        record.verificationAttempts += 1
        record.verification = .running
        let id = record.id
        verificationTasks[id] = Task { [weak self] in await self?.verifyUploadAndTrash(id) }
    }

    private func verifyUploadAndTrash(_ id: TransferID) async {
        defer { verificationTasks[id] = nil }
        guard let record = records[id], let spec = record.rclone, let path = record.localPath, let name = spec.dstRemote else { return }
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
            do {
                _ = try trashItem(source)
                appLog.info(.transfer, "An uploaded file matched the server's checksum and was moved to the Trash",
                            detail: "id: \(id.description)")
                showToast(settings.t(.toastUploadTrashed, shown), systemImage: "trash")
            } catch {
                showToast(settings.t(.toastTrashFailed, 1), systemImage: "exclamationmark.triangle")
            }
        } else {
            showToast(settings.t(.toastUploadKept, shown), systemImage: "exclamationmark.shield")
        }
        recordsDirty = true
        rebuildTransfers(live: Dictionary(uniqueKeysWithValues: transfers.map { ($0.id, $0) }))
        saveRecords(force: true)
    }
}
