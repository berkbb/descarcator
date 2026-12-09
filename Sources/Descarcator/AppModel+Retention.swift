// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Madde 231: düşürülen kuralın şimdi kaldıracağı öğeler (hiçbir şey kaldırılmadan sayılır).
struct RetentionPreview: Equatable {
    var backups: Int
    var versions: Int
}

/// Madde 231: bir çiftin önizlenen kuralı; `rule` nil: çift Ayarlar'daki kurala döner.
struct PendingPairRetention: Equatable {
    let pairID: UUID
    let rule: RetentionRule?
}

/// Kuralın bir saklama klasöründe neye uygulandığı.
enum RetentionScope: Equatable {
    /// Bir dosyanın sürümleri, ".descarcator-versions" klasörünün doğrudan içinde.
    case versions(of: String)
    /// Bir sürüm ağacındaki her dosyanın sürümleri, her biri kendi klasöründe (madde 230: klasör yüklemesi; önizlemede
    /// bütün ".descarcator-versions" klasörü).
    case versionTree
    /// Tarihli eşitleme yedeği klasörleri.
    case syncBackups
}

/// Saklanan sürümlerin ve eşitleme yedeklerinin tutma kuralı (madde 100). Kural Ayarlar › Bağlantılar'dadır (bütün kurallar
/// kapalı varsayılan). Yalnızca başarılı bir eşitleme çalışmasından ya da yeni bir sürüm bırakan yerine koymadan sonra ve
/// yalnızca uygulamanın kendi tarihli adlarına (`Retention.NameFormat`) uygulanır. Mac'teki yedekler ve dosyaları bu Mac'te
/// duran bağlantılardaki öğeler (madde 232) Çöp Sepeti'ne taşınır; sunucuda kaldırmak kalıcıdır, bu yüzden yalnızca
/// kullanıcının o bağlantı için onay verdiği (`serverRetentionConsent`) sunucularda yapılır. Düşürülen kural önce önizlenir
/// ve onaylanana dek eski kural geçerlidir (madde 231). Hata çalışmayı ya da yüklemeyi bozmaz, yalnızca uygulama günlüğüne
/// yazılır.
extension AppModel {
    /// Sürümlerin saklandığı en çok bu kadar klasör hatırlanır (madde 231 önizlemesi; en yenileri).
    static let retentionVersionFolderLimit = 200

    /// Bu bağlantıda sunucuda kalıcı kaldırmaya onay verildi.
    func hasServerRetentionConsent(_ remote: String) -> Bool { settings.serverRetentionConsent.contains(remote) }

    /// Bağlantının dosyaları bu Mac'te (son okunan yapılandırmaya ya da türüne göre; bilinmeyen bağlantı da sayılır).
    func remoteIsOnThisMac(_ name: String) -> Bool {
        guard let remote = remotes.first(where: { $0.name == name }) else { return true }
        return RemoteLocality.localTypes.contains(remote.type) || remotesOnThisMac.contains(name)
    }

    /// Kural bu bağlantıda bir şey kaldırabilir: onay verilen sunucu ya da dosyaları bu Mac'te duran bağlantı (önbellekteki
    /// bilgiye göre; kesin karar kaldırmadan hemen önce yapılandırma yeniden okunarak verilir).
    func mayApplyRetention(on remote: String) -> Bool { hasServerRetentionConsent(remote) || remoteIsOnThisMac(remote) }

    /// Ayarlar'daki onay. Açmak, görünümün kalıcı kaldırmayı söyleyen uyarısından sonra çağrılır; kapatmak hemen geçerlidir.
    func setServerRetentionConsent(_ enabled: Bool, for remote: String) {
        // Dosyaları bu Mac'te duran bağlantıya onay verilmez: Mac'teki veri yalnızca Çöp Sepeti'ne gider (madde 232).
        if enabled, remoteIsOnThisMac(remote) { return }
        if enabled { settings.serverRetentionConsent.insert(remote) } else { settings.serverRetentionConsent.remove(remote) }
        appLog.info(.remote, enabled ? "Retention: permanent removal on a server was allowed for one connection"
                                       : "Retention: permanent removal on a server was turned off for one connection")
    }

    // MARK: Önizleme (madde 231)

