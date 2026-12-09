// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator

/// Ayarlar penceresinin yüksekliği: uzun ekranda uzun, küçük ekranda ekrana sığar.
@Suite @MainActor struct SettingsWindowTests {
    @Test func theSettingsWindowIsTallAndFitsSmallScreens() {
        #expect(SettingsView.contentHeight(screenHeight: 2_530) == SettingsView.preferredHeight)
        #expect(SettingsView.contentHeight(screenHeight: nil) == SettingsView.preferredHeight)
        // 13 inçlik ekran (menü çubuğu ve Dock dışında yaklaşık 800 nk): pencere çerçevesiyle birlikte ekrana sığar.
        let small = SettingsView.contentHeight(screenHeight: 800)
        #expect(small == 670 && small + SettingsView.windowChrome <= 800)
        // Çok kısa ekranda SwiftUI'nin kendi yüksekliğinin altına inilmez.
        #expect(SettingsView.contentHeight(screenHeight: 300) == SettingsView.minimumHeight)
        #expect(SettingsView.preferredHeight > SettingsView.minimumHeight)
    }
}
