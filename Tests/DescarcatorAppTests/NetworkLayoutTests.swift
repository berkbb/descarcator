// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Grup 9 (madde 14, 48, 49) düzenleri: araç çubuğundaki alternatif hız düğmesi en dar pencerede (860 nk) taşma menüsüne
/// düşmez; Ayarlar › Aktarımlar'ın alternatif hız bölümü ve Ayarlar › Ağ (sistem vekil sunucusu, zaman aşımları)
/// Ayarlar penceresinin genişliğinde (600 nk) ve çevresinde istisnasız düzenlenir ve genişliği aşmaz. Her dil tek alt
/// süreçte bütün durumları dener (reflexion episode 45).
@Suite struct NetworkLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func alternativeSpeedToggleStaysInTheToolbar(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.runAltSpeedToolbar(language: language) }
            exit(code)
        }
        Self.report(result)
    }

    /// Alt sürecin hata çıktısı (hangi durumun neden başarısız olduğu) test sonucuna yazılır.
    static func report(_ result: ExitTest.Result?) {
        guard let result, result.exitStatus != .exitCode(0) else { return }
        let text = String(decoding: result.standardErrorContent, as: UTF8.self)
            .split(separator: "\n").filter { !$0.contains("Unable to obtain a task name port") }.suffix(8).joined(separator: "\n")
        if !text.isEmpty { Issue.record(Comment(rawValue: text)) }
    }

    @Test(arguments: ["tr", "en", "ro"])
    func speedAndNetworkSettingsLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.runNetworkSettings(language: language, widths: [520, 600, 760]) }
            exit(code)
        }
        Self.report(result)
    }
}

extension WindowLayoutHarness {
    /// Araç çubuğu, aktarım listesinde en dar pencerede (860 nk) taşmaz: alternatif hız düğmesi dahil bütün öğeler görünür.
    /// Uzak tarayıcıda tarayıcının kendi düğmeleri yer kaplar; 860 nk'de aktarım düğmeleri (Sürdür, Duraklat, Ayrıntılar,
    /// alternatif hız) daha önce de olduğu gibi taşma menüsündedir ve oradan erişilir, 1120 nk'de görünür.
    /// - Returns: 0 başarı; 30 araç çubuğu yok; 31 düğme bulunamadı; 32 aktarım listesinde taşan öğe; 33 tarayıcıda düğme
    ///   1120 nk'de görünmüyor.
    static func runAltSpeedToolbar(language: String) -> Int32 {
        let remote = RemoteConnection(name: "a connection with a rather long name for the toolbar", type: "sftp")
        return withMainWindow(language: language) { model, _ in
            model.injectForPreview(sampleRowTransfers())
            model.remotesForPreview([remote])
        } body: { window, model, settings in
            let title = settings.t(.toolbarAltSpeed)
            for (browsing, on, width) in [(false, false, 860), (false, true, 860), (true, true, 860), (true, false, 1120)] {
                settings.altSpeedEnabled = on
                if browsing {
                    model.browser = RemoteBrowserState(remote: remote, path: "public_html", entries: [])
                    model.sidebarSelection = .remote(remote.name)
                }
                layOut(window, width: width)
                settle(window)
                guard let toolbar = window.toolbar else { return 30 }
                let fixed: Set<NSToolbarItem.Identifier> = [.space, .flexibleSpace]
                let items = toolbar.items.filter { !fixed.contains($0.itemIdentifier) }
                let visible = Set((toolbar.visibleItems ?? []).map(\.itemIdentifier))
                guard let turtle = items.first(where: { $0.label == title }) else {
                    FileHandle.standardError.write(Data("labels: \(items.map(\.label))\n".utf8))
                    return 31
                }
                let hidden = items.filter { !visible.contains($0.itemIdentifier) }
                if !browsing, !hidden.isEmpty {
                    FileHandle.standardError.write(Data("hidden at \(width) (\(language)): \(hidden.map(\.label))\n".utf8))
                    return 32
                }
                if browsing, width >= 1120, !visible.contains(turtle.itemIdentifier) {
                    FileHandle.standardError.write(Data("browser hides the toggle at \(width) (\(language)): \(hidden.map(\.label))\n".utf8))
                    return 33
                }
                snapshot(window, name: "\(language)-toolbar-altspeed-\(browsing ? "browser" : "list")-\(on)-\(width)")
            }
            return 0
        }
    }

    /// Ayarlar › Aktarımlar (alternatif hız bölümü, zamanlama açık; günsüz uyarı) ve Ayarlar › Ağ'ın durumları birkaç
    /// genişlikte. - Returns: 0 başarı; 2 ayarlar açılamadı; 6 genişlik aşıldı ya da görünüm boş.
    static func runNetworkSettings(language: String, widths: [Int]) -> Int32 {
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
        _ = NSApplication.shared
        var cases: [(String, () -> AnyView)] = []
        for variant in 0..<2 {
            cases.append(("transfers-\(variant)", {
                settings.altSpeedEnabled = variant == 0
                settings.altSpeedScheduled = true
                settings.altSpeedDays = variant == 0 ? 0 : SpeedSchedule.everyDay
                settings.altDownloadLimitKB = 1_000_000
                settings.altUploadLimitKB = 1_000_000
                settings.downloadLimitKB = 1_000_000
                return AnyView(TransferSettings().environment(model).environment(settings))
            }))
        }
        // Ayarlar › Ağ: 0 parola isteyen (anahtar zincirinde yok), PAC, basit adlar, uzun istisnalar ve bekleyen yeniden
        // başlatma; 1 parolasız vekil sunucu, istisnasız.
        let long = "a-very-long-proxy-host-name.corporate-network.example.org"
        let samples = [
            SystemProxySettings(http: ProxyServer(host: long, port: 65_535, user: "a.long.user.name@corporate.example.org"),
                                https: ProxyServer(host: "fe80::1234:5678:9abc:def0", port: 8443, user: "alice"),
                                exceptions: ["*.local", "169.254/16", "intranet.corporate-network.example.org", "*.another-long-domain.example.com"],
                                excludesSimpleHostnames: true, usesAutomaticConfiguration: true, usesSOCKS: true),
            SystemProxySettings(http: ProxyServer(host: "proxy", port: 3128)),
        ]
        for (variant, sample) in samples.enumerated() {
            cases.append(("network-\(variant)", {
                model.readSystemProxy = { sample }
                settings.useSystemProxy = true
                model.systemProxy = sample
                model.proxyPassword = variant == 0 ? .missing : .notNeeded
                model.networkRestartsPending = variant == 0 ? Set(EngineKind.allCases) : []
                return AnyView(NetworkSettings().environment(model).environment(settings))
            }))
        }
        for (name, makeView) in cases {
            for width in widths {
                // Form kendi içinde kayar: pencereye bütün bölümleri gösterecek bir yükseklik verilir.
                let controller = NSHostingController(rootView: makeView().frame(width: CGFloat(width), height: 1_600))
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
                let fits = window.frame.width <= CGFloat(width) + 1 && controller.view.fittingSize.height > 300
                if let directory = ProcessInfo.processInfo.environment["DESCARCATOR_SNAPSHOT_DIR"], let content = window.contentView,
                   let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                    content.cacheDisplay(in: content.bounds, to: rep)
                    try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory)
                        .appendingPathComponent("\(language)-settings-\(name)-\(width).png"))
                }
                window.close()
                guard fits else {
                    FileHandle.standardError.write(Data("\(name): \(Int(window.frame.width))x\(Int(controller.view.fittingSize.height)) for \(width)\n".utf8))
                    return 6
                }
            }
        }
        return 0
    }
}
