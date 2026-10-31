// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Hızlı çıkış (reflexion 83): çıkış kesinleşince arayüz gizlenir, motorlar ondan sonra durdurulur, yanıt en sonda verilir;
/// bekleyen yüklemelerin çıkış penceresi her zaman gizlemeden önce gösterilir ve orada vazgeçilirse hiçbir şey gizlenmez.
@Suite @MainActor struct QuitFlowTests {
    final class Recorder {
        var steps: [String] = []
    }

    private func steps(_ recorder: Recorder, pending: Bool, panelQuits: Bool = true) -> QuitSteps {
        QuitSteps(
            hasPendingUploads: { recorder.steps.append("pending"); return pending },
            runUploadsPanel: { recorder.steps.append("panel"); return panelQuits },
            hideInterface: { recorder.steps.append("hide") },
            prepare: {
                recorder.steps.append("prepare")
                try? await Task.sleep(for: .milliseconds(50))
                recorder.steps.append("prepared")
            },
            reply: { recorder.steps.append("reply \($0)") })
    }

    @Test func theInterfaceIsHiddenBeforeTheEnginesStop() async {
        let recorder = Recorder()
        #expect(await QuitFlow.finish(steps(recorder, pending: false)))
        #expect(recorder.steps == ["pending", "hide", "prepare", "prepared", "reply true"])
    }

    @Test func pendingUploadsShowTheirWindowFirst() async {
        let recorder = Recorder()
        #expect(await QuitFlow.finish(steps(recorder, pending: true)))
        #expect(recorder.steps == ["pending", "panel", "hide", "prepare", "prepared", "reply true"])
    }

    @Test func cancellingTheUploadsWindowHidesNothing() async {
        let recorder = Recorder()
        #expect(await QuitFlow.finish(steps(recorder, pending: true, panelQuits: false)) == false)
        #expect(recorder.steps == ["pending", "panel", "reply false"])
    }

