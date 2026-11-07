// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import CryptoKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Uzak tarayıcıda gezinme (grup 8): arama ve gizli öğeler (madde 29), bilgi paneli (madde 30), geri/ileri (madde 34).
/// Gerçek rclone ve yerel bir `alias` uzağı; `AppModelTests` ile aynı sırada çalışır.
extension AppModelTests {
    /// Madde 29: araç çubuğundaki arama tarayıcıda geçerli klasörü süzer, aktarım listesinin aramasına dokunmaz; gizli
    /// öğeler gizlenip gösterilir; alt klasörlerde arama iç içe öğeleri bulur ve sonuçlarla çalışılabilir; başka bir
    /// klasöre geçince arama temizlenir.
    @Test func browserSearchFiltersTheFolderAndSubfolders() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        _ = try await Self.localServer(fixture, files: [
            "site/index.php": "<?php", "site/.htaccess": "deny", "site/Rapor.pdf": "r", "site/Şirket notları.txt": "n",
            "site/assets/logo.svg": "<svg/>", "site/assets/eski/logo-2025.png": "p", "site/.git/logo.txt": "g",
            "gizli/.yalnizca": "x",
        ])
        #expect(await Self.browse(model, "yerel", path: "site") { model.mainBrowser.browser?.entries.count == 6 })
        #expect(model.settings.browserShowsHiddenFiles, "varsayılan: gizli öğeler görünür (önceki davranış)")
        #expect(model.mainBrowser.displayedEntries.count == 6)

        // Aktarım listesinin araması ayrı kalır.
        model.searchText = "aktarım araması"
        model.setBrowserQuery("rapor")
        #expect(model.mainBrowser.displayedEntries.map(\.name) == ["Rapor.pdf"])
        #expect(model.searchText == "aktarım araması")
        model.setBrowserQuery("sirket")
        #expect(model.mainBrowser.displayedEntries.map(\.name) == ["Şirket notları.txt"], "aksan duyarsız")
        model.setBrowserQuery("yok-boyle-bir-sey")
        #expect(model.mainBrowser.emptyState == .noMatches("yok-boyle-bir-sey"))

        // Gizli öğeler: seçili gizli öğe gizlenince seçimden çıkar.
        model.setBrowserQuery("")
        model.mainBrowser.selection = ["site/.htaccess", "site/index.php"]
        model.toggleHiddenFiles()
        #expect(!model.settings.browserShowsHiddenFiles)
        #expect(!model.mainBrowser.displayedEntries.contains { $0.name.hasPrefix(".") } && model.mainBrowser.displayedEntries.count == 4)
        #expect(model.mainBrowser.selection == ["site/index.php"])

