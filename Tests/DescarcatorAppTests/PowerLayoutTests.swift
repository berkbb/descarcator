// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Uyku engeli rozeti ve güç uyarıları: durum çubuğu en dar pencerede içeriğe kalan alana (290 nk) sığar ve rozet gerçekten
/// yer kaplar; menü çubuğu penceresi (320 nk) uyku satırı ve uzun uyarılarla taşmaz; Ayarlar › Genel'in "Uyku ve güç"
/// bölümü 520 ve 600 nk'de, ayar açık ve kapalıyken düzenlenir (gruplu Form'a yükseklik verilir). Her dil tek alt süreçte
/// (reflexion episode 45).
@Suite struct PowerLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func sleepBadgeAndPowerWarningsLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.runPowerLayouts(language: language) }
            exit(code)
        }
        NetworkLayoutTests.report(result)
    }
}

extension WindowLayoutHarness {
    /// - Returns: 0 başarı; 6 görünüm genişliği aşıyor ya da boş; 40 durum çubuğu en dar içerik alanına sığmıyor; 41 rozet yer
    ///   kaplamıyor.
    static func runPowerLayouts(language: String) -> Int32 {
        withLogModel(language: language) { model, settings in
            settings.altSpeedEnabled = true
            model.injectForPreview(sampleRowTransfers())
            let snapshot = PowerSnapshot(source: .battery, hasBattery: true, batteryPercent: 7, lowPowerMode: true)
            let states: [(String, SleepGuard.Status, [PowerAdvice])] = [
                ("verified", SleepGuard.Status(systemSleepPrevented: true),
                 PowerAdvisor.advice(for: snapshot, keepDisplayAwake: false)),
                ("display", SleepGuard.Status(systemSleepPrevented: true, displaySleepPrevented: true),
                 PowerAdvisor.advice(for: PowerSnapshot(source: .ac, hasBattery: true, batteryPercent: 90), keepDisplayAwake: true)),
                ("unverified", SleepGuard.Status(unverified: true), PowerAdvisor.advice(for: snapshot, keepDisplayAwake: false)),
            ]
            model.sleepStatus = nil
            let bare = idealWidth(StatusBar(), model: model, settings: settings)
            for (name, status, advice) in states {
                model.sleepStatus = status
                model.powerAdvice = advice
                model.powerSnapshot = snapshot
                let host = NSHostingController(rootView: StatusBar().environment(model).environment(settings))
                let minimum = host.sizeThatFits(in: CGSize(width: 1, height: 10_000)).width
                guard minimum <= MainWindowLayout.narrowestContentWidth else {
                    FileHandle.standardError.write(Data("\(language) status bar \(name) needs \(minimum)\n".utf8))
                    return 40
                }
                let ideal = idealWidth(StatusBar(), model: model, settings: settings)
                guard ideal > bare + 10 else {
                    FileHandle.standardError.write(Data("\(language) status bar \(name): \(ideal) vs \(bare) without the badge\n".utf8))
                    return 41
                }
                for width in [Int(MainWindowLayout.narrowestContentWidth), 600] {
                    let code = fitsWidth(AnyView(StatusBar().environment(model).environment(settings)), width: width, height: 30,
                                         minimumHeight: 10, name: "\(language)-statusbar-sleep-\(name)-\(width)")
                    if code != 0 { return code }
                }
                let menu = fitsWidth(AnyView(MenuBarContent().environment(model).environment(settings)), width: 320, height: 760,
                                     minimumHeight: 200, name: "\(language)-menubar-sleep-\(name)")
                if menu != 0 { return menu }
            }
            for preventSleep in [true, false] {
                settings.preventSleep = preventSleep
                for width in [520, 600] {
                    let view = AnyView(GeneralSettings().environment(model).environment(settings))
                    let code = fitsWidth(view, width: width, height: Int(generalSettingsHeight),
                                         name: "\(language)-settings-general-power-\(preventSleep)-\(width)")
                    if code != 0 { return code }
                }
            }
            return 0
        }
    }

    /// Görünümün sığdırılmadan istediği genişlik (durum çubuğunda boşluk en küçük genişliğindedir).
    private static func idealWidth(_ view: some View, model: AppModel, settings: AppSettings) -> CGFloat {
        NSHostingController(rootView: view.fixedSize().environment(model).environment(settings))
            .sizeThatFits(in: CGSize(width: 10_000, height: 10_000)).width
    }
}