    /// Ayarlar'da değiştirilen kural. En az eskisi kadar tutan kural hemen geçerlidir; düşürülen kural bekler: önce şimdi
    /// neyin kaldırılacağı sayılır ve kullanıcı onaylayana dek eski kural geçerli kalır.
    func proposeRetentionRule(_ rule: RetentionRule) {
        retentionPreviewTask?.cancel()
        retentionPreview = nil
        pendingPairRetention = nil
        guard !rule.keepsAtLeast(settings.retentionRule) else {
            pendingRetentionRule = nil
            if rule != settings.retentionRule { settings.retentionRule = rule }
            return
        }
        pendingRetentionRule = rule
        retentionPreviewTask = Task { [weak self] in
            guard let preview = await self?.previewRetention(rule), !Task.isCancelled, self?.pendingRetentionRule == rule else { return }
            self?.retentionPreview = preview
        }
    }

    /// Çiftin geçerli kuralı: kendi kuralı ya da Ayarlar'daki (madde 231).
    func retentionRule(for pair: SyncPair) -> RetentionRule { pair.retentionRule ?? settings.retentionRule }

    /// Madde 231: bir çiftin kuralı değişti (`rule` nil: Ayarlar'daki kurala dön). Genel kuraldaki gibi: en az eskisi
    /// kadar tutan kural hemen geçerlidir, düşürülen kural önce sayılır ve onaylanana dek eski kural kalır. Kendi kuralından
    /// genel kurala dönmek, onay verilen sunucudaki yedekleri yeniden kalıcı kaldırmaya açtığı için her zaman önizlenir.
    func proposePairRetentionRule(_ rule: RetentionRule?, for pairID: UUID) {
        retentionPreviewTask?.cancel()
        retentionPreview = nil
        pendingRetentionRule = nil
        guard let pair = syncPair(pairID) else {
            pendingPairRetention = nil
            return
        }
        let proposed = rule ?? settings.retentionRule
        let reopensServer = rule == nil && pair.retentionRule != nil && proposed.isActive && pair.mode != .download
            && hasServerRetentionConsent(pair.remote)
        guard !proposed.keepsAtLeast(retentionRule(for: pair)) || reopensServer else {
            pendingPairRetention = nil
            if pair.retentionRule != rule { updatePair(pairID) { $0.retentionRule = rule } }
            return
        }
        let pending = PendingPairRetention(pairID: pairID, rule: rule)
        pendingPairRetention = pending
        retentionPreviewTask = Task { [weak self] in
            guard let self else { return }
            let preview = await self.previewPairRetention(proposed, for: pair, trashOnly: rule != nil)
            guard !Task.isCancelled, self.pendingPairRetention == pending else { return }
            self.retentionPreview = preview
        }
    }

    /// Önizlenen kural onaylandı: bundan sonraki çalışmalarda ve yerine koymalarda uygulanır.
    func confirmPendingRetentionRule() {
        if let pending = pendingPairRetention {
            cancelPendingRetentionRule()
            updatePair(pending.pairID) { $0.retentionRule = pending.rule }
            appLog.info(.transfer, "Retention: a lowered rule for one sync pair was applied after its preview")
            return
        }
        guard let rule = pendingRetentionRule else { return }
        cancelPendingRetentionRule()
        settings.retentionRule = rule
        appLog.info(.transfer, "Retention: a lowered rule was applied after its preview")
    }

    /// Bekleyen kuraldan vazgeçildi: eski kural kalır.
    func cancelPendingRetentionRule() {
        retentionPreviewTask?.cancel()
        retentionPreviewTask = nil
        pendingRetentionRule = nil
        pendingPairRetention = nil
        retentionPreview = nil
    }

    /// Kuralın şimdi kaldıracağı eşitleme yedekleri (Mac'te ve yedek yazan yönlerde sunucuda) ve sürümler (Descarcator'ın
    /// sürüm sakladığı hatırlanan klasörlerde). Hiçbir şey kaldırılmaz; okunamayan yerler sayılmaz. Kendi kuralı olan
    /// çiftler (madde 231) genel kuralla sayılmaz.
    func previewRetention(_ rule: RetentionRule) async -> RetentionPreview {
        var preview = RetentionPreview(backups: 0, versions: 0)
        for pair in syncPairs where pair.retentionRule == nil {
            preview.backups += await previewPairRetention(rule, for: pair, trashOnly: false).backups
        }
        guard let client = await rclone.client else { return preview }
        for place in settings.retentionVersionFolders {
            guard let colon = place.firstIndex(of: ":") else { continue }
            let name = String(place[..<colon])
            guard mayApplyRetention(on: name) else { continue }
            preview.versions += await prune(.versionTree, in: String(place[place.index(after: colon)...]), inside: [RemoteBackup.folderName],
                                            on: connection(name), rule: rule, dryRun: true, client: client)
        }
        return preview
    }

