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
}
