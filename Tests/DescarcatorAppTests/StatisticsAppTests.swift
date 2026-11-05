// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// İstatistikler (madde 25) gerçek motorlarla: aria2 ve rclone'un indirdikleri uygulamanın sayacına girer ve açılışlar
/// arasında `statistics.json`'da kalır; üç motorun kendi bildirdikleri okunur. `AppModelTests` ile aynı sırada çalışır.
extension AppModelTests {
    @Test func statisticsCountAria2AndRcloneAndSurviveARelaunch() async throws {
        let fixture = try await Fixture()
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
        let relaunched = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        relaunched.model.loadStatistics()
        #expect(relaunched.model.appStatistics.total(.aria2) == ByteTotals(downloaded: 1_500_000))
        #expect(relaunched.model.appStatistics.total(.rclone) == ByteTotals(downloaded: 300_000))
        #expect(abs(relaunched.model.appStatistics.since.timeIntervalSince(since)) < 0.001)
        #expect(relaunched.model.sessionStatistics.isEmpty)
        #expect(relaunched.model.sandboxSetup(for: .aria2)?.privateFiles.contains(file) == true)
    }

    /// Madde 62, paketteki transmission-daemon ile: torrentin izleyicisi bağlantıyı kabul edip hiç yanıt vermez (yalnızca
    /// 127.0.0.1). Çıkışta daemon "stopped" duyurusunu bekler, `announceWait`'ten sonra ikinci SIGTERM onu `stats.json`'ı
    /// yazmadan bitirir: oturumun sayıları daemon'da kaybolur, uygulamanın `statistics.json`'unda kalır ve yeniden açılışta
    /// tüm zamanlar toplamına eklenir. İkinci oturumda izleyici kapalıdır, daemon kendisi çıkar ve `stats.json`'ı yazar:
    /// üçüncü açılış o oturumu iki kez saymaz.
    @Test func transmissionStatisticsSurviveAQuitThatEndsTheDaemonBeforeItsOwnWrite() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        try bindAppTransmissionToLoopback(fixture)
        let model = fixture.model
        await model.launch()
        #expect(model.engineStates[.transmission]?.isRunning == true)
        let tracker = try SilentTracker()
        defer { tracker.stop() }
        let seeder = try await LocalSeeder(root: fixture.root)
        defer { Task { await seeder.stop() } }
        let payload = Self.pseudoRandom(count: 600_000, seed: 62)
        let torrent = makeTorrent(name: "sayac.bin", data: payload, announce: tracker.announceURL)
        let hash = try TorrentNameAppTests.hash(of: torrent)
        try await seeder.seed(torrent, files: [("sayac.bin", payload)])
        try seeder.introduce(hash, to: model)
        let torrentFile = fixture.root.appendingPathComponent("sayac.torrent")
        try torrent.write(to: torrentFile)
        #expect(await model.add([try #require(LinkClassifier.classify(torrentFile.path))], directory: fixture.downloads).isEmpty)
        let id = TransferID(engine: .transmission, native: hash)
        #expect(await waitUntil(model, timeout: 60) { model.transfer(id)?.status == .seeding })
        await model.refreshEngineStatistics()
        let first = try #require(model.engineStatistics?.transmission)
        #expect(first.current.downloadedBytes >= Int64(payload.count), "\(first)")
        let statsFile = model.transmission.configDirectory.appendingPathComponent("stats.json")

        await model.prepareForTermination()
        let quit = try #require(model.lastQuitTimings)
        #expect(quit.transmission >= Int(TransmissionService.announceWait * 1_000) - 500, "ikinci SIGTERM bitirdi: \(quit)")
        let atStop = try #require(fixture.model.statisticsStore.load().transmissionAtStop, "çıkışta okundu")
        #expect(atStop.cumulative.downloadedBytes >= first.cumulative.downloadedBytes)
        tracker.stop()

        // Yeniden açılış: daemon'un dosyası bu oturumu içermez (eski hata); uygulama ekler.
        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        let second = reopened.model
        await second.launch()
        let raw = try #require(try await second.transmission.client?.sessionStats())
        let daemonFile = raw.cumulative.downloadedBytes - raw.current.downloadedBytes
        #expect(daemonFile < Int64(payload.count), "daemon bu oturumu yazmadı: \(raw)")
        #expect(second.appStatistics.transmissionAtStop == nil)
        #expect(second.appStatistics.transmissionUnwritten.downloadedBytes >= Int64(payload.count)
                && second.appStatistics.transmissionUnwritten.sessionCount == 1, "\(second.appStatistics.transmissionUnwritten)")
        await second.refreshEngineStatistics()
        let shown = try #require(second.engineStatistics?.transmission)
        #expect(shown.cumulative.downloadedBytes >= atStop.cumulative.downloadedBytes && shown.cumulative.sessionCount == 2, "\(shown)")
        #expect(shown.cumulative.filesAdded >= first.current.filesAdded && first.current.filesAdded >= 1, "\(shown)")

        // İzleyici kapalı: daemon "stopped" duyurusunu beklemez, kendisi çıkar ve `stats.json`'ı yazar.
        await second.prepareForTermination()
        let secondQuit = try #require(second.lastQuitTimings)
        #expect(secondQuit.transmission < Int(TransmissionService.announceWait * 1_000) - 1_000, "\(secondQuit)")
        #expect(FileManager.default.fileExists(atPath: statsFile.path), "daemon yazdı")

        // Üçüncü açılış: yazılan oturum iki kez sayılmaz.
        let third = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await third.cleanUp() }
        await third.model.launch()
        #expect(third.model.appStatistics.transmissionAtStop == nil)
        #expect(third.model.appStatistics.transmissionUnwritten == second.appStatistics.transmissionUnwritten)
        await third.model.refreshEngineStatistics()
        let last = try #require(third.model.engineStatistics?.transmission)
        #expect(last.cumulative.downloadedBytes == shown.cumulative.downloadedBytes, "iki kez sayılmadı: \(last) \(shown)")
        #expect(last.cumulative.filesAdded - last.current.filesAdded == shown.cumulative.filesAdded && last.cumulative.sessionCount == 3, "\(last)")
    }
}
