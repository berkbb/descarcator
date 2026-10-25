// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Sunucudaki dosyalarla çalışma (madde 28, 47, 7, 43, 42, 35, 38, 39): uygulama modeli, gerçek motorlar ve yerel
/// `rclone serve ftp/s3` sunucuları. `AppModelTests` ile aynı sırada (tek tek) çalışır.
extension AppModelTests {
    /// Yerel bir FTP sunucusu ve ona bağlı "barindirma" bağlantısı (web barındırma gibi: public_html).
    @MainActor
    static func hosting(_ fixture: Fixture, files: [String: String] = [:]) async throws -> (served: URL, remote: String) {
        let served = fixture.root.appendingPathComponent("hosting", isDirectory: true)
        for (path, text) in files {
            let url = served.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try FileManager.default.createDirectory(at: served.appendingPathComponent("public_html"), withIntermediateDirectories: true)
        let (_, port) = try await fixture.serveFTP(served, user: "deneme", password: "deneme-parola")
        try await fixture.model.saveConnection(ConnectionDraft(name: "barindirma", profile: .ftp, values: [
            .host: "127.0.0.1", .port: String(port), .user: "deneme", .password: "deneme-parola",
        ]), mode: .new)
        return (served, "barindirma")
    }

    @MainActor
    static func browse(_ model: AppModel, _ remote: String, path: String, until condition: @escaping () -> Bool) async -> Bool {
        model.sidebarSelection = .remote(remote)
        model.selectRemote(remote)
        model.navigate(to: path)
        return await waitUntil(model, timeout: 15) { model.browser?.path == path && model.browser?.isLoading == false && condition() }
    }

    static func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    static func permissions(_ url: URL) -> Int? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber)?.intValue
    }

    static func contents(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    /// Düzenleyiciler gibi kaydeder: yeni dosya yazılır ve adı kopyanın üzerine değiştirilir.
    static func save(_ text: String, over file: URL) throws {
        let temporary = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).kayit")
        try Data(text.utf8).write(to: temporary)
        guard rename(temporary.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Çöp Sepeti yerine testin kendi klasörüne taşır (kullanıcının Çöp Sepeti'ne dokunulmaz).
    final class FakeTrash {
        let folder: URL
        var items: [URL] = []
        init(_ folder: URL) { self.folder = folder }
        func move(_ url: URL) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            items.append(url)
        }
    }

    /// Madde 47: onaylanan yükleme aynı boyutlu dosyanın da üzerine yazar ve öncekini ".descarcator-versions"ta saklar;
    /// sürümler listelenir ve geri yüklenir; ayar kapalıysa sürüm saklanmaz. S3'te sunucu sürüm listelemeyi desteklemese de
    /// (yerel `rclone serve s3`: NotImplemented) Descarcator'ın sürümleri gösterilir.
    @Test func replacedFilesKeepTheirPreviousVersions() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let (served, remote) = try await Self.hosting(fixture, files: ["public_html/index.php": "<?php echo 1;"])
        #expect(await Self.browse(model, remote, path: "public_html") { model.browser?.entries.map(\.name) == ["index.php"] })
        let local = fixture.root.appendingPathComponent("yerel/index.php")
        try FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("<?php echo 2;".utf8).write(to: local)

        model.requestUpload([local])
        let alert = try #require(model.alert)
        #expect(alert.isDestructive && alert.message.contains(".descarcator-versions"))
        let replace = try #require(alert.action)
        model.alert = nil
        replace()
        #expect(await waitUntil(model) { model.transfers.contains { $0.direction == .upload && $0.status == .completed } })
        #expect(Self.text(served.appendingPathComponent("public_html/index.php")) == "<?php echo 2;")
        let versionsFolder = served.appendingPathComponent("public_html/.descarcator-versions")
        let kept = try FileManager.default.contentsOfDirectory(atPath: versionsFolder.path)
        #expect(kept.count == 1 && kept.allSatisfy { $0.hasPrefix("index-v") && $0.hasSuffix(".php") })
        #expect(Self.text(versionsFolder.appendingPathComponent(kept[0])) == "<?php echo 1;")

        // Önceki Sürümler: liste ve geri yükleme (şimdiki dosya da sürüm olur).
        #expect(await waitUntil(model, timeout: 10) { model.browser?.entries.contains { $0.name == "index.php" } == true })
        let entry = try #require(model.browser?.entries.first { $0.name == "index.php" })
        model.requestVersions(entry)
        let request = try #require(model.versionsRequest)
        let versions = try await model.versions(for: request)
        #expect(versions.count == 1 && versions.first?.source == .descarcator)
        try await model.restore(try #require(versions.first), for: request)
        #expect(Self.text(served.appendingPathComponent("public_html/index.php")) == "<?php echo 1;")
        #expect(try await model.versions(for: request).count == 2)

        // Ayar kapalıyken üzerine yazılır ama sürüm saklanmaz (uyarı bunu söyler).
        fixture.settings.keepRemoteVersions = false
        model.requestUpload([local])
        let unkept = try #require(model.alert)
        #expect(unkept.message.contains(fixture.settings.t(.uploadReplaceLostNote)))
        let replaceAgain = try #require(unkept.action)
        model.alert = nil
        replaceAgain()
        #expect(await waitUntil(model) { model.transfers.filter { $0.direction == .upload && $0.status == .completed }.count == 2 })
        #expect(Self.text(served.appendingPathComponent("public_html/index.php")) == "<?php echo 2;")
        #expect(try FileManager.default.contentsOfDirectory(atPath: versionsFolder.path).count == 2)
        fixture.settings.keepRemoteVersions = true

        // S3: sunucu sürümleri okunamasa da Descarcator'ın sakladığı sürüm listelenir.
        let s3Root = fixture.root.appendingPathComponent("s3", isDirectory: true)
        try FileManager.default.createDirectory(at: s3Root.appendingPathComponent("kova"), withIntermediateDirectories: true)
        try Data("bir".utf8).write(to: s3Root.appendingPathComponent("kova/rapor.txt"))
        let (accessKey, secretKey) = ("DESCARCATORTEST0002", "descarcator-test-secret-key-0002")
        let port = try await fixture.serveS3(s3Root, accessKey: accessKey, secretKey: secretKey)
        let s3 = ConnectionDraft(name: "yerel-s3", profile: try #require(ConnectionProfile.s3Providers.first { $0.s3Provider == "Rclone" }),
                                 values: [.accessKey: accessKey, .secretKey: secretKey, .endpoint: "http://127.0.0.1:\(port)"])
        try await model.saveConnection(s3, mode: .new)
        #expect(await Self.browse(model, "yerel-s3", path: "kova") { model.browser?.entries.map(\.name) == ["rapor.txt"] })
        let report = fixture.root.appendingPathComponent("yerel/rapor.txt")
        try Data("iki".utf8).write(to: report)
        model.requestUpload([report])
        let s3Replace = try #require(model.alert?.action)
        model.alert = nil
        s3Replace()
        #expect(await waitUntil(model) { model.transfers.filter { $0.direction == .upload && $0.status == .completed }.count == 3 })
        #expect(await waitUntil(model, timeout: 10) { model.browser?.entries.contains { $0.name == "rapor.txt" } == true })
        model.requestVersions(try #require(model.browser?.entries.first { $0.name == "rapor.txt" }))
        let s3Versions = try await model.versions(for: try #require(model.versionsRequest))
        #expect(s3Versions.count == 1 && s3Versions.first?.source == .descarcator && s3Versions.first?.fs == "yerel-s3:")
    }

    /// Madde 28: düzenleme oturumu (FTP'de PHP dosyası). Kopya 0700 klasöre karantinayla indirilir ve düzenleyicide açılır;
    /// ilk kayıt sorulur (onaydan önce yüklenmez), sonrakiler sormadan yüklenir; aynı boyutlu değişiklikler de yüklenir;
    /// sunucuda değişen dosyanın üzerine sormadan yazılmaz; ilk yükleme ve onaylanan çakışma önceki sürümü saklar.
    /// Bitirince değişikliksiz kopya silinir, yüklenmemiş değişiklik "Vazgeç" ile Çöp Sepeti'ne taşınır; çıkışta bırakılan
    /// kopya sonraki açılışta Çöp Sepeti'ne taşınır.
    @Test func editingUploadsSavesAfterOneConfirmation() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        var opened: [(file: URL, application: URL?)] = []
        model.openInEditor = { opened.append(($0, $1)) }
        let trash = FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = { try trash.move($0) }
        await model.launch()
        let (served, remote) = try await Self.hosting(fixture, files: ["public_html/index.php": "<?php echo 1;",
                                                                       "public_html/about.html": "<p>a</p>"])
        let index = served.appendingPathComponent("public_html/index.php")
        let versions = served.appendingPathComponent("public_html/.descarcator-versions")
        #expect(await Self.browse(model, remote, path: "public_html") { model.browser?.entries.count == 2 })
        let entry = try #require(model.browser?.entries.first { $0.name == "index.php" })

        model.edit(entry)
        #expect(await waitUntil(model, timeout: 20) { model.editingSessions.first?.state == .editing })
        let session = try #require(model.editingSessions.first)
        #expect(opened.count == 1 && opened.first?.file == session.file && opened.first?.application == nil)
        #expect(Self.text(session.file) == "<?php echo 1;")
        #expect(session.file.path.hasPrefix(model.editingDirectory.path + "/"))
        #expect(Self.permissions(model.editingDirectory) == 0o700 && Self.permissions(session.folder) == 0o700)
        #expect(DownloadQuarantine.value(of: session.file) != nil, "düzenlenen kopya karantinaya alınmalı")
        // Aynı dosya yeniden düzenlenince yeni oturum açılmaz, düzenleyicide yeniden açılır.
        model.edit(entry)
        #expect(model.editingSessions.count == 1 && opened.count == 2)

        // İlk kayıt (aynı boyut): sorulur, onaydan önce yüklenmez.
        try Self.save("<?php echo 2;", over: session.file)
        #expect(await waitUntil(model, timeout: 10) { model.alert != nil })
        let ask = try #require(model.alert)
        #expect(ask.title.contains("index.php") && model.editingSession(session.id)?.state == .modified)
        #expect(Self.text(index) == "<?php echo 1;", "onaydan önce sunucuya yazılmaz")
        let upload = try #require(ask.action)
        model.alert = nil
        upload()
        #expect(await waitUntil(model, timeout: 20) { Self.text(index) == "<?php echo 2;" && model.editingSession(session.id)?.state == .editing })
        #expect(Self.contents(versions).count == 1)
        #expect(Self.text(versions.appendingPathComponent(Self.contents(versions)[0])) == "<?php echo 1;")

        // Sonraki kayıtlar sormadan yüklenir; oturumun kendi yüklemeleri yeni sürüm üretmez.
        try Self.save("<?php echo 'üç';", over: session.file)
        #expect(await waitUntil(model, timeout: 20) { Self.text(index) == "<?php echo 'üç';" && model.editingSession(session.id)?.state == .editing })
        #expect(model.alert == nil && Self.contents(versions).count == 1)

        // Sunucudaki dosya bu arada değişti: sorulur; onaylanınca başkasının sürümü saklanır.
        try Data("<?php echo 'başkası';".utf8).write(to: index)
        try Self.save("<?php echo 4;", over: session.file)
        #expect(await waitUntil(model, timeout: 20) { model.editingSession(session.id)?.state == .conflict && model.alert != nil })
        #expect(Self.text(index) == "<?php echo 'başkası';")
        let replace = try #require(model.alert?.action)
        #expect(model.alert?.isDestructive == true)
        model.alert = nil
        replace()
        #expect(await waitUntil(model, timeout: 20) { Self.text(index) == "<?php echo 4;" && model.editingSession(session.id)?.state == .editing })
        #expect(Self.contents(versions).count == 2)
        #expect(Self.contents(versions).compactMap { Self.text(versions.appendingPathComponent($0)) }.contains("<?php echo 'başkası';"))

        // Değişikliksiz bitirme: kopya silinir, Çöp Sepeti'ne bir şey gitmez.
        model.requestEndEditing(session.id)
        #expect(model.editingSessions.isEmpty && model.alert == nil && trash.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: session.folder.path))

        // "Şimdi Değil", sonra bitirme: "Değişikliklerden Vazgeç" kopyayı Çöp Sepeti'ne taşır, sunucu değişmez.
        let about = try #require(model.browser?.entries.first { $0.name == "about.html" })
        model.edit(about)
        #expect(await waitUntil(model, timeout: 20) { model.editingSessions.first?.state == .editing })
        let second = try #require(model.editingSessions.first)
        try Self.save("<p>b</p>", over: second.file)
        #expect(await waitUntil(model, timeout: 10) { model.alert != nil })
        #expect(model.alert?.cancelTitle == fixture.settings.t(.editNotNow))
        model.alert = nil
        model.requestEndEditing(second.id)
        let end = try #require(model.alert)
        #expect(end.secondaryTitle == fixture.settings.t(.editEndDiscard))
        let discard = try #require(end.secondaryAction)
        model.alert = nil
        discard()
        #expect(trash.items.map(\.lastPathComponent) == ["about.html"] && model.editingSessions.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: second.folder.path))
        #expect(Self.text(served.appendingPathComponent("public_html/about.html")) == "<p>a</p>")

        // Çıkışta yüklenmemiş değişiklik: kopya kalır; sonraki açılışta Çöp Sepeti'ne taşınır ve söylenir.
        model.edit(about)
        #expect(await waitUntil(model, timeout: 20) { model.editingSessions.first?.state == .editing })
        let third = try #require(model.editingSessions.first)
        try Self.save("<p>c</p>", over: third.file)
        #expect(await waitUntil(model, timeout: 10) { model.alert != nil })
        model.alert = nil
        await fixture.shutdown()
        #expect(Self.text(third.file) == "<p>c</p>")
        let reopened = try Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        let secondTrash = FakeTrash(fixture.root.appendingPathComponent("cop2", isDirectory: true))
        reopened.model.moveToTrash = { try secondTrash.move($0) }
        await reopened.model.launch()
        #expect(secondTrash.items.map(\.lastPathComponent) == ["about.html"])
        #expect(reopened.model.alert?.title == fixture.settings.t(.editRecoveredTitle))
        #expect(Self.contents(reopened.model.editingDirectory).isEmpty)
    }
}
