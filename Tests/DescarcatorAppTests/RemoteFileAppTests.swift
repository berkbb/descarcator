// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Sunucudaki dosyalarla çalışma (madde 28, 47, 7, 43, 42, 35, 38, 39): uygulama modeli, gerçek motorlar ve yerel
/// `rclone serve ftp/s3` sunucuları. `AppModelTests` ile aynı sırada (tek tek) çalışır.
extension AppModelTests {
    /// Yerel bir FTP sunucusu ve ona bağlı "barindirma" bağlantısı (web barındırma gibi: public_html).
    /// - Parameter keepsFolderCache: Test sunucuda klasör taşıyor ya da adını değiştiriyor (`Fixture.serveFTP`).
    @MainActor
    static func hosting(_ fixture: Fixture, files: [String: String] = [:], keepsFolderCache: Bool = false,
                        serverOptions: [String] = []) async throws -> (served: URL, remote: String) {
        let served = fixture.root.appendingPathComponent("hosting", isDirectory: true)
        for (path, text) in files {
            let url = served.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try FileManager.default.createDirectory(at: served.appendingPathComponent("public_html"), withIntermediateDirectories: true)
        let (_, port) = try await fixture.serveFTP(served, user: "deneme", password: "deneme-parola", keepsFolderCache: keepsFolderCache,
                                                   extra: serverOptions)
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
        return await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.path == path && model.mainBrowser.browser?.isLoading == false && condition() }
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
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        // Sürüm saklama varsayılan olarak kapalıdır (web barındırmada klasör web'den erişilebilir); bu test açar.
        #expect(!fixture.settings.keepRemoteVersions)
        fixture.settings.keepRemoteVersions = true
        let model = fixture.model
        await model.launch()
        let (served, remote) = try await Self.hosting(fixture, files: ["public_html/index.php": "<?php echo 1;"])
        #expect(await Self.browse(model, remote, path: "public_html") { model.mainBrowser.browser?.entries.map(\.name) == ["index.php"] })
        let local = fixture.root.appendingPathComponent("yerel/index.php")
        try FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("<?php echo 2;".utf8).write(to: local)

        _ = await model.requestUpload([local])?.value
        let sameName = try #require(model.mainBrowser.sameNameRequest)
        #expect(sameName.direction == .upload && sameName.conflicts == ["index.php"])
        // Onaysız "yerine koy" hiçbir şey yapmaz.
        model.resolveSameName(sameName, choice: .replace)
        #expect(model.mainBrowser.sameNameRequest == nil && model.transfers.isEmpty)
        _ = await model.requestUpload([local])?.value
        model.resolveSameName(try #require(model.mainBrowser.sameNameRequest), choice: .replace, replaceConfirmed: true)
        #expect(await waitUntil(model) { model.transfers.contains { $0.direction == .upload && $0.status == .completed } })
        #expect(Self.text(served.appendingPathComponent("public_html/index.php")) == "<?php echo 2;")
        let versionsFolder = served.appendingPathComponent("public_html/.descarcator-versions")
        let kept = try FileManager.default.contentsOfDirectory(atPath: versionsFolder.path)
        #expect(kept.count == 1 && kept.allSatisfy { $0.hasPrefix("index-v") && $0.hasSuffix(".php") })
        #expect(Self.text(versionsFolder.appendingPathComponent(kept[0])) == "<?php echo 1;")

        // Önceki Sürümler: liste ve geri yükleme (şimdiki dosya da sürüm olur).
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.entries.contains { $0.name == "index.php" } == true })
        let entry = try #require(model.mainBrowser.browser?.entries.first { $0.name == "index.php" })
        model.requestVersions(entry)
        let request = try #require(model.mainBrowser.versionsRequest)
        let versions = try await model.versions(for: request)
        #expect(versions.count == 1 && versions.first?.source == .descarcator)
        try await model.restore(try #require(versions.first), for: request)
        #expect(Self.text(served.appendingPathComponent("public_html/index.php")) == "<?php echo 1;")
        #expect(try await model.versions(for: request).count == 2)

        // Ayar kapalıyken üzerine yazılır ama sürüm saklanmaz (uyarı bunu söyler).
        fixture.settings.keepRemoteVersions = false
        _ = await model.requestUpload([local])?.value
        model.resolveSameName(try #require(model.mainBrowser.sameNameRequest), choice: .replace, replaceConfirmed: true)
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
        #expect(await Self.browse(model, "yerel-s3", path: "kova") { model.mainBrowser.browser?.entries.map(\.name) == ["rapor.txt"] })
        let report = fixture.root.appendingPathComponent("yerel/rapor.txt")
        try Data("iki".utf8).write(to: report)
        _ = await model.requestUpload([report])?.value
        model.resolveSameName(try #require(model.mainBrowser.sameNameRequest), choice: .replace, replaceConfirmed: true)
        #expect(await waitUntil(model) { model.transfers.filter { $0.direction == .upload && $0.status == .completed }.count == 3 })
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.entries.contains { $0.name == "rapor.txt" } == true })
        model.requestVersions(try #require(model.mainBrowser.browser?.entries.first { $0.name == "rapor.txt" }))
        let s3Versions = try await model.versions(for: try #require(model.mainBrowser.versionsRequest))
        #expect(s3Versions.count == 1 && s3Versions.first?.source == .descarcator && s3Versions.first?.fs == "yerel-s3:")
    }

    /// Madde 28: düzenleme oturumu (FTP'de PHP dosyası). Kopya 0700 klasöre karantinayla indirilir ve düzenleyicide açılır;
    /// ilk kayıt sorulur (onaydan önce yüklenmez), sonrakiler sormadan yüklenir; aynı boyutlu değişiklikler de yüklenir;
    /// sunucuda değişen dosyanın üzerine sormadan yazılmaz; ilk yükleme ve onaylanan çakışma önceki sürümü saklar.
    /// Bitirince değişikliksiz kopya silinir, yüklenmemiş değişiklik "Vazgeç" ile Çöp Sepeti'ne taşınır; çıkışta bırakılan
    /// kopya sonraki açılışta Çöp Sepeti'ne taşınır.
    @Test func editingUploadsSavesAfterOneConfirmation() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        fixture.settings.keepRemoteVersions = true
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
        #expect(await Self.browse(model, remote, path: "public_html") { model.mainBrowser.browser?.entries.count == 2 })
        let entry = try #require(model.mainBrowser.browser?.entries.first { $0.name == "index.php" })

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
        let about = try #require(model.mainBrowser.browser?.entries.first { $0.name == "about.html" })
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
        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        let secondTrash = FakeTrash(fixture.root.appendingPathComponent("cop2", isDirectory: true))
        reopened.model.moveToTrash = { try secondTrash.move($0) }
        await reopened.model.launch()
        #expect(secondTrash.items.map(\.lastPathComponent) == ["about.html"])
        #expect(reopened.model.alert?.title == fixture.settings.t(.editRecoveredTitle))
        #expect(Self.contents(reopened.model.editingDirectory).isEmpty)
    }

    /// Madde 7: yeniden adlandırma (aynı adlı dosya sorulur, eskisi sürüm olarak saklanır; klasör ve geçersiz ad reddedilir),
    /// düzenleme oturumunun yolu güncellenir, "Taşı…" (çakışan öğe taşınmaz), çoğaltma, Finder'a sürükleme sözü (normal
    /// indirme, yeni ad, karantina) ve klasör indirmesinin dosya dosya ilerlemesi.
    @Test func remoteItemsAreRenamedMovedDuplicatedAndDraggedOut() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        fixture.settings.keepRemoteVersions = true
        let model = fixture.model
        model.openInEditor = { _, _ in }
        await model.launch()
        // Klasörler sunucuda yeniden adlandırılır ve taşınır: sunucu klasör önbelleği tutar (`Fixture.serveFTP`), diske
        // doğrudan yazılanlar `forgetFTPFolderCaches()` ile gösterilir.
        let (served, remote) = try await Self.hosting(fixture, files: [
            "public_html/index.php": "<?php echo 1;", "public_html/eski.php": "<?php echo 2;", "public_html/css/site.css": "body{}",
            "public_html/js/app.js": "x", "arsiv/index.php": "eski arşiv",
        ], keepsFolderCache: true)
        let html = served.appendingPathComponent("public_html")
        #expect(await Self.browse(model, remote, path: "public_html") { model.mainBrowser.browser?.entries.count == 4 })
        func entry(_ name: String) throws -> RemoteEntry { try #require(model.mainBrowser.browser?.entries.first { $0.name == name }) }
        func reloaded(_ names: Set<String>) async -> Bool {
            await waitUntil(model, timeout: 15) { Set(model.mainBrowser.browser?.entries.map(\.name) ?? []) == names }
        }

        // Düzenlenen dosyanın adı değişince oturum yeni yolu kullanır.
        model.edit(try entry("index.php"))
        #expect(await waitUntil(model, timeout: 20) { model.editingSessions.first?.state == .editing })
        model.beginRename(try entry("index.php"))
        #expect(model.mainBrowser.renamingEntry == "public_html/index.php" && model.mainBrowser.selection == ["public_html/index.php"])
        model.rename(try entry("index.php"), to: "  ana.php  ")
        #expect(model.mainBrowser.renamingEntry == nil)
        #expect(await reloaded(["ana.php", "eski.php", "css", "js"]))
        #expect(Self.text(html.appendingPathComponent("ana.php")) == "<?php echo 1;")
        #expect(model.editingSessions.first?.path == "public_html/ana.php")
        model.endEditing(try #require(model.editingSessions.first?.id), trashCopy: false)

        // Aynı boyutlu dosyanın adına: önce sorulur; onaydan önce iki dosya da kalır; sonra eskisi sürüm olarak saklanır.
        model.rename(try entry("ana.php"), to: "eski.php")
        let replace = try #require(model.alert)
        #expect(replace.isDestructive && Self.text(html.appendingPathComponent("eski.php")) == "<?php echo 2;")
        let confirm = try #require(replace.action)
        model.alert = nil
        confirm()
        #expect(await reloaded(["eski.php", "css", "js", ".descarcator-versions"]))
        #expect(Self.text(html.appendingPathComponent("eski.php")) == "<?php echo 1;")
        let kept = Self.contents(html.appendingPathComponent(".descarcator-versions"))
        #expect(kept.count == 1 && kept[0].hasPrefix("eski-v") && kept[0].hasSuffix(".php"))
        #expect(Self.text(html.appendingPathComponent(".descarcator-versions/\(kept[0])")) == "<?php echo 2;")
        // Klasörün üzerine ve geçersiz adla yeniden adlandırılmaz.
        model.rename(try entry("css"), to: "js")
        #expect(model.alert?.message == fixture.settings.engineError(RemoteFileError.exists("js")))
        model.alert = nil
        model.rename(try entry("css"), to: "a/b")
        #expect(model.alert?.message == fixture.settings.engineError(RemoteFileError.invalidName))
        model.alert = nil
        model.rename(try entry("css"), to: "stil")
        #expect(await reloaded(["eski.php", "stil", "js", ".descarcator-versions"]))
        #expect(Self.text(html.appendingPathComponent("stil/site.css")) == "body{}")

        // Taşı…: klasörler listelenir; çakışan öğe taşınmaz, diğeri taşınır.
        try Data("x".utf8).write(to: served.appendingPathComponent("arsiv/app.js"))
        try await fixture.forgetFTPFolderCaches()
        model.requestMove([try entry("eski.php"), try entry("js")])
        let move = try #require(model.mainBrowser.moveRequest)
        #expect(try await model.folders(in: "", for: move).map(\.name) == ["arsiv", "public_html"])
        let js = try entry("js")
        #expect(AppModel.canMove(js, to: "arsiv") && !AppModel.canMove(js, to: "public_html") && !AppModel.canMove(js, to: "public_html/js/alt"))
        let failures = await model.move(move, to: "arsiv")
        #expect(failures.isEmpty)
        #expect(Self.text(served.appendingPathComponent("arsiv/eski.php")) == "<?php echo 1;")
        #expect(Self.text(served.appendingPathComponent("arsiv/js/app.js")) == "x")
        try Data("y".utf8).write(to: html.appendingPathComponent("index.php"))
        try await fixture.forgetFTPFolderCaches()
        #expect(await Self.browse(model, remote, path: "public_html") { model.mainBrowser.browser?.entries.contains { $0.name == "index.php" } == true })
        model.requestMove([try entry("index.php")])
        let conflicting = try #require(model.mainBrowser.moveRequest)
        let refused = await model.move(conflicting, to: "arsiv")
        #expect(refused.count == 1 && Self.text(served.appendingPathComponent("arsiv/index.php")) == "eski arşiv")
        #expect(Self.text(html.appendingPathComponent("index.php")) == "y")

        // Çoğaltma: "ad kopya.uzantı", klasörler içindekilerle.
        model.duplicate([try entry("index.php"), try entry("stil")])
        #expect(await reloaded(["index.php", "index kopya.php", "stil", "stil kopya", ".descarcator-versions"]))
        #expect(Self.text(html.appendingPathComponent("index kopya.php")) == "y")
        #expect(Self.text(html.appendingPathComponent("stil kopya/site.css")) == "body{}")

        // Finder'a sürükleme sözü: bırakılan klasöre normal indirme (aynı ad varsa yeni ad), bitince karantina.
        let drop = fixture.root.appendingPathComponent("finder", isDirectory: true)
        try FileManager.default.createDirectory(at: drop, withIntermediateDirectories: true)
        try Data("yerel".utf8).write(to: drop.appendingPathComponent("index.php"))
        let dragOut = RemoteDragOut()
        dragOut.install(model: model)
        defer { dragOut.uninstall() }
        // Bırakılan yer bir Finder penceresi (madde 457: gerçek bir bırakma yok, yerin sahibi seçilir).
        dragOut.finderProbe = { _ in true }
        let promise = RemoteFilePromise(entry: try entry("index.php"), remote: try #require(model.mainBrowser.browser?.remote),
                                        fileType: "public.php-script", delegate: dragOut)
        #expect(dragOut.filePromiseProvider(promise, fileNameForType: "public.php-script") == "index.php")
        var completed: [Bool] = []
        dragOut.filePromiseProvider(promise, writePromiseTo: drop.appendingPathComponent("index.php")) { completed.append($0 == nil) }
        // Finder'ın sözü indirme bitmeden, aktarım eklenir eklenmez tamamlanır.
        #expect(await waitUntil(model, timeout: 5) { completed == [true] })
        #expect(await waitUntil(model) { model.transfers.contains { $0.name == "index 2.php" && $0.status == .completed } })
        #expect(Self.text(drop.appendingPathComponent("index 2.php")) == "y" && Self.text(drop.appendingPathComponent("index.php")) == "yerel")
        #expect(await waitUntil(model, timeout: 5) { DownloadQuarantine.value(of: drop.appendingPathComponent("index 2.php")) != nil })

        // Klasör indirmesinin dosyaları ayrıntılarda tek tek görünür.
        let big = served.appendingPathComponent("buyuk", isDirectory: true)
        try FileManager.default.createDirectory(at: big, withIntermediateDirectories: true)
        for index in 0..<3 { try Data(repeating: UInt8(index), count: 1_500_000).write(to: big.appendingPathComponent("parca\(index).bin")) }
        try await fixture.forgetFTPFolderCaches()
        fixture.settings.downloadLimitKB = 600
        model.applyEngineSettings()
        #expect(await Self.browse(model, remote, path: "") { model.mainBrowser.browser?.entries.contains { $0.name == "buyuk" } == true })
        model.download([try entry("buyuk")])
        #expect(await waitUntil(model) { model.transfers.contains { $0.name == "buyuk" && $0.status == .downloading } })
        let folderID = try #require(model.transfers.first { $0.name == "buyuk" }?.id)
        model.selection = [folderID]
        model.isInspectorVisible = true
        model.isMainWindowVisible = true
        // Madde 486: ana pencere sunucuyu gösterirken klasörün dosyaları istenmez; aktarım listesine dönülünce istenir.
        model.sidebarSelection = .filter(.all)
        #expect(await waitUntil(model, timeout: 20) { (model.detailFiles[folderID] ?? []).contains { $0.path.hasPrefix("parca") } })
        fixture.settings.downloadLimitKB = 0
        model.applyEngineSettings()
        #expect(await waitUntil(model, timeout: 60) { model.transfer(folderID)?.status == .completed })
    }

    /// Tarayıcı listelemeleri sırayla değil, testin istediği anda yanıtlanır (`AppModel.listFolder`).
    @MainActor
    final class HeldListings {
        private var waiting: [Int: CheckedContinuation<[RemoteEntry], Never>] = [:]
        private(set) var calls = 0

        func next() async -> [RemoteEntry] {
            calls += 1
            let call = calls
            return await withCheckedContinuation { waiting[call] = $0 }
        }

        /// `call`. listeleme bu klasörlerle biter.
        func answer(_ call: Int, with names: [String]) {
            waiting.removeValue(forKey: call)?.resume(returning: names.map {
                RemoteEntry(path: "public_html/\($0)", name: $0, size: nil, modified: nil, isDirectory: true)
            })
        }

        /// En az `count` listeleme başlayana kadar bekler.
        func started(_ count: Int) async -> Bool {
            let deadline = Date().addingTimeInterval(10)
            while calls < count, Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
            return calls >= count
        }
    }

    /// Üst üste binen listelemelerde en son başlayan kazanır: bir değişiklikten önce başlayıp ondan sonraki listelemeden
    /// sonra biten eski liste, yeni durumun (yeniden adlandırılan klasörün) üzerine yazmaz; yükleniyor göstergesini de
    /// yenisi sürerken kapatmaz.
    @Test func olderBrowserListingsNeverReplaceNewerOnes() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let listings = HeldListings()
        model.listFolder = { _, _, _ in await listings.next() }
        model.mainBrowser.browser = RemoteBrowserState(remote: RemoteConnection(name: "barindirma", type: "ftp"), path: "public_html")
        func names() -> [String] { model.mainBrowser.browser?.entries.map(\.name) ?? [] }

        // Eski listeleme ("css" daha yeniden adlandırılmamışken) yeni listelemeden ("stil") sonra biter.
        let older = Task { await model.reloadBrowser() }
        #expect(await listings.started(1))
        let newer = Task { await model.reloadBrowser() }
        #expect(await listings.started(2))
        listings.answer(2, with: ["stil"])
        await newer.value
        #expect(names() == ["stil"] && model.mainBrowser.browser?.isLoading == false)
        listings.answer(1, with: ["css"])
        await older.value
        #expect(names() == ["stil"] && model.mainBrowser.browser?.isLoading == false)

        // Eski listeleme önce biterse yazılmaz ve gösterge yeni listeleme bitene kadar sürer.
        let first = Task { await model.reloadBrowser() }
        #expect(await listings.started(3))
        let second = Task { await model.reloadBrowser() }
        #expect(await listings.started(4))
        listings.answer(3, with: ["css"])
        await first.value
        #expect(names() == ["stil"] && model.mainBrowser.browser?.isLoading == true)
        listings.answer(4, with: ["stil", "yeni"])
        await second.value
        #expect(names() == ["stil", "yeni"] && model.mainBrowser.browser?.isLoading == false && model.mainBrowser.browser?.error == nil)
    }

    /// Madde 43: boş dosya oluşturulur ve seçilir; aynı adlı öğe varsa ya da ad geçersizse oluşturulmaz.
    @Test func emptyFilesAreCreatedButNeverReplaceAnItem() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let (served, remote) = try await Self.hosting(fixture, files: ["public_html/index.php": "<?php echo 1;"])
        #expect(await Self.browse(model, remote, path: "public_html") { model.mainBrowser.browser?.entries.count == 1 })
        await model.makeFile(named: " yeni.html ")
        #expect(model.alert == nil)
        #expect(FileManager.default.fileExists(atPath: served.appendingPathComponent("public_html/yeni.html").path))
        #expect(Self.text(served.appendingPathComponent("public_html/yeni.html")) == "")
        #expect(model.mainBrowser.browser?.entries.map(\.name).sorted() == ["index.php", "yeni.html"] && model.mainBrowser.selection == ["public_html/yeni.html"])
        await model.makeFile(named: "index.php")
        #expect(model.alert?.message == fixture.settings.engineError(RemoteFileError.exists("index.php")))
        #expect(Self.text(served.appendingPathComponent("public_html/index.php")) == "<?php echo 1;")
        model.alert = nil
        await model.makeFile(named: "alt/dosya.txt")
        #expect(model.alert?.message == fixture.settings.engineError(RemoteFileError.invalidName))
        #expect(Self.contents(model.supportDirectory.appendingPathComponent("staging")).isEmpty)
    }

