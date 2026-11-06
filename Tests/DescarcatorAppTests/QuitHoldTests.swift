// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Chrome'daki gibi "çıkmak için ⌘Q'yu basılı tutun": durum makinesi saatle, denetleyici gerçek biçimli `NSEvent`'lerle
/// (tuş basma, bırakma, tekrar, değiştirici tuş değişimi, Latin olmayan klavye düzeni) ve verilen bir saatle denenir.
@Suite @MainActor struct QuitHoldTests {
    // MARK: Durum makinesi

    @Test func holdingForTheFullDurationQuitsOnce() {
        var machine = QuitHoldMachine()
        #expect(machine.keyDown(isRepeat: false, at: 10) == .show)
        #expect(machine.tick(at: 10.5) == .progress(0.5))
        // Tuş tekrarı süreyi baştan başlatmaz.
        #expect(machine.keyDown(isRepeat: true, at: 10.75) == .progress(0.75))
        #expect(machine.tick(at: 11.0) == .quit)
        #expect(machine.phase == .confirmed)
        // Onaydan sonra yeni basışlar ve tikler hiçbir şey yapmaz.
        #expect(machine.tick(at: 11.2) == .none)
        #expect(machine.keyDown(isRepeat: false, at: 11.3) == .none)
        machine.reset()
        #expect(machine.phase == .idle)
    }

    @Test func releasingEarlyCancels() {
        var machine = QuitHoldMachine()
        _ = machine.keyDown(isRepeat: false, at: 0)
        #expect(machine.tick(at: 0.9) == .progress(0.9))
        #expect(machine.keyUp(at: 0.95) == .cancel)
        #expect(machine.tick(at: 2) == .none, "vazgeçildikten sonra süre dolmaz")
        // ⌘ önce bırakılır (Q hâlâ basılı): vazgeçilir; tekrar eden basışlar yeni bir basılı tutma başlatmaz.
        _ = machine.keyDown(isRepeat: false, at: 3)
        #expect(machine.commandReleased(at: 3.2) == .cancel)
        #expect(machine.keyDown(isRepeat: true, at: 3.3) == .none)
        #expect(machine.tick(at: 5) == .none)
        // Uygulama arka plana geçti.
        _ = machine.keyDown(isRepeat: false, at: 6)
        #expect(machine.interrupted() == .cancel)
        #expect(machine.interrupted() == .none && machine.keyUp(at: 7) == .none)
    }

    @Test func aRepeatWithoutAPressStartsNothing() {
        var machine = QuitHoldMachine()
        // Uygulama öne geldiğinde ⌘Q zaten basılıydı: yalnızca tekrarlar gelir.
        #expect(machine.keyDown(isRepeat: true, at: 0) == .none)
        #expect(machine.tick(at: 5) == .none)
        #expect(machine.phase == .idle)
    }

    // MARK: Denetleyici (gerçek biçimli olaylar)

    final class Clock {
        var now: TimeInterval = 100
    }

