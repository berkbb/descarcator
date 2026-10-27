// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import Synchronization
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Birleşik günlüğe gidecek çağrıları tutar (testler gerçek birleşik günlüğe yazmaz).
final class SystemLogCapture: Sendable {
    let calls = Mutex<[String]>([])
    var sink: AppLog.SystemLogSink { { _, category, message, detail in self.calls.withLock { $0.append("\(category.rawValue) \(message) — \(detail ?? "")") } } }
    var text: String { calls.withLock { $0.joined(separator: "\n") } }
}

/// Uygulama Günlüğü penceresi (Arhivar'ın Günlük penceresinden): kayıtlar tabloda görünür, "Hatalar ve Sorunlar" ve
/// arama süzer, pencere açıkken gelen kayıtlar eklenir, Temizle günlüğü boşaltır; penceredeki metin (tablo, ayrıntı,
/// Kopyala) gizli değer içermez. Motor gerekmez.
@Suite(.serialized)
@MainActor
struct AppLogViewTests {
    let suiteName = "DescarcatorAppLogViewTests-\(UUID().uuidString)"
    let directory: URL
    let defaults: UserDefaults
    let settings: AppSettings

    init() throws {
        _ = NSApplication.shared
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
        defaults = try #require(UserDefaults(suiteName: suiteName))
        settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
    }

