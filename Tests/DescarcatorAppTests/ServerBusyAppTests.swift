// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 532: adres başına bağlantıyı sınırlayan sunucudan aria2 indirmeleri. Uygulama modeli, gerçek aria2 ve yerel
/// `rclone serve`; sınır sunucunun önündeki vekildedir (`CountingProxy`). `AppModelTests` ile aynı sırada çalışır.
extension AppModelTests {
    /// Sunucu aynı adresten iki bağlantı alıyor ve ilk indirme ikisini de kullanıyor: sonradan eklenen ikinci indirmenin
    /// bağlantısı reddedilir (FTP "421 Too many connections", HTTP 503). İndirme hata vermez, duraklatılmış bekler ve
    /// nedenini söyler; ilki bitince kendiliğinden sürer ve biter. Eskiden aria2'nin hatasıyla ("Connection failed.", 503)
    /// kalıyordu (1.37.0'da ölçüldü).
    @Test(arguments: ["http", "ftp"]) func downloadsRefusedByABusyServerWaitForTheOtherDownload(scheme: String) async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        // HTTP 503'ü aria2 `max-tries` kez dener; test beklemesin.
        fixture.settings.aria2MaxTries = 1
        fixture.settings.notifyOnFinish = true
        var notifications: [AppNotification] = []
        model.notificationSink = { notifications.append($0) }
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)

        let served = fixture.root.appendingPathComponent("served", isDirectory: true)
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: true)
        let big = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        let small = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ 3) })
        try big.write(to: served.appendingPathComponent("buyuk.bin"))
        try small.write(to: served.appendingPathComponent("kucuk.bin"))
        // Yavaş sunucu: ilk indirme, ikincisi eklenip reddedilene kadar sürer.
        let port = scheme == "http" ? try await fixture.serve(served, extra: ["--bwlimit", "500k"]).1
            : try await fixture.serveFTP(served, extra: ["--bwlimit", "500k"]).port
        let proxy = try await CountingProxy(
            target: port, limit: 2,
            refusal: scheme == "http" ? "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                : "421 Too many connections (2) from this IP\r\n",
            refusesAfterRequest: scheme == "http")
        defer { proxy.stop() }
        func link(_ name: String) throws -> ClassifiedLink {
            try #require(LinkClassifier.classify("\(scheme)://127.0.0.1:\(proxy.port)/\(name)"))
        }
        func transfer(_ name: String) -> Transfer? { model.transfers.first { $0.engine == .aria2 && $0.name == name } }

        #expect(await model.add([try link("buyuk.bin")], directory: fixture.downloads).isEmpty)
        #expect(await waitUntil(model, timeout: 30) { transfer("buyuk.bin")?.status == .downloading && proxy.peak == 2 })
        #expect(await model.add([try link("kucuk.bin")], directory: fixture.downloads).isEmpty)

        // Reddedilen indirme bekler: hata yok, bildirim yok, satır nedenini söyler.
        #expect(await waitUntil(model, timeout: 30) { transfer("kucuk.bin")?.noteKey == .waitingForServer })
        #expect(transfer("kucuk.bin")?.status == .paused && transfer("kucuk.bin")?.errorMessage == nil)
        #expect(transfer("buyuk.bin")?.status == .downloading, "ilk indirme sürerken eklendi")
        #expect(proxy.refused >= 1)
        #expect(model.transfers.filter { $0.name == "kucuk.bin" }.count == 1)

        // İlki bitince ikincisi kendiliğinden sürer ve biter.
        #expect(await waitUntil(model, timeout: 90) { transfer("buyuk.bin")?.status == .completed && transfer("kucuk.bin")?.status == .completed })
        #expect(transfer("kucuk.bin")?.noteKey == nil)
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("buyuk.bin")) == big)
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("kucuk.bin")) == small)
        #expect(!model.transfers.contains { $0.status == .failed })
        #expect(!notifications.contains { $0.category == NotificationActions.failedCategory })
    }

    /// Sunucuyu uygulamanın başka hiçbir aktarımı kullanmıyorken reddedilen indirme beklemez: her zamanki gibi hata verir
    /// (bekleyeceği bir şey yoktur).
    @Test func aRefusalWithNothingElseOnTheServerStaysAnError() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        fixture.settings.aria2MaxTries = 1
        await model.launch()
        let served = fixture.root.appendingPathComponent("served", isDirectory: true)
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: true)
        try Data("merhaba".utf8).write(to: served.appendingPathComponent("not.txt"))
        let (_, port) = try await fixture.serveFTP(served)
        let proxy = try await CountingProxy(target: port, limit: 0, refusal: "421 Too many connections (0) from this IP\r\n")
        defer { proxy.stop() }
        let link = try #require(LinkClassifier.classify("ftp://127.0.0.1:\(proxy.port)/not.txt"))
        #expect(await model.add([link], directory: fixture.downloads).isEmpty)
        #expect(await waitUntil(model, timeout: 30) { model.transfers.first { $0.name == "not.txt" }?.status == .failed })
        #expect(model.transfers.first { $0.name == "not.txt" }?.noteKey != .waitingForServer)
    }
}
