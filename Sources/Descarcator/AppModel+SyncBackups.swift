// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import Foundation

/// Yedeklere Göz At sayfası (madde 104). Görünümün durumu modeldedir (testler ve düzen denetimi kurabilsin); okunan
/// listeler görünümdedir ve arka planda okunur.
struct SyncBackupsRequest: Identifiable {
    enum Mode: String, CaseIterable, Identifiable {
        case browse
        case compare

        var id: String { rawValue }
    }

    /// Madde 501: bu Mac'teki yedekler ya da sunucudaki `.descarcator-sync-backups` (yalnızca okunur).
    enum Source: String, CaseIterable, Identifiable {
        case mac
        case server

        var id: String { rawValue }
    }

    let id = UUID()
    let pairID: UUID
    var source: Source = .mac
    var mode: Mode = .browse
    /// Gösterilen yedek (`SyncBackupBrowser.Backup.name`); nil: en yenisi.
    var selectedBackup: String?
    /// Bütün yedeklerde ada göre arama.
    var query = ""
    /// Sürümleri gösterilen dosyanın köke göre yolu.
    var versionsPath: String?
    /// Karşılaştırılan iki yedek; nil: en yeni ikisi.
    var older: String?
    var newer: String?
    /// Geri yüklenen adı kullanan bir öğe var: aynı adlı öğeler sayfası bu sayfanın üstünde açılır.
    var sameName: SameNameRequest?
    /// Ekran dışı çizim ve düzen testleri: sayfa bu okunmuş verilerle açılır (düzen testi ana iş parçacığını tuttuğu için
    /// `.task`'lar orada çalışmaz).
    var preview: SyncBackupsPreview?
}

/// Yedeklere Göz At sayfasının önceden okunmuş verileri (düzen testleri).
struct SyncBackupsPreview {
    var backups: [SyncBackupBrowser.Backup]
    var listing: SyncBackupBrowser.Listing?
    var results: SyncBackupBrowser.Results?
    var versions: [SyncBackupBrowser.Version]?
    var difference: SyncBackupBrowser.Difference?
    /// Sunucudaki yedekler (madde 501): okunan liste ya da okunamadığında hata metni.
    var server: SyncBackupBrowser.ServerBackups?
    var serverFailure: String?
}

/// Bir yedek sürümünün geri yüklenmesi: kaynak dosya (yedekte), hedef klasör ve ad.
struct BackupRestore: Equatable {
    let source: URL
    let folder: URL
    let name: String
    /// Hedef çiftin eşitlenen klasöründe (madde 494): geri yüklenen dosya geri yükleme anının tarihini alır, sonraki
    /// çalışma onu yeniden değiştirmez ve gönderir (`SyncBackupRestore.markRestored`).
    var inSyncFolder = false
    /// Madde 501: sunucudaki yedekten geri yükleme: sürüm var olan indirme yoluyla (karantina dahil) bu Mac'e indirilir;
    /// `source` kullanılmaz. Sunucuda hiçbir şey değiştirilmez.
    var server: ServerSource?

    struct ServerSource: Equatable {
        let remote: RemoteConnection
        let path: String
        let size: Int64
        let modified: Date?
    }
}

/// Madde 104: bir çiftin Mac'teki tarihli yedeklerine göz atma, arama, bir dosyanın sürümleri, geri yükleme ve iki yedeğin
/// karşılaştırması. Yedekler hiç değiştirilmez (geri yükleme kopyalar); geri yüklenen ad kullanılıyorsa aynı adlı öğeler
/// sorusu sorulur (madde 39: ikisini de tut varsayılan; yerine koymada var olan öğe onaydan sonra Çöp Sepeti'ne).
/// Kopyalama hiçbir zaman üzerine yazmaz (`copyItem` var olan ada yazmaz) ve hiçbir şey kalıcı olarak silinmez.
extension AppModel {
    func beginBrowseSyncBackups(_ id: UUID) {
        guard let pair = syncPair(id) else { return }
        let onMac = FileManager.default.fileExists(atPath: syncBackups(id).path)
        // Madde 501: sunucuya yedek yazan çiftte (Mac'ten sunucuya, iki yönlü) Mac'te yedek yoksa sunucudakiler açılır.
        guard onMac || pair.mode != .download else {
            showToast(settings.t(.syncNoBackups), systemImage: "clock.arrow.circlepath")
            return
        }
        syncBackupsRequest = SyncBackupsRequest(pairID: id, source: onMac ? .mac : .server)
    }

