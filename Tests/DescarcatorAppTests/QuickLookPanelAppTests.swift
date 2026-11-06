// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import QuickLookUI
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 89: Hızlı Bakış'ı art arda hızlıca açıp kapamak (Arhivar 1.3.1'deki `_QuickLook_SwiftUI` çökmesi). Gerçek ana
/// pencere (`ContentView`, `QuickLookPanelHost`), gerçek Görünüm › Hızlı Bakış menü öğesi (`QuickLookCommand`,
/// `QuickLookKeys`) ve gerçek paylaşılan `QLPreviewPanel` alt süreçte: Boşluk'a çok kez hızlıca basılır, panelde oklarla
/// adımlanır, açılırken kapatılır, panel açılırken seçim değişir ya da öğe listeden kalkar ya da diskten taşınır, kenar
/// çubuğunda tarayıcıya geçilip dönülür; tarayıcıda önbelleğe indirilen geçici dosyanın önizlemesi de aynı biçimde
/// sınanır. Her adımdan sonra panelin gösterdiği modelin istediğidir (`AppModel.quickLookPresentation`). Rastgele adımlar
/// tohumludur (`DESCARCATOR_FUZZ_SEED`); bir hata tohumu ve adımıyla yeniden üretilir. Dosyalar yalnızca geçici
/// klasörlerdedir; panel saydamdır, fareyi almaz ve kullanıcı onu görmez.
///
/// Ölçüm: `DESCARCATOR_QUICKLOOK_LOG=<dosya>` adımları yazar, `DESCARCATOR_QUICKLOOK_MEASURE=1` sapmaları yazıp sürer (eski
/// kod, SwiftUI'ın `.quickLookPreview`'u, testin bu sürümünün denetleyiciye bakmayan eşiyle böyle ölçüldü; domain wiki).
@Suite struct QuickLookPanelTests {
    /// Aktarım listesi: Boşluk, oklar, açılırken kapatma, seçim değişikliği, listeden kalkan ve diskten taşınan öğe,
    /// tarayıcıya geçiş ve dönüş, sonra rastgele bir karışım. Süreç çökmez; model ve panel her adımda aynıdır.
    @Test func rapidQuickLookTogglesInTheTransferListNeverCrash() async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent, \.standardErrorContent]) {
            DispatchQueue.global().asyncAfter(deadline: .now() + QuickLookPanelHarness.watchdog) { _exit(97) }
            let code = await QuickLookPanelHarness.onMainRunLoop { QuickLookPanelHarness.runTransferList() }
            QuickLookPanelHarness.finished(code)
        }
        QuickLookPanelHarness.check(result)
    }

    /// Tarayıcı: seçili dosya önbelleğe "indirilir" (testin yazdığı geçici dosya; rclone yok) ve gösterilir; Boşluk,
    /// indirilirken kapatma, seçim değişikliği, listeden kalkan öğe, aktarım listesine geçiş ve dönüş, rastgele karışım.
    /// Süreç çökmez; model ve panel her adımda aynıdır; sonunda önbellekte hiçbir şey kalmaz.
    @Test func rapidQuickLookTogglesInTheBrowserNeverCrash() async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent, \.standardErrorContent]) {
            DispatchQueue.global().asyncAfter(deadline: .now() + QuickLookPanelHarness.watchdog) { _exit(97) }
            let code = await QuickLookPanelHarness.onMainRunLoop { QuickLookPanelHarness.runBrowser() }
            QuickLookPanelHarness.finished(code)
        }
        QuickLookPanelHarness.check(result)
    }

    /// Madde 155: uygulama temsilcisi yanıtlayıcı zincirinde paneli kabul eder; aldığında kaynak ve temsilci paylaşılan
    /// denetleyicinindir. Önde başka bir denetleyici paneli alınca aktarım listesinin önizlemesi bir kez biter ve panel ona
    /// kalır; AppKit aynı denetleyiciyi bırakıp yeniden alınca (kaynak değişmeden) önizleme sürer.
    @Test func theAppDelegateHandsThePreviewPanelToTheController() async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent, \.standardErrorContent]) {
            DispatchQueue.global().asyncAfter(deadline: .now() + QuickLookPanelHarness.watchdog) { _exit(97) }
            let code = await QuickLookPanelHarness.onMainRunLoop { QuickLookPanelHarness.runPanelControl() }
            QuickLookPanelHarness.finished(code)
        }
        QuickLookPanelHarness.check(result)
    }
}

/// Paneli yanıtlayıcı zincirinde alan başka bir denetleyici (ör. ekli bir metin görünümü) yerine.
final class ForeignPreviewSource: NSObject, QLPreviewPanelDataSource {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { 0 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { nil }
}

@MainActor
enum QuickLookPanelHarness {
    static let transferListTest = "rapidQuickLookTogglesInTheTransferListNeverCrash"
    static let browserTest = "rapidQuickLookTogglesInTheBrowserNeverCrash"
    static let started = Date()

