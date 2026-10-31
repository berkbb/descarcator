// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Saklama kuralı (madde 100): gerçek rclone (kum havuzunda) ve geçici klasördeki bir `alias` bağlantısı; Çöp Sepeti
/// enjekte edilir. Mac'teki yedekler yalnızca başarılı çalışmadan sonra Çöp Sepeti'ne taşınır; sunucuda (kalıcı) yalnızca
/// bağlantıya onay verildiyse kaldırılır; tarih biçimine tam uymayan hiçbir öğeye dokunulmaz.
extension AppModelTests {
    static func folders(_ url: URL) -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter { name in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path, isDirectory: &isDirectory) && isDirectory.boolValue
        })
    }

    @Test func successfulSyncRunsPruneOldBackupsByTheRule() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let trash = FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = { try trash.move($0) }
        fixture.settings.retentionRule = RetentionRule(keepLast: 2)
        await model.launch()
        let server = try await Self.localServer(fixture, files: [:])
        let site = server.appendingPathComponent("yedek", isDirectory: true)
        let remoteBackups = site.appendingPathComponent(FolderSync.backupFolderName, isDirectory: true)
        let local = fixture.root.appendingPathComponent("Belgeler", isDirectory: true)
        try Self.write("bir", to: local.appendingPathComponent("bir.txt"))
        model.beginSyncPair(remote: "yerel", path: "yedek")
        model.updateSyncDraft { $0.localPath = local.path }
        let id = try #require(model.syncPairRequest?.draft.id)
        let localBackups = model.syncBackups(id)
        // Önceki çalışmaların yedekleri (1–4 gün önce) iki tarafta; biçime uymayan bir klasör ve yedek gibi adlandırılmış bir dosya.
        let stamps = (1...4).map { FolderSync.stamp(Date(timeIntervalSinceNow: Double(-$0) * 86_400)) }
        for (index, stamp) in stamps.enumerated() {
            try Self.write("yerel \(index)", to: localBackups.appendingPathComponent(stamp + "/dosya.txt"))
            try Self.write("sunucu \(index)", to: remoteBackups.appendingPathComponent(stamp + "/dosya.txt"))
        }
        for root in [localBackups, remoteBackups] { try Self.write("kullanıcının", to: root.appendingPathComponent("Eski yedekler/not.txt")) }
        let fileNamedLikeABackup = FolderSync.stamp(Date(timeIntervalSinceNow: -10 * 86_400))
        try Self.write("dosya", to: localBackups.appendingPathComponent(fileNamedLikeABackup))
        _ = try #require(await Self.compare(model))

        // Başarısız çalışma (okunamayan dosya): hiçbir yedek kaldırılmaz.
        let unreadable = local.appendingPathComponent("okunmaz.txt")
        try Self.write("okunmaz", to: unreadable)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path)
        model.saveSyncDraft(runNow: true)
        #expect(await waitUntil(model, timeout: 60) { Self.syncRun(model)?.status.isFinished == true })
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadable.path)
        #expect(Self.syncRun(model)?.status == .failed)
        #expect(trash.items.isEmpty && Self.folders(localBackups).count == 5 && Self.folders(remoteBackups).count == 5)

        // Başarılı çalışma: en yeni iki yerel yedek kalır (baytları aynı), eskiler Çöp Sepeti'nde; sunucuda onay yok.
        let succeeded = try #require(await Self.runSync(model, id))
        #expect(succeeded.status == .completed, "\(succeeded.errorMessage ?? "")")
        #expect(Set(trash.items.map(\.lastPathComponent)) == [stamps[2], stamps[3]])
        #expect(Self.folders(localBackups) == [stamps[0], stamps[1], "Eski yedekler"])
        #expect(Self.text(localBackups.appendingPathComponent(stamps[0] + "/dosya.txt")) == "yerel 0")
        #expect(Self.text(localBackups.appendingPathComponent(stamps[1] + "/dosya.txt")) == "yerel 1")
        #expect(Self.text(localBackups.appendingPathComponent(fileNamedLikeABackup)) == "dosya")
        #expect(Self.folders(remoteBackups) == Set(stamps + ["Eski yedekler"]), "onay olmadan sunucuda hiçbir şey kaldırılmaz")

        // Bağlantıya onay verildi: sunucudaki eski yedekler de kaldırılır (kalıcı); kalanlar ve biçime uymayan klasör aynı.
        model.setServerRetentionConsent(true, for: "yerel")
        let consented = try #require(await Self.runSync(model, id))
        #expect(consented.status == .completed, "\(consented.errorMessage ?? "")")
        #expect(Self.folders(remoteBackups) == [stamps[0], stamps[1], "Eski yedekler"])
        #expect(Self.text(remoteBackups.appendingPathComponent(stamps[1] + "/dosya.txt")) == "sunucu 1")
        #expect(trash.items.count == 2, "sunucudaki öğeler Mac'in Çöp Sepeti'nden geçmez")
    }

    @Test func serverVersionsArePrunedOnlyWithConsent() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        fixture.settings.keepRemoteVersions = true
        fixture.settings.retentionRule = RetentionRule(keepLast: 2)
        let model = fixture.model
        await model.launch()
        let old = ["rapor-v2026-10-01-090000-000.txt", "rapor-v2026-10-02-090000-000.txt", "rapor-v2026-10-03-090000-000.txt"]
        let foreign = ["rapor 2-v2026-10-01-090000-000.txt", "rapor.txt.notlar"]
        var files = ["docs/rapor.txt": "şimdiki"]
        for (index, name) in old.enumerated() { files["docs/.descarcator-versions/" + name] = "sürüm \(index)" }
        for name in foreign { files["docs/.descarcator-versions/" + name] = "başka" }
        let server = try await Self.localServer(fixture, files: files)
        let versionsFolder = server.appendingPathComponent("docs/.descarcator-versions", isDirectory: true)
        let remote = try #require(model.remotes.first { $0.name == "yerel" })
        let entry = RemoteEntry(path: "docs/rapor.txt", name: "rapor.txt", size: nil, modified: nil, isDirectory: false, mimeType: nil)
        let request = VersionsRequest(remote: remote, entry: entry)

        // Onay yok: geri yükleme yeni bir sürüm bırakır, hiçbiri kaldırılmaz.
        let versions = try await model.versions(for: request)
        #expect(versions.map(\.name) == Array(old.reversed()))
        try await model.restore(try #require(versions.last), for: request)
        #expect(Self.text(server.appendingPathComponent("docs/rapor.txt")) == "sürüm 0")
        let unconsented = Set(try FileManager.default.contentsOfDirectory(atPath: versionsFolder.path))
        #expect(unconsented.count == 6 && unconsented.isSuperset(of: old + foreign))
        let newest = try #require(unconsented.subtracting(old + foreign).first)

        // Onay verildi: yeni sürümden sonra yalnızca en yeni iki sürüm kalır; başka dosyanın sürümü ve biçime uymayan ad kalır.
        model.setServerRetentionConsent(true, for: "yerel")
        try await model.restore(try #require(versions.first { $0.name == old[1] }), for: request)
        #expect(Self.text(server.appendingPathComponent("docs/rapor.txt")) == "sürüm 1")
        let consented = Set(try FileManager.default.contentsOfDirectory(atPath: versionsFolder.path))
        #expect(consented.count == 4 && consented.isSuperset(of: foreign + [newest]) && consented.isDisjoint(with: old), "\(consented)")
        #expect(Self.text(versionsFolder.appendingPathComponent(newest)) == "şimdiki")
        #expect(foreign.allSatisfy { Self.text(versionsFolder.appendingPathComponent($0)) == "başka" })
        #expect(try await model.versions(for: request).count == 2)
    }
}