    func closeSyncBackups() {
        syncBackupsRequest = nil
        endSyncBackupQuickLook()
    }

    // MARK: Okuma (ana iş parçacığının dışında)

    func syncBackupList(_ pairID: UUID) async -> [SyncBackupBrowser.Backup] {
        let folder = syncBackups(pairID)
        return await CancelFlag.run { _ in SyncBackupBrowser.backups(in: folder) }
    }

    func syncBackupFiles(_ backup: SyncBackupBrowser.Backup) async -> SyncBackupBrowser.Listing {
        await CancelFlag.run { isCancelled in SyncBackupBrowser.files(in: backup, isCancelled: isCancelled) }
    }

    func searchSyncBackups(_ query: String, in backups: [SyncBackupBrowser.Backup]) async -> SyncBackupBrowser.Results {
        let portable = syncBackupsRequest.flatMap { syncPair($0.pairID) }?.portableNames == true
        return await CancelFlag.run { isCancelled in
            SyncBackupBrowser.search(query, in: backups, portableNames: portable, isCancelled: isCancelled)
        }
    }

    func syncBackupVersions(of path: String, in backups: [SyncBackupBrowser.Backup]) async -> [SyncBackupBrowser.Version] {
        await CancelFlag.run { _ in SyncBackupBrowser.versions(of: path, in: backups) }
    }

    func compareSyncBackups(_ older: SyncBackupBrowser.Backup, _ newer: SyncBackupBrowser.Backup) async -> SyncBackupBrowser.Difference {
        await CancelFlag.run { isCancelled in SyncBackupBrowser.compare(older, newer, isCancelled: isCancelled) }
    }

    /// Madde 501: çiftin sunucudaki yedek klasörü (`<uzak klasör>/.descarcator-sync-backups`) tek bir özyinelemeli
    /// listeyle (tarayıcının rclone listesi) okunur; yalnızca okunur. Klasör yoksa liste boştur.
    func serverSyncBackups(_ pairID: UUID) async throws -> SyncBackupBrowser.ServerBackups {
        guard let pair = syncPair(pairID) else { return SyncBackupBrowser.ServerBackups(entries: [], folder: "") }
        // Kum havuzu için süren bir yeniden başlatma beklenir (motor birkaç saniyede yeniden açılır; yoksa "durdu" denirdi).
        for _ in 0..<300 where sandboxRestarts.contains(.rclone) { try? await Task.sleep(for: .milliseconds(100)) }
        guard let client = await rclone.client else { throw RPCError.engine(settings.t(.engineStopped, "rclone")) }
        let remote = remotes.first { $0.name == pair.remote } ?? RemoteConnection(name: pair.remote, type: "")
        let folder = RemotePath.join(pair.remotePath, FolderSync.backupFolderName)
        guard try await client.stat(remote, path: folder)?.isDirectory == true else {
            return SyncBackupBrowser.ServerBackups(entries: [], folder: folder)
        }
        let entries = try await client.listRecursively(remote, path: folder)
        return await CancelFlag.run { _ in SyncBackupBrowser.ServerBackups(entries: entries, folder: folder) }
    }

    // MARK: Geri yükleme

