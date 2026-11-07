// SPDX-License-Identifier: GPL-3.0-only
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
        let fixture = try await Fixture()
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
        _ = await model.requestUpload([fresh], in: b)?.value
        #expect(await waitUntil(model, timeout: 20) { model.transfers.contains { $0.direction == .upload && $0.status == .completed } })
        #expect(Self.text(serverB.appendingPathComponent("B/yeni.txt")) == "yeni")
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("server-yerel/A/yeni.txt").path))
        #expect(await waitUntil(model, timeout: 15) { b.browser?.entries.contains { $0.name == "yeni.txt" } == true })
        // Aynı ad sorusu B'de, ana pencerede değil.
        let clash = local.appendingPathComponent("rapor.txt")
        try Data("yerel".utf8).write(to: clash)
        _ = await model.requestUpload([clash], in: b)?.value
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

    /// Madde 160 ve 159: ana pencere ve iki tarayıcı penceresi (A, B) "yerel"in aynı klasörünü gösterir. B'de ad değiştirme,
    /// yeni klasör, yeni dosya, silme ve çoğaltma A'nın ve ana pencerenin listesini de yeniler; B'nin çoğaltmasının balonu
    /// B'de çıkar (A'da ve ana pencerede değil) ve süresi bitince kalkar; ana penceredeki çoğaltma ana pencerenin balonunu
    /// kullanır ve B'yi de yeniler; kapanan pencerenin balonu silinir, kapandıktan sonra gelen balon ana pencerede gösterilir.
    @Test func browserWindowsOnOneFolderReloadTogetherAndToastWhereTheyActed() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = model.settings
        await model.launch()
        let server = try await Self.localServer(fixture, files: ["A/rapor.txt": "r", "A/not.txt": "n"], name: "yerel")
        let main = model.mainBrowser
        #expect(await Self.browse(model, "yerel", path: "A") { main.browser?.entries.count == 2 })
        let a = model.openBrowserWindow("yerel", path: "A")
        let b = model.openBrowserWindow("yerel", path: "A")
        func names(_ session: BrowserSession) -> Set<String> { Set(session.browser?.entries.map(\.name) ?? []) }
        func allShow(_ expected: Set<String>) -> Bool {
            [main, a, b].allSatisfy { names($0) == expected && $0.browser?.isLoading == false }
        }
        #expect(await waitUntil(model, timeout: 15) { allShow(["rapor.txt", "not.txt"]) })
        var mainToasts: [String] = []
        model.toastObserver = { mainToasts.append($0.message) }

        // Ad değiştirme, yeni klasör ve yeni dosya B'de: A ve ana pencere de gösterir.
        model.rename(try #require(b.browser?.entries.first { $0.name == "rapor.txt" }), to: "rapor-2026.txt", in: b)
        #expect(await waitUntil(model, timeout: 15) { allShow(["rapor-2026.txt", "not.txt"]) })
        model.makeFolder(named: "Arsiv", in: b)
        #expect(await waitUntil(model, timeout: 15) { allShow(["rapor-2026.txt", "not.txt", "Arsiv"]) })
        await model.makeFile(named: "bos.txt", in: b)
        #expect(await waitUntil(model, timeout: 15) { allShow(["rapor-2026.txt", "not.txt", "Arsiv", "bos.txt"]) })
        // Silme B'de (onay B'nin uyarısında).
        model.requestDeleteRemote([try #require(b.browser?.entries.first { $0.name == "not.txt" })], in: b)
        let confirm = try #require(b.alert?.action)
        #expect(model.alert == nil && a.alert == nil)
        b.alert = nil
        confirm()
        #expect(await waitUntil(model, timeout: 15) { allShow(["rapor-2026.txt", "Arsiv", "bos.txt"]) })
        #expect(!FileManager.default.fileExists(atPath: server.appendingPathComponent("A/not.txt").path))

        // Çoğaltma B'de: balon B'de, A'da ve ana pencerede değil; süresi bitince kalkar.
        let duplicated = settings.t(.toastDuplicated, 1)
        let firstCopy = UniqueName.copyName(of: "bos.txt", word: settings.t(.copyWord), taken: ["rapor-2026.txt", "Arsiv", "bos.txt"])
        model.duplicate([try #require(b.browser?.entries.first { $0.name == "bos.txt" })], in: b)
        #expect(await waitUntil(model, timeout: 15) { b.toast?.message == duplicated })
        #expect(a.toast == nil && model.toast?.message != duplicated && !mainToasts.contains(duplicated))
        #expect(await waitUntil(model, timeout: 15) { allShow(["rapor-2026.txt", "Arsiv", "bos.txt", firstCopy]) })
        #expect(await waitUntil(model, timeout: 10) { b.toast == nil })

        // Ana penceredeki çoğaltma ana pencerenin balonunu kullanır; A ve B de yenilenir.
        let secondCopy = UniqueName.copyName(of: "rapor-2026.txt", word: settings.t(.copyWord), taken: names(main))
        model.duplicate([try #require(main.browser?.entries.first { $0.name == "rapor-2026.txt" })])
        #expect(await waitUntil(model, timeout: 15) { model.shownToasts.contains(duplicated) })
        #expect(mainToasts.contains(duplicated) && a.toast == nil && b.toast == nil)
        #expect(await waitUntil(model, timeout: 15) { allShow(["rapor-2026.txt", "Arsiv", "bos.txt", firstCopy, secondCopy]) })

        // Kapanan pencerenin balonu silinir; kapandıktan sonra biten işin balonu ana pencerede gösterilir.
        model.showToast(duplicated, systemImage: "plus.square.on.square", in: b)
        #expect(b.toast != nil)
        model.closeBrowserWindow(b.id)
        #expect(b.toast == nil)
        model.toast = nil
        model.showToast(duplicated, systemImage: "plus.square.on.square", in: b)
        #expect(b.toast == nil && model.toast?.message == duplicated)
        model.closeBrowserWindow(a.id)
    }

    /// Madde 158: tarayıcı penceresinin bildiriminden başlayan yeniden oturum açma ana pencerenin bağlantı sayfasındadır:
    /// ana pencere önce öne gelir (yanıtı da orada görünür); ana pencerenin tarayıcısından başlayınca öne getirilmez.
    @Test func reauthorizingFromABrowserWindowBringsTheMainWindowForward() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        _ = NSApplication.shared
        var activations = 0
        model.activateApp = { activations += 1 }
        model.registerWindowOpener {}
        let window = model.openBrowserWindow()
        // rclone çalışmıyor: yanıt ana pencerenin uyarısıdır.
        await model.beginReauthorization("yerel", from: window)
        #expect(activations == 1 && model.alert?.message == model.settings.t(.errorEngineUnreachable) && window.alert == nil)
        model.alert = nil
        await model.beginReauthorization("yerel", from: model.mainBrowser)
        #expect(activations == 1 && model.alert != nil)
        model.closeBrowserWindow(window.id)
    }

    /// Açılışta önce ana pencerenin tarayıcısı geri gelir (madde 41): tarayıcı penceresinde gezinmek son bağlantıyı
    /// değiştirmez (geçmişe yazılır). Madde 161: çıkarken bağlantı gösteren tarayıcı pencereleri ondan sonra kendi klasörlerinde
    /// yeniden açılır; boş pencere ve çıkıştan önce kapatılan pencere açılmaz.
    @Test func workspaceRestoreReopensBrowserWindowsAfterTheMainOne() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        _ = try await Self.localServer(fixture, files: ["A/rapor.txt": "a"], name: "yerel")
        _ = try await Self.localServer(fixture, files: ["B/ic/x.txt": "x"], name: "ikinci")
        #expect(await Self.browse(model, "yerel", path: "A") { model.mainBrowser.browser?.entries.count == 1 })
        let window = model.openBrowserWindow("ikinci", path: "B/ic")
        #expect(await waitUntil(model, timeout: 15) { window.browser?.entries.count == 1 && window.browser?.isLoading == false })
        let closed = model.openBrowserWindow("yerel", path: "A")
        model.closeBrowserWindow(closed.id)
        _ = model.openBrowserWindow()
        model.sidebarSelectionChanged()
        #expect(model.settings.lastConnection == "yerel" && model.settings.lastConnectionPath == "A" && model.settings.lastConnectionShown)
        #expect(model.recentConnections.contains { $0.remote == "ikinci" && $0.path == "B/ic" })

        await fixture.shutdown()
        #expect(fixture.settings.lastBrowserWindows == [BrowserWindowPlace(remote: "ikinci", path: "B/ic")])
        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        var opened: [UUID] = []
        reopened.model.registerBrowserWindowOpener { opened.append($0) }
        await reopened.model.launch()
        #expect(reopened.model.sidebarSelection == .remote("yerel"))
        #expect(await waitUntil(reopened.model, timeout: 15) {
            reopened.model.mainBrowser.browser?.path == "A" && reopened.model.mainBrowser.browser?.entries.first?.name == "rapor.txt"
        })
        let restored = try #require(reopened.model.browserWindows.values.first)
        #expect(reopened.model.browserWindows.count == 1 && opened == [restored.id])
        #expect(await waitUntil(reopened.model, timeout: 15) {
            restored.browser?.path == "B/ic" && restored.browser?.entries.first?.name == "x.txt" && restored.browser?.isLoading == false
        })
        #expect(reopened.model.settings.lastConnection == "yerel", "geri yüklenen pencere son bağlantıyı değiştirmez")
    }
}