    /// Madde 93: denetim karakterli yazılan ad (satır sonu, NUL, U+202E) yeniden adlandırmada, yeni klasörde ve yeni dosyada
    /// kendi iletisiyle reddedilir ve rclone'a hiçbir şey gitmez (rclone'un FTP kodlaması satır sonunu "␊" yapıp adı
    /// değiştirirdi: sunucudaki klasör aynı kalır); eşitleme çiftinin sunucu klasörü de aynı kuralla kaydedilmez.
    @Test func typedNamesWithControlCharactersNeverReachTheServer() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let (served, remote) = try await Self.hosting(fixture, files: ["public_html/index.php": "<?php echo 1;"])
        let html = served.appendingPathComponent("public_html")
        #expect(await Self.browse(model, remote, path: "public_html") { model.mainBrowser.browser?.entries.count == 1 })
        let entry = try #require(model.mainBrowser.browser?.entries.first)
        let refused = fixture.settings.t(.errorRemoteNameControl)
        #expect(fixture.settings.engineError(RemoteFileError.controlCharacters) == refused)

        model.beginRename(entry)
        model.rename(entry, to: "ana\nsayfa.php")
        #expect(model.mainBrowser.renamingEntry == nil)
        #expect(model.alert?.message == refused)
        model.alert = nil
        model.rename(entry, to: "index\u{0}.php")
        #expect(model.alert?.message == refused)
        model.alert = nil
        model.makeFolder(named: "klasör\tadı")
        #expect(model.alert?.message == refused)
        model.alert = nil
        await model.makeFile(named: "fatura\u{202E}fdp.command")
        #expect(model.alert?.message == refused)
        model.alert = nil
        #expect(Self.contents(model.supportDirectory.appendingPathComponent("staging")).isEmpty)