    private static func key(_ type: NSEvent.EventType, _ characters: String, modifiers: NSEvent.ModifierFlags = .command,
                            keyCode: UInt16 = 12, repeat isRepeat: Bool = false) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: keyCode)!
    }

    private static func flags(_ modifiers: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                         characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55)!
    }

    private func controller(holdToQuit: Bool = true) throws -> (QuitHoldController, Clock, () -> [Bool], () -> Void) {
        let store = try TestDefaults("DescarcatorQuitHold")
        let defaults = store.defaults
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        #expect(settings.holdToQuit, "varsayılan olarak açık")
        settings.holdToQuit = holdToQuit
        let controller = QuitHoldController(settings: settings)
        let clock = Clock()
        var requests: [Bool] = []
        controller.now = { clock.now }
        controller.showsPanel = false
        controller.activeTransfers = { 2 }
        controller.requestQuit = { requests.append($0) }
        controller.hasAttachedSheet = { false }
        controller.canHandle = { true }
        return (controller, clock, { requests }, { store.remove() })
    }

    @Test func holdingCommandQQuitsAfterAboutASecondAndConsumesTheKey() throws {
        let (controller, clock, requests, cleanup) = try controller()
        defer { cleanup() }
        #expect(controller.handle(Self.key(.keyDown, "q")) == nil, "⌘Q menüye gitmez")
        #expect(controller.machine.isHolding && controller.display.activeTransfers == 2 && controller.display.progress == 0)
        clock.now += 0.4
        controller.tick()
        #expect(abs(controller.display.progress - 0.4) < 0.001 && requests().isEmpty)
        clock.now += 0.3
        #expect(controller.handle(Self.key(.keyDown, "q", repeat: true)) == nil)
        #expect(requests().isEmpty)
        clock.now += 0.31
        controller.tick()
        #expect(requests() == [true], "basılı tutmak onay sayılır")
        // Çıkış gerçekleşmedi (ör. yükleme penceresinde Vazgeç): sonraki ⌘Q yeniden basılı tutmayla çalışır.
        controller.quitDidNotHappen()
        #expect(controller.handle(Self.key(.keyDown, "q")) == nil && controller.machine.isHolding)
    }

    @Test func releasingQOrCommandEarlyCancels() throws {
        let (controller, clock, requests, cleanup) = try controller()
        defer { cleanup() }
        _ = controller.handle(Self.key(.keyDown, "q"))
        clock.now += 0.5
        let up = Self.key(.keyUp, "q")
        #expect(controller.handle(up) === up, "bırakma olayı geçer")
        clock.now += 1
        controller.tick()
        #expect(!controller.machine.isHolding && requests().isEmpty)

        _ = controller.handle(Self.key(.keyDown, "q"))
        let released = Self.flags([])
        #expect(controller.handle(released) === released)
        clock.now += 2
        controller.tick()
        #expect(requests().isEmpty)
        // ⌘ yeniden basılır, Q hâlâ basılı (yalnızca tekrarlar gelir): başlamaz ve menüye de gitmez.
        _ = controller.handle(Self.flags(.command))
        #expect(controller.handle(Self.key(.keyDown, "q", repeat: true)) == nil)
        clock.now += 2
        controller.tick()
        #expect(requests().isEmpty && !controller.machine.isHolding)
    }

    @Test func otherShortcutsAndModalPanelsPassThrough() throws {
        let (controller, _, requests, cleanup) = try controller()
        defer { cleanup() }
        for event in [Self.key(.keyDown, "q", modifiers: [.command, .shift]), Self.key(.keyDown, "q", modifiers: [.command, .option]),
                      Self.key(.keyDown, "q", modifiers: []), Self.key(.keyDown, "w", keyCode: 13)] {
            #expect(controller.handle(event) === event)
        }
        // Büyük harf kilidi ⌘Q'yu değiştirmez; Latin olmayan düzende Q tuş koduyla tanınır.
        #expect(QuitHoldController.isCommandQ(Self.key(.keyDown, "Q", modifiers: [.command, .capsLock])))
        #expect(QuitHoldController.isCommandQ(Self.key(.keyDown, "й")))
        #expect(!QuitHoldController.isCommandQ(Self.key(.keyDown, "a", keyCode: 12)), "Q tuşu başka bir Latin harf yazıyorsa (AZERTY) Q değildir")
        // Kalıcı bir panel (NSAlert, açma paneli, çıkış penceresi) açıkken ya da çıkılırken AppKit'e bırakılır.
        controller.canHandle = { false }
        let down = Self.key(.keyDown, "q")
        #expect(controller.handle(down) === down)
        #expect(requests().isEmpty && !controller.machine.isHolding)
    }

    /// Madde 242: Ayarlar › Kısayollar bir kısayol kaydederken ⌘Q kaydediciye bırakılır (basılı tutma göstergesi çıkmaz,
    /// çıkış istenmez; ayar kapalı ve sayfa açıkken de); kayıt bitince ⌘Q yeniden basılı tutmayla çalışır.
    @Test func commandQIsLeftToTheShortcutRecorderWhileItRecords() throws {
        for holdToQuit in [true, false] {
            let (controller, clock, requests, cleanup) = try controller(holdToQuit: holdToQuit)
            defer { cleanup() }
            controller.hasAttachedSheet = { true }
            var recording = true
            controller.isRecordingShortcut = { recording }
            let down = Self.key(.keyDown, "q")
            #expect(controller.handle(down) === down)
            #expect(controller.handle(Self.key(.keyUp, "q")) != nil)
            clock.now += 2
            controller.tick()
            #expect(requests().isEmpty && !controller.machine.isHolding, "\(holdToQuit)")
            recording = false
            #expect(controller.handle(Self.key(.keyDown, "q")) == nil)
            #expect(holdToQuit ? controller.machine.isHolding : requests() == [false])
        }
        // Gerçek kaydedicinin bayrağı varsayılan olarak kapalıdır.
        #expect(!ShortcutRecorder.isActive)
    }

    /// Ayar kapalıyken ⌘Q Çık menü öğesine gider (onay penceresi eskisi gibi); yalnızca bir sayfa açıkken burada işlenir,
    /// çünkü AppKit sayfa açıkken çıkmayı sessizce reddeder.
    @Test func withTheSettingOffCommandQGoesToTheMenuUnlessASheetIsOpen() throws {
        let (controller, clock, requests, cleanup) = try controller(holdToQuit: false)
        defer { cleanup() }
        let down = Self.key(.keyDown, "q")
        #expect(controller.handle(down) === down)
        #expect(requests().isEmpty)
        controller.hasAttachedSheet = { true }
        #expect(controller.handle(Self.key(.keyDown, "q")) == nil)
        #expect(controller.handle(Self.key(.keyDown, "q", repeat: true)) == nil)
        #expect(requests() == [false], "onay gerekiyorsa sorulur; tekrar yeni istek değildir")
        clock.now += 2
        controller.tick()
        #expect(requests() == [false])
    }

    /// Sayfası (ve sayfasının sayfası) açık bir pencere: sayfalar kapatılır, sonra çıkış reddedilmez.
    @Test func endSheetsClosesNestedSheets() async {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        defer { window.close() }
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        let inner = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.beginSheet(sheet) { _ in }
        sheet.beginSheet(inner) { _ in }
        for _ in 0..<20 where window.attachedSheet == nil || sheet.attachedSheet == nil { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(window.attachedSheet === sheet && sheet.attachedSheet === inner)
        AppDelegate.endSheets(of: window)
        #expect(window.attachedSheet == nil && sheet.attachedSheet == nil)
    }

    @Test func settingIsBackwardCompatible() throws {
        let store = try TestDefaults("DescarcatorQuitHoldSetting")
        let defaults = store.defaults
        defer { store.remove() }
        // Eski sürümün ayarları (anahtar yok): açık.
        defaults.set(false, forKey: "confirmQuit")
        let old = AppSettings(defaults: defaults, bundle: .main)
        #expect(old.holdToQuit && !old.confirmQuit)
        old.holdToQuit = false
        #expect(!AppSettings(defaults: defaults, bundle: .main).holdToQuit)
        old.resetAll()
        #expect(AppSettings(defaults: defaults, bundle: .main).holdToQuit)
    }
}