    /// Sonuç çıkış koduyla bildirilmez (`#expect(processExitsWith:)` başarısız olunca sonucu `nil` döndürür, alt sürecin
    /// iletisi kaybolur; takip maddesi 145, `AccessibilityAudit.report` gibi): test bitince alt süreç sapmayı (`findingMarker`
    /// satırı) ve bitiş satırını kodla yazar ve 0 ile çıkar; çökme ve bekçi (97) çıkış durumunu yine bozar. Alt sürecin ana
    /// döngüsü durdurulursa süreç yarıda `exit(0)` ile biter (`onMainRunLoop`): bitiş satırı yoksa test başarısızdır.
    /// Alt sürecin bekçisi: tek başına 12 ve 17-20 sn süren testler (her adım bir pencere güncellemesi) tam takım yükü
    /// altında birkaç kat uzar; düzen testlerinin 60 sn'si yerine 120 sn (yalnızca bir askıda kalmayı yakalar).
    nonisolated static let watchdog: DispatchTimeInterval = .seconds(120)
    nonisolated static let endMarker = "descarcator-quicklook-panel-test-finished "
    nonisolated static let findingMarker = "descarcator-quicklook-panel-test-finding "

    nonisolated static func finished(_ code: Int32) -> Never {
        FileHandle.standardOutput.write(Data("\(endMarker)\(code)\n".utf8))
        exit(0)
    }

    nonisolated static func check(_ result: ExitTest.Result?, sourceLocation: SourceLocation = #_sourceLocation) {
        guard let result else { return }
        let lines = String(decoding: result.standardOutputContent, as: UTF8.self).split(separator: "\n")
        guard let end = lines.last(where: { $0.hasPrefix(endMarker) }), let code = Int32(end.dropFirst(endMarker.count)) else {
            Issue.record("the child exited with 0 before its last step", sourceLocation: sourceLocation)
            return
        }
        let findings = lines.filter { $0.hasPrefix(findingMarker) }.map { $0.dropFirst(findingMarker.count) }
        if code != 0 || !findings.isEmpty {
            Issue.record(Comment(rawValue: "exit code \(code): " + findings.joined(separator: "\n")), sourceLocation: sourceLocation)
        }
    }

    // MARK: Günlük ve sapmalar

    /// Ölçüm günlüğü: `DESCARCATOR_QUICKLOOK_LOG` verilmişse adımlar ve panelin durumu bu dosyaya yazılır.
    static let logFile: FileHandle? = {
        guard let path = ProcessInfo.processInfo.environment["DESCARCATOR_QUICKLOOK_LOG"], !path.isEmpty else { return nil }
        FileManager.default.createFile(atPath: path, contents: nil)
        return FileHandle(forWritingAtPath: path)
    }()

    static func note(_ text: String) {
        logFile?.write(Data((String(format: "%6.2f ", Date().timeIntervalSince(started)) + "\(text)\n").utf8))
    }

    static func fail(_ run: FuzzAppTests.Run, step: Int, _ code: Int32, _ message: String) -> Int32 {
        let text = String(format: "seed 0x%016llX, step %d; reproduce: DESCARCATOR_FUZZ_SEED=0x%016llX swift test --filter %@ — ",
                          run.seed, step, run.master, run.test) + message
        note("FAIL \(code): \(text)")
        FileHandle.standardOutput.write(Data("\(findingMarker)\(text)\n".utf8))
        return QuickLookHarness.fail(code, text)
    }

    /// Ölçüm kipi (`DESCARCATOR_QUICKLOOK_MEASURE=1`): bir sapma günlüğe yazılır ve test sürer. Kipsiz her sapma testi bitirir.
    static let measuring = ProcessInfo.processInfo.environment["DESCARCATOR_QUICKLOOK_MEASURE"] == "1"
    static var misses = 0

    /// - Returns: nil: koşul tutuyor ya da ölçülüyor (sapma yazıldı); yoksa çıkış kodu.
    static func expect(_ condition: Bool, _ run: FuzzAppTests.Run, step: Int, _ code: Int32, _ message: @autoclosure () -> String) -> Int32? {
        guard !condition else { return nil }
        guard measuring else { return fail(run, step: step, code, message()) }
        misses += 1
        note("MISS \(code) step \(step): \(message())")
        return nil
    }

    // MARK: Panel

    static var panel: QLPreviewPanel? { QLPreviewPanel.sharedPreviewPanelExists() ? QLPreviewPanel.shared() : nil }

    /// Test süreci etkin uygulama değildir ve olmamalıdır (kullanıcının odağı çalınmaz): panel açılış canlandırmasını
    /// bitirmez (`isOpen` hep 0), bu yüzden `close` ve `orderOut` onu gizlemez, ekranda kalır ve görünürken uygulama
    /// bütün tuşları ona verir (2026-10-30'da macOS 27.0.1'de ölçüldü). Saydamdır ve fareyi almaz; veri kaynağı, yeniden
    /// yükleme, dizin ve temsilcinin tuşları aynen çalışır.
    static func hidePanel() {
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
    }

    /// Panelin veri kaynağından okunan öğe sayısı ve gösterdiği öğe.
    static func panelState() -> String {
        guard let panel else { return "no panel" }
        let count = panel.dataSource?.numberOfPreviewItems(in: panel) ?? -1
        let source = panel.dataSource.map { String(describing: type(of: $0)) } ?? "nil"
        return "visible \(panel.isVisible) source \(source) items \(count) index \(panel.currentPreviewItemIndex) "
            + "item \(panel.currentPreviewItem?.previewItemURL?.lastPathComponent ?? "nil")"
    }

