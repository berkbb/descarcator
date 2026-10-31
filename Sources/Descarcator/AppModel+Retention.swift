// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import Foundation

/// Saklanan sürümlerin ve eşitleme yedeklerinin tutma kuralı (madde 100). Kural Ayarlar › Bağlantılar'dadır (bütün kurallar
/// kapalı varsayılan). Yalnızca başarılı bir eşitleme çalışmasından ya da yeni bir sürüm bırakan yerine koymadan sonra ve
/// yalnızca uygulamanın kendi tarihli adlarına (`Retention.NameFormat`) uygulanır. Mac'teki yedekler Çöp Sepeti'ne taşınır;
/// sunucuda kaldırmak kalıcıdır, bu yüzden yalnızca kullanıcının o bağlantı için onay verdiği (`serverRetentionConsent`)
/// sunucularda yapılır. Hata çalışmayı ya da yüklemeyi bozmaz, yalnızca uygulama günlüğüne yazılır.
extension AppModel {
    /// Bu bağlantıda sunucuda kalıcı kaldırmaya onay verildi.
    func hasServerRetentionConsent(_ remote: String) -> Bool { settings.serverRetentionConsent.contains(remote) }

    /// Bağlantının dosyaları bu Mac'te (son okunan yapılandırmaya ya da türüne göre; bilinmeyen bağlantı da sayılır).
    func remoteIsOnThisMac(_ name: String) -> Bool {
        guard let remote = remotes.first(where: { $0.name == name }) else { return true }
        return RemoteLocality.localTypes.contains(remote.type) || remotesOnThisMac.contains(name)
    }

    /// Ayarlar'daki onay. Açmak, görünümün kalıcı kaldırmayı söyleyen uyarısından sonra çağrılır; kapatmak hemen geçerlidir.
    func setServerRetentionConsent(_ enabled: Bool, for remote: String) {
        // Dosyaları bu Mac'te duran bağlantıya onay verilmez: Mac'teki veri yalnızca Çöp Sepeti'ne gider (izleme 232).
        if enabled, remoteIsOnThisMac(remote) { return }
        if enabled { settings.serverRetentionConsent.insert(remote) } else { settings.serverRetentionConsent.remove(remote) }
        appLog.info(.remote, enabled ? "Retention: permanent removal on a server was allowed for one connection"
                                       : "Retention: permanent removal on a server was turned off for one connection")
    }

    /// Başarılı çalışmadan sonra çiftin Mac'teki yedek klasörleri (`<destek>/SyncBackups/<çift>/<zaman>`): kurala göre
    /// fazlası Çöp Sepeti'ne. Yalnızca gerçek klasörler (bağlantılar değil) ve tam tarih biçimli adlar seçilir.
    /// - Returns: Çöp Sepeti'ne taşınan klasör sayısı.
    @discardableResult
    func pruneLocalSyncBackups(_ pairID: UUID) -> Int {
        let rule = settings.retentionRule
        guard rule.isActive else { return 0 }
        let folder = syncBackups(pairID)
        func isFolder(_ path: String) -> Bool {
            var info = stat()
            return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
        }
        guard isFolder(folder.path) else { return 0 }
        let names = (DirectoryEntries.names(atPath: folder.path) ?? []).filter { isFolder(folder.appendingPathComponent($0).path) }
        var moved = 0
        var failed = 0
        for name in Retention.removals(names, format: .syncBackup, rule: rule) {
            do {
                try moveToTrash(folder.appendingPathComponent(name, isDirectory: true))
                moved += 1
            } catch {
                failed += 1
            }
        }
        if moved + failed > 0 {
            appLog.info(.transfer, "Retention: old local sync backups were moved to the Trash",
                        detail: "pair: \(pairID.uuidString), moved: \(moved), failed: \(failed)")
        }
        return moved
    }