/// Göstergenin düzeni: sabit genişlikte (380 nk), üç dilde, etkin aktarım satırıyla ve onsuz, çok büyük bir sayıyla;
/// içerik genişliği aşmaz, yüksekliği makul kalır. Her dil ayrı alt süreçte.
@Suite struct QuitHoldLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func hudLaysOutInEveryLanguage(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runQuitHoldHUD(language: language) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }
}

/// Kurulu izleyici gerçek olay kuyruğuyla: uygulamanın kendi kuyruğuna gönderilen ⌘Q olayları (`NSApp.postEvent`) yerel
/// izleyiciden ve gerçek zamanlayıcıdan geçer; basılı tutulan ⌘Q yaklaşık bir saniyede bir kez çıkış ister, erken
/// bırakılan istemez. Ayrı alt süreçte (izleyici ve uygulama durumu test sürecine sızmasın).
@Suite struct QuitHoldEventQueueTests {
    @Test func postedKeyEventsDriveTheInstalledMonitor() async {
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) {
            ChildWatchdog.arm(30)
            let code = await MainActor.run { QuitHoldEventQueueTests.run() }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    @MainActor static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        guard let store = try? TestDefaults("DescarcatorQuitHoldQueue") else { return 2 }
        let defaults = store.defaults
        defer { store.remove() }
        let settings = AppSettings(defaults: defaults, bundle: .main)
        let controller = QuitHoldController(settings: settings)
        controller.showsPanel = false
        controller.canHandle = { true }
        var quits: [(Bool, TimeInterval)] = []
        let started = ProcessInfo.processInfo.systemUptime
        controller.requestQuit = { quits.append(($0, ProcessInfo.processInfo.systemUptime - started)) }
        controller.install()
        func post(_ type: NSEvent.EventType, repeat isRepeat: Bool = false) {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: 0, context: nil, characters: "q", charactersIgnoringModifiers: "q",
                                         isARepeat: isRepeat, keyCode: 12)!
            app.postEvent(event, atStart: false)
        }
        func pump(_ seconds: TimeInterval) {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if let event = app.nextEvent(matching: .any, until: Date().addingTimeInterval(0.01), inMode: .default, dequeue: true) {
                    app.sendEvent(event)
                }
            }
        }
        // Erken bırakılır: çıkılmaz.
        post(.keyDown)
        pump(0.4)
        post(.keyUp)
        pump(1.0)
        guard quits.isEmpty, !controller.machine.isHolding else {
            FileHandle.standardError.write(Data("early release quit: \(quits)\n".utf8))
            return 3
        }
        // Basılı tutulur (tekrarlarla): yaklaşık bir saniyede bir kez.
        let pressed = ProcessInfo.processInfo.systemUptime - started
        post(.keyDown)
        for _ in 0..<12 {
            pump(0.1)
            post(.keyDown, repeat: true)
        }
        pump(0.3)
        guard quits.count == 1, quits[0].0, quits[0].1 - pressed >= 0.95, quits[0].1 - pressed < 1.6 else {
            FileHandle.standardError.write(Data("hold: \(quits) pressed at \(pressed)\n".utf8))
            return 4
        }
        return 0
    }
}

extension WindowLayoutHarness {
    static func runQuitHoldHUD(language: String) -> Int32 {
        withLogModel(language: language) { _, settings in
            for (name, active, progress) in [("idle", 0, 0.0), ("active", 2, 0.4), ("many", 123_456_789, 0.99)] {
                let display = QuitHoldDisplay()
                display.activeTransfers = active
                display.progress = progress
                let host = NSHostingView(rootView: QuitHoldHUD(display: display, settings: settings))
                let size = host.fittingSize
                let window = OffscreenWindow(contentRect: NSRect(origin: NSPoint(x: -30_000, y: -30_000), size: size),
                                             styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                window.orderFrontRegardless()
                settle(window)
                snapshot(window, name: "\(language)-quithold-\(name)")
                window.close()
                let maximum: CGFloat = active > 0 ? 330 : 220
                guard abs(size.width - QuitHoldHUD.width) <= 1, size.height >= 110, size.height <= maximum else {
                    FileHandle.standardError.write(Data("\(name): \(Int(size.width))x\(Int(size.height))\n".utf8))
                    return 6
                }
                let title = settings.t(.quitHoldTitle)
                guard title.contains("⌘Q") else { return 7 }
            }
            return 0
        }
    }
}
