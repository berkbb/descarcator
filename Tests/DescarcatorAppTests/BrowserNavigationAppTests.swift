// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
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
}
