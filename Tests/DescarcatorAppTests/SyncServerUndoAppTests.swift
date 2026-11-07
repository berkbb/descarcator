// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 501: gerçek rclone ve bir `alias` bağlantısıyla bir yükleme çalışması, sunucuda geri alınır. Çalışma yüklediklerini
/// kaydeder; onay neyin nereye taşınacağını sayılarıyla söyler; onaydan sonra yalnızca sunucu tarafı taşımalar yapılır:
/// yüklenenler yeni, tarihli bir yedek klasörüne, çalışmanın değiştirdiği dosyanın önceki sürümü yerine. Çalışmadan sonra
/// değişen dosya kalır, hiçbir şey silinmez, geri alma bir kez sunulur.
extension AppModelTests {
    @Test func serverUndoOfAnUploadRunMovesOnlyOnTheServerAfterTheConfirmation() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let server = try await Self.localServer(fixture, files: [:], name: "z501u")
        let site = server.appendingPathComponent("site", isDirectory: true)
        let local = fixture.root.appendingPathComponent("Belgeler", isDirectory: true)
        let hourAgo = Date(timeIntervalSinceNow: -3_600)
        try Self.write("yeni", to: local.appendingPathComponent("yeni.txt"))
        try Self.write("derin", to: local.appendingPathComponent("alt/derin.txt"))
        try Self.write("yerel daha yeni", to: local.appendingPathComponent("degisen.txt"))
        try Self.write("sunucu eski", to: site.appendingPathComponent("degisen.txt"), modified: hourAgo)
        try Self.write("yalnız sunucuda", to: site.appendingPathComponent("kalan.txt"))
        let pair = SyncPair(localPath: local.path, remote: "z501u", remotePath: "site", mode: .upload, confirmed: true)
        model.syncPairs = [pair]

        let run = try #require(await Self.runSync(model, pair.id))
        #expect(run.status == .completed, "\(run.errorMessage ?? "")")
        let undo = try #require(model.syncPair(pair.id)?.lastRunServerUndo)
        #expect(undo.uploaded.map { Set($0.keys) } == ["yeni.txt", "alt/derin.txt", "degisen.txt"])
        #expect(Self.text(site.appendingPathComponent(FolderSync.backupFolderName + "/" + undo.backup + "/degisen.txt")) == "sunucu eski")
        #expect(model.canUndoLastSyncRunOnServer(try #require(model.syncPair(pair.id))))
        // Çalışmadan sonra sunucuda değişen dosya.
        try Self.write("sonra değişti", to: site.appendingPathComponent("alt/derin.txt"))
        let before = Self.files(site).count

        let now = Date()
        model.clock = { now }
        model.requestUndoLastSyncRunOnServer(pair.id)
        #expect(await waitUntil(model, timeout: 30) { model.alert != nil })
        let alert = try #require(model.alert)
        let into = "z501u:site/" + FolderSync.backupFolderName + "/" + FolderSync.stamp(now)
        let from = "z501u:site/" + FolderSync.backupFolderName + "/" + undo.backup
        #expect(alert.title == fixture.settings.t(.syncUndoServerTitle))
        #expect(alert.message == fixture.settings.t(.syncUndoServerMessageUpload, 2, into, 1, from), "\(alert.message)")
        #expect(Self.files(site).count == before && Self.text(site.appendingPathComponent("yeni.txt")) == "yeni", "nothing moves before the confirmation")
        let confirm = try #require(alert.action)
        model.alert = nil
        confirm()