/// Ayarlar › Bağlantılar'ın Eski sürümler ve yedekler bölümü (madde 100): en uzun değerlerle, uzun bağlantı adıyla ve
/// onaylı bir bağlantıyla, her dilde birkaç genişlikte.
@Suite struct RetentionLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func retentionSettingsLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.runRetentionSettings(language: language, widths: [520, 600, 760]) }
            exit(code)
        }
        NetworkLayoutTests.report(result)
    }
}

extension WindowLayoutHarness {
    /// - Returns: 0 başarı; 6 genişlik aşıldı ya da görünüm boş.
    static func runRetentionSettings(language: String, widths: [Int]) -> Int32 {
        withLogModel(language: language) { model, settings in
            model.remotesForPreview([RemoteConnection(name: "a connection with a rather long name for the retention settings", type: "sftp"),
                                     RemoteConnection(name: "yerel", type: "alias")])
            settings.retentionRule = RetentionRule(keepLast: 999, keepDaily: 999, keepWeekly: 999, keepMonthly: 999)
            settings.serverRetentionConsent = ["yerel"]
            for width in widths {
                let view = AnyView(Form { RetentionSection() }.formStyle(.grouped).environment(model).environment(settings))
                let code = fitsWidth(view, width: width, minimumHeight: 200, name: "\(language)-settings-retention-\(width)")
                if code != 0 { return code }
            }
            return 0
        }
    }
}