extension WindowLayoutTests {
    /// Tarayıcı penceresi (madde 37): dosyalar ve Ayrıntılar, bağlantısız hâl (bağlantı menüsü) ve kesilen bağlantı her
    /// dilde, birkaç genişlik ve yükseklikte istisnasız düzenlenir; pencere istenen boyutta kalır, tablo ve Ayrıntılar görünür.
    @Test(arguments: ["tr", "en", "ro"])
    func browserWindowLaysOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run {
                WindowLayoutHarness.firstFailure(WindowLayoutHarness.BrowserWindowCase.allCases.map { state in
                    ("\(state)", { WindowLayoutHarness.runBrowserWindow(language: language, state: state) })
                })
            }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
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
        /// Pencerenin kendi bildirim balonu (madde 159), uzun adlarla.
        case filesWithToast
    }

    /// Pencere içeriğinin çizimi.
    static func contentPixels(_ window: NSWindow) -> NSBitmapImageRep? {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    /// İki çizimde farklı olan piksellerin sınırları (piksel; satır 0 üstte). Fark yoksa ya da biçimler ayrıysa nil.
    static func changedArea(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> (minX: Int, minY: Int, maxX: Int, maxY: Int)? {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh, a.bytesPerRow == b.bytesPerRow, a.bitsPerPixel == b.bitsPerPixel,
              !a.isPlanar, !b.isPlanar, a.bitsPerPixel % 8 == 0, let pa = a.bitmapData, let pb = b.bitmapData else { return nil }
        let bytes = a.bitsPerPixel / 8
        var box: (minX: Int, minY: Int, maxX: Int, maxY: Int)?
        for y in 0..<a.pixelsHigh {
            let row = y * a.bytesPerRow
            guard memcmp(pa + row, pb + row, a.pixelsWide * bytes) != 0 else { continue }
            for x in 0..<a.pixelsWide where memcmp(pa + row + x * bytes, pb + row + x * bytes, bytes) != 0 {
                box = (min(box?.minX ?? x, x), min(box?.minY ?? y, y), max(box?.maxX ?? x, x), max(box?.maxY ?? y, y))
            }
        }
        return box
    }

    /// - Returns: 0 başarı; 2 ayarlar açılamadı; 5 tarayıcı tablosu yok; 20 pencere istenen boyutta kalmadı; 22 Ayrıntılar
    ///   görünmüyor ya da sınırlarının dışında; 23 bildirim balonu çizilmedi; 24 balon pencerenin bir kenarına değiyor (kırpılmış)
    ///   ya da alt yarıda değil.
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
        case .filesWithToast:
            session.browser = RemoteBrowserState(remote: remote, path: longFolder, entries: entries)
            session.toast = Toast(message: settings.t(.toastUploadRenamed, entries[3].name, entries[4].name), systemImage: "doc.on.doc")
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
            // Balon (madde 159): balonsuz ve balonlu çizimin farkı balondur; pencerenin içinde, alt yarıda ve kenarlara
            // değmeden (kırpılmadan) çizilmeli. En dar ve en geniş boyutta denenir (geçiş animasyonu beklenir).
            if state == .filesWithToast, width == 640 || width == 1400, let toast = session.toast {
                session.toast = nil
                for _ in 0..<3 { settle(window) }
                guard let without = contentPixels(window) else { return 23 }
                session.toast = toast
                for _ in 0..<3 { settle(window) }
                guard let with = contentPixels(window), let area = changedArea(without, with) else { return 23 }
                guard area.minX > 0, area.maxX < with.pixelsWide - 1, area.minY > with.pixelsHigh / 2, area.maxY < with.pixelsHigh - 1 else {
                    FileHandle.standardError.write(Data("toast area \(area) in \(with.pixelsWide)×\(with.pixelsHigh)\n".utf8))
                    return 24
                }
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
