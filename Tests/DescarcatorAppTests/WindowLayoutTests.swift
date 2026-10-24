// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Ana pencere (uzak tarayıcıda, rclone'un paylaşılan Google istemcisini kullanan bir Drive bağlantısı) ve oturum açma
/// sayfası (istemci kimliği adımı), uygulamadaki gibi araç çubuklu gerçek bir AppKit penceresinde birkaç genişlikte
/// düzenlenir. Sarılan metnin yüksekliği pencerenin boyutuna geri beslenirse AppKit "more Update Constraints in Window
/// passes than there are views" istisnasını atar; uygulamada bu, pencerenin donmasıyla bitmişti. Her durum ayrı bir alt
/// süreçte çalışır (exit test): istisna yalnızca o süreci düşürür, test başarısız olur. Pencere ekranın dışında öne
/// alınır (sayfa ancak görünür pencereye bağlanır), kullanıcı görmez. DESCARCATOR_SNAPSHOT_DIR verilirse son düzen PNG
/// olarak yazılır.
@Suite struct WindowLayoutTests {
    static let widths = [860, 900, 1000, 1120, 1400, 1800, 960]

    @Test(arguments: ["tr", "en", "ro"], [false, true])
    func remoteBrowserAndSignInSheetLayOutAtEveryWidth(language: String, signInSheet: Bool) async {
        let widths = Self.widths
        await #expect(processExitsWith: .success) { [language, signInSheet, widths = widths as [Int]] in
            // Düzen istisnasız döngüye girerse test takılmaz: süreç 97 koduyla biter.
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.run(language: language, signInSheet: signInSheet, widths: widths) }
            exit(code)
        }
    }
}

/// Ekranın dışında kalan pencere: AppKit ekrana çekmez.
final class OffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
enum WindowLayoutHarness {
    /// - Returns: Çıkış kodu (0 başarı; 3 sayfa açılmadı).
    static func run(language: String, signInSheet: Bool, widths: [Int]) -> Int32 {
        let suite = "DescarcatorLayout-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return 2 }
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")))
        model.engineStates = [.aria2: .running(version: "1.37.0"), .transmission: .running(version: "4.1.4"),
                              .rclone: .running(version: "v1.75.2")]
        // `client_id` yok: uyarı şeridi gösterilir.
        let drive = RemoteConnection(name: "tst-google", type: "drive")
        model.remotesForPreview([drive])
        model.browser = RemoteBrowserState(remote: drive, path: "", entries: (0..<12).map {
            RemoteEntry(path: "Belge \($0).pdf", name: "Belge \($0).pdf", size: 1_000_000, modified: nil, isDirectory: false)
        })
        model.sidebarSelection = .remote(drive.name)

        _ = NSApplication.shared
        // Uygulamadaki `Window` sahnesi gibi: en küçük boyut, araç çubuğu ve başlık pencereye taşınır.
        let controller = NSHostingController(rootView: ContentView().environment(model).environment(settings)
            .frame(minWidth: 860, minHeight: 520))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = OffscreenWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFrontRegardless()
        defer { window.close() }
        layOut(window, width: 1120)

        if signInSheet {
            let setup = RemoteSetup(name: "Drive", profile: .googleDrive,
                                    client: RcloneClient(port: 1, user: "", password: "", transport: LoopbackTransport()),
                                    settings: settings) { _ in }
            setup.showForPreview(.question(RcloneConfigStep(
                state: "client_id_warning", option: "config_shared_client_id", type: "bool", defaultValue: "false",
                choices: [.init(value: "true", help: "Yes"), .init(value: "false", help: "No")], isExclusive: true)))
            model.connectionSetupForPreview(setup, configState: .encrypted)
            model.newConnectionRequest = NewConnectionRequest()
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            guard window.attachedSheet != nil else { return 3 }
        }
        for width in widths { layOut(window, width: width) }

        if let directory = ProcessInfo.processInfo.environment["DESCARCATOR_SNAPSHOT_DIR"],
           let view = window.attachedSheet?.contentView ?? window.contentView,
           let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            let name = "\(language)-window-\(signInSheet ? "signin-clientid" : "browser-shared-google").png"
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
        }
        return 0
    }

    /// Pencereyi (ve bağlı sayfayı) bu genişliğe getirir ve AppKit'in düzen ve çizim geçişlerini çalıştırır.
    private static func layOut(_ window: NSWindow, width: Int) {
        window.setContentSize(NSSize(width: width, height: 700))
        for target in [window, window.attachedSheet].compactMap({ $0 }) {
            target.layoutIfNeeded()
            target.displayIfNeeded()
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    }
}