    /// Başarılı çalışmadan sonra sunucudaki yedek klasörleri (`<uzak klasör>/.descarcator-sync-backups/<zaman>`): yalnızca
    /// onay verilen bağlantıda ve yedek yazan yönlerde (Mac'ten sunucuya, iki yönlü). Kaldırma kalıcıdır.
    func pruneServerSyncBackups(_ run: SyncRun, client: RcloneClient) async {
        guard run.mode != .download, settings.retentionRule.isActive, let pair = syncPair(run.pairID),
              hasServerRetentionConsent(pair.remote) else { return }
        let remote = remotes.first { $0.name == pair.remote } ?? RemoteConnection(name: pair.remote, type: "")
        let root = RemotePath.join(pair.remotePath, FolderSync.backupFolderName)
        await pruneOnServer(remote, folder: root, directories: true, format: .syncBackup, client: client)
    }

    /// Yeni bir sürüm bırakan yerine koymadan sonra (yükleme, düzenleme, ad değiştirme, geri yükleme) dosyanın
    /// ".descarcator-versions" klasöründeki sürümleri: yalnızca onay verilen bağlantıda. Kaldırma kalıcıdır.
    func pruneVersions(of name: String, in folder: String, on remote: RemoteConnection) async {
        guard settings.retentionRule.isActive, hasServerRetentionConsent(remote.name), let client = await rclone.client else { return }
        await pruneOnServer(remote, folder: RemotePath.join(folder, RemoteBackup.folderName), directories: false,
                            format: .version(of: name), client: client)
    }

    /// Yükleme bitti: önceki sürüm saklandıysa (dosya yüklemelerinde) o dosyanın sürümlerine kural uygulanır.
    func pruneVersionsAfterUpload(_ spec: RcloneSpec) {
        guard spec.backup != nil, !spec.isDirectory, let name = spec.dstRemote, let colon = spec.dstFs.firstIndex(of: ":") else { return }
        let remoteName = String(spec.dstFs[..<colon])
        let folder = String(spec.dstFs[spec.dstFs.index(after: colon)...])
        guard hasServerRetentionConsent(remoteName), settings.retentionRule.isActive else { return }
        let remote = remotes.first { $0.name == remoteName } ?? RemoteConnection(name: remoteName, type: "")
        Task { await pruneVersions(of: name, in: folder, on: remote) }
    }

    /// Sunucudaki klasörün tam tarih biçimli öğelerinden kurala göre fazlasını kalıcı olarak kaldırır. Kök ve klasörün
    /// dışındaki yollar hiçbir zaman kaldırılmaz.
    private func pruneOnServer(_ remote: RemoteConnection, folder: String, directories: Bool, format: Retention.NameFormat,
                               client: RcloneClient) async {
        let folder = RemotePath.normalized(folder)
        guard !folder.isEmpty else { return }
        // Dosyaları bu Mac'te duran bağlantıda (local, alias, onları saranlar) kayıtlı bir onay olsa da hiçbir şey kalıcı
        // olarak silinmez; yapılandırma her seferinde yeniden okunur, okunamazsa da silinmez.
        guard !RemoteLocality.localTypes.contains(remote.type), !(await client.isOnThisMac(remote.name)) else {
            appLog.info(.transfer, "Retention: skipped a connection whose files are on this Mac")
            return
        }
        var removed = 0
        var failed = 0
        do {
            guard try await client.stat(remote, path: folder)?.isDirectory == true else { return }
            let entries = try await client.list(remote, path: folder).filter { $0.isDirectory == directories }
            let byName = Dictionary(entries.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
            for name in Retention.removals(entries.map(\.name), format: format, rule: settings.retentionRule) {
                guard let entry = byName[name], RemotePath.normalized(entry.path) == RemotePath.join(folder, name) else { continue }
                do {
                    if directories {
                        try await client.purge(remote, path: entry.path)
                    } else {
                        try await client.deleteFile(remote, path: entry.path)
                    }
                    removed += 1
                } catch {
                    failed += 1
                }
            }
        } catch {
            failed += 1
        }
        touchSession(remote.name)
        if removed + failed > 0 {
            appLog.info(.transfer, "Retention: old \(directories ? "sync backups" : "versions") were removed on a server",
                        detail: "removed: \(removed), failed: \(failed)")
        }
    }
}
