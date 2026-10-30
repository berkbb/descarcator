// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Birden çok tarayıcı penceresi (madde 37): her pencerenin kendi oturumu vardır. Gerçek rclone ve iki yerel `alias` uzağı;
/// `AppModelTests` ile aynı sırada çalışır.
extension AppModelTests {
    /// Ana pencere "yerel"i, bir tarayıcı penceresi (B) "ikinci"yi gösterir: gezinme, seçim ve arama ayrı kalır; B'ye
    /// yükleme B'nin klasörüne gider ve aynı ad sorusu B'de çıkar; Hızlı Bakış'ı soran pencere alır (öbürününki biter,
    /// kapanış bildirimi karışmaz); "yerel"in bağlantısı kesilince onu gösteren her tarayıcı boşalır, B'ye dokunulmaz;
    /// B'nin penceresi kapanınca bekleyen sorusu hiçbir şey yapmadan iptal edilir ve Hızlı Bakış'ı biter.
    @Test func twoBrowserWindowsKeepTheirOwnState() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        _ = try await Self.localServer(fixture, files: ["A/rapor.txt": "a", "A/alt/not.txt": "n"], name: "yerel")
        let serverB = try await Self.localServer(fixture, files: ["B/rapor.txt": "b", "B/resim.png": "p", "B/ic/x.txt": "x"],
                                                 name: "ikinci")
        let main = model.mainBrowser
        #expect(await Self.browse(model, "yerel", path: "A") { main.browser?.entries.count == 2 })
        let b = model.openBrowserWindow("ikinci", path: "B")
        #expect(!b.isMain && model.browserSession(b.id) === b && model.browserSessions.count == 2)
        #expect(await waitUntil(model, timeout: 15) { b.browser?.path == "B" && b.browser?.isLoading == false && b.browser?.entries.count == 3 })

        // Gezinme ve geçmiş ayrı.
        let mainHistory = main.browser?.back
        model.navigate(to: "B/ic", in: b)
        #expect(await waitUntil(model, timeout: 15) { b.browser?.path == "B/ic" && b.browser?.isLoading == false })
        #expect(b.browser?.back == ["B"] && main.browser?.back == mainHistory && main.browser?.path == "A")
        model.goBack(in: b)
        #expect(await waitUntil(model, timeout: 15) { b.browser?.path == "B" && b.browser?.entries.count == 3 })
        // Seçim, ad değiştirme ve arama ayrı.
        let reportB = try #require(b.browser?.entries.first { $0.name == "rapor.txt" })
        model.beginRename(reportB, in: b)
        #expect(b.renamingEntry == reportB.id && b.selection == [reportB.id] && main.renamingEntry == nil && main.selection.isEmpty)
        b.renamingEntry = nil
        model.setBrowserQuery("resim", in: b)
        #expect(b.displayedEntries.map(\.name) == ["resim.png"] && main.query.isEmpty && main.displayedEntries.count == 2)
        model.setBrowserQuery("", in: b)

