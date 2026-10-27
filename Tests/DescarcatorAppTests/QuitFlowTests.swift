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
        let suite = "DescarcatorQuitFlow-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults, bundle: .main)
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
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

    /// Gerçek AppKit nesneleriyle (ayrı alt süreçte): Dock'ta görünen bir uygulamanın görünür pencereleri, gizlemeden sonra
    /// görünmez, Dock simgesi kalkar (`.accessory`) ve günlüğe yazılır.
    @Test func hidingRemovesWindowsAndTheDockIcon() async {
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
        let suite = "DescarcatorQuitHide-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return 2 }
        defer { defaults.removePersistentDomain(forName: suite) }
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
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
