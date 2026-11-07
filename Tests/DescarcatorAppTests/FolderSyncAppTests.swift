// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Klasör eşitleme (madde 31): gerçek rclone (kum havuzunda) ve yerel bir `alias` uzağı. Hiçbir dosya kalıcı olarak
/// silinmez ya da üzerine yazılmaz: kaldırılan ve değişen dosyalar yedek klasörlerine taşınır, çakışmalarda iki sürüm de
/// kalır, silme sınırı ve işaret dosyaları çalışmayı durdurur.
extension AppModelTests {
    static func write(_ text: String, to url: URL, modified: Date? = nil) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
    }

    static func files(_ root: URL) -> [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? []).filter { path in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path, isDirectory: &isDirectory) && !isDirectory.boolValue
        }.sorted()
    }

    /// Eşitleme çalışmasının (son) kaydı.
    @MainActor
    static func syncRun(_ model: AppModel) -> TransferRecord? {
        model.records.values.filter { $0.rclone?.sync != nil }.max { $0.addedAt < $1.addedAt }
    }

    @MainActor
    static func compare(_ model: AppModel) async -> SyncPlan? {
        model.compareSyncDraft()
        _ = await waitUntil(model, timeout: 30) {
            if case .comparing = model.syncPairRequest?.plan { false } else { true }
        }
        if case .done(let plan) = model.syncPairRequest?.plan { return plan }
        Issue.record("karşılaştırma: \(String(describing: model.syncPairRequest?.plan))")
        return nil
    }

    /// Bir çalışmayı başlatır ve bitmesini bekler. - Returns: Son çalışmanın kaydı.
    @MainActor
    static func runSync(_ model: AppModel, _ id: UUID) async -> TransferRecord? {
        let before = Set(model.records.keys)
        model.syncNow(id)
        _ = await waitUntil(model, timeout: 60) {
            guard let run = model.records.values.first(where: { !before.contains($0.id) && $0.rclone?.sync != nil }) else { return false }
            return run.status.isFinished
        }
        return model.records.values.first { !before.contains($0.id) && $0.rclone?.sync != nil }
    }

    /// Kısa yollu bir test klasörü: bisync çalışma dosyasını iki yolun çözülmüş adından adlandırır ve testin `alias`
    /// bağlantısı uzun geçici klasör yolunu verir (255 bayt sınırı; uzun yollar `oneWaySync…` testinde reddedilir).
    static func shortFixture() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ds-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return try await Fixture(root: DownloadTrash.resolved(root))
    }

    @Test func twoWaySyncNeverDeletesOrOverwritesForGood() async throws {
        let fixture = try await Self.shortFixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let trash = FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = { try trash.move($0) }
        await model.launch()
        let old = Date(timeIntervalSinceNow: -3_600)
        let server = try await Self.localServer(fixture, files: [:])
        let site = server.appendingPathComponent("site", isDirectory: true)
        let local = fixture.root.appendingPathComponent("Yerel Site", isDirectory: true)
        // Aynı içerik, farklı zamanlar (ilk taban çizgisi rclone v1.75.2'de bir kez yeniden denenir); farklı içerik; yalnızca
        // bir tarafta olanlar; süzgecin atladığı ad.
        try Self.write("ortak", to: local.appendingPathComponent("ortak.txt"), modified: old)
        try Self.write("ortak", to: site.appendingPathComponent("ortak.txt"))
        try Self.write("yerel sürüm", to: local.appendingPathComponent("farkli.txt"))
        try Self.write("sunucu sürümü", to: site.appendingPathComponent("farkli.txt"), modified: old)
        try Self.write("yerel", to: local.appendingPathComponent("yalniz-yerel.txt"))
        try Self.write("sunucu", to: site.appendingPathComponent("alt/yalniz-sunucu.txt"))
        try Self.write("ds", to: local.appendingPathComponent(".DS_Store"))
        for index in 0..<4 { try Self.write("dosya \(index)", to: site.appendingPathComponent("toplu/\(index).txt")) }

        model.beginSyncPair(remote: "yerel", path: "site")
        model.updateSyncDraft {
            $0.localPath = local.path
            $0.mode = .twoWay
        }
        #expect(model.syncDraftProblem(try #require(model.syncPairRequest).draft) == nil)
        // Taban çizgisinin denemesi: hiçbir dosya değişmez, işaret dosyaları konur.
        let plan = try #require(await Self.compare(model))
        #expect(plan.count(.copyToRemote) == 1 && plan.items.contains(.init(action: .copyToRemote, path: "yalniz-yerel.txt")))
        #expect(plan.items.contains(.init(action: .copyToLocal, path: "alt/yalniz-sunucu.txt")) && plan.count(.copyToLocal) == 5)
        #expect(plan.items.contains(.init(action: .replaceRemote, path: "farkli.txt")))
        #expect(Self.text(site.appendingPathComponent("farkli.txt")) == "sunucu sürümü")
        #expect(!FileManager.default.fileExists(atPath: local.appendingPathComponent("alt").path))
        #expect(FileManager.default.fileExists(atPath: local.appendingPathComponent(FolderSync.markerName).path))
        #expect(FileManager.default.fileExists(atPath: site.appendingPathComponent(FolderSync.markerName).path))

        model.saveSyncDraft(runNow: true)
        let id = try #require(model.syncPairs.first?.id)
        #expect(await waitUntil(model, timeout: 60) { Self.syncRun(model)?.status.isFinished == true })
        let baseline = try #require(Self.syncRun(model))
        #expect(baseline.status == .completed, "\(baseline.errorMessage ?? "")")
        #expect(model.syncPair(id)?.hasBaseline == true && model.syncPair(id)?.isReady == true)
        #expect(Self.text(site.appendingPathComponent("farkli.txt")) == "yerel sürüm")
        let remoteBackups = site.appendingPathComponent(FolderSync.backupFolderName)
        #expect(Self.files(remoteBackups).count == 1 && Self.files(remoteBackups).first?.hasSuffix("/farkli.txt") == true)
        #expect(Self.text(remoteBackups.appendingPathComponent(try #require(Self.files(remoteBackups).first))) == "sunucu sürümü")
        #expect(Self.text(local.appendingPathComponent("alt/yalniz-sunucu.txt")) == "sunucu")
        #expect(FileManager.default.fileExists(atPath: site.appendingPathComponent("yalniz-yerel.txt").path))
        #expect(!FileManager.default.fileExists(atPath: site.appendingPathComponent(".DS_Store").path), "süzgeç")
        #expect(!Self.files(local).contains { $0.hasPrefix(FolderSync.backupFolderName) }, "sunucudaki yedekler eşitlenmez")
        // Sunucudan gelen dosya karantinada, kullanıcının kendi dosyası değil.
        #expect(await waitUntil(model, timeout: 10) { DownloadQuarantine.value(of: local.appendingPathComponent("alt/yalniz-sunucu.txt")) != nil })
        #expect(DownloadQuarantine.value(of: local.appendingPathComponent("yalniz-yerel.txt")) == nil)
        #expect(baseline.syncSummary?.copied ?? 0 >= 6)

        // Sunucuda silinen, Mac'te değişen ve iki tarafta değişen dosyalar.
        try FileManager.default.removeItem(at: site.appendingPathComponent("alt/yalniz-sunucu.txt"))
        try Self.write("ortak 2", to: local.appendingPathComponent("ortak.txt"), modified: Date(timeIntervalSinceNow: 60))
        try Self.write("yerel değişiklik", to: local.appendingPathComponent("farkli.txt"), modified: Date(timeIntervalSinceNow: 60))
        try Self.write("sunucu değişikliği!", to: site.appendingPathComponent("farkli.txt"), modified: Date(timeIntervalSinceNow: 120))
        let second = try #require(await Self.runSync(model, id))
        #expect(second.status == .completed, "\(second.errorMessage ?? "")")
        let localBackups = Self.files(model.syncBackups(id))
        #expect(localBackups.count == 1 && localBackups.first?.hasSuffix("/alt/yalniz-sunucu.txt") == true, "\(localBackups)")
        #expect(!FileManager.default.fileExists(atPath: local.appendingPathComponent("alt/yalniz-sunucu.txt").path))
        #expect(Self.text(site.appendingPathComponent("ortak.txt")) == "ortak 2")
        #expect(Self.files(remoteBackups).contains { $0.hasSuffix("/ortak.txt") }, "\(Self.files(remoteBackups))")
        for root in [local, site] {
            #expect(Self.text(root.appendingPathComponent("farkli.local-conflict1.txt")) == "yerel değişiklik")
            #expect(Self.text(root.appendingPathComponent("farkli.remote-conflict1.txt")) == "sunucu değişikliği!")
        }
        #expect(second.syncSummary?.conflicts == 1 && second.syncSummary?.backedUp == 2,
                "\(String(describing: second.syncSummary)) \(Self.files(remoteBackups)) \(localBackups)")
        #expect(model.transfers.first { $0.id == second.id }?.syncSummary == second.syncSummary)
        #expect(await waitUntil(model, timeout: 10) { DownloadQuarantine.value(of: local.appendingPathComponent("farkli.remote-conflict1.txt")) != nil })
        #expect(DownloadQuarantine.value(of: local.appendingPathComponent("farkli.local-conflict1.txt")) == nil)

        // Silme sınırı: sunucuda dosyaların çoğu silinirse çalışma durur, hiçbir şey değişmez.
        model.syncPairs[0].maxDeletePercent = 20
        for index in 0..<4 { try FileManager.default.removeItem(at: site.appendingPathComponent("toplu/\(index).txt")) }
        let stopped = try #require(await Self.runSync(model, id))
        #expect(stopped.status == .failed && stopped.errorMessage == fixture.settings.t(.syncErrorTooManyDeletes, 20))
        #expect(Self.files(local).filter { $0.hasPrefix("toplu/") }.count == 4)
        #expect(model.syncPair(id)?.lastError != nil && model.syncPair(id)?.hasBaseline == true)
        for index in 0..<4 { try Self.write("dosya \(index)", to: site.appendingPathComponent("toplu/\(index).txt")) }

        // İşaret dosyası: sunucudaki klasör boşaltıldıysa (ya da yanlışsa) çalışma durur, Mac'te hiçbir şey kaldırılmaz.
        try FileManager.default.removeItem(at: site.appendingPathComponent(FolderSync.markerName))
        let unmarked = try #require(await Self.runSync(model, id))
        #expect(unmarked.status == .failed && unmarked.errorMessage == fixture.settings.t(.syncErrorMarkerMissing))
        #expect(Self.files(local).contains("ortak.txt") && Self.files(local).contains("yalniz-yerel.txt"))
        #expect(model.syncPair(id)?.hasBaseline == false && model.syncPair(id)?.isReady == false, "yeniden karşılaştırılmalı")
        #expect(!FileManager.default.fileExists(atPath: site.appendingPathComponent(FolderSync.markerName).path), "işaret kendiliğinden konmaz")

        // Yerel yedekler yalnızca istenince ve onaylanınca Çöp Sepeti'ne taşınır.
        model.requestTrashSyncBackups(id)
        let confirm = try #require(model.alert?.action)
        #expect(model.alert?.isDestructive == true && FileManager.default.fileExists(atPath: model.syncBackups(id).path))
        model.alert = nil
        confirm()
        #expect(trash.items.map(\.lastPathComponent) == [id.uuidString] && !FileManager.default.fileExists(atPath: model.syncBackups(id).path))
        model.requestRemoveSyncPair(id)
        let remove = try #require(model.alert?.action)
        remove()
        #expect(model.syncPairs.isEmpty && model.syncPairStore.load().isEmpty)
    }

    @Test func oneWaySyncCopiesOnlyMissingOrNewerFiles() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let server = try await Self.localServer(fixture, files: [:])
        let site = server.appendingPathComponent("yedek", isDirectory: true)
        let local = fixture.root.appendingPathComponent("Belgeler", isDirectory: true)
        try Self.write("yeni", to: local.appendingPathComponent("yeni.txt"))
        try Self.write("yerel daha yeni", to: local.appendingPathComponent("degisen.txt"))
        try Self.write("sunucu eski", to: site.appendingPathComponent("degisen.txt"), modified: Date(timeIntervalSinceNow: -3_600))
        try Self.write("yerel eski", to: local.appendingPathComponent("sunucu-yeni.txt"), modified: Date(timeIntervalSinceNow: -3_600))
        try Self.write("sunucu daha yeni", to: site.appendingPathComponent("sunucu-yeni.txt"))
        try Self.write("yalnız sunucuda", to: site.appendingPathComponent("yalniz-sunucu.txt"))

        model.beginSyncPair(remote: "yerel", path: "yedek")
        model.updateSyncDraft {
            $0.localPath = local.path
            $0.intervalMinutes = 15
        }
        let plan = try #require(await Self.compare(model))
        #expect(Set(plan.items) == [.init(action: .copyToRemote, path: "yeni.txt"), .init(action: .replaceRemote, path: "degisen.txt")])
        // Kaydedilen ama karşılaştırılıp başlatılmayan çift kendiliğinden çalışmaz.
        model.saveSyncDraft(runNow: false)
        let id = try #require(model.syncPairs.first?.id)
        #expect(model.syncPair(id)?.isReady == false && model.syncPair(id)?.isDue() == false)
        model.beginEditSyncPair(id)
        _ = try #require(await Self.compare(model))
        model.saveSyncDraft(runNow: true)
        #expect(await waitUntil(model, timeout: 60) { Self.syncRun(model)?.status.isFinished == true })
        let run = try #require(Self.syncRun(model))
        #expect(run.status == .completed && run.syncSummary == SyncSummary(copied: 2, backedUp: 1, conflicts: 0), "\(String(describing: run.syncSummary)) \(run.errorMessage ?? "")")
        #expect(Self.text(site.appendingPathComponent("degisen.txt")) == "yerel daha yeni")
        #expect(Self.text(site.appendingPathComponent("sunucu-yeni.txt")) == "sunucu daha yeni", "sunucudaki daha yeni dosyanın üzerine yazılmaz")
        #expect(Self.text(site.appendingPathComponent("yalniz-sunucu.txt")) == "yalnız sunucuda", "sunucuda hiçbir şey silinmez")
        let backups = Self.files(site.appendingPathComponent(FolderSync.backupFolderName))
        #expect(backups.count == 1 && backups.first?.hasSuffix("/degisen.txt") == true)

        // Aralık doldu: kendiliğinden çalışır.
        model.syncPairs[0].lastRun = Date(timeIntervalSinceNow: -16 * 60)
        try Self.write("ikinci", to: local.appendingPathComponent("ikinci.txt"))
        #expect(await waitUntil(model, timeout: 60) { FileManager.default.fileExists(atPath: site.appendingPathComponent("ikinci.txt").path) })

        // Sunucudan Mac'e: değişen yerel dosyanın öncekisi uygulamanın yedeğine, gelen dosyalar karantinaya.
        model.beginEditSyncPair(id)
        model.updateSyncDraft {
            $0.mode = .download
            $0.intervalMinutes = nil
        }
        let back = try #require(await Self.compare(model))
        #expect(Set(back.items) == [.init(action: .copyToLocal, path: "yalniz-sunucu.txt"), .init(action: .replaceLocal, path: "sunucu-yeni.txt")])
        model.saveSyncDraft(runNow: true)
        #expect(await waitUntil(model, timeout: 60) { Self.syncRun(model)?.rclone?.sync?.mode == .download && Self.syncRun(model)?.status.isFinished == true })
        #expect(Self.syncRun(model)?.status == .completed)
        #expect(Self.text(local.appendingPathComponent("sunucu-yeni.txt")) == "sunucu daha yeni")
        let localBackups = Self.files(model.syncBackups(id))
        #expect(localBackups.count == 1 && localBackups.first?.hasSuffix("/sunucu-yeni.txt") == true)
        #expect(Self.text(model.syncBackups(id).appendingPathComponent(try #require(localBackups.first))) == "yerel eski")
        #expect(await waitUntil(model, timeout: 10) { DownloadQuarantine.value(of: local.appendingPathComponent("yalniz-sunucu.txt")) != nil })
        #expect(DownloadQuarantine.value(of: local.appendingPathComponent("yeni.txt")) == nil)

        // İki yönlü: rclone'un çalışma dosyası adı (iki yolun çözülmüş hâli) 255 baytı aşarsa çift kurulmaz.
        model.beginEditSyncPair(id)
        model.updateSyncDraft { $0.mode = .twoWay }
        model.compareSyncDraft()
        #expect(await waitUntil(model, timeout: 30) { model.syncPairRequest?.plan == .failed(fixture.settings.t(.syncErrorPathTooLong)) })
        #expect(!FileManager.default.fileExists(atPath: local.appendingPathComponent(FolderSync.markerName).path))
    }

    /// Madde 79, 103 ve 380: yapacak bir şeyi olmayan çalışma geçmişe yazılmaz; sembolik bağlar varsayılanda atlanıp
    /// sayılır, "Bağ olarak aktar" ile `.rclonelink` olur; çıkışta sayılmayan sunucu yedekleri sonra sayılır.
    @Test func syncHistorySymlinkChoicesAndServerBackupRecount() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        fixture.settings.keepTransferHistory = true
        await model.launch()
        let server = try await Self.localServer(fixture, files: [:])
        let site = server.appendingPathComponent("site", isDirectory: true)
        let local = fixture.root.appendingPathComponent("Proje", isDirectory: true)
        try Self.write("a", to: local.appendingPathComponent("a.txt"))
        try FileManager.default.createSymbolicLink(atPath: local.appendingPathComponent("bag.txt").path, withDestinationPath: "a.txt")

        model.beginSyncPair(remote: "yerel", path: "site")
        model.updateSyncDraft { $0.localPath = local.path }
        _ = try #require(await Self.compare(model))
        model.saveSyncDraft(runNow: true)
        #expect(await waitUntil(model, timeout: 60) { Self.syncRun(model)?.status.isFinished == true })
        let first = try #require(Self.syncRun(model))
        #expect(first.status == .completed && first.syncSummary == SyncSummary(copied: 1, skippedLinks: 1), "\(String(describing: first.syncSummary))")
        #expect(Self.files(site) == ["a.txt"], "bağ varsayılanda atlanır")
        #expect(model.summaryText(try #require(first.syncSummary)).contains(fixture.settings.t(.skippedSymlinks, 1)))
        let id = try #require(model.syncPairs.first?.id)
        #expect(model.transferHistory.filter { $0.kind == .folderSync }.count == 1)

        // Yapacak bir şey yok: geçmiş büyümez, listeden kaldırılınca da.
        let idle = try #require(await Self.runSync(model, id))
        #expect(idle.status == .completed && idle.syncSummary?.didWork == false)
        model.recordRemovalInHistory(idle.id, dataTrashed: false)
        #expect(model.transferHistory.filter { $0.kind == .folderSync }.count == 1)

        // Bağ olarak aktar (`:local,links:`): sunucuda `.rclonelink` dosyası. Aynı klasörün önceki işleri rcd'nin Fs
        // önbelleğindedir; seçenek yine uygulanmalı (`_config` `Links` burada uygulanmıyordu).
        model.beginEditSyncPair(id)
        model.updateSyncDraft { $0.symlinks = .links }
        _ = try #require(await Self.compare(model))
        model.saveSyncDraft(runNow: true)
        #expect(await waitUntil(model, timeout: 60) { Self.syncRun(model)?.rclone?.sync?.symlinks == .links && Self.syncRun(model)?.status.isFinished == true })
        #expect(Self.syncRun(model)?.syncSummary?.skippedLinks == nil)
        #expect(Self.files(site) == ["a.txt", "bag.txt.rclonelink"], "\(Self.files(site))")
        #expect(Self.text(site.appendingPathComponent("bag.txt.rclonelink")) == "a.txt")

        // Madde 380: çıkışta biten çalışmanın sunucu yedekleri açılıştan sonra sayılır; not o zamana kadar görünür.
        try Self.write("eski", to: site.appendingPathComponent(FolderSync.backupFolderName + "/2026-01-01 00.00.00.000/x.txt"))
        let last = try #require(Self.syncRun(model))
        var run = try #require(last.rclone?.sync)
        run.remoteBackup = "yerel:site/" + FolderSync.backupFolderName + "/2026-01-01 00.00.00.000"
        let unlisted = SyncSummary(copied: 1, backedUp: 0, remoteBackupsListed: false)
        #expect(model.summaryText(unlisted).contains(fixture.settings.t(.syncServerBackupsNotCounted)))
        model.records[last.id]?.rclone?.sync = run
        model.records[last.id]?.syncSummary = unlisted
        model.updatePair(id) { $0.lastSummary = unlisted }
        model.recountServerSyncBackups()
        #expect(await waitUntil(model, timeout: 30) { model.records[last.id]?.syncSummary == SyncSummary(copied: 1, backedUp: 1) })
        #expect(model.syncPair(id)?.lastSummary == SyncSummary(copied: 1, backedUp: 1))
    }
}