    static func describe(_ presentation: QuickLookPresentation?) -> String {
        guard let presentation else { return "nothing" }
        return "\(presentation.owner) \(presentation.current.lastPathComponent) of \(presentation.items.map(\.lastPathComponent))"
    }

    /// Panelin gösterdiği modelin istediği mi: denetleyicinin kaydı, panelin veri kaynağı, öğe sayısı ve dizini.
    static func mismatch(_ model: AppModel) -> String? {
        let wanted = model.quickLookPresentation
        let shown = QuickLookPanelController.shared.shown
        guard wanted == shown else { return "model wants \(describe(wanted)), panel shows \(describe(shown)) (\(panelState()))" }
        guard let shown else { return nil }
        guard let panel, panel.dataSource === QuickLookPanelController.shared, panel.delegate === QuickLookPanelController.shared,
              panel.dataSource?.numberOfPreviewItems(in: panel) == shown.items.count,
              panel.currentPreviewItemIndex == shown.items.firstIndex(of: shown.current) else {
            return "panel differs from \(describe(shown)): \(panelState())"
        }
        return nil
    }

    // MARK: Döngü ve pencere

    /// Bekleme: ana döngü döner (SwiftUI güncellemeleri, panelin zamanlayıcıları, olaylar ve `onMainRunLoop` sayesinde ana
    /// aktörün görevleri, tarayıcının indirmesi gibi). `run(until:)` ilk işlenen kaynakta erken döner; süre dolana dek
    /// yeniden çağrılır, böylece "en çok N sn" bekleyen döngüler gerçekten o kadar bekler.
    static func pause(_ milliseconds: Int) {
        let end = Date().addingTimeInterval(Double(milliseconds) / 1000)
        repeat {
            RunLoop.main.run(until: end)
        } while Date() < end
    }

    /// Testi ana kuyruğun bir işi olarak değil, ana döngünün kendisinden çalıştırır. Ana aktörün görevleri ana kuyruktadır:
    /// `MainActor.run` içindeki eşzamanlı bir test onlar bitmeden döner (kuyruk o işi yürütürken iç içe döngü kuyruğu
    /// boşaltmaz), tarayıcının indirmesi hiç çalışmazdı. Bekleyen (`await`) bir test de olmaz: alt sürecin ana döngüsü
    /// `CFRunLoopRun`'dır ve dışarıdan durdurulunca süreç `exit(0)` ile biter (2026-10-30'da ölçüldü: test yarıda "geçti").
    /// Buradan çalışan testin iç içe döngüleri hem kuyruğu boşaltır hem de böyle bir durdurmayı kendileri yutar.
    nonisolated static func onMainRunLoop(_ body: @escaping @MainActor () -> Int32) async -> Int32 {
        await withCheckedContinuation { continuation in
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                continuation.resume(returning: MainActor.assumeIsolated { body() })
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }

    /// `WindowLayoutHarness.withMainWindow` gibi (ana pencere uygulamadaki gibi, ekranın dışında, İngilizce).
    static func withMainWindow(prepare: (AppModel, AppSettings) -> Void, body: (NSWindow, AppModel, AppSettings) -> Int32) -> Int32 {
        guard let store = try? TestDefaults("DescarcatorQuickLookPanel") else { return 2 }
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")))
        model.engineStates = [.aria2: .running(version: "1.37.0"), .transmission: .running(version: "4.1.4"),
                              .rclone: .running(version: "v1.75.2")]
        prepare(model, settings)
        _ = NSApplication.shared
        let controller = NSHostingController(rootView: ContentView().environment(model).environment(settings)
            .frame(minWidth: MainWindowLayout.minWidth, minHeight: MainWindowLayout.minHeight))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = OffscreenWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.identifier = NSUserInterfaceItemIdentifier(WindowID.main)
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFrontRegardless()
        WindowLayoutHarness.layOut(window, width: 1120)
        defer { window.close() }
        return body(window, model, settings)
    }

    // MARK: Tuşlar ve tıklamalar

    /// Görünüm › Hızlı Bakış (gerçek `QuickLookCommand`) ve testin modeli.
    static var menuItem: NSMenuItem?
    static weak var model: AppModel?

    /// Boşluk, listede. Panel görünmezken tuş gerçek yoldan gider (`NSApplication.sendEvent`, `QuickLookKeys`, menü
    /// kısayolu). Panel görünürken uygulama tuşları panele verir (`-[NSApplication sendEvent:]` → `QLPreviewPanel.sendEvent`,
    /// 2026-10-30'da ölçüldü); listede basılan bir Boşluk'u taklit etmek için burada AppKit'in kısayol eşleşmesinde yaptığı
    /// yapılır: menü güncellenir ve öğe etkinse eylemi çalışır (devre dışı öğenin tuşu listenin `onKeyPress`'ine düşer, o
    /// da `canToggleQuickLook` yanlışken bir şey yapmaz).
    static func space(_ window: NSWindow) {
        // Uygulamada SwiftUI menüsü modeli izler; testin `NSHostingMenu`'sü güncellenince izler (`QuickLookHarness` gibi),
        // yük altında birkaç döngü turu sonra: menü modele yetişene dek beklenir (en çok 0,5 sn).
        if let item = menuItem, let menu = item.menu {
            menu.update()
            if let model {
                for _ in 0..<50 where item.isEnabled != model.canToggleQuickLook {
                    pause(10)
                    menu.update()
                }
            }
        }
        guard let panel, panel.isVisible, let item = menuItem, let menu = item.menu else {
            NSApplication.shared.sendEvent(QuickLookHarness.space(window))
            return
        }
        if item.isEnabled { menu.performActionForItem(at: menu.index(of: item)) }
    }

    /// Boşluk, panelin içinde (açık panel anahtar penceredir). - Returns: tuşu panelin kendi yolu (temsilcisi) işledi.
    @discardableResult
    static func spaceInPanel(_ panel: QLPreviewPanel, isOpen: () -> Bool) -> Bool {
        let before = isOpen()
        NSApplication.shared.sendEvent(QuickLookHarness.space(panel))
        guard isOpen() == before else { return true }
        space(panel)
        return false
    }

    /// Satıra tıklama (`WindowLayoutHarness.click`); SwiftUI seçimi ve menünün etkinliği bir sonraki döngü turunda izler,
    /// kısa bir bekleme kullanıcının tıklayıp Boşluk'a basması arasındaki en kısa süredir.
    static func click(_ table: NSTableView, row: Int) {
        WindowLayoutHarness.click(table, row: row)
        pause(30)
        menuItem?.menu?.update()
    }

    /// Sağ ok, panelin içinde (açık panel oklarla adımlanır).
    static func rightArrow(_ panel: NSWindow) {
        let characters = String(Character(UnicodeScalar(UInt32(NSRightArrowFunctionKey))!))
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                                     characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 124)!
        NSApplication.shared.sendEvent(event)
    }

