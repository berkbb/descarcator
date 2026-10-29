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
        let suite = "DescarcatorLastWindow-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults, bundle: .main)
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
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
