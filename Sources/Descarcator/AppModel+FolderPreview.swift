// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import Foundation

// MARK: - Klasör aktarımının önizlemesi (madde 115)

/// İndirmeyi Önizle… ve Yüklemeyi Önizle…: aktarım başlamadan dosya sayısı, toplam boyut ve dışarıda kalanlar bir uyarıda
/// gösterilir; uyarının İndir / Yükle düğmesi her zamanki yoldan başlatır (aynı ad, korunan klasör, FAT32 denetimleri).
/// Okuma ana iş parçacığının dışında ve sınırlıdır (`FolderPreview`).
extension AppModel {
    /// Sunucudaki klasörün önizlemesi; indirme düğmesi `download(_:in:)`'e gider.
    /// - Returns: Okuma görevi (testler bekler).
    @discardableResult
    func previewDownload(_ entry: RemoteEntry, in session: BrowserSession? = nil) -> Task<Void, Never>? {
        let session = session ?? mainBrowser
        guard entry.isDirectory, let remote = session.browser?.remote else { return nil }
        let exclusions = settings.activeTransferExclusions
        let limit = fileSizeLimit(for: settings.downloadDirectory)
        return Task {
            do {
                guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
                let preview = try await FolderPreview.remote(root: entry.path, exclusions: exclusions, fileSizeLimit: limit) {
                    try await client.list(remote, path: $0)
                }
                showAlert(AlertItem(title: settings.t(.folderPreviewTitle, OpenSafety.visibleName(entry.name)),
                                    message: folderPreviewMessage(preview), actionTitle: settings.t(.browserDownload),
                                    action: { self.download([entry], in: session) }), in: session)
            } catch is CancellationError {
                return
            } catch {
                showAlert(AlertItem(error: error, settings: settings), in: session)
            }
        }
    }

    /// Mac'teki klasörün önizlemesi; yükleme düğmesi `requestUpload`'a gider.
    @discardableResult
    func previewUpload(_ folder: URL, in session: BrowserSession? = nil) -> Task<Void, Never>? {
        let session = session ?? mainBrowser
        guard session.browser != nil else { return nil }
        let root = folder.standardizedFileURL.path
        let exclusions = settings.activeTransferExclusions
        let skipsLinks = settings.uploadSymlinks == .skip
        return Task {
            let preview = await Task.detached(priority: .userInitiated) {
                FolderPreview.local(root: root, exclusions: exclusions, skipsLinks: skipsLinks)
            }.value
            showAlert(AlertItem(title: settings.t(.folderPreviewTitle, OpenSafety.visibleName(folder.lastPathComponent)),
                                message: folderPreviewMessage(preview), actionTitle: settings.t(.folderPreviewUpload),
                                action: { self.requestUpload([folder], in: session) }), in: session)
        }
    }

    /// Yüklemeyi Önizle…: tek bir klasör seçilir.
    func choosePreviewUpload(in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        guard session.browser != nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = settings.t(.browserPreviewUpload)
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        previewUpload(folder, in: session)
    }

    /// Uyarının metni: aktarılacaklar, Atlanan Dosyalar'ın dışarıda bıraktıkları (ilk adlarla), atlanan bağlar, FAT32'ye
    /// sığmayanlar ve sınır.
    func folderPreviewMessage(_ preview: FolderPreview) -> String {
        var lines = [settings.t(.folderPreviewFiles, preview.files, settings.bytes(preview.bytes))]
        if preview.skippedFiles > 0 {
            let names = preview.skippedNames.map(OpenSafety.visibleName).joined(separator: ", ")
            lines.append(settings.t(.folderPreviewSkipped, preview.skippedFiles, settings.bytes(preview.skippedBytes), names))
        } else {
            lines.append(settings.t(.folderPreviewNothingSkipped))
        }
        if preview.skippedLinks > 0 { lines.append(settings.t(.skippedSymlinks, preview.skippedLinks)) }
        if preview.tooLarge > 0 { lines.append(settings.t(.folderPreviewTooLarge, preview.tooLarge)) }
        // Madde 502: aynı klasörde yalnızca büyük-küçük harfle ayrılan adlar (ilk adlarla).
        if preview.clashes > 0 {
            lines.append(settings.t(.folderPreviewClashes, preview.clashes, preview.clashNames.map(OpenSafety.visibleName).joined(separator: ", ")))
        }
        if preview.isCapped { lines.append(settings.t(.folderPreviewCapped)) }
        return lines.joined(separator: "\n")
    }
}

// MARK: - FAT ve exFAT'te benzer adlar (madde 390 ve 420)

extension AppModel {
    /// Sunucu klasörünün indirmesi ilk başlatılırken (madde 390): hedef FAT ya da exFAT'te, yolu kodlamayla değişmiyor ve
    /// klasörde düz bir ad yoksa (madde 502: var olan klasöre birleştirmede de) içindeki adlar Windows'a uygun benzerleriyle
    /// yazılır. Karar kayıtta kalır.
    func portableNamesForDownload(_ spec: RcloneSpec) async -> Bool {
        guard spec.isDirectory, spec.sync == nil, spec.dstFs.hasPrefix("/") else { return false }
        let target = spec.dstFs
        let fileSystem = destinationFileSystem(of: target)
        guard fileSystem.restrictsNames else { return false }
        let scan = await Task.detached(priority: .utility) { PortableEncoding.scan(root: target) }.value
        return PortableEncoding.usesForDownload(fileSystem: fileSystem, target: target, scan: scan)
    }

    /// Madde 502: kodlamalı çiftin diskteki (benzer karakterli) yolu, sunucudaki adıyla gösterilir; işlemler diskteki adla.
    func syncDisplayPath(_ path: String, pairID: UUID?) -> String {
        guard let pairID, syncPair(pairID)?.portableNames == true else { return path }
        return PortableEncoding.standardPath(path)
    }

    /// Eşitleme çalışmasından önce (madde 420): yerel klasör taranır (ana iş parçacığının dışında, sınırlı).
    func portableNamesDecision(_ pair: SyncPair, run: SyncRun) async -> PortableEncoding.SyncDecision {
        let fileSystem = destinationFileSystem(of: run.localPath)
        guard pair.portableNames || fileSystem.restrictsNames else { return .off }
        let root = run.localPath
        let scan = await Task.detached(priority: .utility) { PortableEncoding.scan(root: root) }.value
        let paths = [run.localPath, run.localBackup] + (run.linkPath.map { [$0] } ?? [])
        return PortableEncoding.syncDecision(enabled: pair.portableNames, fileSystem: fileSystem, paths: paths,
                                             twoWay: run.mode == .twoWay, baselineRun: run.resync, scan: scan)
    }
}