    @Test func theMenuBarExtraFollowsTheSettingUntilQuitting() throws {
        let store = try TestDefaults("DescarcatorQuitFlow")
        let defaults = store.defaults
        defer { store.remove() }
        let settings = AppSettings(defaults: defaults, bundle: .main)
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: support) }
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        #expect(DescarcatorApp.showsMenuBarExtra(settings: settings, model: model))
        settings.showMenuBarIcon = false
        #expect(!DescarcatorApp.showsMenuBarExtra(settings: settings, model: model))
        settings.showMenuBarIcon = true
        model.hidesInterfaceForQuit = true
        #expect(!DescarcatorApp.showsMenuBarExtra(settings: settings, model: model))
        #expect(settings.showMenuBarIcon, "ayar değişmez: sonraki açılışta simge yine görünür")
    }

    /// Madde 88 (saf kural): son pencere kapanınca uygulama yalnızca menü çubuğu simgesi kapalıyken ve hiçbir şey sürmüyorken
    /// kapanır; sürenler sayılır, duraklatılan, biten, hata veren ve durdurulanlar sayılmaz. Dock simgesi görünen pencere
    /// yokken ana pencereyi açar, çıkış sürerken hiçbir şey açmaz.
    @Test func theLastWindowQuitsOnlyWhenNothingRuns() {
        let idle = LastWindowRule.work(statuses: [.paused, .completed, .failed, .stopped], volumes: [], editingSessions: 0)
        #expect(idle.isEmpty)
        #expect(LastWindowRule.terminatesAfterLastWindowClosed(showsMenuBarIcon: false, isQuitting: false, work: idle))
        #expect(!LastWindowRule.terminatesAfterLastWindowClosed(showsMenuBarIcon: true, isQuitting: false, work: idle), "simge açıkken hep sürer")
        #expect(!LastWindowRule.terminatesAfterLastWindowClosed(showsMenuBarIcon: false, isQuitting: true, work: idle), "çıkış zaten sürüyor")
        for status in TransferStatus.allCases {
            let work = LastWindowRule.work(statuses: [status], volumes: [], editingSessions: 0)
            let runs = status.isActive || status == .seeding || status == .waitingForDisk
            #expect(work.isEmpty == !runs, "\(status)")
            #expect(LastWindowRule.terminatesAfterLastWindowClosed(showsMenuBarIcon: false, isQuitting: false, work: work) == !runs, "\(status)")
        }
        let mixed = LastWindowRule.work(statuses: [.downloading, .queued, .uploading, .checking, .fetchingMetadata, .seeding, .waitingForDisk, .paused],
                                        volumes: [], editingSessions: 0)
        #expect(mixed == LastWindowRule.Work(transfers: 5, waitingForDisk: 1, seeding: 1))
        let point = URL(fileURLWithPath: "/tmp/descarcator-volume", isDirectory: true)
        let volumes = [FinderVolume(name: "nas", mountPoint: point, state: .mounted), FinderVolume(name: "eski", mountPoint: point, state: .failed("x")),
                       FinderVolume(name: "yuk", mountPoint: point, state: .waitingForUploads), FinderVolume(name: "yeni", mountPoint: point, state: .mounting)]
        let mounted = LastWindowRule.work(statuses: [], volumes: volumes, editingSessions: 0)
        #expect(mounted.volumes == 3 && !LastWindowRule.terminatesAfterLastWindowClosed(showsMenuBarIcon: false, isQuitting: false, work: mounted))
        #expect(LastWindowRule.work(statuses: [], volumes: [volumes[1]], editingSessions: 0).isEmpty, "bağlanamayan birim sürmez")
        let editing = LastWindowRule.work(statuses: [], volumes: [], editingSessions: 1)
        #expect(!LastWindowRule.terminatesAfterLastWindowClosed(showsMenuBarIcon: false, isQuitting: false, work: editing))

        #expect(LastWindowRule.reopen(hasVisibleWindows: false, isQuitting: false) == .presentMainWindow)
        #expect(LastWindowRule.reopen(hasVisibleWindows: true, isQuitting: false) == .systemDefault)
        #expect(LastWindowRule.reopen(hasVisibleWindows: false, isQuitting: true) == .ignore)
        #expect(LastWindowRule.reopen(hasVisibleWindows: true, isQuitting: true) == .ignore)
    }

    /// Madde 88, uygulama temsilcisinin kendi yöntemleriyle ve modelin gerçek kayıtlarıyla (motorsuz): menü çubuğu simgesi
    /// kapalıyken süren bir indirme, gönderilen bir torrent, diski bekleyen bir aktarım, bağlı bir Finder birimi ya da bir
    /// düzenleme oturumu varken son pencere uygulamayı kapatmaz; hepsi bitince kapatır. Dock simgesi ana pencereyi açar.
    @Test func theDelegateKeepsTheAppOpenWhileWorkRuns() throws {
        let store = try TestDefaults("DescarcatorLastWindow")
        let defaults = store.defaults
        defer { store.remove() }
        let settings = AppSettings(defaults: defaults, bundle: .main)
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: support) }
        let log = AppLog(directory: nil)
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: log)
        var activations = 0
        var opened = 0
        model.activateApp = { activations += 1 }
        model.registerWindowOpener { opened += 1 }
        let delegate = AppDelegate()
        delegate.currentModel = { model }
        delegate.currentSettings = { settings }
        let app = NSApplication.shared
        func closesApp() -> Bool { delegate.applicationShouldTerminateAfterLastWindowClosed(app) }
        func record(_ engine: EngineKind, _ native: String, _ status: TransferStatus) -> TransferRecord {
            TransferRecord(id: TransferID(engine: engine, native: native), name: "\(native).bin", status: status,
                           direction: engine == .rclone ? .upload : .download, source: "http://127.0.0.1:9/\(native).bin")
        }

        // Eskisi gibi: simge açıkken sürer; simge kapalı ve hiçbir şey sürmüyorken kapanır (biten, hata veren de sürmez).
        #expect(!closesApp())
        settings.showMenuBarIcon = false
        model.insertRecord(record(.aria2, "bitti", .completed))
        model.insertRecord(record(.aria2, "hatali", .failed))
        model.insertRecord(record(.transmission, "duraklatildi", .paused))
        #expect(closesApp())

        // Süren işler: her biri tek başına uygulamayı açık tutar.
        let running: [TransferRecord] = [record(.aria2, "iniyor", .downloading), record(.aria2, "sirada", .queued),
                                         record(.transmission, "gonderiyor", .seeding), record(.rclone, "yukleniyor", .uploading),
                                         record(.transmission, "diskbekliyor", .waitingForDisk)]
        for item in running {
            model.insertRecord(item)
            #expect(!closesApp(), "\(item.status)")
            #expect(log.entries.last?.message.hasPrefix("Last window closed; the app keeps running") == true)
            model.records[item.id] = nil
            model.rebuildTransfers()
            #expect(closesApp(), "\(item.status) bitti")
        }
        model.volumes = [FinderVolume(name: "nas", mountPoint: support.appendingPathComponent("Volumes.noindex/nas"), state: .mounted)]
        #expect(!closesApp())
        model.volumes = []
        model.editingSessions = [EditingSession(id: UUID(), remote: RemoteConnection(name: "nas", type: "sftp"), path: "a/not.txt",
                                                folder: support.appendingPathComponent("editing/x"), file: support.appendingPathComponent("editing/x/edit/not.txt"),
                                                state: .editing)]
        #expect(!closesApp())
        #expect(log.entries.last?.message == "Last window closed; the app keeps running (transfers 0, waiting for disk 0, seeding 0, volumes 0, editing 1)")
        model.editingSessions = []
        #expect(closesApp())

        // Dock simgesi: görünen pencere yoksa ana pencere açılır (uygulama öne gelir); varsa AppKit'in olağanı.
        #expect(!delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false))
        #expect(opened == 1 && activations == 1)
        #expect(delegate.applicationShouldHandleReopen(app, hasVisibleWindows: true))
        #expect(opened == 1 && activations == 1)
        // Çıkış sürerken (arayüz gizlendi) ne pencere açılır ne yeni bir çıkış başlar.
        model.hidesInterfaceForQuit = true
        #expect(!delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false))
        #expect(opened == 1 && activations == 1)
        #expect(!closesApp())
    }

    /// Madde 61, uygulama temsilcisinin kendi yöntemleriyle ve testin modeliyle (motorsuz): çıkış sürerken (arayüz gizlendi,
    /// motorlar duruyor) Dock simgesi ya da `open -a` yeniden açma ister; başka bir uygulamanın açtırdığı adres, magnet ve
    /// .torrent ölmekte olan süreçte işlenmez (hiçbir şey eklenmez, sayfa ya da pencere açılmaz, adres düşmez), saklanır.
    /// Çıkışın sonunda tek bir yeni örnek bu adreslerle istenir. Çıkıştan önceki yeniden açma (ana pencere) sayılmaz: çıkış
    /// sürerken yeniden açılmayan uygulama yeniden açılmaz. Testin kaydedicisi hiçbir şey başlatmaz.
    @Test func reopeningWhileQuittingRelaunchesOnceWithTheOpenedItems() async throws {
        let store = try TestDefaults("DescarcatorReopenQuit")
        defer { store.remove() }
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: support) }
        let settings = AppSettings(defaults: store.defaults, bundle: .main)
        let app = NSApplication.shared
        func makeModel(_ name: String) -> (model: AppModel, log: AppLog) {
            let log = AppLog(directory: nil)
            let model = AppModel(settings: settings, supportDirectory: support.appendingPathComponent(name, isDirectory: true),
                                 keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: log)
            model.markLaunchedForPreview()
            return (model, log)
        }
        func makeDelegate(_ model: AppModel, _ relaunches: @escaping @MainActor ([URL]) -> Void) -> AppDelegate {
            let delegate = AppDelegate()
            delegate.currentModel = { model }
            delegate.currentSettings = { settings }
            delegate.relaunch = { relaunches($0); return nil }
            return delegate
        }

        // Çıkış sürerken yeniden açılır ve adresler gelir.
        let (model, log) = makeModel("quit")
        var windows = 0
        var activations = 0
        model.activateApp = { activations += 1 }
        model.registerWindowOpener { windows += 1 }
        var relaunches: [[URL]] = []
        let delegate = makeDelegate(model) { relaunches.append($0) }
        model.hidesInterfaceForQuit = true
        #expect(!delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false))
        #expect(!delegate.applicationShouldHandleReopen(app, hasVisibleWindows: true), "ikinci tıklama")
        let link = try #require(URL(string: "https://example.com/a.iso"))
        let magnet = try #require(URL(string: "magnet:?xt=urn:btih:\(String(repeating: "ab", count: 20))&dn=Film"))
        let torrent = support.appendingPathComponent("yerel.torrent")
        delegate.application(app, open: [link, magnet])
        await model.prepareForTermination()
        #expect(model.isTerminating)
        delegate.application(app, open: [torrent])
        #expect(model.addLinksRequest == nil && model.addTorrentRequest == nil && model.pendingIncomingLinks == nil && model.toast == nil)
        #expect(model.records.isEmpty && model.transfers.isEmpty && windows == 0 && activations == 0, "ölmekte olan süreç hiçbir şey açmaz")
        #expect(!log.entries.contains { $0.message.contains("ignored: the app is quitting") }, "adres düşmez")
        #expect(relaunches.isEmpty, "çıkış bitmeden yeni örnek açılmaz")
        #expect(await delegate.relaunchIfReopenedWhileQuitting())
        #expect(relaunches == [[link, magnet, torrent]])
        #expect(!(await delegate.relaunchIfReopenedWhileQuitting()) && relaunches.count == 1, "tek bir yeni örnek")
        let messages = log.entries.map(\.message)
        #expect(messages.filter { $0.hasPrefix("Quit: the app was opened again while quitting; it opens again") }.count == 1)
        #expect(messages.contains("Quit: 2 item(s) opened while quitting are kept for a new instance"))
        #expect(messages.contains("Quit: the app was opened again while quitting; opening a new instance (3 item(s))"))

        // Yalnızca Dock simgesi (adres yok): yeni örnek adressiz açılır; açılamazsa günlüğe yazılır.
        let (dockModel, dockLog) = makeModel("dock")
        var dockRelaunches: [[URL]] = []
        let dockDelegate = makeDelegate(dockModel) { _ in }
        dockDelegate.relaunch = { dockRelaunches.append($0); return "test failure" }
        dockModel.hidesInterfaceForQuit = true
        await dockModel.prepareForTermination()
        #expect(!dockDelegate.applicationShouldHandleReopen(app, hasVisibleWindows: false))
        #expect(await dockDelegate.relaunchIfReopenedWhileQuitting())
        #expect(dockRelaunches == [[]])
        #expect(dockLog.entries.last?.message == "Quit: the new instance could not be opened (test failure)")

        // Çıkıştan önce yeniden açıldı (ana pencere), çıkış sürerken açılmadı: yeni örnek yok.
        let (quietModel, _) = makeModel("quiet")
        var quietWindows = 0
        quietModel.activateApp = {}
        quietModel.registerWindowOpener { quietWindows += 1 }
        var quietRelaunches: [[URL]] = []
        let quietDelegate = makeDelegate(quietModel) { quietRelaunches.append($0) }
        #expect(!quietDelegate.applicationShouldHandleReopen(app, hasVisibleWindows: false) && quietWindows == 1)
        quietModel.hidesInterfaceForQuit = true
        await quietModel.prepareForTermination()
        #expect(!(await quietDelegate.relaunchIfReopenedWhileQuitting()))
        #expect(quietRelaunches.isEmpty)
    }

    /// Gerçek AppKit nesneleriyle (ayrı alt süreçte): Dock'ta görünen bir uygulamanın görünür pencereleri, gizlemeden sonra
    /// görünmez, Dock simgesi kalkar (`.accessory`) ve günlüğe yazılır.
    @Test func hidingRemovesWindowsAndTheDockIcon() async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) {
            DispatchQueue.global().asyncAfter(deadline: .now() + 30) { _exit(97) }
            let code = await MainActor.run { QuitFlowTests.runHide() }
            exit(code)
        }
        NetworkLayoutTests.report(result)
    }

    static func runHide() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        guard let store = try? TestDefaults("DescarcatorQuitHide") else { return 2 }
        let defaults = store.defaults
        defer { store.remove() }
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: support) }
        let log = AppLog(directory: nil)
        let model = AppModel(settings: AppSettings(defaults: defaults, bundle: .main), supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: log)
        let windows = (0..<3).map { index in
            let window = NSWindow(contentRect: NSRect(x: -30_000 + index * 500, y: -30_000, width: 400, height: 300), styleMask: [.titled],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.orderFrontRegardless()
            return window
        }
        guard windows.allSatisfy(\.isVisible), app.activationPolicy() == .regular else { return 3 }
        QuitFlow.hideInterface(model: model)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        guard windows.allSatisfy({ !$0.isVisible }) else {
            FileHandle.standardError.write(Data("visible windows remain\n".utf8))
            return 4
        }
        guard app.activationPolicy() == .accessory, model.hidesInterfaceForQuit else {
            FileHandle.standardError.write(Data("policy \(app.activationPolicy().rawValue)\n".utf8))
            return 5
        }
        guard log.entries.last?.message.hasPrefix("Quit: windows, the menu bar icon and the Dock icon hidden") == true else { return 6 }
        return 0
    }
}

