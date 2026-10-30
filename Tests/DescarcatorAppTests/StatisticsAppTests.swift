// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// İstatistikler (madde 25) gerçek motorlarla: aria2 ve rclone'un indirdikleri uygulamanın sayacına girer ve açılışlar
/// arasında `statistics.json`'da kalır; üç motorun kendi bildirdikleri okunur. `AppModelTests` ile aynı sırada çalışır.
extension AppModelTests {
    @Test func statisticsCountAria2AndRcloneAndSurviveARelaunch() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        #expect(EngineKind.allCases.allSatisfy { model.engineStates[$0]?.isRunning == true })
        let since = model.appStatistics.since

        // aria2: yerel HTTP sunucusundan bir dosya.
        let www = fixture.root.appendingPathComponent("www", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        try Data(repeating: 3, count: 1_500_000).write(to: www.appendingPathComponent("veri.bin"))
        let (_, port) = try await fixture.serve(www)
        #expect(await model.add([try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/veri.bin"))], directory: fixture.downloads).isEmpty)
        #expect(await waitUntil(model) { model.transfers.contains { $0.engine == .aria2 && $0.status == .completed } })
        await model.refresh()
        #expect(model.sessionStatistics[.aria2] == ByteTotals(downloaded: 1_500_000), "\(model.sessionStatistics)")

        // rclone: yerel bir bağlantıdan indirme.
        let server = fixture.root.appendingPathComponent("server", isDirectory: true)
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 300_000).write(to: server.appendingPathComponent("foto.jpg"))
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "sunucu", type: "alias", parameters: ["remote": server.path])
        await model.refreshRemotes()
        model.sidebarSelection = .remote("sunucu")
        model.selectRemote("sunucu")
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.entries.count == 1 })
        model.download(try #require(model.mainBrowser.browser?.entries))
        #expect(await waitUntil(model) { model.transfers.contains { $0.engine == .rclone && $0.status == .completed } })
        await model.refresh()
        #expect(model.sessionStatistics[.rclone] == ByteTotals(downloaded: 300_000), "\(model.sessionStatistics)")
        #expect(model.appStatistics.total(.aria2).downloaded == 1_500_000 && model.appStatistics.total(.rclone).downloaded == 300_000)

        // Motorların kendi sayıları.
        await model.refreshEngineStatistics()
        let reported = try #require(model.engineStatistics)
        #expect(reported.transmission?.cumulative.sessionCount ?? 0 >= 1)
        #expect(reported.aria2?.numStoppedTotal ?? 0 >= 1)
        #expect(reported.rclone?.bytes ?? 0 >= 300_000 && reported.rclone?.transfers ?? 0 >= 1, "\(String(describing: reported.rclone))")

        // Çıkarken yazılır (0600); yeni açılış aynı toplamlarla ve aynı başlangıç anıyla sürer.
        await fixture.shutdown()
        let file = fixture.root.appendingPathComponent("support/statistics.json")
        #expect((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let relaunched = try Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        relaunched.model.loadStatistics()
        #expect(relaunched.model.appStatistics.total(.aria2) == ByteTotals(downloaded: 1_500_000))
        #expect(relaunched.model.appStatistics.total(.rclone) == ByteTotals(downloaded: 300_000))
        #expect(abs(relaunched.model.appStatistics.since.timeIntervalSince(since)) < 0.001)
        #expect(relaunched.model.sessionStatistics.isEmpty)
        #expect(relaunched.model.sandboxSetup(for: .aria2)?.privateFiles.contains(file) == true)
    }
}
