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

    /// Madde 533: aria2'nin `ftp://` indirmeleri ve rclone aynı FTP sunucusunda tek sayacı paylaşır. Sınırsız bir sunucudan
    /// aynı anda eklenen üç indirmenin ikisi sürer (ikişer bağlantı, aktarımların payı), üçüncüsü hata vermeden bekler ve
    /// yer açılınca kendiliğinden sürer; bu sırada aynı sunucuda Bağlantılar'dan gezinilir (gezinmenin açık bağlantısı da
    /// aynı sayaçtadır: o varken başlayan indirmelerden yalnızca biri sürer; ölçüldü). Sunucu hiçbir an
    /// `ServerConnectionQueue.interactiveLimit`'ten çok denetim bağlantısı görmez. Eskiden üç indirme 24 bağlantı isterdi.
    @Test func ftpDownloadsAndTheBrowserShareOneCounterOnTheSameServer() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let served = fixture.root.appendingPathComponent("served", isDirectory: true)
        try FileManager.default.createDirectory(at: served.appendingPathComponent("klasor", isDirectory: true), withIntermediateDirectories: true)
        let names = ["bir.bin", "iki.bin", "uc.bin"]
        var payloads: [String: Data] = [:]
        for (index, name) in names.enumerated() {
            let data = Data((0..<2_000_000).map { UInt8(truncatingIfNeeded: $0 &* (index + 3) &+ 11) })
            payloads[name] = data
            try data.write(to: served.appendingPathComponent(name))
        }
        let (_, port) = try await fixture.serveFTP(served, extra: ["--bwlimit", "400k"])
        let proxy = try await CountingProxy(target: port)
        defer { proxy.stop() }
        func transfer(_ name: String) -> Transfer? { model.transfers.first { $0.engine == .aria2 && $0.name == name } }
        func count(_ status: TransferStatus) -> Int { names.filter { transfer($0)?.status == status }.count }

        let links = try names.map { try #require(LinkClassifier.classify("ftp://127.0.0.1:\(proxy.port)/\($0)")) }
        #expect(await model.add(links, directory: fixture.downloads).isEmpty)
        // İkisi sürer, üçüncüsü bekler ve nedenini söyler.
        #expect(await waitUntil(model, timeout: 30) {
            count(.downloading) == 2 && names.filter { transfer($0)?.status == .paused && transfer($0)?.noteKey == .waitingForServer }.count == 1
        })
        #expect(await model.rclone.queue.total("127.0.0.1") == 2 * ServerBusy.ftpConnectionsPerDownload)
        // İndirmeler sürerken aynı sunucuya Bağlantılar'dan girilir ve gezinilir: gezinme kendi payından yer bulur, açık
        // bağlantısı sayaçta kaldıkça bekleyen indirme yer açılmasını bekler.
        try await model.saveConnection(ConnectionDraft(name: "ayni", profile: .ftp, values: [.host: "127.0.0.1", .port: String(proxy.port)],
                                                       isAnonymous: true), mode: .new)
        #expect(await Self.browse(model, "ayni", path: "") { model.mainBrowser.browser?.entries.count == 4 })
        #expect(count(.downloading) <= 2 && count(.failed) == 0)

        #expect(await waitUntil(model, timeout: 120) { count(.completed) == 3 })
        for name in names {
            #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent(name)) == payloads[name], "\(name)")
        }
        #expect(!model.transfers.contains { $0.status == .failed })
        #expect(proxy.peak >= 2, "vekil bağlantıları saymalı")
        #expect(proxy.peak <= ServerConnectionQueue.interactiveLimit, "sunucu aynı anda \(proxy.peak) denetim bağlantısı gördü")
    }
}