/// Madde 60, gerçek giriş noktasının kurduğu `DescarcatorApplication`, gerçek uygulama temsilcisi ve testin modeliyle (bir
/// etkin indirme, onay açık; ayrı alt süreçte): bir pencereye bağlı sayfa açıkken AppKit `terminate:`'i temsilciye sormadan
/// reddeder (yol kurulmadan denenir: onay sorulmaz, sayfa kalır). Yol kuruluyken Çık menü öğesi (`terminate:` eylemi
/// yanıtlayıcı zincirinden) ve menü çubuğu penceresinin Çık düğmesi (`NSApp.terminate(nil)`) önce olağan onayı sorar: Vazgeç
/// denirse sayfa açık kalır ve hiçbir şey gizlenmez; onaylanınca sayfa kapanır, `applicationShouldTerminate` ikinci kez
/// sormaz ve çıkış adımları (gizleme, motorların durması) yanıta kadar sürer. Basılı tutulan ⌘Q onay sormadan aynı yoldan
/// gider (eskisi gibi). AppKit'e "çıkma" denir (gerçek çıkış yok); alt süreç kendi koduyla (42) biter, AppKit'in kendi çıkışı
/// (0) başarısızlıktır. Dock › Çık, AppleScript ve oturum kapatma da AppKit'in `terminate:`'inden geçer; elle denetimi roadmap 12.
@Suite struct QuitEntryPointTests {
    static let passed: CInt = 42