    private func cleanUp(_ window: NSWindow?) {
        window?.close()
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func render(_ window: NSWindow) async {
        for _ in 0..<5 {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func window(for store: AppLogStore, selection: Set<Int> = []) -> NSWindow {
        let view = AppLogView(store: store, initialSelection: selection).environment(settings)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.setContentSize(NSSize(width: 900, height: 560))
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFrontRegardless()
        return window
    }

    /// Erişilebilirlik ağacındaki bütün metinler (tablo hücreleri, ayrıntı bölmesi, düğme adları).
    private func accessibleText(_ element: Any, depth: Int = 0, into result: inout [String]) {
        guard depth < 40, result.count < 50_000, let element = element as? NSAccessibilityProtocol else { return }
        for value in [element.accessibilityLabel(), element.accessibilityValue() as? String, element.accessibilityTitle()] {
            if let value, !value.isEmpty { result.append(value) }
        }
        for child in element.accessibilityChildren() ?? [] { accessibleText(child, depth: depth + 1, into: &result) }
    }

    @Test func windowListsFiltersAndClears() async throws {
        let log = AppLog(directory: directory)
        log.info(.app, "Descarcator 1.0.0 (1) launching on macOS 26.0.0")
        log.info(.engine, "aria2 1.37.0 started in 180 ms")
        log.warning(.transfer, "Transfer failed: aria2 download", detail: "name: Ekran Resmi.png\nerror: 404")
        log.error(.engine, "transmission failed to start after 20000 ms: the engine did not answer in time", detail: "last lines")
        let store = AppLogStore(log: log)
        let window = window(for: store)
        defer { cleanUp(window) }
        await render(window)
        let content = try #require(window.contentView)
        let tableView = try #require(WindowLayoutHarness.tables(in: content).first)
        #expect(tableView.numberOfRows == 4)

        store.scope = .problems
        await render(window)
        #expect(store.visibleEntries.map(\.level) == [.warning, .error])
        #expect(tableView.numberOfRows == 2)

        // Arama özette ve ayrıntıda, büyük/küçük harf duyarsız.
        store.scope = .all
        store.searchText = "ekran resmi"
        await render(window)
        #expect(store.visibleEntries.map(\.category) == [.transfer])
        store.searchText = ""

        // Pencere açıkken başka bir iş parçacığından gelen kayıt tabloya eklenir.
        await Task.detached { log.error(.transfer, "Transfer failed: rclone upload") }.value
        for _ in 0..<20 where store.entries.count < 5 { await render(window) }
        #expect(store.entries.count == 5)
        #expect(tableView.numberOfRows == 5)
        #expect(store.hasFile)

        store.clear()
        await render(window)
        #expect(store.entries.isEmpty)
        #expect(tableView.numberOfRows == 0)
        #expect(!store.hasFile)
    }

    /// Redline 5: gizli değerler günlüğe yazılırken silinir; penceredeki hiçbir metin (tablo, seçili kayıtların ayrıntısı,
    /// Kopyala'nın metni) onları içermez.
    @Test func windowTextNeverShowsPlantedSecrets() async throws {
        let log = AppLog(directory: directory)
        let rpcSecret = "Rpc7SecretForTheWindow9"
        log.addSecrets([rpcSecret])
        log.info(.transfer, "Transfer added: aria2 download",
                 detail: "source: https://berk:Pa55w0rd-Planted@files.example.com/a.bin?token=PlantedToken123&X-Amz-Signature=PlantedSig")
        log.error(.engine, "aria2 failed to start: the engine reported an error", detail: "params=[\"token:\(rpcSecret)\"]")
        log.warning(.remote, "Alert shown: errorTitle", detail: #"{"access_token":"ya29.PlantedAccess","refresh_token":"1//PlantedRefresh"}"#)
        let store = AppLogStore(log: log)
        let window = window(for: store, selection: Set(log.entries.map(\.id)))
        defer { cleanUp(window) }
        await render(window)
        var texts: [String] = []
        accessibleText(try #require(window.contentView), into: &texts)
        let shown = texts.joined(separator: "\n") + "\n" + AppLogView.text(for: store.entries, settings: settings)
        #expect(shown.contains("files.example.com"), "ayrıntı bölmesi ve Kopyala metni görünür")
        for secret in ["Pa55w0rd-Planted", "PlantedToken123", "PlantedSig", rpcSecret, "ya29.PlantedAccess", "1//PlantedRefresh"] {
            #expect(!shown.contains(secret), "pencerede: \(secret)")
        }
    }

    /// Uyarılar günlüğe dil tablosundaki anahtarıyla (özet; ad ve yol içermez) ve metniyle (arındırılmış ayrıntı) yazılır;
    /// başlatılamayan motor türüyle yazılır.
    @Test func alertsAndEngineFailuresAreLogged() async throws {
        let log = AppLog(directory: directory)
        let support = directory.appendingPathComponent("support", isDirectory: true)
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: log)
        defer { cleanUp(nil) }
        #expect(model.alertKey(for: settings.t(.quitConfirmTitle)) == "quitConfirmTitle")
        #expect(model.alertKey(for: settings.t(.sandboxFailedTitle, "aria2, rclone")) == "sandboxFailedTitle")
        #expect(model.alertKey(for: "Some text that is not in the table") == nil)

        model.alert = AlertItem(title: settings.t(.errorTitle), message: "https://berk:AlertPass77@example.com/x?token=AlertToken88")
        let alert = try #require(log.entries.last)
        #expect(alert.message == "Alert shown: errorTitle" && alert.level == .error && alert.category == .app)
        #expect(alert.detail?.contains("example.com") == true)
        #expect(alert.detail?.contains("AlertPass77") == false && alert.detail?.contains("AlertToken88") == false)
        let count = log.entries.count
        model.alert = model.alert
        #expect(log.entries.count == count, "aynı uyarı bir kez yazılır")

        settings.setCustomEnginePath("/nonexistent/aria2c", for: .aria2)
        await model.startEngine(.aria2)
        let messages = log.entries.map(\.message)
        #expect(messages.contains { $0.hasPrefix("Starting aria2 (sandbox on, custom engine)") }, "\(messages)")
        #expect(messages.contains { $0.hasPrefix("aria2 failed to start after") && $0.hasSuffix("aria2 was not found") }, "\(messages)")
    }
}

/// Uygulama günlüğü gerçek motorlarla (`AppModelTests` ile aynı sırada): açılış ve süresi, her motorun başlaması ve
/// sürümü, eklenen ve hatalı aktarımlar, uyarılar, çıkış ve motorların durma süreleri; dosya, birleşik günlük çağrısı ve
/// kayıtlar gizli değer içermez (adresteki parola, sorgu anahtarları, motorların bu açılıştaki RPC parolaları).
extension AppModelTests {
    @Test func appLogRecordsLaunchTransfersAndQuitWithoutSecrets() async throws {
        let logs = FileManager.default.temporaryDirectory.appendingPathComponent("DescarcatorAppLog-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: logs) }
        let mirror = SystemLogCapture()
        let log = AppLog(directory: logs, systemLog: mirror.sink)
        let fixture = try Fixture(appLog: log)
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        #expect(EngineKind.allCases.allSatisfy { model.engineStates[$0]?.isRunning == true })
        var messages = log.entries.map(\.message)
        #expect(messages.first?.hasPrefix("Descarcator ") == true && messages.first?.contains("launching on macOS") == true)
        #expect(messages.contains { $0.hasPrefix("aria2 1.37.0 started in") }, "\(messages)")
        #expect(messages.contains { $0.hasPrefix("transmission 4.1.4 started in") }, "\(messages)")
        #expect(messages.contains { $0.hasPrefix("rclone v1.75.2 started in") }, "\(messages)")
        #expect(messages.contains { $0.hasPrefix("Launch finished in") && $0.contains("aria2 1.37.0, transmission 4.1.4, rclone v1.75.2") }, "\(messages)")
        var secrets = await model.aria2.logSecrets + model.transmission.logSecrets + model.rclone.logSecrets
        #expect(secrets.count >= 3)

        let served = fixture.root.appendingPathComponent("served", isDirectory: true)
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: true)
        try Data(repeating: 5, count: 30_000).write(to: served.appendingPathComponent("kitap.bin"))
        let (_, port) = try await fixture.serve(served)
        let planted = ["Pa55w0rd-Planted", "PlantedToken123", "PlantedSig987", "PlantedPasskey99", "AlertPass77"]
        let good = try #require(LinkClassifier.classify("http://berk:Pa55w0rd-Planted@127.0.0.1:\(port)/kitap.bin?token=PlantedToken123&sig=PlantedSig987"))
        let missing = try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/yok.bin?passkey=PlantedPasskey99"))
        _ = await model.add([good, missing], directory: fixture.downloads)
        #expect(await waitUntil(model, timeout: 60) {
            model.transfers.contains { $0.name == "kitap.bin" && $0.status == .completed } && model.transfers.contains { $0.status == .failed }
        })
        model.alert = AlertItem(title: fixture.settings.t(.errorTitle), message: "https://berk:AlertPass77@example.com/")
        secrets += await model.aria2.logSecrets
        await fixture.shutdown()

        let entries = log.entries
        messages = entries.map(\.message)
        #expect(entries.filter { $0.message == "Transfer added: aria2 download" }.count == 2, "\(messages)")
        #expect(entries.contains { $0.message == "Transfer finished: aria2 download" && $0.detail?.contains("kitap.bin") == true }, "\(messages)")
        let failed = try #require(entries.first { $0.message == "Transfer failed: aria2 download" })
        #expect(failed.level == .warning && failed.category == .transfer && failed.detail?.contains("yok.bin") == true)
        #expect(messages.contains("Alert shown: errorTitle"))
        #expect(messages.contains { $0.hasPrefix("Quitting: ") }, "\(messages)")
        #expect(messages.contains { $0.hasPrefix("Quit: aria2 stopped in") && $0.contains("Transmission in") && $0.contains("rclone in") }, "\(messages)")
        #expect(messages.contains { $0.hasPrefix("Ready to quit after") }, "\(messages)")
        let timings = try #require(model.lastQuitTimings)
        #expect(timings.total >= max(timings.aria2, timings.transmission, timings.rclone))
        // Özet hiçbir zaman adres, yol ya da dosya adı içermez.
        for entry in entries {
            #expect(!entry.message.contains("127.0.0.1") && !entry.message.contains("kitap.bin") && !entry.message.contains(fixture.root.path),
                    "\(entry.message)")
        }
        let file = try String(contentsOf: logs.appendingPathComponent(AppLog.fileName), encoding: .utf8)
        let recorded = entries.map { $0.message + "\n" + ($0.detail ?? "") }.joined(separator: "\n")
        for secret in planted + secrets {
            #expect(!file.contains(secret), "dosyada: \(secret)")
            #expect(!mirror.text.contains(secret), "birleşik günlükte: \(secret)")
            #expect(!recorded.contains(secret), "kayıtlarda: \(secret)")
        }
        #expect(mirror.calls.withLock { $0.count } == entries.count)
    }

    /// Başlatılırken iptal edilen motor (2026-10-27: açılışı başlatan görev iptal edildi) günlükte türüyle görünür: boş
    /// bir hata değil, "cancelled".
    @Test func aCancelledEngineStartIsLoggedAsCancelled() async throws {
        let log = AppLog(directory: nil)
        let fixture = try Fixture(appLog: log)
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let start = Task { await model.startEngine(.aria2) }
        start.cancel()
        await start.value
        let messages = log.entries.map(\.message)
        #expect(messages.contains { $0.hasPrefix("aria2 failed to start after") && $0.hasSuffix(": cancelled") }, "\(messages)")
        #expect(model.engineStates[.aria2]?.isRunning != true)
    }
}