        // Alt klasörlerde arama: gizli klasörün içi (".git") gizliyken bulunmaz.
        model.setSearchesSubfolders(true)
        model.setBrowserQuery("logo")
        #expect(await waitUntil(model, timeout: 15) { if case .done = model.mainBrowser.search { true } else { false } })
        #expect(model.mainBrowser.displayedEntries.map(\.path).sorted() == ["site/assets/eski/logo-2025.png", "site/assets/logo.svg"])
        let nested = try #require(model.mainBrowser.displayedEntries.first { $0.name == "logo-2025.png" })
        #expect(model.mainBrowser.displayedName(nested) == "assets/eski/logo-2025.png")
        model.toggleHiddenFiles()
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.displayedEntries.count == 3 })
        // Sonuçlar seçilip işlenebilir (başka klasördeki öğe de).
        model.mainBrowser.selection = [nested.id]
        #expect(model.mainBrowser.selectedEntries.map(\.path) == [nested.path])

        // Başka klasöre geçmek aramayı temizler.
        model.navigate(to: "gizli")
        #expect(model.mainBrowser.query.isEmpty && model.mainBrowser.search == .idle)
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.path == "gizli" && model.mainBrowser.browser?.isLoading == false })
        model.toggleHiddenFiles()
        #expect(model.mainBrowser.emptyState == .onlyHidden)
        model.toggleHiddenFiles()
        #expect(model.mainBrowser.displayedEntries.map(\.name) == [".yalnizca"])
        #expect(model.searchText == "aktarım araması")
    }

    /// Madde 30: bilgi paneli boyutu, MIME türünü, izinleri ve sahibi gösterir; yerel diskte (yavaş özet) özetler
    /// kendiliğinden hesaplanmaz, istenince doğru hesaplanır; özet bildirmeyen FTP'de SHA-256 indirilerek hesaplanır.
    @Test func infoPanelShowsMetadataAndChecksumsOnDemand() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let text = "Descarcator bilgi paneli\n"
        _ = try await Self.localServer(fixture, files: ["Belgeler/not.txt": text])
        #expect(await Self.browse(model, "yerel", path: "Belgeler") { model.mainBrowser.browser?.entries.count == 1 })
        let entry = try #require(model.mainBrowser.browser?.entries.first)
        model.showInfo(entry)
        #expect(model.isInspectorVisible && model.mainBrowser.selectedEntries == [entry])
        await model.loadRemoteInfo(entry)
        let state = try #require(model.mainBrowser.remoteInfo)
        #expect(state.error == nil && !state.isLoading)
        let info = try #require(state.info)
        #expect(info.entry.size == Int64(text.utf8.count) && info.entry.mimeType?.hasPrefix("text/plain") == true)
        #expect(info.permissions?.hasPrefix("-rw") == true && info.owner == String(getuid()))
        #expect(info.hashes.isEmpty && state.checksums == .notRequested, "yerel diskte özet kendiliğinden hesaplanmaz")
        #expect(model.remoteHashSupport["yerel"]?.isSlow == true)

        model.computeChecksums()
        #expect(await waitUntil(model, timeout: 20) { model.mainBrowser.remoteInfo?.checksums == .shown })
        let hashes = try #require(model.mainBrowser.remoteInfo?.info?.hashes)
        #expect(hashes["sha256"] == Self.sha256(Data(text.utf8)) && hashes["md5"] != nil && hashes["sha1"] != nil)

        // FTP: özet yok, SHA-256 dosya indirilerek hesaplanır.
        let (_, remote) = try await Self.hosting(fixture, files: ["public_html/index.php": "<?php echo 1;"])
        #expect(await Self.browse(model, remote, path: "public_html") { model.mainBrowser.browser?.entries.count == 1 })
        let php = try #require(model.mainBrowser.browser?.entries.first)
        model.showInfo(php)
        await model.loadRemoteInfo(php)
        #expect(model.remoteHashSupport[remote]?.types.isEmpty == true)
        #expect(model.mainBrowser.remoteInfo?.info?.permissions == nil && model.mainBrowser.remoteInfo?.checksums == .notRequested)
        model.computeChecksums()
        #expect(await waitUntil(model, timeout: 20) { model.mainBrowser.remoteInfo?.checksums == .shown })
        #expect(model.mainBrowser.remoteInfo?.info?.hashes == ["sha256": Self.sha256(Data("<?php echo 1;".utf8))])
        model.clearRemoteInfo()
        #expect(model.mainBrowser.remoteInfo == nil)
    }

    /// Madde 40: klasör yüklemesi ve indirmesi `.DS_Store`, `._*` ve `.git`'i (içiyle) atlar, `.htaccess` gibi adlar
    /// aktarılır; tek tek seçilen dosya süzülmez; süzgeç kapatılınca her şey aktarılır.
    @Test func folderTransfersSkipExcludedNames() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let server = try await Self.localServer(fixture, files: [
            "uzak/index.html": "i", "uzak/.DS_Store": "d", "uzak/._index.html": "a", "uzak/.git/HEAD": "h", "uzak/.htaccess": "x",
            "uzak/alt/.DS_Store": "d", "uzak/alt/resim.png": "p",
        ])
        #expect(await Self.browse(model, "yerel", path: "") { model.mainBrowser.browser?.entries.map(\.name) == ["uzak"] })
        let local = fixture.root.appendingPathComponent("yerel-site", isDirectory: true)
        for (path, text) in ["index.php": "<?php", ".DS_Store": "d", "._index.php": "a", ".git/config": "c", ".git/objects/1": "o",
                             ".htaccess": "x", "css/.DS_Store": "d", "css/site.css": "s"] {
            let url = local.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        func tree(_ root: URL) -> [String] { ((try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? []).sorted() }

        _ = await model.requestUpload([local])?.value
        #expect(await waitUntil(model) { model.transfers.contains { $0.direction == .upload && $0.status == .completed } })
        #expect(tree(server.appendingPathComponent("yerel-site")) == [".htaccess", "css", "css/site.css", "index.php"])

        let folder = try #require(model.mainBrowser.browser?.entries.first { $0.name == "uzak" })
        model.download([folder])
        #expect(await waitUntil(model) { model.transfers.contains { $0.direction == .download && $0.status == .completed } })
        #expect(tree(fixture.downloads.appendingPathComponent("uzak")) == [".htaccess", "alt", "alt/resim.png", "index.html"])

        // Tek tek seçilen dosya süzülmez.
        model.navigate(to: "uzak")
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.entries.contains { $0.name == ".DS_Store" } == true })
        model.download([try #require(model.mainBrowser.browser?.entries.first { $0.name == ".DS_Store" })])
        #expect(await waitUntil(model) { FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent(".DS_Store").path) })

        // Süzgeç kapalı: her şey aktarılır.
        fixture.settings.transferExclusionsEnabled = false
        model.navigate(to: "")
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.entries.contains { $0.name == "uzak" } == true })
        model.download([try #require(model.mainBrowser.browser?.entries.first { $0.name == "uzak" })])
        model.resolveSameName(try #require(model.mainBrowser.sameNameRequest), choice: .keepBoth)
        #expect(await waitUntil(model) { model.transfers.filter { $0.direction == .download && $0.status == .completed }.count == 3 })
        #expect(tree(fixture.downloads.appendingPathComponent("uzak 2")).contains(".git/HEAD"))
        #expect(tree(fixture.downloads.appendingPathComponent("uzak 2")).contains("._index.html"))
    }

    /// Madde 34: Geri ve İleri geçmişi Finder'daki gibi: yeni bir klasör İleri'yi temizler, aynı klasör eklenmez, başka bir
    /// bağlantı geçmişi sıfırlar; geçmiş sınırlıdır. Geri ve İleri aramayı temizler.
    @Test func backAndForwardFollowFinder() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let one = RemoteConnection(name: "bir", type: "sftp")
        model.remotesForPreview([one, RemoteConnection(name: "iki", type: "ftp")])
        model.selectRemote("bir")
        #expect(!model.mainBrowser.canGoBack && !model.mainBrowser.canGoForward)
        model.navigate(to: "a")
        model.navigate(to: "a/b")
        model.navigate(to: "a/b")
        #expect(model.mainBrowser.browser?.back == ["", "a"])
        model.setBrowserQuery("arama")
        model.goBack()
        #expect(model.mainBrowser.browser?.path == "a" && model.mainBrowser.browser?.forward == ["a/b"] && model.mainBrowser.query.isEmpty)
        model.goBack()
        #expect(model.mainBrowser.browser?.path == "" && !model.mainBrowser.canGoBack && model.mainBrowser.browser?.forward == ["a/b", "a"])
        model.goForward()
        #expect(model.mainBrowser.browser?.path == "a" && model.mainBrowser.canGoBack && model.mainBrowser.canGoForward)
        model.navigate(to: "c")
        #expect(model.mainBrowser.browser?.back == ["", "a"] && !model.mainBrowser.canGoForward, "yeni klasör İleri'yi temizler")
        for index in 0..<(AppModel.browserHistoryLimit + 10) { model.navigate(to: "d/\(index)") }
        #expect(model.mainBrowser.browser?.back.count == AppModel.browserHistoryLimit)
        model.selectRemote("iki")
        #expect(!model.mainBrowser.canGoBack && !model.mainBrowser.canGoForward && model.mainBrowser.browser?.remote == RemoteConnection(name: "iki", type: "ftp"))
        _ = one
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
