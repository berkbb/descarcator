// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Gatekeeper değerlendirmeleri kapalıyken uyarı (madde 446): model, motor olmadan. spctl hiç çalışmaz (okuyucu sahtedir);
/// dosyalar gerçek uygulamalarda açılmaz (`openDownloaded` kaydedilir), bildirim gönderilmez.
@Suite @MainActor struct GatekeeperModelTests {
    private final class Seams {
        var opened: [URL] = []
        var reads = 0
        var next = GatekeeperStatus.enabled
    }

    private static func model(_ fixture: QuickLookFixture, status: GatekeeperStatus, language: String = "tr", extra: [Transfer] = [])
        throws -> (AppModel, AppSettings, Seams, () -> Void) {
        let store = try TestDefaults("DescarcatorGatekeeper")
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        // Kendi günlüğü: paralel testlerin kayıtları karışmaz.
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        let seams = Seams()
        model.openDownloaded = { seams.opened.append($0) }
        model.revealInFinder = { _ in }
        model.readGatekeeperStatus = {
            seams.reads += 1
            return status
        }
        model.injectForPreview(fixture.transfers + extra)
        return (model, settings, seams, {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        })
    }

    private static func gatekeeperLines(_ model: AppModel) -> [String] {
        model.appLog.entries.map(\.message).filter { $0.hasPrefix("Gatekeeper: ") }
    }