    /// Madde 231: kuralın bir çiftte şimdi kaldıracağı yedekler: Mac'tekiler ve (yedek yazan yönlerde) bağlantıdakiler;
    /// `trashOnly` (çiftin kendi kuralı) ise sunucudakiler sayılmaz. Hiçbir şey kaldırılmaz.
    func previewPairRetention(_ rule: RetentionRule, for pair: SyncPair, trashOnly: Bool) async -> RetentionPreview {
        var preview = RetentionPreview(backups: pruneLocalSyncBackups(pair.id, rule: rule, dryRun: true), versions: 0)
        guard pair.mode != .download, mayApplyRetention(on: pair.remote), let client = await rclone.client else { return preview }
        preview.backups += await prune(.syncBackups, in: pair.remotePath, inside: [FolderSync.backupFolderName],
                                       on: connection(pair.remote), rule: rule, trashOnly: trashOnly, dryRun: true,
                                       protecting: Self.protectedBackupStamps(pair, finishing: nil), client: client)
        return preview
    }

    /// Bir yerine koyma bu klasörün ".descarcator-versions" klasörüne bir sürüm bıraktı (önizleme için hatırlanır).
    func noteVersionFolder(_ folder: String, on remote: String) {
        let place = remote + ":" + RemotePath.normalized(folder)
        guard settings.retentionVersionFolders.first != place else { return }
        settings.retentionVersionFolders = Array(([place] + settings.retentionVersionFolders.filter { $0 != place })
            .prefix(Self.retentionVersionFolderLimit))
    }

    private func connection(_ name: String) -> RemoteConnection {
        remotes.first { $0.name == name } ?? RemoteConnection(name: name, type: "")
    }

    // MARK: Uygulama

    /// Başarılı çalışmadan sonra çiftin Mac'teki yedek klasörleri (`<destek>/SyncBackups/<çift>/<zaman>`): kurala göre
    /// fazlası Çöp Sepeti'ne. Yalnızca gerçek klasörler (bağlantılar değil) ve tam tarih biçimli adlar seçilir.
    /// - Parameter dryRun: Yalnızca sayar (madde 231). - Returns: Çöp Sepeti'ne taşınan (taşınacak) klasör sayısı.
    /// Kaldırılmayacak yedek adları: biten çalışmanın (`finishing`) yedekleri ve geri alma kayıtlarının
    /// (`lastRunUndo`, `lastRunServerUndo`) gösterdikleri. Adlar yerel saatle yazıldığı için yaz saati bitince ya da saat
    /// geri alınınca tekrarlanan saatte yeni çalışmanın yedeği eski sıralanabilir; ad biçimi değişmez.
    static func protectedBackupStamps(_ pair: SyncPair?, finishing run: SyncRun?) -> Set<String> {
        var stamps = Set<String>()
        if let run {
            stamps.insert(URL(fileURLWithPath: run.localBackup).lastPathComponent)
            stamps.insert(RemotePath.lastComponent(run.remoteBackup))
        }
        if let backup = pair?.lastRunUndo?.backup { stamps.insert(backup) }
        if let backup = pair?.lastRunServerUndo?.backup { stamps.insert(backup) }
        return stamps
    }

