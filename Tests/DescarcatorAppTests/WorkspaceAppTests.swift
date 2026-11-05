// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Son bağlantı açılışta (madde 41) ve geçmiş (madde 52): gerçek motorlar ve yerel bir `alias` uzağı.
extension AppModelTests {
    /// Son bağlantı ve klasör açılışta geri gelir (madde 41); geçmiş kaydedilir, açılır ve temizlenir (madde 52).
    @Test func lastConnectionAndHistoryAreRestored() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        _ = try await Self.localServer(fixture, files: ["Belgeler/2026/rapor.txt": "r\n", "Arşiv/eski.txt": "e\n"])
        #expect(await Self.browse(model, "yerel", path: "Arşiv") { model.mainBrowser.browser?.entries.count == 1 })
        #expect(await Self.browse(model, "yerel", path: "Belgeler/2026") { model.mainBrowser.browser?.entries.count == 1 })
        model.sidebarSelectionChanged()
        #expect(model.settings.lastConnection == "yerel" && model.settings.lastConnectionPath == "Belgeler/2026")
        #expect(model.settings.lastConnectionShown)
        #expect(model.recentConnections.map(\.path).prefix(2) == ["Belgeler/2026", "Arşiv"])

        // Geçmişten açma: o klasörde açılır ve geçmişin başına geçer.
        let archive = try #require(model.recentConnections.first { $0.path == "Arşiv" })
        model.openHistoryEntry(archive)
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.path == "Arşiv" && model.mainBrowser.browser?.isLoading == false })
        #expect(model.recentConnections.first?.path == "Arşiv")
        #expect(await Self.browse(model, "yerel", path: "Belgeler/2026") { model.mainBrowser.browser?.entries.count == 1 })

        await fixture.shutdown()
        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        await reopened.model.launch()
        #expect(reopened.model.sidebarSelection == .remote("yerel"))
        #expect(await waitUntil(reopened.model, timeout: 15) {
            reopened.model.mainBrowser.browser?.path == "Belgeler/2026" && reopened.model.mainBrowser.browser?.entries.first?.name == "rapor.txt"
        })
        #expect(Set(reopened.model.recentConnections.map(\.path)).isSuperset(of: ["Belgeler/2026", "Arşiv"]))

        // Silinen klasöre dönülemez: başlangıç klasörüne (kök) düşülür.
        await reopened.shutdown()
        reopened.settings.lastConnectionPath = "Yok/Klasör"
        reopened.settings.lastConnectionShown = false
        let third = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await third.cleanUp() }
        await third.model.launch()
        #expect(third.model.sidebarSelection == .filter(.all))
        #expect(await waitUntil(third.model, timeout: 15) { third.model.mainBrowser.browser?.path == "" && third.model.mainBrowser.browser?.isLoading == false })
        #expect(third.model.mainBrowser.browser?.error == nil)

        // Geçmişten bir giriş ve tümü silinir; ayar kapalıysa açılışta bağlantı açılmaz.
        let first = try #require(third.model.recentConnections.first)
        third.model.removeHistoryEntry(first)
        #expect(!third.model.recentConnections.contains(first))
        third.model.clearHistory()
        #expect(third.model.recentConnections.isEmpty && third.settings.connectionHistory.entries.isEmpty)
        await third.shutdown()
        third.settings.reopenLastConnection = false
        let fourth = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await fourth.cleanUp() }
        await fourth.model.launch()
        #expect(fourth.model.mainBrowser.browser == nil)
    }
}
