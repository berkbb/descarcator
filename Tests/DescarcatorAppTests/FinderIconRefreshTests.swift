// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator

/// Yeniden kayıt yalnızca derleme değişince ve yalnızca gerçek Descarcator paketinde yapılır; Finder ve Dock testlerde asla
/// yeniden başlatılmaz (`refresh` çağrılmaz).
struct FinderIconRefreshTests {
    @Test func reRegistersOnlyWhenTheBuildChanges() {
        #expect(FinderIconRefresh.needsRegistration(lastBuild: nil, currentBuild: "12"))
        #expect(FinderIconRefresh.needsRegistration(lastBuild: "11", currentBuild: "12"))
        #expect(FinderIconRefresh.needsRegistration(lastBuild: "13", currentBuild: "12"), "geri dönüşte de kayıt yenilenir")
        #expect(!FinderIconRefresh.needsRegistration(lastBuild: "12", currentBuild: "12"))
    }

    @Test @MainActor func testBundleIsNeverRegistered() throws {
        let store = try TestDefaults("DescarcatorFinderIcons")
        defer { store.remove() }
        // Bundle.main testlerde xctest'tir: kimlik Descarcator değil, hiçbir şey kaydedilmez ve derleme yazılmaz.
        FinderIconRefresh.registerIfBuildChanged(bundle: .main, defaults: store.defaults)
        #expect(store.defaults.string(forKey: FinderIconRefresh.registeredBuildKey) == nil)
    }

    @Test func cacheClearCommandTargetsOnlyTheIconStore() {
        #expect(FinderIconRefresh.cacheClearCommand.hasPrefix("sudo rm -rf /Library/Caches/com.apple.iconservices.store"))
        #expect(FinderIconRefresh.cacheClearCommand.hasSuffix("killall Finder Dock"))
    }
}