/// Madde 113 ve 103 (2026-11-06'nın kalanları): iki yönlü çakışma kuralı ve Yükle… penceresinin sembolik bağ seçeneği,
/// gerçek rclone ve yerel bir `alias` sunucusuyla.
extension AppModelTests {
    /// Kural seçilince çakışmanın kaybedeni kendi tarafının yedeklerine taşınır, kazanan iki tarafta kalır; çakışma adlı
    /// dosya oluşmaz ve hiçbir sürüm kaybolmaz.
    @Test func twoWayConflictPolicyMovesTheLoserToTheBackups() async throws {
        let fixture = try await Self.shortFixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let server = try await Self.localServer(fixture, files: [:])
        let site = server.appendingPathComponent("site", isDirectory: true)
        let local = fixture.root.appendingPathComponent("Yerel", isDirectory: true)
        let old = Date(timeIntervalSinceNow: -7_200)
        for name in ["a.txt", "b.txt", "c.txt"] {
            try Self.write("ortak " + name, to: local.appendingPathComponent(name), modified: old)
            try Self.write("ortak " + name, to: site.appendingPathComponent(name), modified: old)
        }
        model.beginSyncPair(remote: "yerel", path: "site")
        model.updateSyncDraft {
            $0.localPath = local.path
            $0.mode = .twoWay
            $0.conflictPolicy = .newer
        }
        _ = try #require(await Self.compare(model))
        model.saveSyncDraft(runNow: true)
        let id = try #require(model.syncPairs.first?.id)
        #expect(await waitUntil(model, timeout: 60) { Self.syncRun(model)?.status.isFinished == true })
        #expect(Self.syncRun(model)?.status == .completed && model.syncPair(id)?.conflictPolicy == .newer)

        try Self.write("Mac'te eski", to: local.appendingPathComponent("a.txt"), modified: Date(timeIntervalSinceNow: -60))
        try Self.write("sunucuda yeni", to: site.appendingPathComponent("a.txt"), modified: Date(timeIntervalSinceNow: 60))
        let run = try #require(await Self.runSync(model, id))
        #expect(run.status == .completed, "\(run.errorMessage ?? "")")
        #expect(run.rclone?.sync?.conflictPolicy == .newer)
        for root in [local, site] {
            #expect(Self.text(root.appendingPathComponent("a.txt")) == "sunucuda yeni")
            #expect(!Self.files(root).contains { $0.contains("conflict") }, "\(Self.files(root))")
        }
        let backups = Self.files(model.syncBackups(id))
        #expect(backups.count == 1 && backups.first?.hasSuffix("/a.txt") == true, "\(backups)")
        #expect(Self.text(model.syncBackups(id).appendingPathComponent(try #require(backups.first))) == "Mac'te eski")
        #expect(run.syncSummary?.conflicts == 1 && run.syncSummary?.backedUp == 1, "\(String(describing: run.syncSummary))")
    }