    // MARK: Ortak hazırlık

    /// Örnek bağlantı ve tarayıcı: üç dosya ve bir klasör.
    static let remote = RemoteConnection(name: "sunucu", type: "sftp")
    static let entries: [RemoteEntry] = ["a-rapor.pdf", "b-not.txt", "c-resim.png"].map {
        RemoteEntry(path: "Belgeler/\($0)", name: $0, size: 11, modified: nil, isDirectory: false)
    } + [RemoteEntry(path: "Belgeler/klasor", name: "klasor", size: nil, modified: nil, isDirectory: true)]

    static func prepareBrowser(_ model: AppModel) {
        model.remotesForPreview([remote])
        model.mainBrowser.browser = RemoteBrowserState(remote: remote, path: "Belgeler", entries: entries)
    }

    static func showTransfers(_ model: AppModel, _ window: NSWindow) {
        model.sidebarSelection = .filter(.all)
        model.sidebarSelectionChanged()
        WindowLayoutHarness.settle(window)
    }

    static func showBrowser(_ model: AppModel, _ window: NSWindow) {
        model.sidebarSelection = .remote(remote.name)
        model.sidebarSelectionChanged()
        WindowLayoutHarness.settle(window)
    }

    /// Ana pencerede odak gösterilen tablodadır (aktarım listesi ya da tarayıcı): Boşluk menüye gider.
    static func focusList(_ window: NSWindow) -> NSTableView? {
        guard let table = WindowLayoutHarness.transferTable(in: window), window.makeFirstResponder(table),
              window.firstResponder === table else { return nil }
        return table
    }

    // MARK: - Yanıtlayıcı zincirindeki denetim (madde 155)

    /// - Returns: 0 başarı; 2 kurulum; 40 temsilci kabul etmedi; 41 alınca kaynak ya da temsilci denetleyicinin değil;
    ///   42 aynı denetleyici bırakıp alınca önizleme bitti; 43 başkası alınca önizleme bitmedi ya da panel ona kalmadı;
    ///   44 sonraki Boşluk yeniden göstermedi.
    static func runPanelControl() -> Int32 {
        guard let store = try? TestDefaults("DescarcatorQuickLookControl") else { return 2 }
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }
        guard (try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)) != nil else { return 2 }
        let first = support.appendingPathComponent("bir.txt"), second = support.appendingPathComponent("iki.txt")
        guard (try? Data("1".utf8).write(to: first)) != nil, (try? Data("2".utf8).write(to: second)) != nil else { return 2 }
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        let model = AppModel(settings: settings, supportDirectory: support.appendingPathComponent("support", isDirectory: true),
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")))
        _ = NSApplication.shared
        let controller = QuickLookPanelController.shared
        model.transferPreviewItems = [first, second]
        model.transferPreviewURL = first
        controller.show(model.quickLookPresentation, for: model)
        hidePanel()
        defer { controller.close() }
        guard let panel, controller.shown != nil else { return 2 }
        let delegate = AppDelegate()
        guard delegate.acceptsPreviewPanelControl(panel) else { return 40 }
        let foreign = ForeignPreviewSource()
        panel.dataSource = foreign
        panel.delegate = nil
        delegate.beginPreviewPanelControl(panel)
        guard panel.dataSource === controller, panel.delegate === controller,
              panel.dataSource?.numberOfPreviewItems(in: panel) == 2 else { return 41 }
        // AppKit aynı denetleyiciyi bırakıp yeniden alır: kaynak değişmedi, önizleme sürer.
        delegate.endPreviewPanelControl(panel)
        delegate.beginPreviewPanelControl(panel)
        pause(100)
        guard controller.shown != nil, model.transferPreviewURL == first else { return 42 }
        // Önde başka bir denetleyici paneli aldı: önizleme bir kez biter, panel onundur (kaynak değiştirilmez).
        delegate.endPreviewPanelControl(panel)
        panel.dataSource = foreign
        pause(100)
        guard controller.shown == nil, model.transferPreviewURL == nil, model.quickLookPresentation == nil,
              panel.dataSource === foreign else { return 43 }
        // Sonraki Boşluk paneli yeniden alır.
        model.transferPreviewURL = second
        controller.show(model.quickLookPresentation, for: model)
        guard panel.dataSource === controller, controller.shown?.current == second,
              panel.currentPreviewItemIndex == 1 else { return 44 }
        return 0
    }