        let done = fixture.settings.t(.syncUndoServerDone, 2, 1, 1)
        #expect(await waitUntil(model, timeout: 60) { model.shownToasts.contains(done) }, "\(model.shownToasts)")
        let aside = site.appendingPathComponent(FolderSync.backupFolderName + "/" + FolderSync.stamp(now), isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: site.appendingPathComponent("yeni.txt").path))
        #expect(Self.text(aside.appendingPathComponent("yeni.txt")) == "yeni")
        #expect(Self.text(site.appendingPathComponent("degisen.txt")) == "sunucu eski")
        #expect(Self.text(aside.appendingPathComponent("degisen.txt")) == "yerel daha yeni")
        #expect(Self.text(site.appendingPathComponent("alt/derin.txt")) == "sonra değişti", "changed after the run: stays")
        #expect(Self.text(site.appendingPathComponent("kalan.txt")) == "yalnız sunucuda")
        #expect(Self.files(site).count == before, "nothing on the server is deleted")
        #expect(Self.text(local.appendingPathComponent("yeni.txt")) == "yeni", "this Mac is not touched")
        let stored = try #require(model.syncPair(pair.id))
        #expect(stored.lastRunServerUndo == nil && !model.canUndoLastSyncRunOnServer(stored))
        #expect(model.syncPairStore.load().first?.lastRunServerUndo == nil, "offered once, also after a relaunch")
    }

    /// Çalışmanın sunucuda oluşturduğu klasör (`yeni/derin`) geri almada kenara koyma klasörüne taşınır; geri yüklenen dosyanın
    /// klasörü (`var`, çalışmadan önce vardı) yerinde kalır. Sonuç balonu klasörleri sayar; hiçbir şey silinmez.
    @Test func z702ServerUndoSetsAsideTheFoldersTheRunCreated() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let server = try await Self.localServer(fixture, files: [:], name: "z702")
        let site = server.appendingPathComponent("site", isDirectory: true)
        let local = fixture.root.appendingPathComponent("Belgeler", isDirectory: true)
        let hourAgo = Date(timeIntervalSinceNow: -3_600)
        try Self.write("derin", to: local.appendingPathComponent("yeni/derin/a.txt"))
        try Self.write("yerel daha yeni", to: local.appendingPathComponent("var/eski.txt"))
        try Self.write("ikinci", to: local.appendingPathComponent("var/yeni2.txt"))
        try Self.write("sunucu eski", to: site.appendingPathComponent("var/eski.txt"), modified: hourAgo)
        // 2026-11-07: çalışmadan önce boş olan sunucu klasörü (çalışma içine yükler) yerinde kalır.
        try FileManager.default.createDirectory(at: site.appendingPathComponent("bos"), withIntermediateDirectories: true)
        try Self.write("bosa", to: local.appendingPathComponent("bos/c.txt"))
        let pair = SyncPair(localPath: local.path, remote: "z702", remotePath: "site", mode: .upload, confirmed: true)
        model.syncPairs = [pair]

        let run = try #require(await Self.runSync(model, pair.id))
        #expect(run.status == .completed, "\(run.errorMessage ?? "")")
        let undo = try #require(model.syncPair(pair.id)?.lastRunServerUndo)
        #expect(undo.uploaded.map { Set($0.keys) } == ["yeni/derin/a.txt", "var/eski.txt", "var/yeni2.txt", "bos/c.txt"])
        #expect(undo.newFolders == ["yeni", "yeni/derin"], "only the folders the run created are proven")
        let before = Self.files(site).count

        let now = Date()
        model.clock = { now }
        model.requestUndoLastSyncRunOnServer(pair.id)
        #expect(await waitUntil(model, timeout: 30) { model.alert != nil })
        let confirm = try #require(model.alert?.action)
        model.alert = nil
        confirm()

        let done = fixture.settings.t(.syncUndoServerDoneFolders, 4, 1, 0, 1, 0)
        #expect(await waitUntil(model, timeout: 60) { model.shownToasts.contains(done) }, "\(model.shownToasts)")
        let aside = site.appendingPathComponent(FolderSync.backupFolderName + "/" + FolderSync.stamp(now), isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: site.appendingPathComponent("yeni").path), "the created folder is set aside")
        #expect(Self.text(aside.appendingPathComponent("yeni/derin/a.txt")) == "derin")
        #expect(Self.text(site.appendingPathComponent("var/eski.txt")) == "sunucu eski")
        #expect(Self.text(aside.appendingPathComponent("var/eski.txt")) == "yerel daha yeni")
        #expect(Self.text(aside.appendingPathComponent("var/yeni2.txt")) == "ikinci")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: site.appendingPathComponent("var").path)) ?? []) == ["eski.txt"],
                "the folder that was there before stays")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: site.appendingPathComponent("bos").path)) ?? ["?"]).isEmpty,
                "the folder that was empty before the run stays, empty")
        #expect(Self.text(aside.appendingPathComponent("bos/c.txt")) == "bosa")
        #expect(Self.files(site).count == before, "nothing on the server is deleted")
    }
}