    /// Sürümü özgün yerine (`folder` nil: eşitlenen klasörde aynı yola) ya da seçilen klasöre geri yükler. Ad
    /// kullanılıyorsa aynı adlı öğeler sorusu bu sayfanın üstünde açılır; değilse hemen kopyalanır.
    func requestRestoreSyncBackup(_ version: SyncBackupBrowser.Version, to folder: URL? = nil) {
        guard let request = syncBackupsRequest, let pair = syncPair(request.pairID) else { return }
        let server: BackupRestore.ServerSource?
        if let remotePath = version.remotePath {
            // Madde 501: yalnızca bu çiftin sunucudaki yedek klasöründeki bir dosya.
            let root = RemotePath.join(pair.remotePath, FolderSync.backupFolderName)
            guard SyncBackupBrowser.isSafeRelativePath(version.relativePath), RemotePath.normalized(remotePath).hasPrefix(root + "/") else {
                alert = AlertItem(title: settings.t(.errorTitle), message: settings.t(.syncBackupsSourceMissing))
                return
            }
            let remote = remotes.first { $0.name == pair.remote } ?? RemoteConnection(name: pair.remote, type: "")
            server = BackupRestore.ServerSource(remote: remote, path: RemotePath.normalized(remotePath), size: version.size,
                                                modified: version.modified)
        } else {
            // Yalnızca bu çiftin yedeklerindeki sıradan bir dosya (bağlantı ya da klasör değil).
            let backups = MountPaths.canonicalRoot(syncBackups(pair.id))
            var info = stat()
            guard SyncBackupBrowser.isSafeRelativePath(version.relativePath),
                  MountPaths.canonicalRoot(version.backup.url.deletingLastPathComponent()) == backups,
                  lstat(version.url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                alert = AlertItem(title: settings.t(.errorTitle), message: settings.t(.syncBackupsSourceMissing))
                return
            }
            server = nil
        }
        let target: URL
        if let folder {
            target = folder
        } else {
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
            let parent = (version.relativePath as NSString).deletingLastPathComponent
            target = parent.isEmpty ? pair.localURL : pair.localURL.appendingPathComponent(parent, isDirectory: true)
        }
        let root = MountPaths.canonicalRoot(pair.localURL)
        let resolvedTarget = MountPaths.canonicalRoot(target)
        // Sunucudaki ad indirmelerdeki gibi bu klasörde yazılabilen ada çevrilir ("/", ":"; FAT ve exFAT'te daha fazlası).
        let name = server == nil ? version.name : localDownloadName(version.name, in: target)
        let restore = BackupRestore(source: version.url, folder: target, name: name,
                                    inSyncFolder: resolvedTarget == root || resolvedTarget.hasPrefix(root + "/"), server: server)
        guard Self.localItemExists(target.appendingPathComponent(name)) else {
            Task { await restoreSyncBackup(restore, choice: .keepBoth) }
            return
        }
        syncBackupsRequest?.sameName = SameNameRequest(
            direction: .restore, remote: RemoteConnection(name: pair.remote, type: ""), conflicts: [name],
            foldersConflict: false, restore: restore)
    }

