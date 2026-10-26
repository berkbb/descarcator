// SPDX-License-Identifier: GPL-3.0-or-later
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
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        _ = try await Self.localServer(fixture, files: [
            "site/index.php": "<?php", "site/.htaccess": "deny", "site/Rapor.pdf": "r", "site/Şirket notları.txt": "n",
            "site/assets/logo.svg": "<svg/>", "site/assets/eski/logo-2025.png": "p", "site/.git/logo.txt": "g",
            "gizli/.yalnizca": "x",
        ])
        #expect(await Self.browse(model, "yerel", path: "site") { model.browser?.entries.count == 6 })
        #expect(model.settings.browserShowsHiddenFiles, "varsayılan: gizli öğeler görünür (önceki davranış)")
        #expect(model.displayedBrowserEntries.count == 6)

        // Aktarım listesinin araması ayrı kalır.
        model.searchText = "aktarım araması"
        model.setBrowserQuery("rapor")
        #expect(model.displayedBrowserEntries.map(\.name) == ["Rapor.pdf"])
        #expect(model.searchText == "aktarım araması")
        model.setBrowserQuery("sirket")
        #expect(model.displayedBrowserEntries.map(\.name) == ["Şirket notları.txt"], "aksan duyarsız")
        model.setBrowserQuery("yok-boyle-bir-sey")
        #expect(model.browserEmptyState == .noMatches("yok-boyle-bir-sey"))

        // Gizli öğeler: seçili gizli öğe gizlenince seçimden çıkar.
        model.setBrowserQuery("")
        model.browserSelection = ["site/.htaccess", "site/index.php"]
        model.toggleHiddenFiles()
        #expect(!model.settings.browserShowsHiddenFiles)
        #expect(!model.displayedBrowserEntries.contains { $0.name.hasPrefix(".") } && model.displayedBrowserEntries.count == 4)
        #expect(model.browserSelection == ["site/index.php"])

        // Alt klasörlerde arama: gizli klasörün içi (".git") gizliyken bulunmaz.
        model.setSearchesSubfolders(true)
        model.setBrowserQuery("logo")
        #expect(await waitUntil(model, timeout: 15) { if case .done = model.browserSearch { true } else { false } })
        #expect(model.displayedBrowserEntries.map(\.path).sorted() == ["site/assets/eski/logo-2025.png", "site/assets/logo.svg"])
        let nested = try #require(model.displayedBrowserEntries.first { $0.name == "logo-2025.png" })
        #expect(model.displayedName(nested) == "assets/eski/logo-2025.png")
        model.toggleHiddenFiles()
        #expect(await waitUntil(model, timeout: 15) { model.displayedBrowserEntries.count == 3 })
        // Sonuçlar seçilip işlenebilir (başka klasördeki öğe de).
        model.browserSelection = [nested.id]
        #expect(model.selectedBrowserEntries.map(\.path) == [nested.path])

        // Başka klasöre geçmek aramayı temizler.
        model.navigate(to: "gizli")
        #expect(model.browserQuery.isEmpty && model.browserSearch == .idle)
        #expect(await waitUntil(model, timeout: 15) { model.browser?.path == "gizli" && model.browser?.isLoading == false })
        model.toggleHiddenFiles()
        #expect(model.browserEmptyState == .onlyHidden)
        model.toggleHiddenFiles()
        #expect(model.displayedBrowserEntries.map(\.name) == [".yalnizca"])
        #expect(model.searchText == "aktarım araması")
    }

    /// Madde 30: bilgi paneli boyutu, MIME türünü, izinleri ve sahibi gösterir; yerel diskte (yavaş özet) özetler
    /// kendiliğinden hesaplanmaz, istenince doğru hesaplanır; özet bildirmeyen FTP'de SHA-256 indirilerek hesaplanır.
    @Test func infoPanelShowsMetadataAndChecksumsOnDemand() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let text = "Descarcator bilgi paneli\n"
        _ = try await Self.localServer(fixture, files: ["Belgeler/not.txt": text])
        #expect(await Self.browse(model, "yerel", path: "Belgeler") { model.browser?.entries.count == 1 })
        let entry = try #require(model.browser?.entries.first)
        model.showInfo(entry)
        #expect(model.isInspectorVisible && model.selectedBrowserEntries == [entry])
        await model.loadRemoteInfo(entry)
        let state = try #require(model.remoteInfo)
        #expect(state.error == nil && !state.isLoading)
        let info = try #require(state.info)
        #expect(info.entry.size == Int64(text.utf8.count) && info.entry.mimeType?.hasPrefix("text/plain") == true)
        #expect(info.permissions?.hasPrefix("-rw") == true && info.owner == String(getuid()))
        #expect(info.hashes.isEmpty && state.checksums == .notRequested, "yerel diskte özet kendiliğinden hesaplanmaz")
        #expect(model.remoteHashSupport["yerel"]?.isSlow == true)

        model.computeChecksums()
        #expect(await waitUntil(model, timeout: 20) { model.remoteInfo?.checksums == .shown })
        let hashes = try #require(model.remoteInfo?.info?.hashes)
        #expect(hashes["sha256"] == Self.sha256(Data(text.utf8)) && hashes["md5"] != nil && hashes["sha1"] != nil)

        // FTP: özet yok, SHA-256 dosya indirilerek hesaplanır.
        let (_, remote) = try await Self.hosting(fixture, files: ["public_html/index.php": "<?php echo 1;"])
        #expect(await Self.browse(model, remote, path: "public_html") { model.browser?.entries.count == 1 })
        let php = try #require(model.browser?.entries.first)
        model.showInfo(php)
        await model.loadRemoteInfo(php)
        #expect(model.remoteHashSupport[remote]?.types.isEmpty == true)
        #expect(model.remoteInfo?.info?.permissions == nil && model.remoteInfo?.checksums == .notRequested)
        model.computeChecksums()
        #expect(await waitUntil(model, timeout: 20) { model.remoteInfo?.checksums == .shown })
        #expect(model.remoteInfo?.info?.hashes == ["sha256": Self.sha256(Data("<?php echo 1;".utf8))])
        model.clearRemoteInfo()
        #expect(model.remoteInfo == nil)
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