    // MARK: - Aktarım listesi

    static func runTransferList() -> Int32 {
        _ = started
        guard let fixture = try? QuickLookFixture() else { return 2 }
        var run = FuzzAppTests.Run(transferListTest, offset: 230)
        let finished = fixture.transfers.filter { fixture.items[$0.id] != nil }
        return withMainWindow { model, _ in
            model.injectForPreview(fixture.transfers)
            prepareBrowser(model)
            model.sidebarSelection = .filter(.all)
            model.selection = Set(finished.map(\.id))
        } body: { window, model, settings in
            QuickLookKeys.install()
            defer { QuickLookKeys.uninstall() }
            menuItem = QuickLookHarness.installMenu(model: model, settings: settings)
            Self.model = model
            guard menuItem != nil else { return fail(run, step: 0, 3, "no menu item") }
            hidePanel()
            guard let table = focusList(window) else { return fail(run, step: 0, 4, "transfer list not focused") }
            let shown = model.visibleTransfers.compactMap { fixture.items[$0.id] }
            guard shown.count == 4 else { return fail(run, step: 0, 4, "items \(shown)") }
            var step = 0
            /// Panel modelin istediğini gösteriyor mu (kısa bir beklemeden sonra: SwiftUI bir sonraki turda uygular).
            @MainActor func matches(_ code: Int32, _ what: String) -> Int32? {
                // SwiftUI uygular bir sonraki güncellemede; yük altında birkaç tur sürebilir (en çok 3 sn).
                var problem = mismatch(model)
                for _ in 0..<150 where problem != nil {
                    pause(20)
                    problem = mismatch(model)
                }
                guard let problem else { return nil }
                return expect(false, run, step: step, code, "\(what): \(problem)")
            }

            // 1. Boşluk'a çok kez hızlıca basılır: her basış açar ya da kapatır.
            for press in 0..<40 {
                step += 1
                space(window)
                run.state = run.seed ^ UInt64(step)
                pause(run.below(31))
                let expected = press.isMultiple(of: 2) ? shown.first : nil
                if let code = expect(model.transferPreviewURL == expected, run, step: step, 10,
                                     "press \(press): preview \(String(describing: model.transferPreviewURL)), expected \(String(describing: expected))") {
                    return code
                }
            }
            if let code = matches(10, "after 40 presses") { return code }
            note("after 40 presses: \(panelState())")

            // 2. Açılırken kapatma: iki Boşluk aynı döngü turunda.
            for _ in 0..<10 {
                step += 1
                space(window)
                space(window)
                pause(run.below(31))
                if let code = expect(model.transferPreviewURL == nil, run, step: step, 11, "open after two presses") { return code }
            }
            if let code = matches(11, "after double presses") { return code }

            // 3. Panelde oklarla adımlama; panelin Boşluk'u kapatır.
            step += 1
            space(window)
            if let code = matches(12, "open for stepping") { return code }
            if let code = expect(model.transferPreviewURL == shown[0] && model.transferPreviewItems == shown, run, step: step, 12,
                                 "stepping did not open: \(String(describing: model.transferPreviewURL)) \(panelState())") {
                return code
            }
            guard let panel = Self.panel else { return fail(run, step: step, 12, "no panel") }
            for index in 1..<shown.count {
                step += 1
                rightArrow(panel)
                for _ in 0..<100 where model.transferPreviewURL != shown[index] { pause(20) }
                note("after arrow \(index): model \(model.transferPreviewURL?.lastPathComponent ?? "nil") \(panelState())")
                if let code = expect(model.transferPreviewURL == shown[index], run, step: step, 13,
                                     "arrow \(index): preview \(String(describing: model.transferPreviewURL)) \(panelState())") {
                    return code
                }
                if let code = matches(13, "arrow \(index)") { return code }
            }
            step += 1
            let handled = spaceInPanel(panel) { model.transferPreviewURL != nil }
            note("Space in the panel handled by the panel: \(handled)")
            if let code = expect(model.transferPreviewURL == nil, run, step: step, 14, "Space in the panel did not close") { return code }
            if let code = matches(14, "Space in the panel") { return code }

            // 4. Panel açılırken seçim değişir: Boşluk kapatır, sonraki Boşluk yeni seçimi açar.
            guard let album = finished.first(where: { $0.name == "Album 2026" }),
                  let albumRow = model.visibleTransfers.firstIndex(where: { $0.id == album.id }), let albumItem = fixture.items[album.id] else {
                return fail(run, step: step, 15, "no album row")
            }
            step += 1
            space(window)
            click(table, row: albumRow)
            space(window)
            space(window)
            if let code = expect(model.selection == [album.id] && model.transferPreviewURL == albumItem && model.transferPreviewItems == [albumItem],
                                 run, step: step, 15,
                                 "selection change: \(String(describing: model.transferPreviewURL)) \(model.transferPreviewItems)") {
                return code
            }
            if let code = matches(15, "selection change") { return code }
            space(window)

            // 5. Panel açılırken öğe listeden kalkar; diskten taşınan öğe kısa bildirimle söylenir.
            step += 1
            space(window)
            model.injectForPreview(fixture.transfers.filter { $0.id != album.id })
            pause(run.below(31))
            space(window)
            pause(50)
            if let code = expect(model.transferPreviewURL == nil, run, step: step, 16, "removed item: preview still open") { return code }
            space(window)
            pause(50)
            if let code = expect(model.transferPreviewURL == nil && model.toast == nil, run, step: step, 16,
                                 "removed item opened: \(String(describing: model.transferPreviewURL))") {
                return code
            }
            if let code = matches(16, "removed item") { return code }
            model.injectForPreview(fixture.transfers)
            step += 1
            let film = fixture.transfers[1]
            guard let filmRow = model.visibleTransfers.firstIndex(where: { $0.id == film.id }) else { return fail(run, step: step, 17, "no film row") }
            click(table, row: filmRow)
            guard model.selection == [film.id], let filmFile = fixture.items[film.id] else { return fail(run, step: step, 17, "film not selected") }
            let moved = filmFile.deletingLastPathComponent().appendingPathComponent("film-moved.mkv")
            space(window)
            try? FileManager.default.moveItem(at: filmFile, to: moved)
            pause(run.below(31))
            space(window)
            space(window)
            pause(80)
            if let code = expect(model.transferPreviewURL == nil && model.toast?.message == settings.t(.toastItemMissing, "film.mkv"), run,
                                 step: step, 17,
                                 "moved file: preview \(String(describing: model.transferPreviewURL)) toast \(model.toast?.message ?? "nil")") {
                return code
            }
            if let code = matches(17, "moved file") { return code }
            try? FileManager.default.moveItem(at: moved, to: filmFile)
            model.toast = nil

            // 6. Panel açıkken tarayıcıya geçilir (önizleme biter, panel kapanır) ve geri dönülür (Boşluk yeniden açar).
            step += 1
            model.selection = Set(finished.map(\.id))
            space(window)
            pause(run.below(31))
            showBrowser(model, window)
            if let code = expect(model.transferPreviewURL == nil, run, step: step, 18, "browser: transfer preview still open") { return code }
            if let code = matches(18, "browser shown") { return code }
            showTransfers(model, window)
            guard focusList(window) != nil else { return fail(run, step: step, 18, "transfer list not focused again") }
            space(window)
            pause(100)
            if let code = expect(model.transferPreviewURL == shown[0], run, step: step, 18,
                                 "reopen after the browser: \(String(describing: model.transferPreviewURL)) \(panelState())") {
                return code
            }
            if let code = matches(18, "reopen after the browser") { return code }
            space(window)

            // 7. Rastgele karışım (her adım bir pencere güncellemesi, ~40 ms): her 10 adımda bir panel modelle karşılaştırılır.
            for index in 0..<60 {
                step += 1
                run.state = run.seed ^ (UInt64(step) &* 0xD1B5_4A32_D192_ED03)
                let action = run.below(8)
                switch action {
                case 0, 1, 2:
                    space(window)
                case 3:
                    space(window)
                    space(window)
                case 4:
                    if let panel = Self.panel, model.transferPreviewURL != nil {
                        if run.below(2) == 0 { rightArrow(panel) } else { spaceInPanel(panel) { model.transferPreviewURL != nil } }
                    }
                case 5:
                    if table.numberOfRows > 0 { click(table, row: run.below(table.numberOfRows)) }
                case 6:
                    model.selection = Set((0...run.below(finished.count)).map { _ in run.pick(finished).id })
                default:
                    model.injectForPreview(run.below(2) == 0 ? fixture.transfers : fixture.transfers.filter { $0.id != album.id })
                }
                pause(run.below(31))
                if let url = model.transferPreviewURL, let code = expect(model.transferPreviewItems.contains(url), run, step: step, 19,
                                                                         "mix \(index) action \(action): shown \(url.lastPathComponent) not in \(model.transferPreviewItems)") {
                    return code
                }
                if index % 10 == 9, let code = matches(19, "mix \(index) action \(action)") { return code }
            }
            model.endTransferQuickLook()
            if let code = matches(19, "end") { return code }
            note("end: misses \(misses) \(panelState())")
            return 0
        }
    }