        // B'ye yükleme B'nin klasörüne gider (ana pencere başka bir bağlantıda).
        let local = fixture.root.appendingPathComponent("yerel-dosyalar", isDirectory: true)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        let fresh = local.appendingPathComponent("yeni.txt")
        try Data("yeni".utf8).write(to: fresh)
        model.requestUpload([fresh], in: b)
        #expect(await waitUntil(model, timeout: 20) { model.transfers.contains { $0.direction == .upload && $0.status == .completed } })
        #expect(Self.text(serverB.appendingPathComponent("B/yeni.txt")) == "yeni")
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("server-yerel/A/yeni.txt").path))
        #expect(await waitUntil(model, timeout: 15) { b.browser?.entries.contains { $0.name == "yeni.txt" } == true })
        // Aynı ad sorusu B'de, ana pencerede değil.
        let clash = local.appendingPathComponent("rapor.txt")
        try Data("yerel".utf8).write(to: clash)
        model.requestUpload([clash], in: b)
        let question = try #require(b.sameNameRequest)
        #expect(question.remote.name == "ikinci" && question.folder == "B" && question.conflicts == ["rapor.txt"])
        #expect(main.sameNameRequest == nil && model.alert == nil)

        // Hızlı Bakış: ana pencere açar, sonra B; panel B'nindir, ana pencerenin önizlemesi biter (önbelleği silinir).
        model.quickLook(try #require(main.browser?.entries.first { $0.name == "rapor.txt" }), in: main)
        #expect(await waitUntil(model, timeout: 15) { main.quickLookURL != nil })
        let mainPreview = try #require(main.quickLookURL)
        model.quickLook(reportB, in: b)
        #expect(main.quickLookURL == nil && !FileManager.default.fileExists(atPath: mainPreview.path))
        #expect(await waitUntil(model, timeout: 15) { b.quickLookURL != nil })
        let previewB = try #require(b.quickLookURL)
        #expect(Self.text(previewB) == "b")
        #expect(model.quickLookPresentation == QuickLookPresentation(owner: .browser(b.id), items: [previewB], current: previewB))
        // Ana pencerenin (artık gösterilmeyen) önizlemesinin geç gelen kapanışı B'ninkini bitirmez.
        model.quickLookPanelClosed(.browser(main.id))
        #expect(b.quickLookURL == previewB && FileManager.default.fileExists(atPath: previewB.path))

        // "yerel"in bağlantısı kesilir: onu gösteren her tarayıcı (ana pencere ve ikinci bir pencere) boşalır; B kalır.
        let another = model.openBrowserWindow("yerel", path: "A")
        #expect(await waitUntil(model, timeout: 15) { another.browser?.entries.count == 2 })
        await model.disconnect("yerel", stopTransfers: false)
        #expect(main.browser == nil && main.disconnectedRemote == "yerel")
        #expect(another.browser == nil && another.disconnectedRemote == "yerel")
        #expect(b.browser?.remote.name == "ikinci" && b.browser?.entries.count == 4 && b.disconnectedRemote == nil)
        #expect(b.sameNameRequest?.id == question.id && b.quickLookURL == previewB)
        #expect(model.openSessions.contains("ikinci") && !model.openSessions.contains("yerel"))
        model.closeBrowserWindow(another.id)

        // B'nin penceresi kapanır: soru hiçbir şey yüklemeden iptal edilir, Hızlı Bakış'ı biter, oturum kaydı silinir.
        let uploads = model.transfers.filter { $0.direction == .upload }.count
        model.closeBrowserWindow(b.id)
        #expect(b.sameNameRequest == nil && b.quickLookURL == nil && b.quickLookLoading == nil)
        #expect(!FileManager.default.fileExists(atPath: previewB.deletingLastPathComponent().path))
        #expect(model.quickLookPresentation == nil && model.browserWindows.isEmpty && model.browserSession(b.id) == nil)
        await model.refresh()
        #expect(model.transfers.filter { $0.direction == .upload }.count == uploads)
        #expect(Self.text(serverB.appendingPathComponent("B/rapor.txt")) == "b" && Self.contents(serverB.appendingPathComponent("B")).count == 4)
    }

    /// Açılışta yalnızca ana pencerenin tarayıcısı geri gelir (madde 41): tarayıcı penceresinde gezinmek son bağlantıyı
    /// değiştirmez (geçmişe yazılır) ve pencereler geri yüklenmez.
    @Test func workspaceRestoreKeepsOnlyTheMainBrowser() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        _ = try await Self.localServer(fixture, files: ["A/rapor.txt": "a"], name: "yerel")
        _ = try await Self.localServer(fixture, files: ["B/ic/x.txt": "x"], name: "ikinci")
        #expect(await Self.browse(model, "yerel", path: "A") { model.mainBrowser.browser?.entries.count == 1 })
        let window = model.openBrowserWindow("ikinci", path: "B/ic")
        #expect(await waitUntil(model, timeout: 15) { window.browser?.entries.count == 1 && window.browser?.isLoading == false })
        model.sidebarSelectionChanged()
        #expect(model.settings.lastConnection == "yerel" && model.settings.lastConnectionPath == "A" && model.settings.lastConnectionShown)
        #expect(model.recentConnections.contains { $0.remote == "ikinci" && $0.path == "B/ic" })

        await fixture.shutdown()
        let reopened = try Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        await reopened.model.launch()
        #expect(reopened.model.sidebarSelection == .remote("yerel") && reopened.model.browserWindows.isEmpty)
        #expect(await waitUntil(reopened.model, timeout: 15) {
            reopened.model.mainBrowser.browser?.path == "A" && reopened.model.mainBrowser.browser?.entries.first?.name == "rapor.txt"
        })
    }
}

