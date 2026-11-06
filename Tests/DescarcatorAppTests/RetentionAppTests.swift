// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Saklama kuralı (madde 100): gerçek rclone (kum havuzunda); sunucu tarafı yerel bir `rclone serve s3` (dosyaları Mac'te
/// olmayan bir bağlantı türü), Çöp Sepeti enjekte edilir. Mac'teki yedekler yalnızca başarılı çalışmadan sonra Çöp
/// Sepeti'ne taşınır; sunucuda (kalıcı) yalnızca bağlantıya onay verildiyse kaldırılır; dosyaları bu Mac'te duran bir
/// `alias` bağlantısında kayıtlı bir onay olsa da hiçbir şey kaldırılmaz; tarih biçimine tam uymayan hiçbir öğeye dokunulmaz.
extension AppModelTests {
    static func folders(_ url: URL) -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter { name in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path, isDirectory: &isDirectory) && isDirectory.boolValue
        })
    }

    /// `files` (kova içindeki yollar) yazılmış bir `rclone serve s3` ve ona giden "bulut" bağlantısı. Dosyalar sunucu
    /// başlamadan yazılır. - Returns: Sunucunun kök klasörü ("kova" onun içinde).
    static func s3Server(_ fixture: Fixture, files: [String: String]) async throws -> URL {
        let root = fixture.root.appendingPathComponent("s3", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("kova"), withIntermediateDirectories: true)
        for (path, text) in files { try write(text, to: root.appendingPathComponent("kova/" + path)) }
        let (accessKey, secretKey) = ("DESCARCATORTEST0100", "descarcator-test-secret-key-0100")
        let port = try await fixture.serveS3(root, accessKey: accessKey, secretKey: secretKey)
        let draft = ConnectionDraft(name: "bulut", profile: try #require(ConnectionProfile.s3Providers.first { $0.s3Provider == "Rclone" }),
                                    values: [.accessKey: accessKey, .secretKey: secretKey, .endpoint: "http://127.0.0.1:\(port)"])
        try await fixture.model.saveConnection(draft, mode: .new)
        await fixture.model.refreshRemotes()
        return root
    }

    @Test func successfulSyncRunsPruneOldBackupsByTheRule() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let trash = FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = { try trash.move($0) }
        fixture.settings.retentionRule = RetentionRule(keepLast: 2)
        await model.launch()
        // Önceki çalışmaların yedekleri (1–4 gün önce) iki tarafta; biçime uymayan bir klasör ve yedek gibi adlandırılmış bir dosya.
        let stamps = (1...4).map { FolderSync.stamp(Date(timeIntervalSinceNow: Double(-$0) * 86_400)) }
        let backupsPath = "yedek/" + FolderSync.backupFolderName + "/"
        var seeded = [backupsPath + "Eski yedekler/not.txt": "kullanıcının"]
        for (index, stamp) in stamps.enumerated() { seeded[backupsPath + stamp + "/dosya.txt"] = "sunucu \(index)" }
        let server = try await Self.s3Server(fixture, files: seeded)
        let remoteBackups = server.appendingPathComponent("kova/" + backupsPath, isDirectory: true)
        let allRemote = Self.files(remoteBackups)
        #expect(allRemote.count == 5)
        let local = fixture.root.appendingPathComponent("Belgeler", isDirectory: true)
        try Self.write("bir", to: local.appendingPathComponent("bir.txt"))
        model.beginSyncPair(remote: "bulut", path: "kova/yedek")
        model.updateSyncDraft { $0.localPath = local.path }
        let id = try #require(model.syncPairRequest?.draft.id)
        let localBackups = model.syncBackups(id)
        for (index, stamp) in stamps.enumerated() {
            try Self.write("yerel \(index)", to: localBackups.appendingPathComponent(stamp + "/dosya.txt"))
        }
        try Self.write("kullanıcının", to: localBackups.appendingPathComponent("Eski yedekler/not.txt"))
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
        #expect(trash.items.isEmpty && Self.folders(localBackups).count == 5 && Self.files(remoteBackups) == allRemote)

        // Başarılı çalışma: en yeni iki yerel yedek kalır (baytları aynı), eskiler Çöp Sepeti'nde; sunucuda onay yok.
        let succeeded = try #require(await Self.runSync(model, id))
        #expect(succeeded.status == .completed, "\(succeeded.errorMessage ?? "")")
        #expect(Set(trash.items.map(\.lastPathComponent)) == [stamps[2], stamps[3]])
        #expect(Self.folders(localBackups) == [stamps[0], stamps[1], "Eski yedekler"])
        #expect(Self.text(localBackups.appendingPathComponent(stamps[0] + "/dosya.txt")) == "yerel 0")
        #expect(Self.text(localBackups.appendingPathComponent(stamps[1] + "/dosya.txt")) == "yerel 1")
        #expect(Self.text(localBackups.appendingPathComponent(fileNamedLikeABackup)) == "dosya")
        #expect(Self.files(remoteBackups) == allRemote, "onay olmadan sunucuda hiçbir şey kaldırılmaz")

        // Bağlantıya onay verildi: sunucudaki eski yedekler de kaldırılır (kalıcı); kalanlar ve biçime uymayan klasör aynı.
        model.setServerRetentionConsent(true, for: "bulut")
        #expect(fixture.settings.serverRetentionConsent == ["bulut"])
        let consented = try #require(await Self.runSync(model, id))
        #expect(consented.status == .completed, "\(consented.errorMessage ?? "")")
        #expect(Self.files(remoteBackups) == [stamps[0] + "/dosya.txt", stamps[1] + "/dosya.txt", "Eski yedekler/not.txt"].sorted(),
                "\(Self.files(remoteBackups))")
        #expect(Self.text(remoteBackups.appendingPathComponent(stamps[1] + "/dosya.txt")) == "sunucu 1")
        #expect(trash.items.count == 2, "sunucudaki öğeler Mac'in Çöp Sepeti'nden geçmez")
    }

    @Test func serverVersionsArePrunedOnlyWithConsentAndGoToTheTrashOnThisMac() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        fixture.settings.keepRemoteVersions = true
        fixture.settings.retentionRule = RetentionRule(keepLast: 2)
        let model = fixture.model
        let trash = FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = { try trash.move($0) }
        await model.launch()
        let old = ["rapor-v2026-10-01-090000-000.txt", "rapor-v2026-10-02-090000-000.txt", "rapor-v2026-10-03-090000-000.txt"]
        let foreign = ["rapor 2-v2026-10-01-090000-000.txt", "rapor.txt.notlar"]
        var files = ["docs/rapor.txt": "şimdiki"]
        for (index, name) in old.enumerated() { files["docs/.descarcator-versions/" + name] = "sürüm \(index)" }
        for name in foreign { files["docs/.descarcator-versions/" + name] = "başka" }

        // Dosyaları bu Mac'te duran bağlantı (alias): onay verilmez, kayıtlı bir onay olsa da sürümleri kalıcı olarak silinmez;
        // madde 232'den beri fazlası Çöp Sepeti'ne taşınır (onaysız), başka dosyanın sürümü ve biçime uymayan ad kalır.
        let mac = try await Self.localServer(fixture, files: files)
        let macVersions = mac.appendingPathComponent("docs/.descarcator-versions", isDirectory: true)
        model.setServerRetentionConsent(true, for: "yerel")
        #expect(fixture.settings.serverRetentionConsent.isEmpty, "bu Mac'teki bağlantıya onay verilmez")
        fixture.settings.serverRetentionConsent = ["yerel"]
        let macRemote = try #require(model.remotes.first { $0.name == "yerel" })
        let macEntry = RemoteEntry(path: "docs/rapor.txt", name: "rapor.txt", size: nil, modified: nil, isDirectory: false, mimeType: nil)
        let macRequest = VersionsRequest(remote: macRemote, entry: macEntry)
        try await model.restore(try #require(try await model.versions(for: macRequest).last), for: macRequest)
        #expect(Self.text(mac.appendingPathComponent("docs/rapor.txt")) == "sürüm 0")
        let macKept = Set(try FileManager.default.contentsOfDirectory(atPath: macVersions.path))
        #expect(macKept.count == 4 && macKept.isSuperset(of: foreign + [old[2]]) && macKept.isDisjoint(with: old.prefix(2)), "\(macKept)")
        #expect(Set(trash.items.map(\.lastPathComponent)) == Set(old.prefix(2)))
        fixture.settings.serverRetentionConsent = []

        let server = try await Self.s3Server(fixture, files: files)
        let versionsFolder = server.appendingPathComponent("kova/docs/.descarcator-versions", isDirectory: true)
        let remote = try #require(model.remotes.first { $0.name == "bulut" })
        let entry = RemoteEntry(path: "kova/docs/rapor.txt", name: "rapor.txt", size: nil, modified: nil, isDirectory: false, mimeType: nil)
        let request = VersionsRequest(remote: remote, entry: entry)

        // Onay yok: geri yükleme yeni bir sürüm bırakır, hiçbiri kaldırılmaz.
        let versions = try await model.versions(for: request)
        #expect(versions.map(\.name) == Array(old.reversed()))
        try await model.restore(try #require(versions.last), for: request)
        #expect(Self.text(server.appendingPathComponent("kova/docs/rapor.txt")) == "sürüm 0")
        let unconsented = Set(try FileManager.default.contentsOfDirectory(atPath: versionsFolder.path))
        #expect(unconsented.count == 6 && unconsented.isSuperset(of: old + foreign), "\(unconsented)")
        let newest = try #require(unconsented.subtracting(old + foreign).first)

        // Onay verildi: yeni sürümden sonra yalnızca en yeni iki sürüm kalır; başka dosyanın sürümü ve biçime uymayan ad kalır.
        model.setServerRetentionConsent(true, for: "bulut")
        #expect(fixture.settings.serverRetentionConsent == ["bulut"])
        try await model.restore(try #require(versions.first { $0.name == old[1] }), for: request)
        #expect(Self.text(server.appendingPathComponent("kova/docs/rapor.txt")) == "sürüm 1")
        let consented = Set(try FileManager.default.contentsOfDirectory(atPath: versionsFolder.path))
        #expect(consented.count == 4 && consented.isSuperset(of: foreign + [newest]) && consented.isDisjoint(with: old), "\(consented)")
        #expect(Self.text(versionsFolder.appendingPathComponent(newest)) == "şimdiki")
        #expect(foreign.allSatisfy { Self.text(versionsFolder.appendingPathComponent($0)) == "başka" })
        #expect(try await model.versions(for: request).count == 2)
    }

    /// Madde 230, 231, 232: düşürülen kural önce önizlenir ve onaylanana dek hiçbir şey kaldırılmaz; sonra bir klasör
    /// yüklemesinin sürüm ağacı dosya dosya inceltilir: dosyaları bu Mac'te duran `alias`ta Çöp Sepeti'ne, sunucuda yalnızca
    /// onayla (kalıcı). Ağacın dışındaki sürümler ve biçime uymayan dosya kalır.
    @Test func folderUploadVersionsArePrunedPerFileAfterAPreviewedRule() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let trash = FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = { try trash.move($0) }
        fixture.settings.keepRemoteVersions = true
        await model.launch()
        let days = ["2026-10-01-090000-000", "2026-10-02-090000-000", "2026-10-03-090000-000"]
        let tree = "docs/.descarcator-versions/site/"
        var files = ["docs/site/index.html": "şimdiki", tree + "notlar.txt": "kullanıcının"]
        for (index, day) in days.enumerated() {
            files[tree + "index-v\(day).html"] = "index \(index)"
            files[tree + "css/app-v\(day).css"] = "app \(index)"
            files["docs/.descarcator-versions/rapor-v\(day).txt"] = "rapor \(index)"
        }
        let kept = ["css/app-v\(days[2]).css", "index-v\(days[2]).html", "notlar.txt"]
        let mac = try await Self.localServer(fixture, files: files)
        let macRemote = try #require(model.remotes.first { $0.name == "yerel" })
        let local = fixture.root.appendingPathComponent("site", isDirectory: true)
        try Self.write("yeni", to: local.appendingPathComponent("index.html"))
        func upload(to remote: RemoteConnection, folder: String) -> RcloneSpec {
            var spec = RcloneSpec.upload(local, isDirectory: true, to: remote, folder: folder)
            spec.backup = RemoteBackup.item(named: "site", isDirectory: true, in: folder, on: remote)
            return spec
        }
        model.noteVersionFolder("docs", on: "yerel")

        // Kapalıdan açılan kural düşürülmüştür: önce sayılır, onaylanana dek eski kural (kapalı) geçerlidir.
        model.proposeRetentionRule(RetentionRule(keepLast: 1))
        #expect(model.pendingRetentionRule == RetentionRule(keepLast: 1) && fixture.settings.retentionRule == .off)
        #expect(await waitUntil(model, timeout: 30) { model.retentionPreview != nil })
        #expect(model.retentionPreview == RetentionPreview(backups: 0, versions: 6))
        #expect(model.pruneVersionsAfterUpload(upload(to: macRemote, folder: "docs")) == nil)
        #expect(trash.items.isEmpty && Self.files(mac.appendingPathComponent("docs/.descarcator-versions")).count == 10)
        model.confirmPendingRetentionRule()
        #expect(fixture.settings.retentionRule == RetentionRule(keepLast: 1) && model.pendingRetentionRule == nil)
        // Daha çok tutan kural önizlemesiz hemen geçerlidir.
        model.proposeRetentionRule(RetentionRule(keepLast: 1, keepDaily: 1))
        #expect(model.pendingRetentionRule == nil && fixture.settings.retentionRule == RetentionRule(keepLast: 1, keepDaily: 1))
        // Yedek klasörü klasör yüklemesinin ağacı değilse hiçbir şey kaldırılmaz.
        var elsewhere = upload(to: macRemote, folder: "docs")
        elsewhere.backup = RemoteBackup(directory: "yerel:docs/.descarcator-versions", suffix: "-v2026-10-04-090000-000")
        #expect(model.pruneVersionsAfterUpload(elsewhere) == nil)

        // Dosyaları bu Mac'te (madde 232): her dosyanın en yeni sürümü kalır, eskiler Çöp Sepeti'ne.
        await model.pruneVersionsAfterUpload(upload(to: macRemote, folder: "docs"))?.value
        #expect(Self.files(mac.appendingPathComponent(tree)) == kept)
        #expect(trash.items.count == 4)
        #expect(Self.files(mac.appendingPathComponent("docs/.descarcator-versions")).filter { $0.hasPrefix("rapor") }.count == 3)
        #expect(Self.text(mac.appendingPathComponent(tree + "css/app-v\(days[2]).css")) == "app 2")

        // Sunucu: onay olmadan hiçbir şey; onaydan sonra aynı inceltme kalıcıdır ve Çöp Sepeti'nden geçmez.
        let server = try await Self.s3Server(fixture, files: files.filter { $0.key.hasPrefix(tree) })
        let remote = try #require(model.remotes.first { $0.name == "bulut" })
        let serverTree = server.appendingPathComponent("kova/" + tree)
        #expect(model.pruneVersionsAfterUpload(upload(to: remote, folder: "kova/docs")) == nil, "onay yok")
        #expect(Self.files(serverTree).count == 7)
        model.setServerRetentionConsent(true, for: "bulut")
        await model.pruneVersionsAfterUpload(upload(to: remote, folder: "kova/docs"))?.value
        #expect(Self.files(serverTree) == kept, "\(Self.files(serverTree))")
        #expect(trash.items.count == 4)
    }

    /// Madde 231: çiftin kendi kuralı genel kuralın yerine geçer, aynı önizlemeden geçer ve yalnızca Çöp Sepeti'ne taşır:
    /// onay verilen sunucudaki yedekleri kalır. Genel kuralın önizlemesi o çifti saymaz; genel kurala dönmek sunucuyu yeniden
    /// açtığı için önizlenir. Eski kayıtlar (anahtar yok) genel kurala uyar.
    @Test func pairRetentionRuleOverridesTheGlobalRuleAndOnlyMovesToTheTrash() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let trash = FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = { try trash.move($0) }
        fixture.settings.retentionRule = RetentionRule(keepLast: 2)
        await model.launch()
        let stamps = (1...3).map { FolderSync.stamp(Date(timeIntervalSinceNow: Double(-$0) * 86_400)) }
        let backupsPath = "yedek/" + FolderSync.backupFolderName + "/"
        var seeded: [String: String] = [:]
        for (index, stamp) in stamps.enumerated() { seeded[backupsPath + stamp + "/dosya.txt"] = "sunucu \(index)" }
        let server = try await Self.s3Server(fixture, files: seeded)
        let remoteBackups = server.appendingPathComponent("kova/" + backupsPath, isDirectory: true)
        model.setServerRetentionConsent(true, for: "bulut")
        let local = fixture.root.appendingPathComponent("Belgeler", isDirectory: true)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        let pair = SyncPair(localPath: local.path, remote: "bulut", remotePath: "kova/yedek", mode: .upload)
        model.syncPairs = [pair]
        let localBackups = model.syncBackups(pair.id)
        for (index, stamp) in stamps.enumerated() { try Self.write("yerel \(index)", to: localBackups.appendingPathComponent(stamp + "/dosya.txt")) }
        let legacy = try JSONDecoder().decode(SyncPair.self, from: JSONSerialization.data(withJSONObject: [
            "id": pair.id.uuidString, "localPath": local.path, "remote": "bulut", "mode": "upload"]))
        #expect(legacy.retentionRule == nil && model.retentionRule(for: legacy) == RetentionRule(keepLast: 2))

        // Daha az tutan kendi kuralı önce sayılır: Mac'te 2 yedek; sunucudakiler (kalıcı) sayılmaz.
        model.proposePairRetentionRule(RetentionRule(keepLast: 1), for: pair.id)
        #expect(model.pendingPairRetention == PendingPairRetention(pairID: pair.id, rule: RetentionRule(keepLast: 1)))
        #expect(await waitUntil(model, timeout: 30) { model.retentionPreview != nil })
        #expect(model.retentionPreview == RetentionPreview(backups: 2, versions: 0))
        #expect(model.syncPair(pair.id)?.retentionRule == nil && trash.items.isEmpty)
        model.confirmPendingRetentionRule()
        #expect(model.syncPair(pair.id)?.retentionRule == RetentionRule(keepLast: 1) && model.pendingPairRetention == nil)
        #expect(model.syncPairStore.load().first?.retentionRule == RetentionRule(keepLast: 1))

        // Genel kuralın önizlemesi kendi kuralı olan çifti saymaz.
        model.proposeRetentionRule(RetentionRule(keepLast: 1))
        #expect(await waitUntil(model, timeout: 30) { model.retentionPreview != nil })
        #expect(model.retentionPreview == RetentionPreview(backups: 0, versions: 0))
        model.cancelPendingRetentionRule()
        #expect(fixture.settings.retentionRule == RetentionRule(keepLast: 2))

        // Uygulama: Mac'te en yeni yedek kalır, eskiler Çöp Sepeti'nde; onaylı sunucuda bile hiçbir şey kaldırılmaz.
        #expect(model.pruneLocalSyncBackups(pair.id) == 2)
        #expect(Self.folders(localBackups) == [stamps[0]] && trash.items.count == 2)
        let client = try #require(await model.rclone.client)
        let run = SyncRun.make(try #require(model.syncPair(pair.id)), backups: model.syncBackupsDirectory, links: model.syncLinksDirectory,
                               workdir: model.syncWorkDirectory)
        await model.pruneServerSyncBackups(run, client: client)
        #expect(Self.files(remoteBackups).count == 3)

        // Genel kurala dönmek onaylı sunucuyu yeniden açar: önizlenir (sunucuda 1), vazgeçilince kendi kuralı kalır.
        model.proposePairRetentionRule(nil, for: pair.id)
        #expect(model.pendingPairRetention == PendingPairRetention(pairID: pair.id, rule: nil))
        #expect(await waitUntil(model, timeout: 30) { model.retentionPreview != nil })
        #expect(model.retentionPreview == RetentionPreview(backups: 1, versions: 0))
        model.cancelPendingRetentionRule()
        #expect(model.syncPair(pair.id)?.retentionRule == RetentionRule(keepLast: 1) && Self.files(remoteBackups).count == 3)
    }
}