    @discardableResult
    func pruneLocalSyncBackups(_ pairID: UUID, rule: RetentionRule? = nil, dryRun: Bool = false, finishing run: SyncRun? = nil) -> Int {
        // Madde 231: çiftin kendi kuralı varsa o.
        let rule = rule ?? syncPair(pairID).map(retentionRule(for:)) ?? settings.retentionRule
        guard rule.isActive else { return 0 }
        let folder = syncBackups(pairID)
        func isFolder(_ path: String) -> Bool {
            var info = stat()
            return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
        }
        guard isFolder(folder.path) else { return 0 }
        let names = (DirectoryEntries.names(atPath: folder.path) ?? []).filter { isFolder(folder.appendingPathComponent($0).path) }
        let selected = Retention.removals(names, format: .syncBackup, rule: rule,
                                          protecting: Self.protectedBackupStamps(syncPair(pairID), finishing: run))
        if dryRun { return selected.count }
        var moved = 0
        var failed = 0
        for name in selected {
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

    /// Başarılı çalışmadan sonra bağlantıdaki yedek klasörleri (`<uzak klasör>/.descarcator-sync-backups/<zaman>`): yalnızca
    /// yedek yazan yönlerde (Mac'ten sunucuya, iki yönlü); sunucuda onayla (kalıcı), dosyaları bu Mac'te duran bağlantıda
    /// Çöp Sepeti'ne. Çiftin kendi kuralı (madde 231) yalnızca Çöp Sepeti'ne taşır: sunucuda hiçbir şey kaldırılmaz.
    func pruneServerSyncBackups(_ run: SyncRun, client: RcloneClient) async {
        guard run.mode != .download, let pair = syncPair(run.pairID), retentionRule(for: pair).isActive,
              mayApplyRetention(on: pair.remote) else { return }
        await prune(.syncBackups, in: pair.remotePath, inside: [FolderSync.backupFolderName], on: connection(pair.remote),
                    rule: retentionRule(for: pair), trashOnly: pair.retentionRule != nil,
                    protecting: Self.protectedBackupStamps(pair, finishing: run), client: client)
    }

    /// Yeni bir sürüm bırakan yerine koymadan sonra (yükleme, düzenleme, ad değiştirme, geri yükleme) dosyanın
    /// ".descarcator-versions" klasöründeki sürümleri.
    func pruneVersions(of name: String, in folder: String, on remote: RemoteConnection) async {
        noteVersionFolder(folder, on: remote.name)
        guard settings.retentionRule.isActive, mayApplyRetention(on: remote.name), let client = await rclone.client else { return }
        await prune(.versions(of: name), in: folder, inside: [RemoteBackup.folderName], on: remote, client: client)
    }

    /// Yükleme bitti: önceki sürüm saklandıysa o dosyanın sürümlerine, klasör yüklemesinde (madde 230) klasörün sürüm
    /// ağacındaki her dosyanın sürümlerine kural uygulanır. - Returns: Kuralı uygulayan görev (yoksa nil).
    @discardableResult
    func pruneVersionsAfterUpload(_ spec: RcloneSpec) -> Task<Void, Never>? {
        guard let backup = spec.backup, let colon = spec.dstFs.firstIndex(of: ":") else { return nil }
        let remote = connection(String(spec.dstFs[..<colon]))
        let path = RemotePath.normalized(String(spec.dstFs[spec.dstFs.index(after: colon)...]))
        guard spec.isDirectory else {
            guard let name = spec.dstRemote else { return nil }
            return Task { await pruneVersions(of: name, in: path, on: remote) }
        }
        // Klasör yüklemesinin sürümleri ".descarcator-versions/<klasör>/<yol>-v…" ağacındadır (`RemoteBackup.item`);
        // yedek klasörü tam bu değilse hiçbir şey kaldırılmaz.
        let folder = RemotePath.parent(path)
        let name = RemotePath.lastComponent(path)
        guard !name.isEmpty, backup.directory == remote.fs + RemotePath.join(RemotePath.join(folder, RemoteBackup.folderName), name) else {
            return nil
        }
        noteVersionFolder(folder, on: remote.name)
        guard settings.retentionRule.isActive, mayApplyRetention(on: remote.name) else { return nil }
        return Task {
            guard let client = await rclone.client else { return }
            await prune(.versionTree, in: folder, inside: [RemoteBackup.folderName, name], on: remote, client: client)
        }
    }

    /// Kuralın `base` altındaki saklama klasöründe (`inside`) seçtiği öğeleri kaldırır: dosyaları bu Mac'te tek bir yerel
    /// klasörde duran bağlantıda Çöp Sepeti'ne (madde 232), sunucuda (kalıcı) yalnızca onay verildiyse. Yapılandırma her
    /// seferinde yeniden okunur; okunamazsa ya da yerel klasör çözülemezse (crypt, union…) hiçbir şey kaldırılmaz.
    /// - Parameters:
    ///   - trashOnly: Yalnızca Çöp Sepeti'ne taşınır, sunucuda hiçbir şey kaldırılmaz (madde 231: çiftin kendi kuralı).
    ///   - dryRun: Yalnızca sayar (madde 231).
    /// - Returns: Kaldırılan (kaldırılacak) öğe sayısı.
    @discardableResult
    func prune(_ scope: RetentionScope, in base: String, inside: [String], on remote: RemoteConnection, rule: RetentionRule? = nil,
               trashOnly: Bool = false, dryRun: Bool = false, protecting: Set<String> = [], client: RcloneClient) async -> Int {
        let rule = rule ?? settings.retentionRule
        guard rule.isActive else { return 0 }
        switch await client.retentionLocation(of: remote.name, workingDirectory: rclone.stateDirectory) {
        case .mac(let root)?:
            return pruneOnMac(scope, root: root, base: base, inside: inside, rule: rule, dryRun: dryRun, protecting: protecting)
        case .server?:
            // Dosyaları bu Mac'te duran türde kayıtlı bir onay olsa da sunucu yolu kullanılmaz.
            guard !trashOnly, hasServerRetentionConsent(remote.name), !RemoteLocality.localTypes.contains(remote.type) else { return 0 }
            return await pruneOnServer(scope, folder: RemotePath.join(base, inside.joined(separator: "/")), on: remote, rule: rule,
                                       dryRun: dryRun, protecting: protecting, client: client)
        case .unresolvedMac?, nil:
            if !dryRun { appLog.info(.transfer, "Retention: skipped a connection whose files are on this Mac but not in one local folder") }
            return 0
        }
    }

    /// Dosyaları bu Mac'te duran bağlantı (madde 232): öğeler Çöp Sepeti'ne, yalnızca gerçek yolları saklama klasörünün
    /// içindeyse (`LocalRetentionFolder`).
    private func pruneOnMac(_ scope: RetentionScope, root: String, base: String, inside: [String], rule: RetentionRule,
                            dryRun: Bool, protecting: Set<String>) -> Int {
        guard let folder = LocalRetentionFolder(root: root, base: base, inside: inside) else { return 0 }
        let selected = switch scope {
        case .versions(let name): Retention.removals(folder.names(directories: false), format: .version(of: name), rule: rule)
        case .versionTree: Retention.versionRemovals(folder.regularFiles(), rule: rule)
        case .syncBackups: Retention.removals(folder.names(directories: true), format: .syncBackup, rule: rule, protecting: protecting)
        }
        if dryRun { return selected.count }
        var moved = 0
        var failed = 0
        for relative in selected {
            guard let item = folder.item(relative, isDirectory: scope == .syncBackups) else {
                failed += 1
                continue
            }
            do {
                try moveToTrash(item)
                moved += 1
            } catch {
                failed += 1
            }
        }
        if moved + failed > 0 {
            appLog.info(.transfer, "Retention: old \(scope == .syncBackups ? "sync backups" : "versions") on a connection whose files are on this Mac were moved to the Trash",
                        detail: "moved: \(moved), failed: \(failed)")
        }
        return moved
    }

    /// Sunucudaki klasörün tam tarih biçimli öğelerinden kurala göre fazlasını kalıcı olarak kaldırır. Kök ve klasörün
    /// dışındaki yollar hiçbir zaman kaldırılmaz.
    private func pruneOnServer(_ scope: RetentionScope, folder: String, on remote: RemoteConnection, rule: RetentionRule,
                               dryRun: Bool, protecting: Set<String>, client: RcloneClient) async -> Int {
        let folder = RemotePath.normalized(folder)
        guard !folder.isEmpty else { return 0 }
        let directories = scope == .syncBackups
        var removed = 0
        var failed = 0
        do {
            guard try await client.stat(remote, path: folder)?.isDirectory == true else { return 0 }
            let entries = scope == .versionTree ? try await client.listRecursively(remote, path: folder) : try await client.list(remote, path: folder)
            // Öğeler klasöre göre yollarıyla; klasörün dışını gösteren öğe sayılmaz.
            var byPath: [String: RemoteEntry] = [:]
            for entry in entries where entry.isDirectory == directories {
                let path = RemotePath.normalized(entry.path)
                guard path.hasPrefix(folder + "/") else { continue }
                let relative = String(path.dropFirst(folder.count + 1))
                if byPath[relative] == nil { byPath[relative] = entry }
            }
            let direct = byPath.keys.filter { !$0.contains("/") }
            let selected = switch scope {
            case .versions(let name): Retention.removals(direct, format: .version(of: name), rule: rule)
            case .versionTree: Retention.versionRemovals(Array(byPath.keys), rule: rule)
            case .syncBackups: Retention.removals(direct, format: .syncBackup, rule: rule, protecting: protecting)
            }
            if dryRun { return selected.count }
            for relative in selected {
                guard let entry = byPath[relative], RemotePath.normalized(entry.path) == RemotePath.join(folder, relative) else { continue }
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
        if !dryRun { touchSession(remote.name) }
        if removed + failed > 0, !dryRun {
            appLog.info(.transfer, "Retention: old \(directories ? "sync backups" : "versions") were removed on a server",
                        detail: "removed: \(removed), failed: \(failed)")
        }
        return removed
    }
}
