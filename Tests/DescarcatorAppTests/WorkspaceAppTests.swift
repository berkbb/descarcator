// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Son bağlantı açılışta (madde 41): gerçek motorlar ve yerel bir `alias` uzağı.
extension AppModelTests {
    /// Son bağlantı ve klasör açılışta geri gelir; silinen klasörde başlangıç klasörüne düşülür; ayar kapalıysa açılmaz.
    @Test func lastConnectionIsRestored() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        _ = try await Self.localServer(fixture, files: ["Belgeler/2026/rapor.txt": "r\n", "Arşiv/eski.txt": "e\n"])
        #expect(await Self.browse(model, "yerel", path: "Arşiv") { model.browser?.entries.count == 1 })
        #expect(await Self.browse(model, "yerel", path: "Belgeler/2026") { model.browser?.entries.count == 1 })
        model.sidebarSelectionChanged()
        #expect(model.settings.lastConnection == "yerel" && model.settings.lastConnectionPath == "Belgeler/2026")
        #expect(model.settings.lastConnectionShown)

        await fixture.shutdown()
        let reopened = try Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        await reopened.model.launch()
        #expect(reopened.model.sidebarSelection == .remote("yerel"))
        #expect(await waitUntil(reopened.model, timeout: 15) {
            reopened.model.browser?.path == "Belgeler/2026" && reopened.model.browser?.entries.first?.name == "rapor.txt"
        })

        // Silinen klasöre dönülemez: başlangıç klasörüne (kök) düşülür.
        await reopened.shutdown()
        reopened.settings.lastConnectionPath = "Yok/Klasör"
        reopened.settings.lastConnectionShown = false
        let third = try Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await third.cleanUp() }
        await third.model.launch()
        #expect(third.model.sidebarSelection == .filter(.all))
        #expect(await waitUntil(third.model, timeout: 15) { third.model.browser?.path == "" && third.model.browser?.isLoading == false })
        #expect(third.model.browser?.error == nil)

        // Ayar kapalıysa açılışta bağlantı açılmaz.
        await third.shutdown()
        third.settings.reopenLastConnection = false
        let fourth = try Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await fourth.cleanUp() }
        await fourth.model.launch()
        #expect(fourth.model.browser == nil)
    }
}