    /// Aynı adlı öğeler sorusunun yanıtı (`resolveSameName`). Atla hiçbir şey yapmaz; ikisini de tut boş bir ad seçer
    /// ("ad 2"); yerine koy var olan öğeyi önce Çöp Sepeti'ne taşır (taşınamazsa hiçbir şey kopyalanmaz). Kopya var olan
    /// bir adın üzerine hiçbir zaman yazmaz.
    func restoreSyncBackup(_ restore: BackupRestore, choice: SameNameChoice) async {
        let target: URL
        // Yerine koymanın Çöp Sepeti'ne taşıdığı öğe (madde 454, 494): balonun Geri Al düğmesi onu "ad 2" olarak geri koyar.
        var replaced: [TrashedItem] = []
        switch choice {
        case .skip:
            return
        case .replace:
            target = restore.folder.appendingPathComponent(restore.name)
            if Self.localItemExists(target) {
                do {
                    replaced = try trashRecording(target)
                } catch {
                    alert = AlertItem(error: error, settings: settings)
                    return
                }
            }
        case .keepBoth, .resume:
            target = UniqueName.available(for: restore.name, in: restore.folder)
        }
        if let server = restore.server {
            queueServerBackupRestore(server, to: target, marks: restore.inSyncFolder, putBack: replaced)
            return
        }
        let source = restore.source
        let marks = restore.inSyncFolder
        let failure = await CancelFlag.run { _ -> String? in
            do {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                // `copyItem` hedef ad varsa hata verir: arada konan bir öğenin üzerine de yazılmaz.
                try FileManager.default.copyItem(at: source, to: target)
                if marks { SyncBackupRestore.markRestored(target) }
                return nil
            } catch {
                return error.localizedDescription
            }
        }
        if let failure {
            alert = AlertItem(title: settings.t(.errorTitle), message: failure)
            return
        }
        appLog.info(.transfer, "Sync backups: a version was restored")
        let shown = syncDisplayPath(target.lastPathComponent, pairID: marks ? syncBackupsRequest?.pairID : nil)
        showToast(settings.t(.versionsRestored, OpenSafety.visibleName(shown)), systemImage: "clock.arrow.circlepath",
                  reveal: target, putBack: replaced)
    }

    /// Madde 501: sunucudaki sürüm var olan indirme yoluyla tam bu yola indirilir (yol boş ya da yerine koymada var olan
    /// öğe Çöp Sepeti'ne taşındı); indirme karantinaya alınır, sunucuda hiçbir şey değiştirilmez. Eşitlenen klasöre geri
    /// yüklenen dosya bitince geri yükleme anının tarihini alır (madde 494, `complete`).
    private func queueServerBackupRestore(_ server: BackupRestore.ServerSource, to target: URL, marks: Bool, putBack: [TrashedItem]) {
        let directory = target.deletingLastPathComponent()
        if !isOnMissingDisk(directory) { try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let entry = RemoteEntry(path: server.path, name: target.lastPathComponent, size: server.size, modified: server.modified,
                                isDirectory: false)
        let id = TransferID(engine: .rclone, native: UUID().uuidString)
        insertRecord(TransferRecord(
            id: id, name: target.lastPathComponent, status: .queued, direction: .download, source: server.remote.fs + server.path,
            directory: directory.path, localPath: target.path, totalBytes: server.size, sawIncomplete: true,
            rclone: RcloneSpec.into(target, entry: entry, from: server.remote)))
        if marks { restoredIntoSyncFolder.insert(id) }
        appLog.info(.transfer, "Sync backups: a server version is being downloaded to restore it")
        showToast(settings.t(.toastAdded, 1), systemImage: "arrow.down.circle.fill", putBack: putBack)
        Task { await refresh() }
    }

    /// "Şuraya Geri Yükle…": klasör seçilir, sonra aynı akış.
    func chooseRestoreFolderForSyncBackup(_ version: SyncBackupBrowser.Version) {
        guard let pair = syncBackupsRequest.flatMap({ syncPair($0.pairID) }),
              let folder = SyncPairSheet.chooseFolder(settings: settings, current: pair.localPath) else { return }
        requestRestoreSyncBackup(version, to: folder)
    }

    // MARK: Hızlı Bakış (paylaşılan panel, madde 89)

    func quickLookSyncBackup(_ url: URL) {
        // Panel tektir: tarayıcı pencerelerinin ve aktarım listesinin önizlemesi biter.
        for session in browserWindows.values { endQuickLook(in: session) }
        endTransferQuickLook()
        syncBackupPreviewURL = url
    }

    func endSyncBackupQuickLook() {
        if syncBackupPreviewURL != nil { syncBackupPreviewURL = nil }
    }

    /// Finder'da gösterir (yedek klasörü ya da seçili yedek).
    func revealSyncBackup(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
