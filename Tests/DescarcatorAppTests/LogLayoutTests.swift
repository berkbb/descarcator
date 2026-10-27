// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Grup 10 (madde 51, 25) düzenleri: Ayarlar › Motorlar'ın Günlükler bölümü Ayarlar penceresinin genişliğinde (600 nk) ve
/// çevresinde istisnasız düzenlenir ve genişliği aşmaz. Her dil tek alt süreçte bütün durumları dener (reflexion episode 45).
@Suite struct LogLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func logSettingsLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.runLogSettings(language: language, widths: [520, 600, 760]) }
            exit(code)
        }
        NetworkLayoutTests.report(result)
    }
}

extension WindowLayoutHarness {
    /// Ayrı bir ayar ve model (dil, uzun günlük klasörü); `body` modeli kullanır. - Returns: `body`'nin kodu (2: ayarlar
    /// açılamadı).
    static func withLogModel(language: String, body: (AppModel, AppSettings) -> Int32) -> Int32 {
        let suite = "DescarcatorLayout-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return 2 }
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        let logs = support.appendingPathComponent("A very long folder name for the log files of Descarcator on this Mac/Logs", isDirectory: true)
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), logDirectory: logs)
        model.engineStates = [.aria2: .running(version: "1.37.0"), .transmission: .running(version: "4.1.4"),
                              .rclone: .running(version: "v1.75.2")]
        _ = NSApplication.shared
        return body(model, settings)
    }

    /// Görünümü sabit genişlikte bir pencerede düzenler; genişliği aşarsa ya da boşsa 6.
    static func fitsWidth(_ view: AnyView, width: Int, height: Int? = nil, minimumHeight: CGFloat = 300, name: String) -> Int32 {
        let framed = height.map { AnyView(view.frame(width: CGFloat(width), height: CGFloat($0))) } ?? AnyView(view.frame(width: CGFloat(width)))
        let controller = NSHostingController(rootView: framed)
        let window = OffscreenWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFrontRegardless()
        for _ in 0..<3 {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        let fits = window.frame.width <= CGFloat(width) + 1 && controller.view.fittingSize.height > minimumHeight
        snapshot(window, name: name)
        window.close()
        guard fits else {
            FileHandle.standardError.write(Data("\(name): \(Int(window.frame.width))x\(Int(controller.view.fittingSize.height)) for \(width)\n".utf8))
            return 6
        }
        return 0
    }

    /// Ayarlar › Motorlar: Günlükler bölümü kapalıyken ve açık, bekleyen yeniden başlatmayla, uzun günlük klasörüyle.
    static func runLogSettings(language: String, widths: [Int]) -> Int32 {
        withLogModel(language: language) { model, settings in
            for verbose in [false, true] {
                settings.verboseEngineLogs = verbose
                model.networkRestartsPending = verbose ? Set(EngineKind.allCases) : []
                for width in widths {
                    let view = AnyView(EngineSettings().environment(model).environment(settings))
                    let code = fitsWidth(view, width: width, name: "\(language)-settings-logs-\(verbose)-\(width)")
                    if code != 0 { return code }
                }
            }
            return 0
        }
    }
}
