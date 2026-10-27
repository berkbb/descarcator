// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Canlı hız göstergeleri: Ayarlar › Genel'in Dock ve menü çubuğu hız anahtarları (açık, kapalı, bağlı oldukları anahtar
/// kapalıyken devre dışı) Ayarlar penceresinin genişliğinde ve çevresinde istisnasız düzenlenir; menü çubuğu etiketi uzun
/// hızlarla da düzenlenir. Her dil tek alt süreçte (reflexion episode 45).
@Suite struct SpeedDisplayLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func speedSettingsAndMenuBarLabelLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.runSpeedDisplays(language: language, widths: [520, 600, 760]) }
            exit(code)
        }
        NetworkLayoutTests.report(result)
    }
}

extension WindowLayoutHarness {
    static func runSpeedDisplays(language: String, widths: [Int]) -> Int32 {
        withLogModel(language: language) { model, settings in
            for (menuBar, dock) in [(true, true), (false, false), (true, false)] {
                settings.showMenuBarIcon = menuBar
                settings.showMenuBarSpeed = menuBar
                settings.showDockProgress = dock
                settings.showDockSpeed = dock
                // "Çıkmak için ⌘Q'yu basılı tut" ve açıklaması (açık ve kapalı).
                settings.holdToQuit = dock
                for width in widths {
                    let view = AnyView(GeneralSettings().environment(model).environment(settings))
                    let code = fitsWidth(view, width: width, name: "\(language)-settings-general-\(menuBar)-\(dock)-\(width)")
                    if code != 0 { return code }
                }
            }
            let speeds = (download: "↓ " + settings.speed(1_234_567_890), upload: "↑ " + settings.speed(987_654_321))
            for label in [MenuBarLabel(isActive: true, title: settings.t(.appName), speeds: speeds),
                          MenuBarLabel(isActive: false, title: settings.t(.appName))] {
                let code = fitsWidth(AnyView(label), width: 320, minimumHeight: 0, name: "\(language)-menubar-label")
                if code != 0 { return code }
            }
            return 0
        }
    }
}