    @Test(arguments: ["menu", "menuBar", "heldCommandQ"])
    func aQuitWithASheetOpenClosesTheSheetAndContinues(entry: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        // `.failure`: her sıfır dışı kod (AppKit'in kendi çıkışı 0 olur ve eşleşmez); kodun 42 olduğu aşağıda denetlenir.
        let result = await #expect(processExitsWith: .failure, observing: [\.standardErrorContent]) { [entry = entry as String] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 30) { _exit(97) }
            let code = await QuitEntryPointTests.run(entry)
            exit(code)
        }
        let text = result.map { String(decoding: $0.standardErrorContent, as: UTF8.self) } ?? ""
        #expect(result?.exitStatus == .exitCode(Self.passed), "\(entry):\n\(text.split(separator: "\n").suffix(12).joined(separator: "\n"))")
    }

    @MainActor final class Probe {
        var answer: NSApplication.ModalResponse = .alertSecondButtonReturn
        var confirmations: [String] = []
        var sheetEnded = 0
        var replies: [Bool] = []
        var releasedAppKit = false
    }

    @MainActor static func run(_ entry: String) async -> Int32 {
        func fail(_ code: Int32, _ text: String) -> Int32 {
            FileHandle.standardError.write(Data("\(text)\n".utf8))
            return code
        }
        func step(_ text: String) { FileHandle.standardError.write(Data("step: \(text)\n".utf8)) }
        // Alt süreçte NSApp'a ilk erişim: gerçek giriş noktasının sınıfı.
        guard let app = DescarcatorMain.makeApplication() as? DescarcatorApplication else { return fail(2, "NSApp is \(type(of: NSApp!))") }
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        guard let store = try? TestDefaults("DescarcatorQuitEntry") else { return 3 }
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        func cleanUp() {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }
        defer { cleanUp() }
        let settings = AppSettings(defaults: store.defaults, bundle: .main)
        settings.confirmQuit = true
        let log = AppLog(directory: nil)
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: log)
        model.markLaunchedForPreview()
        model.notificationSink = { _ in }
        model.insertRecord(TransferRecord(id: TransferID(engine: .aria2, native: "iniyor"), name: "iniyor.bin", status: .downloading,
                                          direction: .download, source: "http://127.0.0.1:9/iniyor.bin"))
        model.rebuildTransfers()
        guard model.activeCount == 1 else { return fail(4, "active transfers: \(model.activeCount)") }

        let probe = Probe()
        let delegate = AppDelegate()
        delegate.currentModel = { model }
        delegate.currentSettings = { settings }
        delegate.relaunch = { _ in nil }
        delegate.runQuitConfirmation = { alert in
            probe.confirmations.append(alert.messageText)
            return probe.answer
        }
        app.delegate = delegate

        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 400, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.beginSheet(sheet) { _ in probe.sheetEnded += 1 }
        for _ in 0..<50 where window.attachedSheet == nil { try? await Task.sleep(for: .milliseconds(20)) }
        guard window.attachedSheet === sheet else { return fail(5, "the sheet did not attach") }
        step("sheet attached")
        let title = settings.t(.quitConfirmTitle)
        func untouched() -> Bool {
            window.attachedSheet === sheet && probe.sheetEnded == 0 && window.isVisible && !model.isQuitting
        }

        // Yol yokken (eski davranış): AppKit reddeder, temsilciye sormaz (onay yok), sayfa kalır.
        app.terminate(nil)
        try? await Task.sleep(for: .milliseconds(100))
        guard probe.confirmations.isEmpty, untouched() else {
            return fail(6, "AppKit no longer refuses terminate: with a sheet (asked \(probe.confirmations.count))")
        }
        step("AppKit refused without the route")

        delegate.routeTerminate(of: app)
        func trigger() {
            switch entry {
            case "menu":
                let item = NSMenuItem(title: title, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
                _ = app.sendAction(#selector(NSApplication.terminate(_:)), to: nil, from: item)
            case "menuBar":
                app.terminate(nil)
            default:
                delegate.requestQuit(confirmedByHold: true)
            }
        }
        let asks = entry == "heldCommandQ" ? 0 : 1
        if asks > 0 {
            // Onayda Vazgeç: sayfa açık kalır, hiçbir şey gizlenmez.
            trigger()
            try? await Task.sleep(for: .milliseconds(100))
            guard probe.confirmations == [title], untouched(), log.entries.contains(where: { $0.message == "Quit cancelled in the confirmation" }) else {
                return fail(7, "cancel: confirmations \(probe.confirmations), sheet ended \(probe.sheetEnded), quitting \(model.isQuitting)")
            }
            step("cancel kept the sheet")
        }

        // Onaylanır: sayfa kapanır, `applicationShouldTerminate` çıkışı başlatır (`.terminateLater`). AppKit yanıta kadar kendi
        // döngüsünde kalır; testin işi ana kuyrukta sürdüğü için çıkış görevi orada çalışamaz. Döngüdeki bir zamanlayıcı AppKit'e
        // "çıkma" der (gerçek çıkış olmaz); çıkış adımları sonra çalışır ve yanıtları kaydedilir.
        delegate.replyToTerminate = { probe.replies.append($0) }
        let release = Timer(timeInterval: 0.3, repeats: false) { _ in
            MainActor.assumeIsolated {
                probe.releasedAppKit = true
                NSApp.reply(toApplicationShouldTerminate: false)
            }
        }
        RunLoop.main.add(release, forMode: .common)
        probe.answer = .alertFirstButtonReturn
        step("quit")
        trigger()
        step("terminate returned (AppKit released: \(probe.releasedAppKit))")
        for _ in 0..<250 where probe.replies.isEmpty { try? await Task.sleep(for: .milliseconds(20)) }
        if !probe.releasedAppKit {
            release.invalidate()
            NSApp.reply(toApplicationShouldTerminate: false)
        }
        var problems: [String] = []
        if probe.replies != [true] { problems.append("quit steps replied \(probe.replies)") }
        if probe.confirmations != Array(repeating: title, count: asks * 2) { problems.append("confirmations \(probe.confirmations)") }
        if probe.sheetEnded != 1 || window.attachedSheet != nil { problems.append("sheet ended \(probe.sheetEnded) times") }
        if window.isVisible || !model.hidesInterfaceForQuit || !model.isTerminating { problems.append("the quit steps did not run") }
        let routed = log.entries.filter { $0.message == "Quit requested while a sheet is open; the sheet closes after the confirmation" }.count
        if routed != asks * 2 { problems.append("routed \(routed) times") }
        guard problems.isEmpty else { return fail(8, problems.joined(separator: "\n")) }
        return QuitEntryPointTests.passed
    }
}