    // MARK: - Tarayıcı

    static func runBrowser() -> Int32 {
        _ = started
        guard let fixture = try? QuickLookFixture() else { return 2 }
        var run = FuzzAppTests.Run(browserTest, offset: 240)
        return withMainWindow { model, _ in
            model.injectForPreview(fixture.transfers)
            prepareBrowser(model)
            model.sidebarSelection = .remote(remote.name)
            model.selection = [fixture.transfers[0].id]
        } body: { window, model, settings in
            QuickLookKeys.install()
            defer { QuickLookKeys.uninstall() }
            menuItem = QuickLookHarness.installMenu(model: model, settings: settings)
            Self.model = model
            guard menuItem != nil else { return fail(run, step: 0, 3, "no menu item") }
            hidePanel()
            // İndirme yerine: kısa ve değişen bir beklemeden sonra önbelleğe geçici bir dosya yazılır.
            var fetches = 0
            var delays = FuzzAppTests.Run(browserTest, offset: 245)
            model.quickLookFetch = { entry, file in
                fetches += 1
                let delay = delays.below(25)
                try await Task.sleep(for: .milliseconds(delay))
                try Data("Descarcator \(entry.name)\n".utf8).write(to: file)
            }
            guard let table = focusList(window), table.numberOfRows == entries.count else {
                return fail(run, step: 0, 4, "browser table not focused")
            }
            // Sıra: klasör önce, sonra dosyalar ada göre.
            let rows = [entries[3]] + entries.prefix(3)
            var step = 0
            @MainActor func select(_ entry: RemoteEntry) {
                if let row = rows.firstIndex(of: entry) { click(table, row: row) }
            }
            @MainActor func cached() -> [String] {
                ((try? FileManager.default.contentsOfDirectory(atPath: model.quickLookDirectory.path)) ?? []).sorted()
            }
            @MainActor func isOpen() -> Bool { model.mainBrowser.quickLookURL != nil || model.mainBrowser.quickLookLoading != nil }
            /// İndirme bitene ya da duruncaya dek bekler (en çok 5 sn; yük altında).
            @MainActor func settled() -> Bool {
                for _ in 0..<200 where model.mainBrowser.quickLookLoading != nil { pause(25) }
                return model.mainBrowser.quickLookLoading == nil
            }
            /// Durdurulan indirmeler klasörlerini kendileri siler, görev durunca (`quickLook(_:)`'un `catch`'i): Boşluk'tan
            /// sonra bir an kalabilirler (2026-10-30'da ölçüldü: son iki çiftin klasörleri). En çok 5 sn beklenir.
            @MainActor func cacheEmptied() -> Bool {
                for _ in 0..<200 where !cached().isEmpty { pause(25) }
                return cached().isEmpty
            }
            @MainActor func matches(_ code: Int32, _ what: String) -> Int32? {
                // SwiftUI uygular bir sonraki güncellemede; yük altında birkaç tur sürebilir (en çok 3 sn).
                var problem = mismatch(model)
                for _ in 0..<150 where problem != nil {
                    pause(20)
                    problem = mismatch(model)
                }
                guard let problem else { return nil }
                return expect(false, run, step: step, code, "\(what): \(problem)")
            }
            /// Önizleme kapalı, indirme yok, önbellek boş ve panel kapalı.
            @MainActor func closedAndClean(_ code: Int32, _ what: String) -> Int32? {
                let isSettled = settled()
                let isEmpty = cacheEmptied()
                if let code = expect(isSettled && isEmpty && !isOpen(), run, step: step, code,
                                     "\(what): \(String(describing: model.mainBrowser.quickLookURL)) loading \(String(describing: model.mainBrowser.quickLookLoading)) cache \(cached())") {
                    return code
                }
                return matches(code, what)
            }
            select(entries[0])
            guard model.mainBrowser.selection == [entries[0].id] else { return fail(run, step: 0, 4, "selection \(model.mainBrowser.selection)") }

            // 1. Boşluk'a çok kez hızlıca basılır: indirilirken ya da açıkken kapatır, kapalıyken indirip açar.
            var opened = 0
            for press in 0..<30 {
                step += 1
                let wasOpen = isOpen()
                space(window)
                if let code = expect(isOpen() != wasOpen, run, step: step, 20, "press \(press): open \(wasOpen) → \(isOpen())") { return code }
                run.state = run.seed ^ UInt64(step)
                // Çoğu basış hemen ardından gelir (indirme durur); arada bir indirme bitecek kadar beklenir (açıkken basış).
                pause(run.below(3) == 0 ? 150 + run.below(100) : run.below(31))
                if let url = model.mainBrowser.quickLookURL {
                    opened += 1
                    if let code = expect(url.lastPathComponent == entries[0].name && FileManager.default.fileExists(atPath: url.path), run,
                                         step: step, 20, "press \(press): shows \(url.path)") {
                        return code
                    }
                }
            }
            if isOpen() { space(window) }
            if let code = closedAndClean(21, "after the presses") { return code }
            note("browser after 30 presses: fetches \(fetches), shown after \(opened) presses \(panelState())")

            // 2. İndirme bitince açılır; panelin Boşluk'u kapatır ve önbellek silinir.
            step += 1
            space(window)
            for _ in 0..<200 where model.mainBrowser.quickLookURL == nil { pause(25) }
            if let code = expect(model.mainBrowser.quickLookURL?.lastPathComponent == entries[0].name, run, step: step, 22,
                                 "did not open: \(String(describing: model.mainBrowser.quickLookURL)) \(panelState())") {
                return code
            }
            if let code = matches(22, "browser open") { return code }
            guard let panel = Self.panel else { return fail(run, step: step, 22, "no panel") }
            let handled = spaceInPanel(panel, isOpen: isOpen)
            note("Space in the panel handled by the panel: \(handled)")
            if let code = closedAndClean(22, "Space in the panel") { return code }

            // 3. İndirilirken kapatma: iki Boşluk aynı döngü turunda.
            for _ in 0..<10 {
                step += 1
                space(window)
                space(window)
                pause(run.below(31))
            }
            if let code = closedAndClean(23, "open while closing") { return code }

            // 4. Açıkken başka bir dosya seçilir: Boşluk kapatır, sonraki Boşluk yeni dosyayı açar.
            step += 1
            space(window)
            pause(run.below(31))
            select(entries[1])
            space(window)
            space(window)
            for _ in 0..<200 where model.mainBrowser.quickLookURL == nil { pause(25) }
            if let code = expect(model.mainBrowser.quickLookURL?.lastPathComponent == entries[1].name && cached().count == 1, run, step: step, 24,
                                 "selection change: \(String(describing: model.mainBrowser.quickLookURL)) cache \(cached())") {
                return code
            }
            if let code = matches(24, "selection change") { return code }
            space(window)
            if let code = closedAndClean(24, "closed after the selection change") { return code }

            // 5. İndirilirken öğe listeden kalkar (yenileme): önizleme yine de tutarlı açılır ve kapanır.
            step += 1
            select(entries[2])
            space(window)
            model.mainBrowser.browser?.entries = entries.filter { $0 != entries[2] }
            pause(run.below(31))
            _ = settled()
            if let code = matches(25, "removed entry") { return code }
            if isOpen() { space(window) }
            if let code = closedAndClean(25, "removed entry closed") { return code }
            model.mainBrowser.browser?.entries = entries
            WindowLayoutHarness.settle(window)

            // 6. Açıkken aktarım listesine geçilir: tarayıcının önizlemesi biter (önbellek silinir); listenin Hızlı Bakış'ı
            // aynı paneli kullanır; tarayıcıya dönülünce Boşluk seçili dosyayı yeniden açar.
            step += 1
            select(entries[0])
            space(window)
            for _ in 0..<200 where model.mainBrowser.quickLookURL == nil { pause(25) }
            showTransfers(model, window)
            if let code = closedAndClean(26, "transfers shown") { return code }
            guard focusList(window) != nil else { return fail(run, step: step, 26, "transfer list not focused") }
            space(window)
            if let code = expect(model.transferPreviewURL == fixture.items[fixture.transfers[0].id], run, step: step, 26,
                                 "transfer preview: \(String(describing: model.transferPreviewURL)) \(panelState())") {
                return code
            }
            if let code = matches(26, "transfer preview") { return code }
            space(window)
            if let code = matches(26, "transfer preview closed") { return code }
            showBrowser(model, window)
            guard let browserTable = focusList(window) else { return fail(run, step: step, 26, "browser not focused again") }
            if model.mainBrowser.selection != [entries[0].id] { click(browserTable, row: 1) }
            space(window)
            for _ in 0..<200 where model.mainBrowser.quickLookURL == nil { pause(25) }
            if let code = expect(model.mainBrowser.quickLookURL?.lastPathComponent == entries[0].name, run, step: step, 26,
                                 "browser preview after switching back: \(String(describing: model.mainBrowser.quickLookURL))") {
                return code
            }
            if let code = matches(26, "browser preview after switching back") { return code }
            space(window)
            if let code = closedAndClean(26, "browser preview closed after switching back") { return code }

            // 7. Rastgele karışım (her adım bir pencere güncellemesi, ~40 ms): her 10 adımda bir panel modelle karşılaştırılır.
            for index in 0..<60 {
                step += 1
                run.state = run.seed ^ (UInt64(step) &* 0xD1B5_4A32_D192_ED03)
                let action = run.below(7)
                switch action {
                case 0, 1, 2:
                    space(window)
                case 3:
                    space(window)
                    space(window)
                case 4:
                    if let panel = Self.panel, model.mainBrowser.quickLookURL != nil { spaceInPanel(panel, isOpen: isOpen) }
                case 5:
                    if browserTable.numberOfRows > 0 { click(browserTable, row: run.below(browserTable.numberOfRows)) }
                default:
                    model.mainBrowser.browser?.entries = run.below(2) == 0 ? entries : entries.filter { $0 != entries[1] }
                }
                pause(run.below(31))
                if let url = model.mainBrowser.quickLookURL, let code = expect(url.path.hasPrefix(model.quickLookDirectory.path + "/")
                                                                   && FileManager.default.fileExists(atPath: url.path), run, step: step, 27,
                                                                   "mix \(index) action \(action): shows \(url.path)") {
                    return code
                }
                if index % 10 == 9, let code = matches(27, "mix \(index) action \(action)") { return code }
            }
            model.endQuickLook()
            if let code = closedAndClean(28, "end") { return code }
            note("browser end: fetches \(fetches) misses \(misses) \(panelState())")
            return 0
        }
    }
}
