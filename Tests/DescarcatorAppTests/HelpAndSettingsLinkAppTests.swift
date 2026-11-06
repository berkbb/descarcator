// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 130, 133 ve 142: uyarıların Ayarları Aç düğmesinin bölmesi, yardım sayfası ve Bağlantı Ekle sayfasında kullanıcı
/// bilgili bağlantının işareti; düzenler üç dilde, alt süreçlerde.
@Suite struct HelpAndSettingsLinkAppTests {
    /// Bölme adlandıran hatalar (rclone parolası anahtar zincirinde yok, kum havuzu) Ayarları Aç düğmesini alır, ötekiler
    /// almaz; kum havuzu uyarısı Motorlar'ı açar; Ayarlar penceresinin her sekmesi bir bölmedir; yardım sayfası Yardım
    /// menüsündedir ve her bölümünün metni üç dilde vardır.
    @MainActor @Test func alertsNameTheirSettingsPaneAndTheHelpPageIsInTheHelpMenu() throws {
        let store = try TestDefaults("DescarcatorSettingsLink")
        defer { store.remove() }
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        let missing = AlertItem(error: RcloneConfigError.passwordMissing, settings: settings)
        #expect(missing.settingsPane == .connections && missing.message == settings.t(.errorRclonePasswordMissing))
        #expect(AlertItem(error: EngineError.sandboxFailed("x"), settings: settings).settingsPane == .engines)
        #expect(AlertItem(error: EngineError.sandboxUnavailable, settings: settings).settingsPane == .engines)
        #expect(AlertItem(error: RPCError.unauthorized, settings: settings).settingsPane == nil)
        #expect(AlertItem(title: "t", message: "m").settingsPane == nil)

        let sources = packageRoot.appendingPathComponent("Sources/Descarcator", isDirectory: true)
        let settingsView = try String(contentsOf: sources.appendingPathComponent("Views/SettingsView.swift"), encoding: .utf8)
        for pane in SettingsPane.allCases {
            #expect(settingsView.components(separatedBy: "value: SettingsPane.\(pane.rawValue))").count == 2, "\(pane)")
        }
        let sandbox = try String(contentsOf: sources.appendingPathComponent("AppModel+Sandbox.swift"), encoding: .utf8)
        #expect(sandbox.contains("settingsPane: .engines"))
        // Hata uyarıları tek yardımcıdan geçer (bölmeyi o bulur).
        let app = try String(contentsOf: sources.appendingPathComponent("DescarcatorApp.swift"), encoding: .utf8)
        #expect(app.contains("Button(settings.t(.menuHelp)) { openWindow(id: WindowID.help) }"))
        #expect(app.contains("Window(settings.t(.menuHelp), id: WindowID.help)"))
        #expect(HelpView.sections.count == 6 && Set(HelpView.sections.map(\.title)).count == 6)
        for (title, body, _) in HelpView.sections {
            #expect(settings.t(title) != title.rawValue && settings.t(body) != body.rawValue, "\(title)")
        }
    }

    @Test(arguments: ["tr", "en", "ro"])
    func helpPageAndCredentialMarkLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(90)
            let code = await MainActor.run { WindowLayoutHarness.runHelpAndCredentialMark(language: language) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }
}

extension WindowLayoutHarness {
    /// Yardım sayfası en dar ve varsayılan genişlikte; Bağlantı Ekle sayfası kullanıcı bilgili, uzun adresli bağlantılarla
    /// 600 noktada kalır. - Returns: 0 başarı; 6 yardım sayfası genişliği aştı; 50 Bağlantı Ekle sayfası genişliği aştı ya da
    /// boş.
    static func runHelpAndCredentialMark(language: String) -> Int32 {
        withLogModel(language: language) { model, settings in
            for (width, height) in [(Int(HelpView.minWidth), Int(HelpView.minHeight)), (Int(HelpView.defaultSize.width), Int(HelpView.defaultSize.height))] {
                let code = fitsWidth(AnyView(HelpView().environment(settings)), width: width, height: height, minimumHeight: 100,
                                     name: "\(language)-help-\(width)")
                if code != 0 { return code }
            }
            let text = "https://bank.example@evil-host-with-a-very-long-name-that-keeps-going.example/files/statement.pdf\n"
                + "ftp://user:secret@ftp.example.org:2121/pub/very/long/path/that/keeps/going/archive.tar.gz\nhttps://example.com/plain.iso"
            let request = AddLinksRequest(text: text, directory: URL(fileURLWithPath: "/Users/someone/Downloads", isDirectory: true), label: nil)
            let controller = NSHostingController(rootView: AddLinksSheet(request: request).environment(model).environment(settings))
            let window = OffscreenWindow(contentViewController: controller)
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
            window.orderFrontRegardless()
            window.setContentSize(controller.view.fittingSize)
            settle(window)
            let name = "\(language)-addlinks-credentials"
            snapshot(window, name: name)
            let width = window.frame.width
            let height = controller.view.fittingSize.height
            window.close()
            guard width <= 601, height > 200 else {
                FileHandle.standardError.write(Data("\(name): \(Int(width))x\(Int(height))\n".utf8))
                return 50
            }
            return 0
        }
    }
}