    /// Madde 113, gerçek rclone ile: "yalnızca görseller" kuralı olan iki yönlü çift alt klasörlerdeki görselleri (büyük
    /// harfli uzantılar dahil) iki yöne eşitler, öteki dosyalara iki tarafta da dokunmaz ve denetim dosyası çalışır.
    @Test func twoWayIncludeRuleSyncsOnlyTheChosenKinds() async throws {
        let fixture = try await Self.shortFixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let server = try await Self.localServer(fixture, files: ["site/e.jpg": "e", "site/f.txt": "f"])
        let site = server.appendingPathComponent("site", isDirectory: true)
        let local = fixture.root.appendingPathComponent("Yerel", isDirectory: true)
        for name in ["a.jpg", "c.txt", "alt/b.PNG", "alt/d.pdf"] { try Self.write(name, to: local.appendingPathComponent(name)) }
        model.beginSyncPair(remote: "yerel", path: "site")
        model.updateSyncDraft {
            $0.localPath = local.path
            $0.mode = .twoWay
            $0.includeKinds = [FileKind.image.rawValue]
        }
        _ = try #require(await Self.compare(model))
        model.saveSyncDraft(runNow: true)
        #expect(await waitUntil(model, timeout: 60) { Self.syncRun(model)?.status.isFinished == true })
        let run = try #require(Self.syncRun(model))
        #expect(run.status == .completed, "\(run.errorMessage ?? "")")
        #expect(run.rclone?.sync?.includePatterns?.contains("*.[jJ][pP][gG]") == true)
        let onServer = Self.files(site)
        let onMac = Self.files(local)
        #expect(["a.jpg", "alt/b.PNG", "e.jpg", "f.txt"].allSatisfy(onServer.contains) && !onServer.contains("c.txt")
                && !onServer.contains("alt/d.pdf"), "\(onServer)")
        #expect(["a.jpg", "alt/b.PNG", "alt/d.pdf", "c.txt", "e.jpg"].allSatisfy(onMac.contains) && !onMac.contains("f.txt"), "\(onMac)")
    }

    /// Yükle… penceresinde seçilen seçenek bu yüklemeye yazılır (Ayarlar'dakinin yerine); izlemede bağ döngüsü varsa yükleme
    /// başlamaz ve sunucuya hiçbir şey yazılmaz (rclone döngüyü fark etmez, ölçüldü).
    @Test func uploadWindowChoosesSymlinksAndFollowStopsAtALoop() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let server = try await Self.localServer(fixture, files: ["hedef/.keep": ""])
        #expect(await Self.browse(model, "yerel", path: "hedef") { model.mainBrowser.browser?.entries.map(\.name) == [".keep"] })
        let loop = fixture.root.appendingPathComponent("Dongu", isDirectory: true)
        try Self.write("a", to: loop.appendingPathComponent("alt/a.txt"))
        try FileManager.default.createSymbolicLink(atPath: loop.appendingPathComponent("alt/yukari").path, withDestinationPath: "..")
        let plain = fixture.root.appendingPathComponent("Duz", isDirectory: true)
        try Self.write("b", to: plain.appendingPathComponent("b.txt"))
        try FileManager.default.createSymbolicLink(atPath: plain.appendingPathComponent("bag.txt").path, withDestinationPath: "b.txt")
        #expect(fixture.settings.uploadSymlinks == .skip)

        _ = await model.requestUpload([loop], symlinks: .follow)?.value
        #expect(await waitUntil(model, timeout: 30) { model.records.values.contains { $0.name == "Dongu" && $0.status == .failed } })
        let failed = try #require(model.records.values.first { $0.name == "Dongu" })
        #expect(failed.rclone?.symlinks == .follow && failed.rclone?.jobID == nil)
        #expect(failed.errorMessage == fixture.settings.t(.symlinkLoopError, "alt/yukari"))
        #expect(!FileManager.default.fileExists(atPath: server.appendingPathComponent("hedef/Dongu").path), "sunucuya bir şey yazılmadı")

        _ = await model.requestUpload([plain], symlinks: .links)?.value
        #expect(await waitUntil(model, timeout: 60) { model.records.values.contains { $0.name == "Duz" && $0.status == .completed } })
        #expect(model.records.values.first { $0.name == "Duz" }?.rclone?.symlinks == .links)
        #expect(Self.files(server.appendingPathComponent("hedef/Duz")) == ["b.txt", "bag.txt.rclonelink"])

        // "Descarcator ile Yükle" sayfasının seçeneği de bu yüklemeye yazılır (uploadFromOtherApp → requestUpload).
        try FileManager.default.createDirectory(at: server.appendingPathComponent("ikinci"), withIntermediateDirectories: true)
        model.activateApp = {}
        #expect(await model.uploadFromOtherApp([plain], toRemote: "yerel", folder: "ikinci", symlinks: .links) == .started(1))
        #expect(await waitUntil(model, timeout: 60) {
            model.records.values.filter { $0.name == "Duz" && $0.status == .completed }.count == 2
        })
        #expect(Self.files(server.appendingPathComponent("ikinci/Duz")) == ["b.txt", "bag.txt.rclonelink"])
    }
}
