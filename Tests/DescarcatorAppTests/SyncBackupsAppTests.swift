// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 104: Yedeklere Göz At'ta geri yükleme. Dolu bir yere geri yükleme aynı adlı öğeler sorusunu sorar ve yanıta
/// uyar; hiçbir şeyin üzerine yazılmaz, hiçbir şey kalıcı olarak silinmez (yerine koyma var olan öğeyi testin Çöp Sepeti
/// yerine geçen klasörüne taşır), yedekler değişmez.
@Suite(.serialized)
@MainActor
struct SyncBackupsAppTests {
    private static func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    private static func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    @Test func restoreIntoAnOccupiedPlaceFollowsTheSameNameAnswerAndNeverOverwrites() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let trash = AppModelTests.FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = trash.move
        let local = fixture.root.appendingPathComponent("yerel", isDirectory: true)
        let pair = SyncPair(localPath: local.path, remote: "sunucu", remotePath: "site", mode: .download)
        model.syncPairs = [pair]
        // Yedek yokken sayfa açılmaz, kısa bir bildirim gösterilir.
        model.beginBrowseSyncBackups(pair.id)
        #expect(model.syncBackupsRequest == nil && model.toast?.message == fixture.settings.t(.syncNoBackups))

        let backups = model.syncBackups(pair.id)
        let older = backups.appendingPathComponent("2026-10-26 09.00.00.000/docs/rapor.txt")
        let newer = backups.appendingPathComponent("2026-10-27 09.00.00.000/docs/rapor.txt")
        for (url, content) in [(older, "v1"), (newer, "v2"), (local.appendingPathComponent("docs/rapor.txt"), "şimdiki")] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }
        let current = local.appendingPathComponent("docs/rapor.txt")
        model.beginBrowseSyncBackups(pair.id)
        #expect(model.syncBackupsRequest?.pairID == pair.id)
        let list = await model.syncBackupList(pair.id)
        let versions = await model.syncBackupVersions(of: "docs/rapor.txt", in: list)
        #expect(versions.map { Self.text($0.url) } == ["v2", "v1"], "en yeni önce")

        // Dolu yer: soru sorulur, hiçbir şey değişmez.
        model.requestRestoreSyncBackup(versions[0])
        let question = try #require(model.syncBackupsRequest?.sameName)
        #expect(question.direction == .restore && question.conflicts == ["rapor.txt"] && !question.foldersConflict)
        #expect(Self.text(current) == "şimdiki")
        // Onaysız "yerine koy" hiçbir şey yapmaz (soru kapanır).
        model.resolveSameName(question, choice: .replace)
        #expect(model.syncBackupsRequest?.sameName == nil)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(Self.text(current) == "şimdiki" && trash.items.isEmpty)

        // İkisini de tut: boş bir ad ("rapor 2.txt").
        model.requestRestoreSyncBackup(versions[0])
        model.resolveSameName(try #require(model.syncBackupsRequest?.sameName), choice: .keepBoth)
        let second = local.appendingPathComponent("docs/rapor 2.txt")
        #expect(await Self.waitUntil { Self.text(second) == "v2" })
        #expect(Self.text(current) == "şimdiki" && trash.items.isEmpty)

        // Atla: hiçbir şey kopyalanmaz.
        model.requestRestoreSyncBackup(versions[0])
        let skip = try #require(model.syncBackupsRequest?.sameName?.restore)
        model.syncBackupsRequest?.sameName = nil
        await model.restoreSyncBackup(skip, choice: .skip)
        #expect(!FileManager.default.fileExists(atPath: local.appendingPathComponent("docs/rapor 3.txt").path))

        // Onaylı yerine koyma: var olan dosya önce (testin) Çöp Sepeti'ne, sonra eski sürüm yerine.
        model.requestRestoreSyncBackup(versions[1])
        model.resolveSameName(try #require(model.syncBackupsRequest?.sameName), choice: .replace, replaceConfirmed: true)
        #expect(await Self.waitUntil { Self.text(current) == "v1" })
        #expect(trash.items.map(\.path) == [current.path])
        let trashed = try FileManager.default.contentsOfDirectory(at: trash.folder, includingPropertiesForKeys: nil)
        #expect(trashed.map { Self.text($0) } == ["şimdiki"], "yerine konan dosya Çöp Sepeti'nde, silinmedi")
        #expect(Self.text(older) == "v1" && Self.text(newer) == "v2", "yedekler değişmez")

        // Başka bir klasöre: ad boşsa soru sorulmadan kopyalanır.
        let elsewhere = fixture.root.appendingPathComponent("baska", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        model.requestRestoreSyncBackup(versions[0], to: elsewhere)
        #expect(model.syncBackupsRequest?.sameName == nil)
        #expect(await Self.waitUntil { Self.text(elsewhere.appendingPathComponent("rapor.txt")) == "v2" })

        // Eşitlenen klasör yoksa (diski takılı değil, taşınmış) yolu oluşturulmaz.
        let gone = fixture.root.appendingPathComponent("gitti", isDirectory: true)
        model.syncPairs[0].localPath = gone.path
        model.requestRestoreSyncBackup(versions[0])
        #expect(model.alert?.message == fixture.settings.t(.syncBackupsFolderMissing) && !FileManager.default.fileExists(atPath: gone.path))
        model.alert = nil

        // Hızlı Bakış paylaşılan panelin gösterimiyle; panel kapanınca ve sayfa kapanınca biter.
        model.quickLookSyncBackup(versions[0].url)
        #expect(model.quickLookPresentation == QuickLookPresentation(owner: .syncBackups, items: [versions[0].url], current: versions[0].url))
        model.quickLookPanelClosed(.syncBackups)
        #expect(model.quickLookPresentation == nil)
        model.quickLookSyncBackup(versions[0].url)
        model.closeSyncBackups()
        #expect(model.syncBackupsRequest == nil && model.syncBackupPreviewURL == nil)
    }

    /// Madde 454 ve 494: yerine koyarak geri yüklemenin Çöp Sepeti'ne (fixture'ın sahte Çöp Sepeti'ne) taşıdığı dosya
    /// balonun Geri Al düğmesiyle "ad 2" olarak geri konur; eşitlenen klasöre geri yüklenen dosya bugünün tarihini alır,
    /// başka bir klasöre geri yüklenen yedeğin tarihini korur.
    @Test func replacingRestoreOffersUndoAndARestoreInTheSyncFolderGetsTodaysDate() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let local = fixture.root.appendingPathComponent("yerel", isDirectory: true)
        let pair = SyncPair(localPath: local.path, remote: "sunucu", remotePath: "site", mode: .download)
        model.syncPairs = [pair]
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        let backup = model.syncBackups(pair.id).appendingPathComponent("2026-10-26 09.00.00.000/rapor.txt")
        let current = local.appendingPathComponent("rapor.txt")
        for (url, content) in [(backup, "v1"), (current, "şimdiki")] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: backup.path)
        func modified(_ url: URL) -> Date? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }
        model.beginBrowseSyncBackups(pair.id)
        let versions = await model.syncBackupVersions(of: "rapor.txt", in: await model.syncBackupList(pair.id))
        let started = Date()

        model.requestRestoreSyncBackup(versions[0])
        model.resolveSameName(try #require(model.syncBackupsRequest?.sameName), choice: .replace, replaceConfirmed: true)
        #expect(await Self.waitUntil { model.toast?.putBack.isEmpty == false })
        let toast = try #require(model.toast)
        #expect(Self.text(current) == "v1" && toast.putBack.map(\.original) == [current.path])
        #expect(toast.putBack.allSatisfy { $0.trashed.contains("/Trash.test/") }, "the fixture's fake Trash")
        #expect(try #require(modified(current)) > started.addingTimeInterval(-1) && modified(backup) == old)

        model.undoTrash(toast)
        #expect(Self.text(local.appendingPathComponent("rapor 2.txt")) == "şimdiki" && Self.text(current) == "v1", "never over a name")

        let elsewhere = fixture.root.appendingPathComponent("baska", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        model.requestRestoreSyncBackup(versions[0], to: elsewhere)
        #expect(await Self.waitUntil { Self.text(elsewhere.appendingPathComponent("rapor.txt")) == "v1" })
        #expect(modified(elsewhere.appendingPathComponent("rapor.txt")) == old)
    }

    /// Madde 501: sunucudaki `.descarcator-sync-backups` (gerçek rclone, `alias` bağlantısı) Mac'te yedek olmayan bir
    /// yükleme çiftinde Sunucu kaynağıyla açılır ve yalnızca okunur. Dolu bir yere geri yükleme aynı adlı öğeler sorusunu
    /// sorar; ikisini de tut sürümü var olan indirme yoluyla "ad 2" olarak indirir, eşitlenen klasörde bugünün tarihini
    /// alır. Sunucudaki yedek değişmez, yerel dosyanın üzerine yazılmaz.
    @Test func serverBackupsAreListedReadOnlyAndRestoredThroughTheSameNameFlow() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let stamp = FolderSync.stamp(Date(timeIntervalSinceNow: -86_400))
        let backupPath = "site/" + FolderSync.backupFolderName + "/" + stamp + "/docs/rapor.txt"
        let server = try await AppModelTests.localServer(fixture, files: [backupPath: "v1", "site/docs/rapor.txt": "sunucu"], name: "z231")
        let local = fixture.root.appendingPathComponent("yerel", isDirectory: true)
        let current = local.appendingPathComponent("docs/rapor.txt")
        try FileManager.default.createDirectory(at: current.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("şimdiki".utf8).write(to: current)
        let pair = SyncPair(localPath: local.path, remote: "z231", remotePath: "site", mode: .upload)
        model.syncPairs = [pair]

        model.beginBrowseSyncBackups(pair.id)
        #expect(model.syncBackupsRequest?.source == .server, "Mac'te yedek yok: sunucudakiler açılır")
        let backups = try await model.serverSyncBackups(pair.id)
        #expect(backups.backups.map(\.name) == [stamp])
        let version = try #require(backups.versions(of: "docs/rapor.txt").first)
        #expect(version.remotePath == "site/" + FolderSync.backupFolderName + "/" + stamp + "/docs/rapor.txt" && version.size == 2)

        let started = Date()
        model.requestRestoreSyncBackup(version)
        let question = try #require(model.syncBackupsRequest?.sameName)
        #expect(question.direction == .restore && question.conflicts == ["rapor.txt"] && question.restore?.server != nil)
        model.resolveSameName(question, choice: .keepBoth)
        let second = local.appendingPathComponent("docs/rapor 2.txt")
        #expect(await DescarcatorAppTests.waitUntil(model, timeout: 60) { Self.text(second) == "v1" && model.restoredIntoSyncFolder.isEmpty })
        // İşaret karantina görevinde yazılır: görev bitene dek beklenir.
        #expect(await DescarcatorAppTests.waitUntil(model, timeout: 30) { model.quarantineTasks.isEmpty })
        let modified = (try? FileManager.default.attributesOfItem(atPath: second.path))?[.modificationDate] as? Date
        #expect(try #require(modified) > started.addingTimeInterval(-1), "eşitlenen klasörde geri yükleme anının tarihi")
        #expect(Self.text(current) == "şimdiki")
        #expect(Self.text(server.appendingPathComponent(backupPath)) == "v1", "sunucudaki yedek değişmez")
        #expect(Self.text(server.appendingPathComponent("site/docs/rapor.txt")) == "sunucu")

        // Klasörün dışını gösteren bir sürüm geri yüklenmez.
        var outside = version
        outside.backup.remotePath = "site/docs"
        model.requestRestoreSyncBackup(outside)
        #expect(model.alert?.message == fixture.settings.t(.syncBackupsSourceMissing))
        model.alert = nil
        model.closeSyncBackups()
    }
}