extension WindowLayoutTests {
    /// Tarayıcı penceresi (madde 37): dosyalar ve Ayrıntılar, bağlantısız hâl (bağlantı menüsü) ve kesilen bağlantı her
    /// dilde, birkaç genişlik ve yükseklikte istisnasız düzenlenir; pencere istenen boyutta kalır, tablo ve Ayrıntılar görünür.
    @Test(arguments: ["tr", "en", "ro"])
    func browserWindowLaysOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        await #expect(processExitsWith: .success) { [language] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run {
                WindowLayoutHarness.firstFailure(WindowLayoutHarness.BrowserWindowCase.allCases.map { state in
                    ("\(state)", { WindowLayoutHarness.runBrowserWindow(language: language, state: state) })
                })
            }
            exit(code)
        }
    }
}

extension WindowLayoutHarness {
    enum BrowserWindowCase: String, CaseIterable, Sendable {
        /// Uzun adlı bağlantı ve klasör, seçili dosya, Ayrıntılar açık.
        case filesWithInspector
        /// Pencere bağlantısız açıldı: bağlantı menüsü.
        case noConnection
        /// Bağlantısı kesildi: Bağlan düğmesi.
        case disconnected
    }

    /// - Returns: 0 başarı; 2 ayarlar açılamadı; 5 tarayıcı tablosu yok; 20 pencere istenen boyutta kalmadı; 22 Ayrıntılar
    ///   görünmüyor ya da sınırlarının dışında.
    static func runBrowserWindow(language: String, state: BrowserWindowCase) -> Int32 {
        guard let store = try? TestDefaults("DescarcatorLayout") else { return 2 }
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")))
        model.engineStates = [.aria2: .running(version: "1.37.0"), .transmission: .running(version: "4.1.4"),
                              .rclone: .running(version: "v1.75.2")]
        let remote = RemoteConnection(name: "a connection with a rather long name for the window toolbar", type: "sftp")
        model.remotesForPreview([remote])
        let session = model.registerBrowserWindow(nil)
        let entries = (0..<12).map { index in
            RemoteEntry(path: "\(longFolder)/Un document cu un nume destul de lung \(index).pdf",
                        name: "Un document cu un nume destul de lung \(index).pdf", size: 1_000_000,
                        modified: Date(timeIntervalSince1970: 1_792_900_000), isDirectory: false, mimeType: "application/pdf")
        }
        switch state {
        case .filesWithInspector:
            session.browser = RemoteBrowserState(remote: remote, path: longFolder, entries: entries)
            session.selection = [entries[2].id]
            session.isInspectorVisible = true
        case .noConnection:
            break
        case .disconnected:
            session.disconnectedRemote = remote.name
        }
        _ = NSApplication.shared
        let controller = NSHostingController(rootView: BrowserWindowContent(session: session).environment(model).environment(settings)
            .frame(minWidth: BrowserWindowLayout.minWidth, minHeight: BrowserWindowLayout.minHeight))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = OffscreenWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFrontRegardless()
        defer { window.close() }
        // Yükseklikler araç çubuğuyla birlikte en küçük yüksekliğin (420 nk içerik) üstünde: pencere tam bu boyutta kalmalı.
        for (width, height) in [(960, 620), (640, 480), (800, 540), (1400, 900), (700, 500)] {
            window.setContentSize(NSSize(width: width, height: height))
            settle(window)
            guard Int(window.frame.width) == width, Int(window.frame.height) == height else {
                FileHandle.standardError.write(Data("window \(window.frame.size) != \(width)×\(height)\n".utf8))
                return 20
            }
            guard state == .filesWithInspector else { continue }
            guard let content = window.contentView,
                  RemoteDragOut.browserTable(in: content, columnTitles: RemoteDragOut.columnTitles(settings)) != nil else { return 5 }
            let splits = splitViews(in: content)
            guard let inspector = splits.last?.arrangedSubviews.last else { return 22 }
            let frame = inspector.convert(inspector.bounds, to: nil)
            guard !inspector.isHidden, frame.width >= MainWindowLayout.inspector.min - 0.5, frame.width <= MainWindowLayout.inspector.max + 0.5,
                  frame.maxX <= window.frame.width + 0.5 else {
                FileHandle.standardError.write(Data("inspector \(frame) at \(width)\n".utf8))
                return 22
            }
        }
        snapshot(window, name: "\(language)-browser-window-\(state.rawValue)")
        return 0
    }
}