        // Reddedilenler için hiçbir iş başlamadı: sonraki geçerli ad değişikliğinden sonra sunucuda yalnızca o ad vardır.
        model.rename(entry, to: "ana sayfa.php")
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.entries.map(\.name) == ["ana sayfa.php"] })
        #expect(model.alert == nil)
        #expect(Self.contents(html) == ["ana sayfa.php"])
        #expect(Self.text(html.appendingPathComponent("ana sayfa.php")) == "<?php echo 1;")

        let local = fixture.root.appendingPathComponent("Yerel Site", isDirectory: true)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        model.beginSyncPair(remote: remote, path: "public_html")
        model.updateSyncDraft {
            $0.localPath = local.path
            $0.remotePath = "public_html/yeni\nklasör"
        }
        #expect(model.syncDraftProblem(try #require(model.syncPairRequest).draft) == refused)
        model.saveSyncDraft(runNow: false)
        #expect(model.syncPairs.isEmpty)
        model.updateSyncDraft { $0.remotePath = "public_html/yeni klasör" }
        #expect(model.syncDraftProblem(try #require(model.syncPairRequest).draft) == nil)
        model.closeSyncPairSheet()
    }

    /// Madde 42: gerçek rclone bölümünden (gizlenmiş parolayla) adres; parola hiçbir zaman panoya gitmez. rclone yolu her
    /// bağlantıda kopyalanır.
    @Test func addressesAreCopiedWithoutPasswords() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        var copied: [String] = []
        model.copyText = { copied.append($0) }
        await model.launch()
        let (_, remote) = try await Self.hosting(fixture, files: ["public_html/yıl 2026/index.php": "<?php echo 1;"])
        #expect(await Self.browse(model, remote, path: "public_html/yıl 2026") { model.mainBrowser.browser?.entries.count == 1 })
        let entry = try #require(model.mainBrowser.browser?.entries.first)
        let client = try #require(await model.rclone.client)
        let section = try await client.section(remote)
        let port = try #require(section["port"])
        await model.copyAddress(entry)
        model.copyRclonePath(entry)
        #expect(copied == ["ftp://deneme@127.0.0.1:\(port)/public_html/y%C4%B1l%202026/index.php", "barindirma:public_html/yıl 2026/index.php"])
        #expect(!copied.contains { $0.contains("deneme-parola") || $0.contains(section["pass"] ?? "-") })
        #expect(model.alert == nil && model.toast != nil)
    }

    /// Madde 35: Hızlı Bakış dosyayı 0700 önbelleğe karantinayla indirir; panel kapanınca önbellek silinir; sınırdan büyük
    /// dosya indirilmez; önceki oturumdan kalan önbellek açılışta silinir.
    @Test func quickLookUsesAQuarantinedCacheThatIsRemoved() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let leftover = model.quickLookDirectory.appendingPathComponent("eski/onceki.pdf")
        try FileManager.default.createDirectory(at: leftover.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: leftover)
        await model.launch()
        #expect(!FileManager.default.fileExists(atPath: leftover.path))
        let (_, remote) = try await Self.hosting(fixture, files: ["public_html/index.php": "<?php echo 1;", "public_html/logo.svg": "<svg/>"])
        #expect(await Self.browse(model, remote, path: "public_html") { model.mainBrowser.browser?.entries.count == 2 })
        let entry = try #require(model.mainBrowser.browser?.entries.first { $0.name == "index.php" })

        model.quickLook(entry)
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.quickLookURL != nil && model.mainBrowser.quickLookLoading == nil })
        let shown = try #require(model.mainBrowser.quickLookURL)
        #expect(Self.text(shown) == "<?php echo 1;" && DownloadQuarantine.value(of: shown) != nil)
        #expect(shown.path.hasPrefix(model.quickLookDirectory.path + "/"))
        #expect(Self.permissions(model.quickLookDirectory) == 0o700 && Self.permissions(shown.deletingLastPathComponent()) == 0o700)
        // Panel kapanır (görünüm bağlantıyı nil yapar ve kapanışı bildirir).
        model.mainBrowser.quickLookURL = nil
        model.quickLookClosed(shown)
        #expect(!FileManager.default.fileExists(atPath: shown.deletingLastPathComponent().path))

        // Başka bir dosyaya geçmek öncekinin önbelleğini siler.
        model.quickLook(entry)
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.quickLookURL != nil })
        let first = try #require(model.mainBrowser.quickLookURL)
        model.quickLook(try #require(model.mainBrowser.browser?.entries.first { $0.name == "logo.svg" }))
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.quickLookURL?.lastPathComponent == "logo.svg" })
        #expect(!FileManager.default.fileExists(atPath: first.path))
        model.endQuickLook()
        #expect(Self.contents(model.quickLookDirectory).isEmpty && model.mainBrowser.quickLookURL == nil)

        // Sınırdan büyük dosya indirilmez.
        model.quickLookLimit = 5
        model.quickLook(entry)
        #expect(model.alert?.message == fixture.settings.engineError(RemoteFileError.tooLarge(5)))
        #expect(model.mainBrowser.quickLookLoading == nil && Self.contents(model.quickLookDirectory).isEmpty)
    }

    /// Madde 38: "Şuraya İndir…" ve "Farklı İndir…" (var olan öğe önce Çöp Sepeti'ne), "İndirince aç" yalnızca karantinadan
    /// sonra ve kod çalıştırabilen dosyada açmadan Finder'da gösterme.
    @Test func downloadsGoToTheChosenFolderOrNameAndOpenAfterQuarantine() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        var opened: [(url: URL, quarantined: Bool)] = []
        model.openDownloaded = { opened.append(($0, DownloadQuarantine.value(of: $0) != nil)) }
        let trash = FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = { try trash.move($0) }
        await model.launch()
        let (_, remote) = try await Self.hosting(fixture, files: ["public_html/index.php": "<?php echo 1;", "public_html/kur.command": "#!/bin/sh\n",
                                                                  "public_html/notlar.txt": "metin"])
        #expect(await Self.browse(model, remote, path: "public_html") { model.mainBrowser.browser?.entries.count == 3 })
        let index = try #require(model.mainBrowser.browser?.entries.first { $0.name == "index.php" })
        let notes = try #require(model.mainBrowser.browser?.entries.first { $0.name == "notlar.txt" })
        let script = try #require(model.mainBrowser.browser?.entries.first { $0.name == "kur.command" })
        let chosen = fixture.root.appendingPathComponent("secilen", isDirectory: true)

        model.download([notes], to: chosen, openWhenDone: true)
        #expect(await waitUntil(model) { model.transfers.filter { $0.status == .completed }.count == 1 })
        #expect(await waitUntil(model, timeout: 5) { opened.count == 1 })
        #expect(opened.first?.url == chosen.appendingPathComponent("notlar.txt") && opened.first?.quarantined == true)

        let named = chosen.appendingPathComponent("ana sayfa.php")
        model.download(index, as: named, openWhenDone: false)
        #expect(await waitUntil(model) { model.transfers.filter { $0.status == .completed }.count == 2 })
        #expect(Self.text(named) == "<?php echo 1;" && trash.items.isEmpty)
        // Kayıt panelinde "Değiştir" onaylanmıştır: var olan öğe Çöp Sepeti'ne taşınır, sonra indirilir.
        try Data("yerel".utf8).write(to: named)
        model.download(index, as: named, openWhenDone: false)
        #expect(trash.items == [named])
        #expect(await waitUntil(model) { model.transfers.filter { $0.status == .completed }.count == 3 })
        #expect(Self.text(named) == "<?php echo 1;")

        // Kod çalıştırabilen dosyalar (betikler, PHP de) açılmaz; Finder'da gösterilir.
        model.download([script], to: chosen, openWhenDone: true)
        #expect(await waitUntil(model) { model.transfers.filter { $0.status == .completed }.count == 4 })
        #expect(await waitUntil(model, timeout: 5) { model.toast?.revealURL == chosen.appendingPathComponent("kur.command") })
        #expect(opened.count == 1)
    }

    /// Madde 39: aynı adlı öğe varken indirmede ve yüklemede seçim: atla, sürdür (klasörde yalnızca eksik dosyalar; var olan
    /// dosyalara dokunulmaz), ikisini de tut, yerine koy (yalnızca onaydan sonra; yerel öğe Çöp Sepeti'ne, uzak öğenin önceki
    /// sürümü saklanır; FTP'de aynı boyutlu dosya da yazılır).
    @Test func sameNameChoicesAreAppliedPerTransfer() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        fixture.settings.keepRemoteVersions = true
        let model = fixture.model
        let trash = FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = { try trash.move($0) }
        await model.launch()
        let (served, remote) = try await Self.hosting(fixture, files: [
            "public_html/index.php": "<?php echo 1;", "public_html/assets/a.css": "a", "public_html/assets/b.css": "b",
        ])
        let html = served.appendingPathComponent("public_html")
        #expect(await Self.browse(model, remote, path: "public_html") { model.mainBrowser.browser?.entries.count == 2 })
        func entries() throws -> [RemoteEntry] {
            [try #require(model.mainBrowser.browser?.entries.first { $0.name == "assets" }), try #require(model.mainBrowser.browser?.entries.first { $0.name == "index.php" })]
        }
        func completed(_ direction: TransferDirection) -> Int { model.transfers.filter { $0.direction == direction && $0.status == .completed }.count }
        let local = fixture.downloads

        // İlk indirme: soru yok.
        model.download(try entries())
        #expect(model.mainBrowser.sameNameRequest == nil)
        #expect(await waitUntil(model) { completed(.download) == 2 })
        try Data("yerel a".utf8).write(to: local.appendingPathComponent("assets/a.css"))
        try FileManager.default.removeItem(at: local.appendingPathComponent("assets/b.css"))

        model.download(try entries())
        var request = try #require(model.mainBrowser.sameNameRequest)
        #expect(request.conflicts == ["assets", "index.php"] && request.foldersConflict)
        model.resolveSameName(request, choice: .skip)
        #expect(model.mainBrowser.sameNameRequest == nil && model.transfers.count == 2)

        // Sürdür: klasörde yalnızca eksik dosya gelir, değiştirilen yerel dosya korunur; dosya atlanır.
        model.download(try entries())
        model.resolveSameName(try #require(model.mainBrowser.sameNameRequest), choice: .resume)
        #expect(await waitUntil(model) { completed(.download) == 3 })
        #expect(Self.text(local.appendingPathComponent("assets/b.css")) == "b" && Self.text(local.appendingPathComponent("assets/a.css")) == "yerel a")
        #expect(Self.contents(local) == ["assets", "index.php"])

        // Yerine koy: onaysız hiçbir şey olmaz; onaylanınca var olanlar Çöp Sepeti'ne taşınır ve yeniden indirilir.
        model.download(try entries())
        request = try #require(model.mainBrowser.sameNameRequest)
        model.resolveSameName(request, choice: .replace)
        #expect(trash.items.isEmpty && model.transfers.count == 3)
        model.download(try entries())
        model.resolveSameName(try #require(model.mainBrowser.sameNameRequest), choice: .replace, replaceConfirmed: true)
        #expect(trash.items.map(\.lastPathComponent) == ["assets", "index.php"])
        #expect(await waitUntil(model) { completed(.download) == 5 })
        #expect(Self.text(local.appendingPathComponent("assets/a.css")) == "a" && Self.text(local.appendingPathComponent("index.php")) == "<?php echo 1;")

        // Yükleme: aynı boyutlu index.php ve klasör.
        let site = fixture.root.appendingPathComponent("site", isDirectory: true)
        try FileManager.default.createDirectory(at: site.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try Data("<?php echo 9;".utf8).write(to: site.appendingPathComponent("index.php"))
        try Data("yeni a".utf8).write(to: site.appendingPathComponent("assets/a.css"))
        try Data("c".utf8).write(to: site.appendingPathComponent("assets/c.css"))
        let uploads = [site.appendingPathComponent("index.php"), site.appendingPathComponent("assets")]

        _ = await model.requestUpload(uploads)?.value
        request = try #require(model.mainBrowser.sameNameRequest)
        #expect(request.direction == .upload && request.conflicts == ["index.php", "assets"] && request.foldersConflict)
        model.resolveSameName(request, choice: .keepBoth)
        #expect(await waitUntil(model) { completed(.upload) == 2 })
        #expect(Self.text(html.appendingPathComponent("index 2.php")) == "<?php echo 9;" && Self.text(html.appendingPathComponent("assets 2/c.css")) == "c")
        #expect(Self.text(html.appendingPathComponent("index.php")) == "<?php echo 1;")

        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.entries.contains { $0.name == "assets 2" } == true })
        _ = await model.requestUpload(uploads)?.value
        model.resolveSameName(try #require(model.mainBrowser.sameNameRequest), choice: .resume)
        #expect(await waitUntil(model) { completed(.upload) == 3 })
        #expect(Self.text(html.appendingPathComponent("assets/c.css")) == "c" && Self.text(html.appendingPathComponent("assets/a.css")) == "a")
        #expect(Self.text(html.appendingPathComponent("index.php")) == "<?php echo 1;")

        _ = await model.requestUpload(uploads)?.value
        model.resolveSameName(try #require(model.mainBrowser.sameNameRequest), choice: .replace, replaceConfirmed: true)
        #expect(await waitUntil(model) { completed(.upload) == 5 })
        #expect(Self.text(html.appendingPathComponent("index.php")) == "<?php echo 9;", "aynı boyutlu dosya da yazılır")
        #expect(Self.text(html.appendingPathComponent("assets/a.css")) == "yeni a")
        let versions = html.appendingPathComponent(".descarcator-versions")
        let keptFile = try #require(Self.contents(versions).first { $0.hasPrefix("index-v") })
        #expect(Self.text(versions.appendingPathComponent(keptFile)) == "<?php echo 1;")
        let keptCSS = try #require(Self.contents(versions.appendingPathComponent("assets")).first { $0.hasPrefix("a-v") })
        #expect(Self.text(versions.appendingPathComponent("assets/\(keptCSS)")) == "a")
    }

    /// Madde 85: önceki oturumdan kalan düzenleme kopyasının adı "._config" (FileManager klasör listelerinde göstermez): kopya
    /// Çöp Sepeti'ne taşınır ve söylenir; klasörüyle birlikte kalıcı olarak silinmez.
    @Test func editingLeftoversNamedLikeAppleDoubleGoToTheTrash() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let trash = FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = { try trash.move($0) }
        let session = model.editingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let edits = session.appendingPathComponent("edit", isDirectory: true)
        try FileManager.default.createDirectory(at: edits, withIntermediateDirectories: true)
        try Data("kullanıcının değişikliği".utf8).write(to: edits.appendingPathComponent("._config"))
        #expect(!(try FileManager.default.contentsOfDirectory(atPath: edits.path)).contains("._config"), "FileManager göstermez")
        model.recoverEditingLeftovers()
        #expect(trash.items.map(\.lastPathComponent) == ["._config"])
        let kept = try #require(DirectoryEntries.names(atPath: trash.folder.path)?.first)
        #expect(Self.text(trash.folder.appendingPathComponent(kept)) == "kullanıcının değişikliği")
        #expect(model.alert?.title == fixture.settings.t(.editRecoveredTitle))
        #expect(!FileManager.default.fileExists(atPath: session.path), "oturumun boşalan klasörü kaldırılır")
    }

    /// Yükleme kayıtlarının hedefleri: uzak klasör → adlar (dosyada `dstRemote`, klasörde `dstFs`'in son bileşeni).
    static func uploadTargets(_ model: AppModel, in folder: String, on remote: RemoteConnection) -> [String] {
        model.records.values.filter { $0.direction == .upload }.compactMap { record -> String? in
            guard let spec = record.rclone else { return nil }
            let path = String(spec.dstFs.dropFirst(remote.fs.count))
            if spec.isDirectory { return RemotePath.parent(path) == folder ? RemotePath.lastComponent(path) : nil }
            return path == folder ? spec.dstRemote : nil
        }.sorted()
    }

    /// Madde 86 (model, motorsuz): bir yüklemede aynı adı taşıyan öğeler (iki ayrı klasörden; büyük küçük harfi farklı olan da)
    /// ve bitmemiş bir yüklemenin adını taşıyanlar hiçbir zaman aynı hedefe gitmez. Sonrakiler, sunucudaki adlar için
    /// seçilen ne olursa olsun yeni ad alır; sayfa sunucuyla çakışan her adı bir kez sorar; bildirim yeni adı söyler.
    @Test func uploadBatchesNeverTargetOneNameTwice() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        let remote = RemoteConnection(name: "sunucu", type: "alias")
        func item(_ path: String, folder: Bool = false) throws -> URL {
            let url = fixture.root.appendingPathComponent("yerel/" + path, isDirectory: folder)
            if folder {
                try FileManager.default.createDirectory(at: url.appendingPathComponent("ic"), withIntermediateDirectories: true)
                try Data(path.utf8).write(to: url.appendingPathComponent("ic/not.txt"))
            } else {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(path.utf8).write(to: url)
            }
            return url
        }
        let a = try item("A/rapor.pdf"), b = try item("B/rapor.pdf"), c = try item("C/Rapor.pdf")
        let folderA = try item("A/Klasor", folder: true), folderB = try item("B/Klasor", folder: true)

        // Sunucuda aynı ad yok: soru sorulmaz, sonrakiler yeni ad alır ve bildirim kaçının yeni adla yüklendiğini söyler.
        model.mainBrowser.browser = RemoteBrowserState(remote: remote, path: "belgeler")
        _ = await model.requestUpload([a, b, c, folderA, folderB])?.value
        #expect(model.mainBrowser.sameNameRequest == nil)
        #expect(Self.uploadTargets(model, in: "belgeler", on: remote) == ["Klasor", "Klasor 2", "Rapor 3.pdf", "rapor 2.pdf", "rapor.pdf"])
        #expect(model.toast?.message == settings.t(.toastUploadRenamedMany, 3))
        let byTarget = Dictionary(model.records.values.filter { $0.direction == .upload }.map { ($0.name, $0) }, uniquingKeysWith: { $1 })
        #expect(byTarget["rapor.pdf"]?.localPath == a.path && byTarget["rapor 2.pdf"]?.localPath == b.path)
        #expect(byTarget["Rapor 3.pdf"]?.localPath == c.path)
        #expect(byTarget["Klasor"]?.localPath == folderA.path && byTarget["Klasor 2"]?.rclone?.dstFs == "sunucu:belgeler/Klasor 2")

        // Bitmemiş (sıradaki) yüklemenin adı da ayrılmıştır; başka bir klasördeki yüklemeleri etkilemez.
        _ = await model.requestUpload([b])?.value
        #expect(model.mainBrowser.sameNameRequest == nil)
        #expect(Self.uploadTargets(model, in: "belgeler", on: remote).contains("rapor 4.pdf"))
        #expect(model.toast?.message == settings.t(.toastUploadRenamed, "rapor.pdf", "rapor 4.pdf"))
        model.mainBrowser.browser = RemoteBrowserState(remote: remote, path: "arsiv")
        _ = await model.requestUpload([a])?.value
        #expect(Self.uploadTargets(model, in: "arsiv", on: remote) == ["rapor.pdf"])
        #expect(model.toast?.message == settings.t(.toastUploadAdded, 1))

        // Sunucuda aynı adlar var: her ad bir kez sorulur; seçim yalnızca ilk öğeye uygulanır, sonrakiler yeni ad alır.
        let onServer = [RemoteEntry(path: "p/rapor.pdf", name: "rapor.pdf", size: 3, modified: nil, isDirectory: false),
                        RemoteEntry(path: "p/Klasor", name: "Klasor", size: nil, modified: nil, isDirectory: true)]
        func ask(_ folder: String) async throws -> SameNameRequest {
            model.mainBrowser.browser = RemoteBrowserState(remote: remote, path: folder, entries: onServer)
            _ = await model.requestUpload([a, b, folderA, folderB])?.value
            let request = try #require(model.mainBrowser.sameNameRequest)
            #expect(request.conflicts == ["rapor.pdf", "Klasor"] && request.foldersConflict)
            return request
        }
        model.resolveSameName(try await ask("yerine"), choice: .replace, replaceConfirmed: true)
        #expect(Self.uploadTargets(model, in: "yerine", on: remote) == ["Klasor", "Klasor 2", "rapor 2.pdf", "rapor.pdf"])
        let replaced = model.records.values.filter { $0.rclone?.dstFs.hasPrefix("sunucu:yerine") == true }
        #expect(replaced.filter { $0.rclone?.replaces == true }.map(\.name).sorted() == ["Klasor", "rapor.pdf"])
        #expect(replaced.first { $0.name == "rapor 2.pdf" }?.localPath == b.path)
        #expect(model.toast?.message == settings.t(.toastUploadRenamedMany, 2))

        model.resolveSameName(try await ask("atla"), choice: .skip)
        #expect(Self.uploadTargets(model, in: "atla", on: remote).isEmpty, "atlanan adı sonraki öğe de atlar")
        #expect(model.toast?.message == settings.t(.toastSkipped, 4))

        model.resolveSameName(try await ask("surdur"), choice: .resume)
        #expect(Self.uploadTargets(model, in: "surdur", on: remote) == ["Klasor", "Klasor 2"])
        #expect(model.records.values.first { $0.rclone?.dstFs == "sunucu:surdur/Klasor" }?.rclone?.onlyMissing == true)

        model.resolveSameName(try await ask("ikisi"), choice: .keepBoth)
        #expect(Self.uploadTargets(model, in: "ikisi", on: remote) == ["Klasor 2", "Klasor 3", "rapor 2.pdf", "rapor 3.pdf"])
        #expect(model.toast?.message == settings.t(.toastUploadAdded, 4), "ikisini de tut seçildi: yeni adlar soruldu")
    }

    /// Madde 136 (model, motorsuz): sunucudaki adlarla karşılaştırma bağlantının ad kuralına göre yapılır. Okunmamış ya da
    /// rclone'un söylemediği kural ayrımsızdır (sorar); yalnızca `sensitive` iki adı da sorulmadan tutar. Sürdür ve yerine koy
    /// sunucudaki adı hedefler, ikisini de tut ayrımsız boş ad verir.
    @Test func serverClashesFollowTheServersNameRule() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        fixture.settings.keepRemoteVersions = true
        let remote = RemoteConnection(name: "sunucu", type: "alias")
        let local = fixture.root.appendingPathComponent("yerel", isDirectory: true)
        try FileManager.default.createDirectory(at: local.appendingPathComponent("klasor"), withIntermediateDirectories: true)
        let upper = local.appendingPathComponent("Rapor.pdf")
        try Data("yeni".utf8).write(to: upper)
        let folder = local.appendingPathComponent("klasor", isDirectory: true)
        let onServer = [RemoteEntry(path: "rapor.pdf", name: "rapor.pdf", size: 3, modified: nil, isDirectory: false),
                        RemoteEntry(path: "Klasor", name: "Klasor", size: nil, modified: nil, isDirectory: true)]
        func ask(_ path: String, _ nameCase: RemoteNameCase?) async -> SameNameRequest? {
            model.nameCaseForPreview(remote.name, nameCase)
            model.mainBrowser.browser = RemoteBrowserState(remote: remote, path: path, entries: onServer)
            _ = await model.requestUpload([upper, folder])?.value
            return model.mainBrowser.sameNameRequest
        }

        for nameCase: RemoteNameCase? in [nil, .unreported, .insensitive] {
            let request = try #require(await ask("sor", nameCase), "\(String(describing: nameCase))")
            #expect(request.conflicts == ["Rapor.pdf", "klasor"] && request.foldersConflict && request.ignoresCase)
            #expect(request.serverNames == ["Rapor.pdf": "rapor.pdf", "klasor": "Klasor"])
            model.mainBrowser.sameNameRequest = nil
        }
        #expect(model.transfers.isEmpty)

        // Ayrımlı sunucu, yüklenen adlar sunucuda yok (madde 148, `operations/stat`): sorulmaz, iki ad da kendi adıyla yüklenir.
        var asked: [String] = []
        model.statUploadName = { _, path in
            asked.append(path)
            return nil
        }
        #expect(await ask("ayrimli", .sensitive) == nil)
        #expect(await waitUntil(model, timeout: 5) { Self.uploadTargets(model, in: "ayrimli", on: remote) == ["Rapor.pdf", "klasor"] })
        #expect(model.mainBrowser.sameNameRequest == nil && asked == ["ayrimli/Rapor.pdf", "ayrimli/klasor"])
        #expect(model.remoteNameCases["sunucu"] == .sensitive)

        // Sürdür: klasör sunucudaki adıyla; dosya atlanır.
        model.resolveSameName(try #require(await ask("surdur", nil)), choice: .resume)
        #expect(Self.uploadTargets(model, in: "surdur", on: remote) == ["Klasor"])
        #expect(model.records.values.first { $0.rclone?.dstFs == "sunucu:surdur/Klasor" }?.rclone?.onlyMissing == true)

        // Yerine koy: ikisi de sunucudaki adı hedefler; önceki sürüm o adla saklanır.
        model.resolveSameName(try #require(await ask("yerine", .insensitive)), choice: .replace, replaceConfirmed: true)
        #expect(Self.uploadTargets(model, in: "yerine", on: remote) == ["Klasor", "rapor.pdf"])
        let replaced = model.records.values.filter { $0.rclone?.dstFs.hasPrefix("sunucu:yerine") == true }
        #expect(replaced.allSatisfy { $0.rclone?.replaces == true } && replaced.count == 2)
        let file = try #require(replaced.first { $0.rclone?.isDirectory == false }?.rclone)
        #expect(file.backup?.config["BackupDir"] == "sunucu:yerine/.descarcator-versions")
        let directory = try #require(replaced.first { $0.rclone?.isDirectory == true }?.rclone)
        #expect(directory.backup?.directory == "sunucu:yerine/.descarcator-versions/Klasor")

        // İkisini de tut: yeni adlar sunucudaki adlarla ayrımsız boştur.
        model.resolveSameName(try #require(await ask("ikisi", .unreported)), choice: .keepBoth)
        #expect(Self.uploadTargets(model, in: "ikisi", on: remote) == ["Rapor 2.pdf", "klasor 2"])
    }

    /// Madde 148, motorsuz: ayrımlı denen sunucuya yüklenen adın sorusu başarısız olursa yükleme güvenli tarafta kalıp
    /// sorar ve bağlantı ayrımlı kalır; sunucu listede olmayan tam adı bulursa sorar ve bağlantı ayrımsız hatırlanır
    /// (sonraki yükleme sunucuya sormadan sorar). Tam adı listede olan ya da sunucuda benzeri olmayan adlar sorulmaz.
    @Test func caseVariantUploadsAskWhenTheServerCannotBeAsked() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let remote = RemoteConnection(name: "sunucu", type: "sftp")
        let local = fixture.root.appendingPathComponent("yerel", isDirectory: true)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        let upper = local.appendingPathComponent("Rapor.pdf")
        let fresh = local.appendingPathComponent("yeni.txt")
        for file in [upper, fresh] { try Data("yeni".utf8).write(to: file) }
        let onServer = [RemoteEntry(path: "klasor/rapor.pdf", name: "rapor.pdf", size: 3, modified: nil, isDirectory: false)]
        var asked: [String] = []
        func upload(_ path: String) async {
            model.mainBrowser.browser = RemoteBrowserState(remote: remote, path: path, entries: onServer)
            _ = await model.requestUpload([upper, fresh])?.value
        }
        model.nameCaseForPreview(remote.name, .sensitive)
        #expect(AppModel.caseVariantNames(["Rapor.pdf", "rapor.pdf", "yeni.txt", "Rapor.pdf"], in: onServer) == ["Rapor.pdf"])

        // Soru başarısız: sorulur, bağlantı ayrımlı kalır.
        model.statUploadName = { _, path in
            asked.append(path)
            throw RPCError.engine("stat başarısız (test)")
        }
        await upload("klasor")
        #expect(await waitUntil(model, timeout: 5) { model.mainBrowser.sameNameRequest != nil })
        var request = try #require(model.mainBrowser.sameNameRequest)
        #expect(request.conflicts == ["Rapor.pdf"] && request.ignoresCase && request.serverNames == ["Rapor.pdf": "rapor.pdf"])
        #expect(asked == ["klasor/Rapor.pdf"] && model.remoteNameCases["sunucu"] == .sensitive && model.transfers.isEmpty)
        model.mainBrowser.sameNameRequest = nil

        // Sunucu tam adı buldu: sorulur, bağlantı ayrımsız hatırlanır.
        model.statUploadName = { _, path in
            asked.append(path)
            return RemoteEntry(path: path, name: "Rapor.pdf", size: 3, modified: nil, isDirectory: false)
        }
        await upload("klasor")
        #expect(await waitUntil(model, timeout: 5) { model.mainBrowser.sameNameRequest != nil })
        request = try #require(model.mainBrowser.sameNameRequest)
        #expect(request.conflicts == ["Rapor.pdf"] && request.ignoresCase)
        #expect(asked.count == 2 && model.remoteNameCases["sunucu"] == .insensitive && model.uploadNamesIgnoreCase(on: remote))
        model.mainBrowser.sameNameRequest = nil
        // Sonraki yükleme sunucuya sormadan, hemen sorar.
        await upload("klasor")
        #expect(model.mainBrowser.sameNameRequest?.conflicts == ["Rapor.pdf"] && asked.count == 2)
        #expect(model.transfers.isEmpty)
    }

    /// Madde 86, gerçek rclone ve yerel bir `alias` sunucusuyla (APFS: büyük küçük harf ayrımsız): iki ayrı yerel klasördeki
    /// aynı adlı dosyalar, büyük küçük harfi farklı bir dosya ve aynı adlı iki klasör tek yüklemede; sonra sunucudakiyle
    /// çakışan aynı adlı iki dosya "yerine koy" ile. Sunucudaki her sonuç bayt bayt kendi kaynağıdır.
    @Test func sameNamedUploadsOfOneBatchAllArriveIntact() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let server = fixture.root.appendingPathComponent("sunucu", isDirectory: true)
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "sunucu", type: "alias", parameters: ["remote": server.path])
        await model.refreshRemotes()
        model.sidebarSelection = .remote("sunucu")
        model.selectRemote("sunucu")
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.isLoading == false && model.mainBrowser.browser?.remote.name == "sunucu" })
        func pseudoRandom(_ count: Int, seed: UInt8) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }) }
        func write(_ data: Data, _ path: String) throws -> URL {
            let url = fixture.root.appendingPathComponent("yerel/" + path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            return url
        }
        let first = pseudoRandom(300_000, seed: 1), second = pseudoRandom(300_001, seed: 2), third = pseudoRandom(299_999, seed: 3)
        let a = try write(first, "A/rapor.pdf"), b = try write(second, "B/rapor.pdf"), c = try write(third, "C/Rapor.pdf")
        _ = try write(Data("A klasörü".utf8), "A/Klasor/not.txt")
        _ = try write(Data("B klasörü".utf8), "B/Klasor/not.txt")
        let folders = [fixture.root.appendingPathComponent("yerel/A/Klasor"), fixture.root.appendingPathComponent("yerel/B/Klasor")]
        func completedUploads() -> Int { model.transfers.filter { $0.direction == .upload && $0.status == .completed }.count }

        _ = await model.requestUpload([a, b, c] + folders)?.value
        #expect(model.mainBrowser.sameNameRequest == nil)
        #expect(await waitUntil(model, timeout: 60) { completedUploads() == 5 })
        #expect(try Data(contentsOf: server.appendingPathComponent("rapor.pdf")) == first)
        #expect(try Data(contentsOf: server.appendingPathComponent("rapor 2.pdf")) == second)
        #expect(try Data(contentsOf: server.appendingPathComponent("Rapor 3.pdf")) == third)
        #expect(Self.text(server.appendingPathComponent("Klasor/not.txt")) == "A klasörü")
        #expect(Self.text(server.appendingPathComponent("Klasor 2/not.txt")) == "B klasörü")
        #expect(Self.contents(server) == ["Klasor", "Klasor 2", "Rapor 3.pdf", "rapor 2.pdf", "rapor.pdf"])
        // Yerel dosyalara dokunulmaz.
        #expect(try Data(contentsOf: a) == first && Data(contentsOf: b) == second && Data(contentsOf: c) == third)

        // Sunucuda "rapor.pdf" var: bir kez sorulur; "yerine koy" yalnızca ilkini yazar, ikincisi yeni adla gelir.
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.entries.count == 5 })
        let fourth = pseudoRandom(250_000, seed: 4), fifth = pseudoRandom(250_001, seed: 5)
        let d = try write(fourth, "D/rapor.pdf"), e = try write(fifth, "E/rapor.pdf")
        _ = await model.requestUpload([d, e])?.value
        let request = try #require(model.mainBrowser.sameNameRequest)
        #expect(request.conflicts == ["rapor.pdf"])
        model.resolveSameName(request, choice: .replace, replaceConfirmed: true)
        #expect(model.toast?.message == fixture.settings.t(.toastUploadRenamed, "rapor.pdf", "rapor 4.pdf"))
        #expect(await waitUntil(model, timeout: 60) { completedUploads() == 7 })
        #expect(try Data(contentsOf: server.appendingPathComponent("rapor.pdf")) == fourth)
        #expect(try Data(contentsOf: server.appendingPathComponent("rapor 4.pdf")) == fifth)
        #expect(try Data(contentsOf: server.appendingPathComponent("rapor 2.pdf")) == second)
        #expect(try Data(contentsOf: server.appendingPathComponent("Rapor 3.pdf")) == third)
    }

    /// Madde 136, gerçek rclone ve yerel bir `alias` sunucusuyla (APFS: büyük küçük harf ayrımsız; rclone v1.75.2 `fsinfo`
    /// `CaseInsensitive: true` der): sunucuda "rapor.pdf" ve "Klasor/not.txt" varken "Rapor.pdf" ve "klasor" yüklenir.
    /// Düzeltmeden önce soru sorulmadı: rclone "rapor.pdf"nin ve "Klasor/not.txt"nin içeriğini değiştirdi (adlar sunucudaki
    /// gibi kaldı). Şimdi aynı adlı öğe penceresi sorar: ikisini de tut ayrımsız boş ad verir, sürdür ve yerine koy sunucudaki
    /// adı hedefler (yerine koyma önceki sürümü ".descarcator-versions"ta saklar), atla hiçbir şey yüklemez.
    @Test func caseVariantUploadsAreAskedAboutOnCaseInsensitiveServers() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        fixture.settings.keepRemoteVersions = true
        let model = fixture.model
        await model.launch()
        let server = fixture.root.appendingPathComponent("sunucu", isDirectory: true)
        try FileManager.default.createDirectory(at: server.appendingPathComponent("Klasor"), withIntermediateDirectories: true)
        try Data("sunucudaki rapor".utf8).write(to: server.appendingPathComponent("rapor.pdf"))
        try Data("sunucudaki not".utf8).write(to: server.appendingPathComponent("Klasor/not.txt"))
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "sunucu", type: "alias", parameters: ["remote": server.path])
        await model.refreshRemotes()
        model.sidebarSelection = .remote("sunucu")
        model.selectRemote("sunucu")
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.isLoading == false && model.mainBrowser.browser?.entries.count == 2 })
        let local = fixture.root.appendingPathComponent("yerel", isDirectory: true)
        try FileManager.default.createDirectory(at: local.appendingPathComponent("klasor"), withIntermediateDirectories: true)
        let upper = local.appendingPathComponent("Rapor.pdf")
        try Data("yüklenen rapor".utf8).write(to: upper)
        try Data("yüklenen not".utf8).write(to: local.appendingPathComponent("klasor/not.txt"))
        try Data("yeni dosya".utf8).write(to: local.appendingPathComponent("klasor/yeni.txt"))
        let folder = local.appendingPathComponent("klasor", isDirectory: true)
        func completedUploads() -> Int { model.transfers.filter { $0.direction == .upload && $0.status == .completed }.count }

        _ = await model.requestUpload([upper, folder])?.value
        if model.mainBrowser.sameNameRequest == nil {
            // Eski davranışın ölçümü: soru sorulmadan yüklendi; sunucudaki öğelerin ne olduğu kaydedilir.
            _ = await waitUntil(model, timeout: 60) { completedUploads() == 2 }
            Issue.record("""
                No same-name question: the server folder holds \(Self.contents(server)), rapor.pdf holds \
                “\(Self.text(server.appendingPathComponent("rapor.pdf")) ?? "-")”, Klasor/not.txt holds \
                “\(Self.text(server.appendingPathComponent("Klasor/not.txt")) ?? "-")”
                """)
        }
        var request = try #require(model.mainBrowser.sameNameRequest)
        #expect(model.remoteNameCases["sunucu"] == .insensitive)
        #expect(request.conflicts == ["Rapor.pdf", "klasor"] && request.foldersConflict && request.ignoresCase)
        #expect(request.serverNames == ["Rapor.pdf": "rapor.pdf", "klasor": "Klasor"])

        // Atla: hiçbir şey yüklenmez.
        model.resolveSameName(request, choice: .skip)
        #expect(model.transfers.isEmpty && model.toast?.message == fixture.settings.t(.toastSkipped, 2))

        // İkisini de tut: yeni adlar sunucudaki adlarla büyük küçük harf ayrımsız da boştur.
        _ = await model.requestUpload([upper, folder])?.value
        model.resolveSameName(try #require(model.mainBrowser.sameNameRequest), choice: .keepBoth)
        #expect(await waitUntil(model, timeout: 60) { completedUploads() == 2 })
        #expect(Self.contents(server) == ["Klasor", "Rapor 2.pdf", "klasor 2", "rapor.pdf"])
        #expect(Self.text(server.appendingPathComponent("rapor.pdf")) == "sunucudaki rapor")
        #expect(Self.text(server.appendingPathComponent("Rapor 2.pdf")) == "yüklenen rapor")
        #expect(Self.contents(server.appendingPathComponent("Klasor")) == ["not.txt"])
        #expect(Self.text(server.appendingPathComponent("Klasor/not.txt")) == "sunucudaki not")
        #expect(Self.text(server.appendingPathComponent("klasor 2/not.txt")) == "yüklenen not")

        // Sürdür: klasör sunucudaki adıyla ("Klasor") hedeflenir; yalnızca eksik dosya gelir, var olana dokunulmaz.
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.entries.count == 4 })
        _ = await model.requestUpload([folder])?.value
        request = try #require(model.mainBrowser.sameNameRequest)
        #expect(request.conflicts == ["klasor"] && request.serverNames == ["klasor": "Klasor"])
        model.resolveSameName(request, choice: .resume)
        #expect(model.records.values.contains { $0.rclone?.dstFs == "sunucu:Klasor" && $0.rclone?.onlyMissing == true })
        #expect(await waitUntil(model, timeout: 60) { completedUploads() == 3 })
        #expect(Self.contents(server.appendingPathComponent("Klasor")) == ["not.txt", "yeni.txt"])
        #expect(Self.text(server.appendingPathComponent("Klasor/not.txt")) == "sunucudaki not")

        // Yerine koy (onaylı): sunucudaki "rapor.pdf" hedeflenir; önceki sürüm saklanır, ad sunucudaki gibi kalır.
        _ = await model.requestUpload([upper])?.value
        model.resolveSameName(try #require(model.mainBrowser.sameNameRequest), choice: .replace, replaceConfirmed: true)
        let replacing = try #require(model.records.values.first { $0.rclone?.replaces == true })
        #expect(replacing.name == "rapor.pdf" && replacing.rclone?.dstRemote == "rapor.pdf" && replacing.localPath == upper.path)
        #expect(await waitUntil(model, timeout: 60) { completedUploads() == 4 })
        #expect(Self.text(server.appendingPathComponent("rapor.pdf")) == "yüklenen rapor")
        #expect(Self.contents(server) == [".descarcator-versions", "Klasor", "Rapor 2.pdf", "klasor 2", "rapor.pdf"])
        let kept = Self.contents(server.appendingPathComponent(".descarcator-versions"))
        #expect(kept.count == 1 && kept.allSatisfy { $0.hasPrefix("rapor-v") && $0.hasSuffix(".pdf") })
        #expect(Self.text(server.appendingPathComponent(".descarcator-versions/\(kept.first ?? "-")")) == "sunucudaki rapor")
        // Yerel dosyalara dokunulmaz.
        #expect(Self.text(upper) == "yüklenen rapor" && Self.contents(folder) == ["not.txt", "yeni.txt"])
    }

    /// Madde 136, gerçek rclone ve büyük küçük harfi gerçekten ayıran bir sunucuyla: rclone'un `memory` arka ucu (rcd'nin
    /// belleğinde, kova tabanlı; `fsinfo` `CaseInsensitive: false`). "Rapor.pdf" sunucudaki "rapor.pdf"nin yanına sorulmadan
    /// kendi adıyla yüklenir ve ikisi de kalır. Sonra `fsinfo` okunamıyor: aynı yükleme güvenli tarafta kalıp sorar; okuma
    /// düzelince yanıt bir kez okunur. Yapılandırmada bir bölüm değişince ad kuralı unutulur ve yeniden okunur.
    @Test func caseVariantUploadsKeepBothNamesOnCaseSensitiveServers() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "bellek", type: "memory", parameters: [:])
        let remote = RemoteConnection(name: "bellek", type: "memory")
        try await client.makeDirectory(remote, path: "kova")
        try await client.createFile(remote, path: "kova/rapor.pdf", contents: Data("server copy".utf8),
                                    staging: fixture.root.appendingPathComponent("staging", isDirectory: true))
        await model.refreshRemotes()
        var reads = 0
        var failing = false
        model.readFeatures = { client, remote in
            reads += 1
            if failing { throw RPCError.engine("fsinfo okunamadı (test)") }
            return try await client.featureSet(remote)
        }
        #expect(await Self.browse(model, "bellek", path: "kova") { model.mainBrowser.browser?.entries.map(\.name) == ["rapor.pdf"] })
        #expect(model.remoteNameCases["bellek"] == .sensitive && !model.uploadNamesIgnoreCase(on: remote))
        // Kök ve "kova" listelemeleri üst üste binebilir: ikisi de okuyabilir; sonrakiler okumaz.
        let firstReads = reads
        #expect((1...2).contains(firstReads))
        let local = fixture.root.appendingPathComponent("yerel", isDirectory: true)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        let upper = local.appendingPathComponent("Rapor.pdf")
        try Data("uploaded version".utf8).write(to: upper)
        func completedUploads() -> Int { model.transfers.filter { $0.direction == .upload && $0.status == .completed }.count }
        func onServer() async throws -> [String: Int64] {
            Dictionary(try await client.list(remote, path: "kova").map { ($0.name, $0.size ?? -1) }, uniquingKeysWith: { $1 })
        }

        _ = await model.requestUpload([upper])?.value
        #expect(model.mainBrowser.sameNameRequest == nil, "ayrımlı sunucuda sorulmaz")
        #expect(await waitUntil(model, timeout: 60) { completedUploads() == 1 })
        #expect(try await onServer() == ["rapor.pdf": 11, "Rapor.pdf": 16])
        // Liste yenilendi; özellikler yeniden okunmadı (bağlantı başına bir kez).
        model.navigate(to: "kova")
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.isLoading == false && model.mainBrowser.browser?.entries.count == 2 })
        #expect(reads == firstReads)

        // Yapılandırmada bir bölüm değişti: ad kuralı unutulur; yeniden okunana dek yüklemeler sorar. Okuma başarısız.
        try await client.createRemote(name: "baska", type: "memory", parameters: [:])
        await model.refreshRemotes()
        #expect(model.remoteNameCases["bellek"] == nil && model.uploadNamesIgnoreCase(on: remote))
        failing = true
        model.navigate(to: "kova")
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.isLoading == false && reads > firstReads })
        #expect(model.remoteNameCases["bellek"] == nil && model.uploadNamesIgnoreCase(on: remote))
        let shouting = fixture.root.appendingPathComponent("yerel2/RAPOR.pdf")
        try FileManager.default.createDirectory(at: shouting.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("shouting".utf8).write(to: shouting)
        _ = await model.requestUpload([shouting])?.value
        let request = try #require(model.mainBrowser.sameNameRequest, "okunamayan sunucu ayrımsız sayılır: sorulur")
        #expect(request.conflicts == ["RAPOR.pdf"] && request.ignoresCase && request.serverNames["RAPOR.pdf"] != nil)
        model.resolveSameName(request, choice: .keepBoth)
        #expect(await waitUntil(model, timeout: 60) { completedUploads() == 2 })
        #expect(try await onServer() == ["rapor.pdf": 11, "Rapor.pdf": 16, "RAPOR 2.pdf": 8])
        // Okunamadıkça her listelemede yeniden denenir (yüklemenin bitişi de listeler); okuma düzelince yanıt saklanır ve
        // ayrımlı sunucuda yine sorulmaz.
        let beforeRecovery = reads
        #expect(beforeRecovery >= firstReads + 1)
        failing = false
        model.navigate(to: "kova")
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.isLoading == false && model.remoteNameCases["bellek"] == .sensitive })
        let recovered = reads
        #expect(recovered > beforeRecovery)
        let other = local.appendingPathComponent("rapor 2.PDF")
        try Data("x".utf8).write(to: other)
        _ = await model.requestUpload([other])?.value
        #expect(model.mainBrowser.sameNameRequest == nil)
        #expect(await waitUntil(model, timeout: 60) { completedUploads() == 3 })
        #expect(try await onServer() == ["rapor.pdf": 11, "Rapor.pdf": 16, "RAPOR 2.pdf": 8, "rapor 2.PDF": 1])
        model.navigate(to: "kova")
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.isLoading == false && model.mainBrowser.browser?.entries.count == 4 })
        #expect(reads == recovered, "yanıt okununca bir daha okunmaz")
    }

    /// Madde 148, gerçek rclone ve yerel bir WebDAV sunucusuyla (`rclone serve webdav`, yalnızca 127.0.0.1, APFS klasörü:
    /// büyük küçük harf ayrımsız). rclone v1.75.2 WebDAV ve SFTP için sunucunun yazdığı disk ne olursa olsun `fsinfo`
    /// `CaseInsensitive: false` der. Düzeltmeden önce "Rapor.pdf" sorulmadan yüklendi ve sunucudaki "rapor.pdf"nin yerini
    /// aldı. Şimdi yüklenen ad önce sunucuya sorulur (`operations/stat`): sunucu listede olmayan tam adı bulur, bağlantı
    /// ayrımsız sayılır ve aynı adlı öğe penceresi sorar; ikisini de tut ve yerine koy madde 136'daki gibidir.
    @Test func caseVariantUploadsAreAskedAboutOnWebDAVServersOnCaseInsensitiveDisks() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        fixture.settings.keepRemoteVersions = true
        let model = fixture.model
        await model.launch()
        let server = fixture.root.appendingPathComponent("sunucu", isDirectory: true)
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        try Data("sunucudaki rapor".utf8).write(to: server.appendingPathComponent("rapor.pdf"))
        let port = try await fixture.serveWebDAV(server)
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "dav", type: "webdav", parameters: ["url": "http://127.0.0.1:\(port)/", "vendor": "other"])
        await model.refreshRemotes()
        model.sidebarSelection = .remote("dav")
        model.selectRemote("dav")
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.isLoading == false && model.mainBrowser.browser?.entries.count == 1 })
        #expect(model.remoteNameCases["dav"] == .sensitive, "rclone v1.75.2: WebDAV CaseInsensitive false")
        let local = fixture.root.appendingPathComponent("yerel", isDirectory: true)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        let upper = local.appendingPathComponent("Rapor.pdf")
        try Data("yüklenen rapor".utf8).write(to: upper)
        func completedUploads() -> Int { model.transfers.filter { $0.direction == .upload && $0.status == .completed }.count }

        _ = await model.requestUpload([upper])?.value
        // Soru sunucunun yanıtından sonra gelir.
        _ = await waitUntil(model, timeout: 30) { model.mainBrowser.sameNameRequest != nil || completedUploads() == 1 }
        if model.mainBrowser.sameNameRequest == nil {
            // Eski davranışın ölçümü: soru sorulmadan yüklendi; sunucudaki öğelerin ne olduğu kaydedilir.
            _ = await waitUntil(model, timeout: 60) { completedUploads() == 1 }
            Issue.record("""
                No same-name question: the server folder holds \(Self.contents(server)), rapor.pdf holds \
                “\(Self.text(server.appendingPathComponent("rapor.pdf")) ?? "-")”
                """)
        }
        let request = try #require(model.mainBrowser.sameNameRequest)
        #expect(model.remoteNameCases["dav"] == .insensitive, "sunucu bulduysa bağlantı ayrımsız sayılır")
        #expect(request.conflicts == ["Rapor.pdf"] && request.ignoresCase && request.serverNames == ["Rapor.pdf": "rapor.pdf"])

        // İkisini de tut: sunucudaki dosyaya dokunulmaz.
        model.resolveSameName(request, choice: .keepBoth)
        #expect(await waitUntil(model, timeout: 60) { completedUploads() == 1 })
        #expect(Self.contents(server) == ["Rapor 2.pdf", "rapor.pdf"])
        #expect(Self.text(server.appendingPathComponent("rapor.pdf")) == "sunucudaki rapor")
        #expect(Self.text(server.appendingPathComponent("Rapor 2.pdf")) == "yüklenen rapor")

        // Yerine koy (onaylı): bağlantı artık ayrımsız bilinir, soru hemen gelir; sunucudaki ad hedeflenir, önceki sürüm saklanır.
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.entries.count == 2 })
        _ = await model.requestUpload([upper])?.value
        model.resolveSameName(try #require(model.mainBrowser.sameNameRequest), choice: .replace, replaceConfirmed: true)
        let replacing = try #require(model.records.values.first { $0.rclone?.replaces == true })
        #expect(replacing.rclone?.dstRemote == "rapor.pdf")
        #expect(await waitUntil(model, timeout: 60) { completedUploads() == 2 })
        #expect(Self.text(server.appendingPathComponent("rapor.pdf")) == "yüklenen rapor")
        #expect(Self.contents(server) == [".descarcator-versions", "Rapor 2.pdf", "rapor.pdf"])
        let kept = Self.contents(server.appendingPathComponent(".descarcator-versions"))
        #expect(kept.count == 1 && kept.allSatisfy { $0.hasPrefix("rapor-v") && $0.hasSuffix(".pdf") })
        #expect(Self.text(server.appendingPathComponent(".descarcator-versions/\(kept.first ?? "-")")) == "sunucudaki rapor")
        #expect(Self.text(upper) == "yüklenen rapor")
    }

    /// Madde 149, gerçek rclone ve yerel bir `alias` sunucusuyla (APFS: büyük küçük harf ayrımsız; `fsinfo`
    /// `CaseInsensitive: true`). `operations/stat` "B.txt" sorulunca "b.txt"yi bulur ve "B.txt" adıyla bildirir: düzeltmeden
    /// önce "b.txt" → "B.txt" "zaten var" diye reddedildi. Şimdi yalnızca harfleri değişen ad geçici bir addan geçer (dosya
    /// ve klasör; içerik aynı kalır, geçici ad kalmaz); başka bir öğenin harf çeşidine yeniden adlandırma tam adla aynı
    /// soruyu sorar (Vazgeç ikisine de dokunmaz; Yerine Koy öncekini ".descarcator-versions"ta saklar); Yeni Dosya sunucudaki
    /// öğenin adıyla reddedilir.
    @Test func caseOnlyRenamesWorkAndCaseVariantsAskOnCaseInsensitiveServers() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        fixture.settings.keepRemoteVersions = true
        let model = fixture.model
        await model.launch()
        let server = fixture.root.appendingPathComponent("sunucu", isDirectory: true)
        try FileManager.default.createDirectory(at: server.appendingPathComponent("Docs"), withIntermediateDirectories: true)
        try Data("sunucudaki b".utf8).write(to: server.appendingPathComponent("b.txt"))
        try Data("sunucudaki a".utf8).write(to: server.appendingPathComponent("a.txt"))
        try Data("klasördeki".utf8).write(to: server.appendingPathComponent("Docs/in.txt"))
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "sunucu", type: "alias", parameters: ["remote": server.path])
        await model.refreshRemotes()
        model.sidebarSelection = .remote("sunucu")
        model.selectRemote("sunucu")
        #expect(await waitUntil(model, timeout: 15) {
            model.mainBrowser.browser?.isLoading == false && model.mainBrowser.browser?.entries.count == 3 && model.remoteNameCases["sunucu"] != nil
        })
        #expect(model.remoteNameCases["sunucu"] == .insensitive)
        func entry(_ name: String) throws -> RemoteEntry { try #require(model.mainBrowser.browser?.entries.first { $0.name == name }) }
        func reloaded(_ names: Set<String>) async -> Bool {
            await waitUntil(model, timeout: 15) { Set(model.mainBrowser.browser?.entries.map(\.name) ?? []) == names }
        }

        // Yalnızca harfleri değişen ad: dosya.
        model.rename(try entry("b.txt"), to: "B.txt")
        _ = await waitUntil(model, timeout: 15) { model.alert != nil || Self.contents(server).contains("B.txt") }
        if let alert = model.alert {
            Issue.record("Case-only rename refused: “\(alert.message)”; the server folder holds \(Self.contents(server))")
            model.alert = nil
        }
        #expect(await reloaded(["B.txt", "a.txt", "Docs"]))
        #expect(Self.contents(server) == ["B.txt", "Docs", "a.txt"], "geçici ad kalmaz")
        #expect(Self.text(server.appendingPathComponent("B.txt")) == "sunucudaki b")
        #expect(model.mainBrowser.selection == ["B.txt"])
        // Klasör (rclone `sync/move` "Docs" → "docs"yi örtüşen uzaklar diye reddeder).
        model.rename(try entry("Docs"), to: "docs")
        #expect(await reloaded(["B.txt", "a.txt", "docs"]))
        #expect(model.alert == nil)
        #expect(Self.contents(server) == ["B.txt", "a.txt", "docs"])
        #expect(Self.contents(server.appendingPathComponent("docs")) == ["in.txt"])
        #expect(Self.text(server.appendingPathComponent("docs/in.txt")) == "klasördeki")

        // Başka bir öğenin harf çeşidi: tam adla aynı soru, sunucudaki adla. Vazgeç: ikisine de dokunulmaz.
        model.rename(try entry("a.txt"), to: "b.txt")
        let replace = try #require(model.alert)
        #expect(replace.isDestructive && replace.action != nil)
        #expect(replace.title == fixture.settings.t(.renameReplaceTitle, "B.txt"))
        #expect(replace.message.contains(fixture.settings.t(.sameNameCaseNote)))
        model.alert = nil
        #expect(Self.contents(server) == ["B.txt", "a.txt", "docs"])
        #expect(Self.text(server.appendingPathComponent("B.txt")) == "sunucudaki b" && Self.text(server.appendingPathComponent("a.txt")) == "sunucudaki a")
        // Yerine Koy (onaylı): önceki dosya sürüm olarak saklanır, yeni ad yazıldığı gibidir.
        model.rename(try entry("a.txt"), to: "b.txt")
        let confirm = try #require(model.alert?.action)
        model.alert = nil
        confirm()
        #expect(await reloaded(["b.txt", "docs", ".descarcator-versions"]))
        #expect(model.alert == nil)
        #expect(Self.contents(server) == [".descarcator-versions", "b.txt", "docs"])
        #expect(Self.text(server.appendingPathComponent("b.txt")) == "sunucudaki a")
        let kept = Self.contents(server.appendingPathComponent(".descarcator-versions"))
        #expect(kept.count == 1 && kept.allSatisfy { $0.hasPrefix("B-v") && $0.hasSuffix(".txt") })
        #expect(Self.text(server.appendingPathComponent(".descarcator-versions/\(kept.first ?? "-")")) == "sunucudaki b")
        // Klasörün harf çeşidine dosya taşınmaz; Yeni Dosya sunucudaki öğenin adıyla reddedilir.
        model.rename(try entry("b.txt"), to: "DOCS")
        #expect(model.alert?.message == fixture.settings.engineError(RemoteFileError.exists("docs")))
        model.alert = nil
        await model.makeFile(named: "B.TXT")
        #expect(model.alert?.message == fixture.settings.engineError(RemoteFileError.exists("b.txt")))
        model.alert = nil
        #expect(Self.contents(server) == [".descarcator-versions", "b.txt", "docs"])
        #expect(Self.text(server.appendingPathComponent("b.txt")) == "sunucudaki a")
    }

    /// Madde 280, gerçek rclone ve APFS (ayrımsız) klasörünü sunan yerel bir WebDAV sunucusu (`rclone serve webdav`): rclone
    /// WebDAV için `CaseInsensitive: false` der, `operations/stat` "B.txt" sorulunca "b.txt"yi bulur. Düzeltmeden önce
    /// "b.txt" → "B.txt" ve "a.txt" → "B.txt" ("b.txt"nin yanında) "zaten var" diye reddedildi. Şimdi listede tam adı olmayan
    /// harf çeşidi önce sunucuya sorulur: bulunursa bağlantı ayrımsız sayılır, yalnızca harfleri değişen ad geçici bir addan
    /// geçer ve başka bir öğenin harf çeşidi yerine koyma sorusunu sunucudaki adla sorar.
    @Test func renamesOnCaseInsensitiveDisksBehindCaseSensitiveProtocolsAsk() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let server = fixture.root.appendingPathComponent("sunucu", isDirectory: true)
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        try Data("sunucudaki b".utf8).write(to: server.appendingPathComponent("b.txt"))
        try Data("sunucudaki a".utf8).write(to: server.appendingPathComponent("a.txt"))
        let port = try await fixture.serveWebDAV(server)
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "dav", type: "webdav", parameters: ["url": "http://127.0.0.1:\(port)/", "vendor": "other"])
        await model.refreshRemotes()
        model.sidebarSelection = .remote("dav")
        model.selectRemote("dav")
        #expect(await waitUntil(model, timeout: 15) {
            model.mainBrowser.browser?.isLoading == false && model.mainBrowser.browser?.entries.count == 2 && model.remoteNameCases["dav"] != nil
        })
        #expect(model.remoteNameCases["dav"] == .sensitive, "rclone v1.75.2: WebDAV CaseInsensitive false")
        func entry(_ name: String) throws -> RemoteEntry { try #require(model.mainBrowser.browser?.entries.first { $0.name == name }) }

        // Yalnızca harfleri değişen ad: sunucu sorulur, bağlantı ayrımsız sayılır, ad geçici bir addan geçer.
        model.rename(try entry("b.txt"), to: "B.txt")
        _ = await waitUntil(model, timeout: 30) { model.alert != nil || Self.contents(server) == ["B.txt", "a.txt"] }
        if let alert = model.alert {
            Issue.record("Case-only rename refused: “\(alert.message)”; the server folder holds \(Self.contents(server))")
            model.alert = nil
        }
        #expect(Self.contents(server) == ["B.txt", "a.txt"], "geçici ad kalmaz")
        #expect(Self.text(server.appendingPathComponent("B.txt")) == "sunucudaki b")
        #expect(model.remoteNameCases["dav"] == .insensitive)
        #expect(await waitUntil(model, timeout: 15) { Set(model.mainBrowser.browser?.entries.map(\.name) ?? []) == ["B.txt", "a.txt"] })

        // Başka bir öğenin harf çeşidi (bağlantı yine ayrımlı bilinirken): soru sunucunun yanıtından sonra, sunucudaki adla gelir.
        model.nameCaseForPreview("dav", .sensitive)
        model.rename(try entry("a.txt"), to: "b.txt")
        _ = await waitUntil(model, timeout: 30) { model.alert != nil }
        let replace = try #require(model.alert)
        #expect(replace.isDestructive && replace.action != nil, "\(replace.message)")
        #expect(replace.title == fixture.settings.t(.renameReplaceTitle, "B.txt"))
        #expect(replace.message.contains(fixture.settings.t(.sameNameCaseNote)))
        #expect(model.remoteNameCases["dav"] == .insensitive)
        model.alert = nil
        #expect(Self.contents(server) == ["B.txt", "a.txt"])
        #expect(Self.text(server.appendingPathComponent("B.txt")) == "sunucudaki b" && Self.text(server.appendingPathComponent("a.txt")) == "sunucudaki a")
    }

    /// Madde 149, büyük küçük harfi gerçekten ayıran sunucu (rclone `memory`, `CaseInsensitive: false`): "a.txt" → "B.txt"
    /// "b.txt"nin yanına sorulmadan yapılır ve iki ad da kalır; yalnızca harfleri değişen ad tek taşımayla değişir.
    @Test func renamesKeepBothCaseVariantsOnCaseSensitiveServers() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "bellek", type: "memory", parameters: [:])
        let remote = RemoteConnection(name: "bellek", type: "memory")
        try await client.makeDirectory(remote, path: "kova")
        let staging = fixture.root.appendingPathComponent("staging", isDirectory: true)
        try await client.createFile(remote, path: "kova/b.txt", contents: Data("bb".utf8), staging: staging)
        try await client.createFile(remote, path: "kova/a.txt", contents: Data("aaa".utf8), staging: staging)
        await model.refreshRemotes()
        #expect(await Self.browse(model, "bellek", path: "kova") {
            model.mainBrowser.browser?.entries.count == 2 && model.remoteNameCases["bellek"] != nil
        })
        #expect(model.remoteNameCases["bellek"] == .sensitive)
        func entry(_ name: String) throws -> RemoteEntry { try #require(model.mainBrowser.browser?.entries.first { $0.name == name }) }
        func onServer() async throws -> [String: Int64] {
            Dictionary(try await client.list(remote, path: "kova").map { ($0.name, $0.size ?? -1) }, uniquingKeysWith: { $1 })
        }

        model.rename(try entry("a.txt"), to: "B.txt")
        #expect(model.alert == nil, "ayrımlı sunucuda sorulmaz")
        #expect(await waitUntil(model, timeout: 15) { Set(model.mainBrowser.browser?.entries.map(\.name) ?? []) == ["B.txt", "b.txt"] })
        #expect(try await onServer() == ["b.txt": 2, "B.txt": 3])
        model.rename(try entry("b.txt"), to: "b.TXT")
        #expect(await waitUntil(model, timeout: 15) { Set(model.mainBrowser.browser?.entries.map(\.name) ?? []) == ["B.txt", "b.TXT"] })
        #expect(model.alert == nil)
        #expect(try await onServer() == ["b.TXT": 2, "B.txt": 3])
        // Tam ad: bugünkü gibi sorulur.
        model.rename(try entry("b.TXT"), to: "B.txt")
        #expect(model.alert?.isDestructive == true && model.alert?.title == fixture.settings.t(.renameReplaceTitle, "B.txt"))
        #expect(model.alert?.message.contains(fixture.settings.t(.sameNameCaseNote)) == false)
        model.alert = nil
    }

    /// Madde 150, gerçek rclone ve büyük küçük harfi ayıran bir APFS disk görüntüsündeki klasöre giden `alias`: rclone
    /// v1.75.2 yerel arka uç için birim ne olursa olsun `CaseInsensitive: true` der. Düzeltmeden önce "Rapor.pdf" sunucudaki
    /// "rapor.pdf"nin yanına yüklenirken sorulurdu (fazladan bir soru; rclone ikisini de tutardı). Şimdi klasörün biriminin
    /// kuralı okunur: sorulmadan iki dosya da kalır (rclone'un `operations/stat`'ı orada da harf ayrımsız arar: madde 148'in
    /// sorusu yerine birim sorulur). Yalnızca harfleri değişen ad (dosya ve klasör) tek taşımayla değişir.
    /// Madde 340: aynı `stat` yüzünden başka bir öğenin harf çeşidine yeniden adlandırma, Yeni Dosya ve Çoğalt "zaten var"
    /// diye reddediliyordu; şimdi birim iki adı da tuttuğu için ikisi de kalır.
    @Test func caseVariantUploadsKeepBothNamesOnCaseSensitiveLocalVolumes() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let disk = try await AppTestDiskImage(in: fixture.root.appendingPathComponent("images", isDirectory: true), megabytes: 16,
                                        fileSystem: "Case-sensitive APFS", prefix: "DescCase")
        defer { await disk.cleanUp() }
        let model = fixture.model
        await model.launch()
        let server = try #require(disk.mountPoint).appendingPathComponent("sunucu", isDirectory: true)
        try FileManager.default.createDirectory(at: server.appendingPathComponent("Docs"), withIntermediateDirectories: true)
        try Data("sunucudaki rapor".utf8).write(to: server.appendingPathComponent("rapor.pdf"))
        try Data("sunucudaki b".utf8).write(to: server.appendingPathComponent("b.txt"))
        try Data("klasördeki".utf8).write(to: server.appendingPathComponent("Docs/in.txt"))
        // Madde 520: bağlantının hedefi testin klasörünün dışındadır (disk görüntüsü); kullanıcı izin vermiş gibi.
        model.loadedApprovedFolders = model.approvedProtectedFolders() + [EngineSandbox.resolved(server).path]
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "sunucu", type: "alias", parameters: ["remote": server.path])
        #expect(try await client.featureSet(RemoteConnection(name: "sunucu", type: "alias")).nameCase == .insensitive, "rclone birime bakmaz")
        await model.refreshRemotes()
        #expect(model.remoteLocalRoots["sunucu"] == server.standardizedFileURL.path)
        model.sidebarSelection = .remote("sunucu")
        model.selectRemote("sunucu")
        #expect(await waitUntil(model, timeout: 15) {
            model.mainBrowser.browser?.isLoading == false && model.mainBrowser.browser?.entries.count == 3 && model.remoteNameCases["sunucu"] != nil
        })
        #expect(model.remoteNameCases["sunucu"] == .sensitive)
        let upper = fixture.root.appendingPathComponent("yerel/Rapor.pdf")
        try FileManager.default.createDirectory(at: upper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("yüklenen rapor".utf8).write(to: upper)
        func completedUploads() -> Int { model.transfers.filter { $0.direction == .upload && $0.status == .completed }.count }

        // Ayrımlı bağlantıda harf çeşidi önce denetlenir (burada birim, başka sunucuda madde 148'in `operations/stat`'ı): soru
        // gelecekse ondan sonra gelir.
        _ = await model.requestUpload([upper])?.value
        #expect(await waitUntil(model, timeout: 60) { completedUploads() == 1 || model.mainBrowser.sameNameRequest != nil })
        if let request = model.mainBrowser.sameNameRequest {
            Issue.record("Same-name question on a case-sensitive volume: conflicts \(request.conflicts), server names \(request.serverNames)")
            model.resolveSameName(request, choice: .keepBoth)
            _ = await waitUntil(model, timeout: 60) { completedUploads() == 1 }
        }
        #expect(Self.contents(server) == ["Docs", "Rapor.pdf", "b.txt", "rapor.pdf"])
        #expect(model.remoteNameCases["sunucu"] == .sensitive)
        #expect(Self.text(server.appendingPathComponent("rapor.pdf")) == "sunucudaki rapor")
        #expect(Self.text(server.appendingPathComponent("Rapor.pdf")) == "yüklenen rapor")

        // Yalnızca harfleri değişen ad: dosya ve klasör tek taşımayla değişir (ayrımlı birimde `movefile` "b.txt" → "B.txt"
        // ve `sync/move` "Docs" → "docs" doğrudan çalışır; elle ölçüldü).
        func entry(_ name: String) throws -> RemoteEntry { try #require(model.mainBrowser.browser?.entries.first { $0.name == name }) }
        func reloaded(_ names: Set<String>) async -> Bool {
            await waitUntil(model, timeout: 15) { Set(model.mainBrowser.browser?.entries.map(\.name) ?? []) == names }
        }
        #expect(await reloaded(["Docs", "Rapor.pdf", "b.txt", "rapor.pdf"]))
        model.rename(try entry("b.txt"), to: "B.txt")
        #expect(await reloaded(["Docs", "Rapor.pdf", "B.txt", "rapor.pdf"]))
        model.rename(try entry("Docs"), to: "docs")
        #expect(await reloaded(["docs", "Rapor.pdf", "B.txt", "rapor.pdf"]))
        #expect(model.alert == nil, "\(model.alert?.message ?? "")")
        #expect(Self.contents(server) == ["B.txt", "Rapor.pdf", "docs", "rapor.pdf"])
        #expect(Self.text(server.appendingPathComponent("B.txt")) == "sunucudaki b")
        #expect(Self.text(server.appendingPathComponent("docs/in.txt")) == "klasördeki")

        // Madde 340: başka bir öğenin harf çeşidine yeniden adlandırma, Yeni Dosya ve Çoğalt; iki ad da kalır.
        let copy = UniqueName.copyName(of: "B.txt", word: fixture.settings.t(.copyWord), taken: [])
        try Data("küçük kopya".utf8).write(to: server.appendingPathComponent(copy.lowercased()))
        model.rename(try entry("Rapor.pdf"), to: "RAPOR.pdf")
        _ = await waitUntil(model, timeout: 15) { model.alert != nil || Self.contents(server).contains("RAPOR.pdf") }
        #expect(model.alert == nil, "\(model.alert?.message ?? "")")
        model.alert = nil
        await model.makeFile(named: "b.txt")
        #expect(model.alert == nil, "\(model.alert?.message ?? "")")
        model.alert = nil
        #expect(await reloaded(["docs", "RAPOR.pdf", "B.txt", "b.txt", "rapor.pdf", copy.lowercased()]))
        model.duplicate([try entry("B.txt")])
        #expect(await reloaded(["docs", "RAPOR.pdf", "B.txt", "b.txt", "rapor.pdf", copy.lowercased(), copy]))
        #expect(model.alert == nil, "\(model.alert?.message ?? "")")
        #expect(Self.contents(server) == ["B.txt", copy, "RAPOR.pdf", "b.txt", copy.lowercased(), "docs", "rapor.pdf"].sorted())
        #expect(Self.text(server.appendingPathComponent("RAPOR.pdf")) == "yüklenen rapor")
        #expect(Self.text(server.appendingPathComponent("rapor.pdf")) == "sunucudaki rapor")
        #expect(Self.text(server.appendingPathComponent("b.txt")) == "")
        #expect(Self.text(server.appendingPathComponent(copy)) == "sunucudaki b")
        #expect(Self.text(server.appendingPathComponent(copy.lowercased())) == "küçük kopya")
        await fixture.shutdown()
        await disk.cleanUp()
        #expect(!(await AppTestDiskImage.attachedTestImages()).contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }
}

