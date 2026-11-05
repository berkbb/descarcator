// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Uyku engeli rozeti ve güç uyarıları: durum çubuğu en dar pencerede içeriğe kalan alana (290 nk) sığar ve rozet gerçekten
/// yer kaplar; hızlar rozetle ve rozetsiz 290 nk'de de 600 nk'deki kadar geniştir (kısalmaz, madde 65), motor adları geniş
/// çubukta görünür, dar çubukta yalnızca noktalar kalır ama her motor erişilebilirlik adıyla durur (reflexion episode 131);
/// menü çubuğu penceresi (320 nk) uyku satırı ve uzun uyarılarla taşmaz; Ayarlar › Genel'in "Uyku ve güç" bölümü (madde
/// 445'in pil satırıyla) 520 ve 600 nk'de, ayar açık ve kapalıyken düzenlenir (gruplu Form'a yükseklik verilir). Bütün
/// durum çubuğu ve menü çubuğu denetimleri pil beklemesiyle (madde 445: rozetin güç uyarısının yerinde ya da rozet yokken
/// tek simge) de yapılır. Her dil tek alt süreçte (reflexion episode 45).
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
    ///   kaplamıyor; 42 bir hız en dar genişlikte kısalıyor; 43 geniş çubukta motor adları yok; 44 bir motorun erişilebilirlik
    ///   adı yok.
    static func runPowerLayouts(language: String) -> Int32 {
        withLogModel(language: language) { model, settings in
            // SwiftUI erişilebilirlik ağacını yalnızca "geliştirilmiş erişilebilirlik" açıkken kurar (AccessibilityAudit gibi,
            // ilk görünümden önce); hızların ve motorların genişliği bu ağaçtan okunur. Anahtar yalnızca bu alt süreçtedir.
            NSApp.setValue(true, forKey: "accessibilityEnhancedUserInterface")
            settings.altSpeedEnabled = true
            model.injectForPreview(sampleRowTransfers())
            let snapshot = PowerSnapshot(source: .battery, hasBattery: true, batteryPercent: 7, lowPowerMode: true)
            let states: [(String, SleepGuard.Status?, [PowerAdvice])] = [
                ("none", nil, []),
                ("verified", SleepGuard.Status(systemSleepPrevented: true),
                 PowerAdvisor.advice(for: snapshot, keepDisplayAwake: false)),
                ("display", SleepGuard.Status(systemSleepPrevented: true, displaySleepPrevented: true),
                 PowerAdvisor.advice(for: PowerSnapshot(source: .ac, hasBattery: true, batteryPercent: 90), keepDisplayAwake: true)),
                ("unverified", SleepGuard.Status(unverified: true), PowerAdvisor.advice(for: snapshot, keepDisplayAwake: false)),
            ]
            model.sleepStatus = nil
            let bare = idealWidth(StatusBar(), model: model, settings: settings)
            // Pil beklemesi (madde 445): rozet yokken ("none") tek simge, rozette güç uyarısının yerinde; menü çubuğu satırı da.
            for hold in [false, true] {
                model.batteryHold = hold
                for (name, status, advice) in states.map({ (hold ? "\($0.0)-battery" : $0.0, $0.1, $0.2) }) {
                    model.sleepStatus = status
                    model.powerAdvice = advice
                    model.powerSnapshot = status == nil ? nil : snapshot
                    let host = NSHostingController(rootView: StatusBar().environment(model).environment(settings))
                    let minimum = host.sizeThatFits(in: CGSize(width: 1, height: 10_000)).width
                    guard minimum <= MainWindowLayout.narrowestContentWidth else {
                        FileHandle.standardError.write(Data("\(language) status bar \(name) needs \(minimum)\n".utf8))
                        return 40
                    }
                    let ideal = idealWidth(StatusBar(), model: model, settings: settings)
                    guard (status == nil && !hold) || ideal > bare + 10 else {
                        FileHandle.standardError.write(Data("\(language) status bar \(name): \(ideal) vs \(bare) without the badge\n".utf8))
                        return 41
                    }
                    for width in [Int(MainWindowLayout.narrowestContentWidth), 600] {
                        let code = fitsWidth(AnyView(StatusBar().environment(model).environment(settings)), width: width, height: 30,
                                             minimumHeight: 10, name: "\(language)-statusbar-sleep-\(name)-\(width)")
                        if code != 0 { return code }
                    }
                    let speeds = statusBarSpeedsAndEngines(model: model, settings: settings, name: "\(language) status bar \(name)")
                    if speeds != 0 { return speeds }
                    guard status != nil || hold else { continue }
                    let menu = fitsWidth(AnyView(MenuBarContent().environment(model).environment(settings)), width: 320, height: 760,
                                         minimumHeight: 200, name: "\(language)-menubar-sleep-\(name)")
                    if menu != 0 { return menu }
                }
            }
            for preventSleep in [true, false] {
                settings.preventSleep = preventSleep
                // "Pil çok azalınca aktarımları duraklat" satırı (madde 445) iki durumda da.
                settings.pauseOnCriticalBattery = !preventSleep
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

    /// En dar içerik genişliğinde hızlar 600 nk'deki kadar geniştir (kısalmaz); motor adları 600 nk'de görünür (öğe bir noktadan
    /// geniştir); her iki genişlikte her motor durumunu söyleyen erişilebilirlik adıyla bulunur. - Returns: 0, 42, 43 ya da 44.
    private static func statusBarSpeedsAndEngines(model: AppModel, settings: AppSettings, name: String) -> Int32 {
        let narrow = statusBarElements(model: model, settings: settings, width: Int(MainWindowLayout.narrowestContentWidth))
        let wide = statusBarElements(model: model, settings: settings, width: 600)
        func fail(_ code: Int32, _ message: String) -> Int32 {
            let list = { (elements: [(label: String, width: CGFloat)]) in
                elements.map { "\($0.label.prefix(40))=\(Int($0.width))" }.joined(separator: ", ")
            }
            FileHandle.standardError.write(Data("\(name): \(message)\nnarrow: \(list(narrow))\nwide: \(list(wide))\n".utf8))
            return code
        }
        for speed in [settings.speed(model.totalDownloadSpeed), settings.speed(model.totalUploadSpeed)] {
            guard let full = wide.first(where: { $0.label == speed })?.width, full > 20,
                  let shown = narrow.first(where: { $0.label == speed })?.width, shown >= full - 0.5 else {
                return fail(42, "the speed \(speed) is shortened")
            }
        }
        for kind in EngineKind.allCases {
            guard case .running(let version) = model.engineStates[kind] else { return fail(44, "\(kind) is not running") }
            let label = settings.t(.engineRunning, kind.displayName, version)
            guard let dot = narrow.first(where: { $0.label == label }) else { return fail(44, "\(kind) has no label") }
            guard let named = wide.first(where: { $0.label == label }), named.width > dot.width + 10 else {
                return fail(43, "\(kind) shows no name at 600 pt")
            }
        }
        return 0
    }

    /// Durum çubuğunu verilen genişlikte çizer; erişilebilirlik ağacındaki adlı öğeler ve genişlikleri (kısalan bir metnin
    /// öğesi kısalır, adı tam kalır).
    private static func statusBarElements(model: AppModel, settings: AppSettings, width: Int) -> [(label: String, width: CGFloat)] {
        let controller = NSHostingController(rootView: StatusBar().environment(model).environment(settings)
            .frame(width: CGFloat(width), height: 30))
        let window = OffscreenWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFrontRegardless()
        defer { window.close() }
        var elements: [(label: String, width: CGFloat)] = []
        for _ in 0..<12 {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            elements = []
            collectNamedElements(window.contentView, depth: 0, into: &elements)
            if elements.count >= 2 + EngineKind.allCases.count { break }
        }
        return elements
    }

    /// SwiftUI'nin erişilebilirlik düğümleri `NSAccessibilityProtocol`'e uyduğunu bildirmez: AccessibilityAudit gibi KVC ile okunur.
    private static func collectNamedElements(_ element: Any?, depth: Int, into elements: inout [(label: String, width: CGFloat)]) {
        guard depth < 30, let object = element as? NSObject,
              object.responds(to: NSSelectorFromString("accessibilityChildren")) else { return }
        let label = AccessibilityAudit.string(object, "accessibilityLabel") ?? ""
        let name = label.isEmpty ? (AccessibilityAudit.string(object, "accessibilityValue") ?? "") : label
        if !name.isEmpty, object.responds(to: NSSelectorFromString("accessibilityFrame")),
           let frame = object.value(forKey: "accessibilityFrame") as? NSValue {
            elements.append((name, frame.rectValue.width))
        }
        for child in (object.value(forKey: "accessibilityChildren") as? [Any]) ?? [] {
            collectNamedElements(child, depth: depth + 1, into: &elements)
        }
    }

    /// Görünümün sığdırılmadan istediği genişlik (durum çubuğunda boşluk en küçük genişliğindedir).
    private static func idealWidth(_ view: some View, model: AppModel, settings: AppSettings) -> CGFloat {
        NSHostingController(rootView: view.fixedSize().environment(model).environment(settings))
            .sizeThatFits(in: CGSize(width: 10_000, height: 10_000)).width
    }
}