    /// Not yalnızca değerlendirmeler kapalı okununca görünür (bilinmiyor kapalı sayılmaz); yanıt birkaç dakika saklanır,
    /// günlüğe ilk okumada bir bilgi satırı yazılır (yol yok).
    @Test(arguments: GatekeeperStatus.allCases)
    func theNoteAppearsOnlyWhenAssessmentsAreOff(status: GatekeeperStatus) async throws {
        let fixture = try QuickLookFixture()
        let (model, _, seams, cleanUp) = try Self.model(fixture, status: status)
        defer { cleanUp() }
        #expect(!model.gatekeeperOff && seams.reads == 0)
        let start = Date()
        #expect(await model.refreshGatekeeperStatus(now: start) == status)
        #expect(model.gatekeeperOff == (status == .disabled))
        #expect(await model.refreshGatekeeperStatus(now: start.addingTimeInterval(AppModel.gatekeeperCacheLifetime - 1)) == status)
        #expect(seams.reads == 1)
        #expect(Self.gatekeeperLines(model) == [AppModel.gatekeeperLogLine(status)])
        let entries = model.appLog.entries.filter { $0.message.hasPrefix("Gatekeeper: ") }
        #expect(entries.allSatisfy { $0.level == .info && $0.category == .app && $0.detail == nil })
        // Süre dolunca yeniden okunur; aynı durum günlüğe yeniden yazılmaz.
        await model.refreshGatekeeperStatus(now: start.addingTimeInterval(AppModel.gatekeeperCacheLifetime + 1))
        #expect(seams.reads == 2 && Self.gatekeeperLines(model).count == 1)
        for line in Self.gatekeeperLines(model) { #expect(!line.contains("/")) }
    }

    /// Aynı anda gelen okumalar tek spctl çalıştırmasını bekler; değişen durum günlüğe yazılır.
    @Test func concurrentReadsShareOneRunAndChangesAreLogged() async throws {
        let fixture = try QuickLookFixture()
        let (model, _, seams, cleanUp) = try Self.model(fixture, status: .enabled)
        defer { cleanUp() }
        model.readGatekeeperStatus = {
            seams.reads += 1
            try? await Task.sleep(for: .milliseconds(50))
            return seams.next
        }
        async let first = model.refreshGatekeeperStatus()
        async let second = model.refreshGatekeeperStatus()
        #expect(await [first, second] == [.enabled, .enabled])
        #expect(seams.reads == 1)
        seams.next = .disabled
        await model.refreshGatekeeperStatus(now: Date().addingTimeInterval(AppModel.gatekeeperCacheLifetime + 1))
        #expect(model.gatekeeperOff)
        #expect(Self.gatekeeperLines(model) == [AppModel.gatekeeperLogLine(.enabled), AppModel.gatekeeperLogLine(.disabled)])
    }

    /// Kod çalıştırabilen öğe ("İndirince aç" ve bildirimdeki Aç) hiçbir zaman açılmaz; Gatekeeper kapalıysa kısa bildirim
    /// Ayarlar'daki notun aynısını da söyler. Zararsız tür açma yoluyla hemen açılır ve spctl'i okutmaz.
    @Test(arguments: ["tr", "en", "ro"])
    func riskyOpensWarnWhileHarmlessOnesOpen(language: String) async throws {
        let fixture = try QuickLookFixture()
        let script = fixture.root.appendingPathComponent("Descarcari/kur.command")
        try Data("#!/bin/sh\n".utf8).write(to: script)
        let risky = TransferRecord(id: TransferID(engine: .rclone, native: "0F7E4C1B-2D3A-4B5C-8D9E-1A2B3C4D5E6F"), name: "kur.command",
                                   status: .completed, direction: .download, source: "sftp-acasa:/srv/kur.command",
                                   directory: script.deletingLastPathComponent().path, localPath: script.path, totalBytes: 10,
                                   sawIncomplete: true).transfer
        let report = try #require(fixture.transfers.first { $0.name == "raport.pdf" })
        for status in GatekeeperStatus.allCases {
            let (model, settings, seams, cleanUp) = try Self.model(fixture, status: status, language: language, extra: [risky])
            defer { cleanUp() }
            // Zararsız tür: açılır, spctl okunmaz.
            let document = try #require(fixture.items[report.id])
            let openedDocument = await model.openAfterDownload(document)
            #expect(openedDocument)
            await model.handleNotificationTap(.button(.open, report.id))
            #expect(seams.opened == [fixture.items[report.id], fixture.items[report.id]])
            #expect(seams.reads == 0 && model.toast == nil)

            let expected = status == .disabled
                ? settings.t(.openAfterRiskyGatekeeperOff, "kur.command") : settings.t(.openAfterRisky, "kur.command")
            let openedScript = await model.openAfterDownload(script)
            #expect(!openedScript)
            #expect(model.toast?.message == expected)
            #expect(model.toast?.revealURL == script)
            model.toast = nil
            await model.handleNotificationTap(.button(.open, risky.id))
            #expect(model.toast?.message == expected)
            #expect(model.toast?.revealURL == script.standardizedFileURL)
            #expect(seams.opened.count == 2 && seams.reads == 1)
            // Uyarı Ayarlar'daki notun aynısıdır; sistem ayarını değiştirmeyi önermez.
            #expect(expected.hasSuffix(settings.t(.settingsGatekeeperOff)) == (status == .disabled))
            #expect(settings.t(.settingsGatekeeperOff) != "settingsGatekeeperOff")
        }
    }
}

// MARK: - Düzen

/// Ayarlar › Aktarımlar › İndirme bitince, Gatekeeper notuyla: her dilde Ayarlar penceresinin genişliğinde ve daha darda;
/// Aktarımlar sekmesinin tamamı da (okuyucu sahtedir, spctl çalışmaz). Her dil tek alt süreçte (reflexion episode 45).
@Suite struct GatekeeperLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func theGatekeeperNoteLaysOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.runGatekeeperNote(language: language, widths: [460, 520, 600]) }
            exit(code)
        }
        NetworkLayoutTests.report(result)
    }
}

extension WindowLayoutHarness {
    static func runGatekeeperNote(language: String, widths: [Int]) -> Int32 {
        withLogModel(language: language) { model, settings in
            settings.notifyOnFinish = true
            for width in widths {
                let view = AnyView(Form { FinishActionsSection(settings: settings, gatekeeperOff: true) }.formStyle(.grouped))
                let code = fitsWidth(view, width: width, height: 700, minimumHeight: 200, name: "\(language)-settings-gatekeeper-\(width)")
                if code != 0 { return code }
            }
            model.readGatekeeperStatus = { .disabled }
            model.gatekeeperStatus = .disabled
            let tab = AnyView(TransferSettings().environment(model).environment(settings))
            return fitsWidth(tab, width: 600, height: 900, name: "\(language)-settings-transfers-gatekeeper")
        }
    }
}