/// Ayarlar › Bağlantılar'ın Eski sürümler ve yedekler bölümü (madde 100): en uzun değerlerle, uzun bağlantı adıyla ve
/// anahtarı gösterilmeyen bir bu-Mac bağlantısıyla (notuyla), her dilde birkaç genişlikte.
@Suite struct RetentionLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func retentionSettingsLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runRetentionSettings(language: language, widths: [520, 600, 760]) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }
}

extension WindowLayoutHarness {
    /// - Returns: 0 başarı; 6 genişlik aşıldı ya da görünüm boş.
    static func runRetentionSettings(language: String, widths: [Int]) -> Int32 {
        withLogModel(language: language) { model, settings in
            model.remotesForPreview([RemoteConnection(name: "a connection with a rather long name for the retention settings", type: "sftp"),
                                     RemoteConnection(name: "yerel", type: "alias")])
            settings.retentionRule = RetentionRule(keepLast: 999, keepDaily: 999, keepWeekly: 999, keepMonthly: 999)
            settings.serverRetentionConsent = ["a connection with a rather long name for the retention settings"]
            // Madde 231: düşürülen kuralın önizlemesi, en uzun sayılarla.
            model.pendingRetentionRule = RetentionRule(keepLast: 1)
            model.retentionPreview = RetentionPreview(backups: 999_999, versions: 999_999)
            // Madde 231: uzun adlı bir çiftin kendi kuralı, notu ve bekleyen önizlemesi.
            var pair = SyncPair(localPath: "/Users/test/A local folder with a rather long name for the retention settings",
                                remote: "a connection with a rather long name for the retention settings",
                                remotePath: "a remote folder/with a long path", mode: .twoWay)
            pair.retentionRule = RetentionRule(keepLast: 999, keepDaily: 999, keepWeekly: 999, keepMonthly: 999)
            model.syncPairs = [pair]
            for target in [nil, pair.id] {
                model.retentionTargetPair = target
                if target != nil {
                    model.pendingPairRetention = PendingPairRetention(pairID: pair.id, rule: RetentionRule(keepLast: 1))
                    model.retentionPreview = RetentionPreview(backups: 999_999, versions: 0)
                }
                for width in widths {
                    let view = AnyView(Form { RetentionSection() }.formStyle(.grouped).environment(model).environment(settings))
                    let name = "\(language)-settings-retention\(target == nil ? "" : "-pair")-\(width)"
                    let code = fitsWidth(view, width: width, minimumHeight: 200, name: name)
                    if code != 0 { return code }
                }
            }
            return 0
        }
    }
}
