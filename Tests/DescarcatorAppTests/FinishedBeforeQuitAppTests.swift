// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 59, gerçek aria2 ve yerel sunucuyla: aria2 bitmiş indirmeleri oturum dosyasına (`aria2.session`) yazmaz. Son
/// yenilemeden sonra biten indirmenin kaydı hâlâ "iniyor" der; eskiden yeniden açılışta "motorda yok" diye hatalı
/// gösteriliyordu (dosya tamamken). `AppModelTests` ile aynı sırada çalışır.
extension AppModelTests {
    /// İndirme, uygulamanın yenileme döngüsü durdurulduktan sonra aria2'de biter: hiçbir yenileme bitişi görmez.
    /// "İndirince aç" istenir (bitişte bir kez açılmalı). - Returns: Aktarım, verisi ve dosyası.
    static func downloadFinishingUnseen(_ fixture: Fixture, name: String, seed: UInt64) async throws -> (TransferID, Data, URL) {
        let model = fixture.model
        let www = fixture.root.appendingPathComponent("www-\(seed)", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        let payload = pseudoRandom(count: 2_400_000, seed: seed)
        try payload.write(to: www.appendingPathComponent(name))
        // Yavaş sunucu: ilk yenileme indirmeyi yarıda görür, kalanı birkaç saniye sürer.
        let (_, port) = try await fixture.serve(www, extra: ["--bwlimit", "800k"])
        #expect(await model.add([try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/\(name)"))],
                                directory: fixture.downloads).isEmpty)
        let id = try #require(model.transfers.first { $0.name == name }?.id)
        model.records[id]?.openWhenDone = true
        let file = fixture.downloads.appendingPathComponent(name).standardizedFileURL
        #expect(await waitUntil(model, timeout: 30) {
            let record = model.records[id]
            return record?.status == .downloading && (record?.completedBytes ?? 0) > 0 && record?.totalBytes == Int64(payload.count)
                && record?.localPath.map { URL(fileURLWithPath: $0).standardizedFileURL } == file
        })
        await model.stopRefreshLoop()
        let seen = try #require(model.records[id])
        #expect(seen.status == .downloading && seen.completedBytes < Int64(payload.count), "\(seen.status) \(seen.completedBytes)")
        // aria2 indirmeyi bitirir; uygulama bakmaz.
        let client = try #require(await model.aria2.client)
        var complete = false
        let deadline = Date().addingTimeInterval(30)
        while !complete, Date() < deadline {
            complete = ((try? await client.statuses()) ?? []).contains {
                $0["gid"]?.string == id.native && $0["status"]?.string == "complete"
            }
            if !complete { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(complete, "aria2 indirmeyi bitirdi")
        #expect(model.records[id]?.status == .downloading, "hiçbir yenileme bitişi görmedi")
        #expect(try Data(contentsOf: file) == payload)
        #expect(!FileManager.default.fileExists(atPath: file.path + ".aria2"), "aria2 denetim dosyasını sildi")
        #expect(DownloadQuarantine.value(of: file) == nil, "henüz karantinada değil")
        return (id, payload, file)
    }

    /// Madde 152: çıkışta gönderilen bildirim, motorlar durdurulmadan önce Bildirim Merkezi'nin yanıtına dek beklenir; yanıt
    /// vermeyen bir gönderim çıkışı en çok `quitNotificationWait` tutar. Gerçek bildirim gönderilmez (testin gönderimi).
    @Test func quitWaitsForNotificationsToReachNotificationCenter() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        model.settings.notifyOnFinish = true
        final class Delivered { var titles: [String] = [] }
        let delivered = Delivered()
        model.notificationDelivery = { notification in
            try? await Task.sleep(for: .milliseconds(300))
            delivered.titles.append(notification.title)
            return .delivered
        }
        model.notifyPower(title: "bir", body: "")
        #expect(delivered.titles.isEmpty && model.notificationDeliveries.count == 1)
        await model.finishBeforeQuit()
        #expect(delivered.titles == ["bir"] && model.notificationDeliveries.isEmpty)

        model.notificationDelivery = { _ in
            try? await Task.sleep(for: .seconds(30))
            return .delivered
        }
        model.notifyPower(title: "iki", body: "")
        let started = ContinuousClock.now
        await model.finishBeforeQuit()
        let waited = ContinuousClock.now - started
        #expect(waited >= AppModel.quitNotificationWait && waited < .seconds(20) && model.notificationDeliveries.count == 1, "\(waited)")
        model.notificationDeliveries.values.forEach { $0.cancel() }
    }

    private static func finishedNotifications(_ list: [AppNotification], _ settings: AppSettings) -> [AppNotification] {
        list.filter { $0.title == settings.t(.notifyFinishedTitle) }
    }

    /// Olağan çıkış: aria2 durdurulmadan önce durumları bir kez daha okunur ve olağan bitiş yolu çalışır (karantina çıkış
    /// bitmeden, tek bildirim, geçmiş, "İndirince aç" bir kez). Yeniden açılışta hiçbiri yinelenmez.
    @Test func aDownloadFinishedJustBeforeQuittingIsCompletedOnceAtQuit() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        settings.notifyOnFinish = true
        settings.language = .en
        var notifications: [AppNotification] = []
        model.notificationSink = { notifications.append($0) }
        var opened: [URL] = []
        model.openDownloaded = { opened.append($0) }
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)
        let (id, payload, file) = try await Self.downloadFinishingUnseen(fixture, name: "kitap.bin", seed: 591)

        await model.prepareForTermination()
        let atQuit = model.records[id]
        #expect(atQuit?.status == .completed && atQuit?.note == nil,
                "çıkışta: \(String(describing: atQuit?.status)) \(String(describing: atQuit?.note))")
        #expect(atQuit?.completedBytes == Int64(payload.count) && atQuit?.finishedAt != nil)
        #expect(DownloadQuarantine.value(of: file) != nil, "çıkış bitmeden karantinada")
        let finished = Self.finishedNotifications(notifications, settings)
        #expect(finished.count == 1 && finished.first?.body == "kitap.bin" && finished.first?.userInfo == ["transfer": id.description]
                && finished.first?.category == NotificationActions.finishedCategory, "\(notifications)")
        #expect(opened.map(\.standardizedFileURL) == [file], "İndirince aç bir kez")
        #expect(model.transferHistory.filter { $0.transferID == id.description }.map(\.result) == [.completed])

        // Yeniden açılış: kayıt tamamlanmış; bildirim, açma ya da yeni geçmiş kaydı yok.
        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        let second = reopened.model
        reopened.settings.notifyOnFinish = true
        var later: [AppNotification] = []
        second.notificationSink = { later.append($0) }
        var openedLater: [URL] = []
        second.openDownloaded = { openedLater.append($0) }
        await second.launch()
        // Açılışın yenileme döngüsü durur (süren yenilemesi biter); sonraki yenilemeler bütünüyle çalışır.
        await second.stopRefreshLoop()
        for _ in 0..<3 { await second.refresh() }
        let relaunched = second.records[id]
        #expect(relaunched?.status == .completed && relaunched?.note == nil,
                "yeniden açılışta: \(String(describing: relaunched?.status)) \(String(describing: relaunched?.note))")
        #expect(later.isEmpty && openedLater.isEmpty, "\(later) \(openedLater)")
        #expect(second.transferHistory.filter { $0.transferID == id.description }.map(\.result) == [.completed])
        #expect(try Data(contentsOf: file) == payload)
        #expect(DownloadQuarantine.value(of: file) != nil)
    }

    /// Çıkış aria2'ye soramadı: uygulama çöker ya da zorla kapatılırsa aria2 kendiliğinden kapanır (`stop-with-process`,
    /// bitmiş indirme oturumda yok), olağan çıkışta da son okuma ile durdurma arasında bitebilir. Burada aria2 önce durdurulur,
    /// kayıt "iniyor" diye yazılır. Yeniden açılışta dosya tam boyutta ve `.aria2` dosyası yok: olağan bitiş yolu bir kez
    /// çalışır (karantina, bildirim, geçmiş, "İndirince aç").
    @Test func aDownloadFinishedAfterAria2StoppedIsCompletedAtTheNextLaunch() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        settings.notifyOnFinish = true
        settings.language = .en
        var notifications: [AppNotification] = []
        model.notificationSink = { notifications.append($0) }
        var opened: [URL] = []
        model.openDownloaded = { opened.append($0) }
        await model.launch()
        let (id, payload, file) = try await Self.downloadFinishingUnseen(fixture, name: "harita.bin", seed: 592)
        await model.stopEngine(.aria2)
        await model.prepareForTermination()
        #expect(model.records[id]?.status == .downloading, "çıkış aria2'ye soramadı")
        #expect(notifications.isEmpty && opened.isEmpty)

        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        let second = reopened.model
        reopened.settings.notifyOnFinish = true
        reopened.settings.language = .en
        var later: [AppNotification] = []
        second.notificationSink = { later.append($0) }
        var openedLater: [URL] = []
        second.openDownloaded = { openedLater.append($0) }
        await second.launch()
        #expect(await waitUntil(second, timeout: 15) { second.records[id]?.status == .completed })
        let relaunched = second.records[id]
        #expect(relaunched?.status == .completed && relaunched?.note == nil,
                "yeniden açılışta: \(String(describing: relaunched?.status)) \(String(describing: relaunched?.note))")
        #expect(relaunched?.completedBytes == Int64(payload.count) && relaunched?.finishedAt != nil)
        #expect(await waitUntil(second, timeout: 10) { DownloadQuarantine.value(of: file) != nil && !openedLater.isEmpty },
                "karantina, sonra İndirince aç")
        await second.stopRefreshLoop()
        for _ in 0..<3 { await second.refresh() }
        let finished = Self.finishedNotifications(later, reopened.settings)
        #expect(finished.count == 1 && finished.first?.body == "harita.bin" && finished.first?.userInfo == ["transfer": id.description]
                && finished.first?.category == NotificationActions.finishedCategory, "\(later)")
        #expect(openedLater.map(\.standardizedFileURL) == [file], "İndirince aç bir kez")
        #expect(second.transferHistory.filter { $0.transferID == id.description }.map(\.result) == [.completed])
        #expect(try Data(contentsOf: file) == payload)
    }

    /// Bugünkü davranış korunur: oturum dosyası indirmeyi kaybetmişse (aria2 kaydetmeden öldü) yarım dosya `.aria2` denetim
    /// dosyasıyla yerindedir; yeniden açılışta aktarım "motorda yok" hatası olur (bildirim, karantina, geçmiş yok), Yeniden
    /// Dene denetim dosyasıyla kaldığı yerden sürer ve aynı dosyayı bitirir ("ad.1.uzantı" değil).
    @Test func aPartialDownloadLostFromTheSessionStaysFailedAndRetryResumesIt() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let www = fixture.root.appendingPathComponent("www-593", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        let payload = Self.pseudoRandom(count: 2_400_000, seed: 593)
        try payload.write(to: www.appendingPathComponent("yarim.bin"))
        let (_, port) = try await fixture.serve(www, extra: ["--bwlimit", "500k"])
        #expect(await model.add([try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/yarim.bin"))],
                                directory: fixture.downloads).isEmpty)
        let id = try #require(model.transfers.first { $0.name == "yarim.bin" }?.id)
        #expect(await waitUntil(model, timeout: 30) {
            model.records[id]?.status == .downloading && (model.records[id]?.completedBytes ?? 0) > 100_000
        })
        await model.prepareForTermination()
        let file = fixture.downloads.appendingPathComponent("yarim.bin")
        let kept = try Data(contentsOf: file)
        #expect(FileManager.default.fileExists(atPath: file.path + ".aria2"), "aria2 çıkarken denetim dosyasını yazdı")
        // aria2'nin oturum dosyası indirmeyi kaybetti.
        let session = fixture.root.appendingPathComponent("support/aria2/aria2.session")
        #expect(try String(contentsOf: session, encoding: .utf8).contains("yarim.bin"))
        try Data().write(to: session)

        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        let second = reopened.model
        reopened.settings.notifyOnFinish = true
        var later: [AppNotification] = []
        second.notificationSink = { later.append($0) }
        await second.launch()
        #expect(await waitUntil(second, timeout: 15) { second.records[id]?.status == .failed })
        await second.waitForLeftoverChecks()
        #expect(second.records[id]?.note == .missingInEngine && second.transfer(id)?.noteKey == .missingInEngine)
        #expect(later.isEmpty, "\(later)")
        #expect(second.transferHistory.allSatisfy { $0.transferID != id.description })
        #expect(DownloadQuarantine.value(of: file) == nil)
        #expect(try Data(contentsOf: file) == kept && FileManager.default.fileExists(atPath: file.path + ".aria2"))
        #expect(AppModel.rowActions(for: try #require(second.transfer(id))).toggle == .retry)

        // Madde 151: Yeniden Dene önce dosyaya bakar (denetim dosyası yerinde: bitmemiş), sonra bağlantıyı yeniden ekler.
        await second.resumeTransfers([id])
        await second.waitForLeftoverChecks()
        let retried = try #require(second.transfers.first { $0.name == "yarim.bin" })
        #expect(retried.id != id)
        #expect(await waitUntil(second, timeout: 60) { second.transfer(retried.id)?.status == .completed })
        #expect(try Data(contentsOf: file) == payload)
        let names = try FileManager.default.contentsOfDirectory(atPath: fixture.downloads.path).sorted()
        #expect(names == ["yarim.bin"], "kaldığı yerden aynı dosyaya: \(names)")
    }

    /// Madde 151, gerçek aria2 ve yerel sunucuyla: "motorda yok" hatası olmuş kaydın dosyası aslında tam (ör. açılışta diski
    /// takılı değildi). Eskiden Yeniden Dene bağlantıyı yeniden ekliyordu; aria2 denetim dosyası olmayan tam dosyayı bulup
    /// ikinci bir kopya indiriyordu ("tamam.1.bin"). Şimdi Yeniden Dene önce madde 59'un denetimini çalıştırır: tam dosya
    /// olağan yoldan bir kez biter (karantina, bildirim, geçmiş), aria2'ye hiçbir şey eklenmez.
    @Test func retryingADownloadMissingInEngineWithACompleteFileFinishesItWithoutASecondCopy() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        fixture.settings.notifyOnFinish = true
        fixture.settings.language = .en
        var notifications: [AppNotification] = []
        model.notificationSink = { notifications.append($0) }
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)
        let www = fixture.root.appendingPathComponent("www-1511", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        let payload = Self.pseudoRandom(count: 600_000, seed: 1511)
        try payload.write(to: www.appendingPathComponent("tamam.bin"))
        let (_, port) = try await fixture.serve(www)
        let file = fixture.downloads.appendingPathComponent("tamam.bin")
        try payload.write(to: file)
        let id = TransferID(engine: .aria2, native: "00000000000a1511")
        model.records[id] = TransferRecord(
            id: id, name: "tamam.bin", status: .failed, source: "http://127.0.0.1:\(port)/tamam.bin", directory: fixture.downloads.path,
            localPath: file.path, totalBytes: Int64(payload.count), completedBytes: 200_000, addedAt: Date().addingTimeInterval(-300),
            note: .missingInEngine, sawIncomplete: true
        )
        await model.refresh()
        let shown = try #require(model.transfer(id))
        #expect(shown.status == .failed && shown.noteKey == .missingInEngine)
        #expect(AppModel.rowActions(for: shown).toggle == .retry)

        await model.resumeTransfers([id])
        await model.waitForLeftoverChecks()
        #expect(await waitUntil(model, timeout: 15) { model.records[id]?.status == .completed })
        let record = model.records[id]
        #expect(record?.note == nil && record?.completedBytes == Int64(payload.count) && record?.finishedAt != nil,
                "\(String(describing: record?.status)) \(String(describing: record?.note))")
        #expect(await waitUntil(model, timeout: 10) { DownloadQuarantine.value(of: file) != nil }, "karantinada")
        // aria2'ye bir şey eklenmediyse sonraki yenilemelerde de ikinci kopya ya da satır yok.
        for _ in 0..<3 {
            await model.refresh()
            try await Task.sleep(for: .milliseconds(300))
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: fixture.downloads.path).sorted()
        #expect(names == ["tamam.bin"], "ikinci kopya yok: \(names)")
        #expect(model.transfers.filter { $0.name.hasPrefix("tamam") }.map(\.id) == [id])
        #expect(try Data(contentsOf: file) == payload)
        let finished = Self.finishedNotifications(notifications, fixture.settings)
        #expect(finished.count == 1 && finished.first?.userInfo == ["transfer": id.description], "\(notifications)")
        #expect(model.transferHistory.filter { $0.transferID == id.description }.map(\.result) == [.completed])
    }

    /// Madde 153, gerçek rclone ile (yerel `alias` bağlantısı, geçici klasörler ve yapılandırma): sunucu indirmesinin işi,
    /// yenileme döngüsü durdurulduktan sonra biter. Çıkış onu olağan yoldan bitirir (karantina çıkış bitmeden, tek bildirim,
    /// geçmiş); bitmiş iş durdurulup "kesildi" diye kaydedilmez, yeniden açılışta tamamlanmıştır ve hiçbir şey yinelenmez.
    @Test func aServerDownloadFinishedJustBeforeQuittingIsCompletedAtQuit() async throws {
        // Kendi günlüğü: paylaşılan günlükte paralel testlerin "rclone job(s) stopped" satırları olur.
        let fixture = try await Fixture(appLog: AppLog(directory: nil))
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        settings.notifyOnFinish = true
        settings.language = .en
        var notifications: [AppNotification] = []
        model.notificationSink = { notifications.append($0) }
        await model.launch()
        #expect(model.engineStates[.rclone]?.isRunning == true)
        let server = fixture.root.appendingPathComponent("server", isDirectory: true)
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        let payload = Self.pseudoRandom(count: 2_000_000, seed: 1531)
        try payload.write(to: server.appendingPathComponent("rapor.bin"))
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "sunucu", type: "alias", parameters: ["remote": server.path])
        await model.refreshRemotes()
        model.sidebarSelection = .remote("sunucu")
        model.selectRemote("sunucu")
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.entries.count == 1 })
        // Yavaş aktarım: ilk yenilemeler indirmeyi yarıda görür, kalanı birkaç saniye sürer. Sınır rclone'a arka planda, aria2
        // ve Transmission'ın çağrılarından sonra ulaşır: indirme ondan önce başlarsa yerel 2 MB sınırsız, bir yenilemeden kısa
        // sürede biter ve hiçbir yenileme onu "iniyor" görmez (roadmap 74; eskiden sabit 500 ms beklenirdi). rclone 500 KB/sn
        // bildirene kadar beklenir.
        settings.downloadLimitKB = 500
        model.applyEngineSettings()
        let limit: Int64 = 500_000
        let limitDeadline = Date().addingTimeInterval(15)
        while Date() < limitDeadline, (try? await model.rclone.client?.bandwidth().download) != limit {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect((try? await model.rclone.client?.bandwidth().download) == limit, "rclone 500 KB/sn sınırını almadı")
        model.download(try #require(model.mainBrowser.browser?.entries))
        #expect(await waitUntil(model, timeout: 10) { model.transfers.contains { $0.name == "rapor.bin" } })
        let id = try #require(model.transfers.first { $0.name == "rapor.bin" }?.id)
        let file = fixture.downloads.appendingPathComponent("rapor.bin")
        #expect(await waitUntil(model, timeout: 30) {
            model.records[id]?.status == .downloading && (model.records[id]?.completedBytes ?? 0) > 0 && model.records[id]?.rclone?.jobID != nil
        })
        await model.stopRefreshLoop()
        let seen = try #require(model.records[id])
        #expect(seen.status == .downloading && seen.completedBytes < Int64(payload.count), "\(seen.status) \(seen.completedBytes)")
        // rclone işi bitirir; uygulama bakmaz. (İndirme klasörü için kum havuzu rclone'u yeniden başlatmış olabilir: yeni istemci.)
        let job = try #require(seen.rclone?.jobID)
        let jobs = try #require(await model.rclone.client)
        var status = try await jobs.jobStatus(job)
        let deadline = Date().addingTimeInterval(30)
        while !status.finished, Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
            status = try await jobs.jobStatus(job)
        }
        #expect(status.finished && status.success, "rclone işi bitirdi: \(status)")
        #expect(model.records[id]?.status == .downloading, "hiçbir yenileme bitişi görmedi")
        #expect(try Data(contentsOf: file) == payload)
        #expect(DownloadQuarantine.value(of: file) == nil, "henüz karantinada değil")

        await model.prepareForTermination()
        let atQuit = model.records[id]
        #expect(atQuit?.status == .completed && atQuit?.note == nil,
                "çıkışta: \(String(describing: atQuit?.status)) \(String(describing: atQuit?.note))")
        #expect(atQuit?.completedBytes == Int64(payload.count) && atQuit?.finishedAt != nil && atQuit?.rclone?.jobID == nil)
        #expect(DownloadQuarantine.value(of: file) != nil, "çıkış bitmeden karantinada")
        let finished = Self.finishedNotifications(notifications, settings)
        #expect(finished.count == 1 && finished.first?.body == "rapor.bin" && finished.first?.userInfo == ["transfer": id.description],
                "\(notifications)")
        #expect(model.transferHistory.filter { $0.transferID == id.description }.map(\.result) == [.completed])
        #expect(!model.appLog.entries.contains { $0.message.hasPrefix("Quit:") && $0.message.contains("rclone job(s) stopped") },
                "bitmiş iş durdurulmadı")

        // Yeniden açılış: kayıt tamamlanmış ("kesildi" değil, Sürdür yok); bildirim ya da yeni geçmiş kaydı yok.
        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        let second = reopened.model
        reopened.settings.notifyOnFinish = true
        var later: [AppNotification] = []
        second.notificationSink = { later.append($0) }
        await second.launch()
        await second.stopRefreshLoop()
        for _ in 0..<3 { await second.refresh() }
        let relaunched = second.records[id]
        #expect(relaunched?.status == .completed && relaunched?.note == nil && second.transfer(id)?.noteKey == nil,
                "yeniden açılışta: \(String(describing: relaunched?.status)) \(String(describing: relaunched?.note))")
        #expect(later.isEmpty, "\(later)")
        #expect(second.transferHistory.filter { $0.transferID == id.description }.map(\.result) == [.completed])
        #expect(try Data(contentsOf: file) == payload)
    }

    /// Madde 153, gerçek Transmission ile (testin kendi yavaş gönderen daemon'u, izleyicisiz, DHT/PEX/LPD kapalı): torrent,
    /// yenileme döngüsü durdurulduktan sonra biter. Çıkış onu olağan yoldan bitirir (karantina çıkış bitmeden, tek bildirim,
    /// geçmiş); yeniden açılışta hiçbiri yinelenmez.
    @Test func aTorrentFinishedJustBeforeQuittingIsCompletedAtQuit() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        settings.notifyOnFinish = true
        settings.language = .en
        var notifications: [AppNotification] = []
        model.notificationSink = { notifications.append($0) }
        try bindAppTransmissionToLoopback(fixture)
        await model.launch()
        #expect(model.engineStates[.transmission]?.isRunning == true)
        // Yavaş gönderen: ilk yenilemeler torrenti yarıda görür.
        let seeder = try await LocalSeeder(root: fixture.root, uploadLimit: 300_000)
        defer { await seeder.stop() }
        let film = Self.pseudoRandom(count: 1_500_000, seed: 1532)
        let torrent = makeTorrent(name: "dizi.mkv", data: film)
        let hash = try TorrentNameAppTests.hash(of: torrent)
        try await seeder.seed(torrent, files: [("dizi.mkv", film)])
        try seeder.introduce(hash, to: model)
        let torrentFile = fixture.root.appendingPathComponent("dizi.torrent")
        try torrent.write(to: torrentFile)
        #expect(await model.add([try #require(LinkClassifier.classify(torrentFile.path))], directory: fixture.downloads).isEmpty)
        let id = TransferID(engine: .transmission, native: hash)
        #expect(await waitUntil(model, timeout: 60) {
            model.records[id]?.status == .downloading && (model.records[id]?.completedBytes ?? 0) > 0
        })
        await model.stopRefreshLoop()
        let seen = try #require(model.records[id])
        #expect(seen.status == .downloading && seen.completedBytes < Int64(film.count), "\(seen.status) \(seen.completedBytes)")
        // Transmission torrenti bitirir; uygulama bakmaz.
        let client = try #require(await model.transmission.client)
        var complete = false
        let deadline = Date().addingTimeInterval(60)
        while !complete, Date() < deadline {
            complete = ((try? await client.torrents(fields: ["hashString", "status", "leftUntilDone"], hashes: [hash])) ?? []).contains {
                $0["status"]?.int == 6 && $0["leftUntilDone"]?.int64 == 0
            }
            if !complete { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(complete, "Transmission torrenti bitirdi")
        #expect(model.records[id]?.status == .downloading, "hiçbir yenileme bitişi görmedi")
        let file = fixture.downloads.appendingPathComponent("dizi.mkv")
        #expect(try Data(contentsOf: file) == film)
        #expect(DownloadQuarantine.value(of: file) == nil, "henüz karantinada değil")

        await model.prepareForTermination()
        let atQuit = model.records[id]
        #expect(atQuit?.status.isDone == true && atQuit?.finishedAt != nil && atQuit?.quarantined == true,
                "çıkışta: \(String(describing: atQuit?.status))")
        #expect(DownloadQuarantine.value(of: file) != nil, "çıkış bitmeden karantinada")
        let finished = Self.finishedNotifications(notifications, settings)
        #expect(finished.count == 1 && finished.first?.body == "dizi.mkv" && finished.first?.userInfo == ["transfer": id.description],
                "\(notifications)")
        #expect(model.transferHistory.filter { $0.transferID == id.description }.map(\.result) == [.completed])

        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        let second = reopened.model
        reopened.settings.notifyOnFinish = true
        var later: [AppNotification] = []
        second.notificationSink = { later.append($0) }
        await second.launch()
        await second.stopRefreshLoop()
        for _ in 0..<3 { await second.refresh() }
        #expect(second.records[id]?.status.isDone == true, "\(String(describing: second.records[id]?.status))")
        #expect(later.isEmpty, "\(later)")
        #expect(second.transferHistory.filter { $0.transferID == id.description }.map(\.result) == [.completed])
    }
}

/// Madde 180, gerçek rclone ile (yerel `alias` bağlantısı): Sunucudan Mac'e bir eşitleme çalışmasının işi, yenileme döngüsü
/// durdurulduktan sonra biter. Çıkış onu bitmiş sayar (özet, karantina çıkış bitmeden, tek bildirim, geçmiş); iş durdurulup
/// "kesildi" diye kaydedilmez, yeniden açılışta tamamlanmıştır ve hiçbir şey yinelenmez.
extension AppModelTests {
    @Test func aSyncRunFinishedJustBeforeQuittingIsSettledFinishedAtQuit() async throws {
        let fixture = try await Fixture(appLog: AppLog(directory: nil))
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        settings.notifyOnFinish = true
        settings.language = .en
        var notifications: [AppNotification] = []
        model.notificationSink = { notifications.append($0) }
        await model.launch()
        #expect(model.engineStates[.rclone]?.isRunning == true)
        let server = try await Self.localServer(fixture, files: [:])
        let payload = Self.pseudoRandom(count: 2_000_000, seed: 180)
        let site = server.appendingPathComponent("site", isDirectory: true)
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        try payload.write(to: site.appendingPathComponent("arsiv.bin"))
        let local = fixture.root.appendingPathComponent("Yerel", isDirectory: true)
        model.beginSyncPair(remote: "yerel", path: "site")
        model.updateSyncDraft {
            $0.localPath = local.path
            $0.mode = .download
        }
        _ = try #require(await Self.compare(model))
        // Yenileme döngüsü çalışmadan önce durur: çalışmayı başlatan yenileme (`enqueueSyncRun`) işi rclone'a verir ve
        // sonra hiçbir yenileme işin bitişini okumaz (yerel 2 MB, hız sınırı olmadan milisaniyeler sürer; ilk denemede
        // 500 KB/sn sınırı eşitleme işini yavaşlatmadı ve bir yenileme onu bitmiş gördü). Burada yenileme yapılmaz.
        await model.stopRefreshLoop()
        model.saveSyncDraft(runNow: true)
        let startDeadline = Date().addingTimeInterval(30)
        while Date() < startDeadline, Self.syncRun(model)?.rclone?.jobID == nil { try await Task.sleep(for: .milliseconds(20)) }
        let seen = try #require(Self.syncRun(model))
        let id = seen.id
        #expect(seen.status == .downloading, "\(seen.status) \(seen.completedBytes)")
        // rclone çalışmayı bitirir; uygulama bakmaz.
        let job = try #require(seen.rclone?.jobID)
        let client = try #require(await model.rclone.client)
        var status = try await client.jobStatus(job)
        let finishDeadline = Date().addingTimeInterval(30)
        while !status.finished, Date() < finishDeadline {
            try await Task.sleep(for: .milliseconds(100))
            status = try await client.jobStatus(job)
        }
        #expect(status.finished && status.success, "rclone çalışmayı bitirdi: \(status)")
        #expect(model.records[id]?.status == .downloading, "hiçbir yenileme bitişi görmedi")
        let file = local.appendingPathComponent("arsiv.bin")
        #expect(try Data(contentsOf: file) == payload)

        let started = ContinuousClock.now
        await model.prepareForTermination()
        #expect(ContinuousClock.now - started < .seconds(20))
        let atQuit = model.records[id]
        #expect(atQuit?.status == .completed && atQuit?.note == nil && atQuit?.rclone?.jobID == nil,
                "çıkışta: \(String(describing: atQuit?.status)) \(String(describing: atQuit?.note))")
        #expect(atQuit?.syncSummary?.copied == 1 && atQuit?.syncSummary?.remoteBackupsListed == nil, "\(String(describing: atQuit?.syncSummary))")
        #expect(DownloadQuarantine.value(of: file) != nil, "çıkış bitmeden karantinada")
        let synced = notifications.filter { $0.title == settings.t(.notifySyncedTitle) }
        #expect(synced.count == 1 && synced.first?.userInfo == ["transfer": id.description], "\(notifications)")
        #expect(model.transferHistory.filter { $0.transferID == id.description }.map(\.result) == [.completed])
        #expect(!model.appLog.entries.contains { $0.message.hasPrefix("Quit:") && $0.message.contains("rclone job(s) stopped") },
                "bitmiş çalışma durdurulmadı")
        let pairID = try #require(seen.rclone?.sync?.pairID)
        #expect(model.syncPairStore.load().first { $0.id == pairID }?.lastSummary == atQuit?.syncSummary)

        // Yeniden açılış: çalışma tamamlanmış ("kesildi" değil, Sürdür yok); bildirim ya da yeni geçmiş kaydı yok.
        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        let second = reopened.model
        reopened.settings.notifyOnFinish = true
        var later: [AppNotification] = []
        second.notificationSink = { later.append($0) }
        await second.launch()
        await second.stopRefreshLoop()
        for _ in 0..<3 { await second.refresh() }
        let relaunched = second.records[id]
        #expect(relaunched?.status == .completed && relaunched?.note == nil, "yeniden açılışta: \(String(describing: relaunched?.status))")
        #expect(later.isEmpty, "\(later)")
        #expect(second.transferHistory.filter { $0.transferID == id.description }.map(\.result) == [.completed])
    }
}

// MARK: - Motorsuz: kanıtın her biçimi (madde 59)

/// Uygulama modeli motor başlatmadan: aria2 çalışıyor ve kaydı listelemiyor (`merge(live: [:], liveEngines: [.aria2])`).
/// Dosyalar geçici bir klasörde gerçek biçimlidir; bildirimler `notificationSink`'e, açmalar `openDownloaded`'a gider.
@MainActor final class UnlistedDownloadFixture {
    let store: TestDefaults
    let support: URL
    let folder: URL
    let settings: AppSettings
    let model: AppModel
    var notifications: [AppNotification] = []
    var opened: [URL] = []

    init() throws {
        store = try TestDefaults("DescarcatorUnlisted")
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("DescarcatorUnlisted-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("Descarcari"), withIntermediateDirectories: true)
        support = base.resolvingSymlinksInPath()
        folder = support.appendingPathComponent("Descarcari", isDirectory: true)
        settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
        settings.notifyOnFinish = true
        model = AppModel(settings: settings, supportDirectory: support.appendingPathComponent("support", isDirectory: true),
                         keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        model.notificationSink = { [unowned self] in notifications.append($0) }
        model.openDownloaded = { [unowned self] in opened.append($0) }
    }

    func cleanUp() {
        store.remove()
        try? FileManager.default.removeItem(at: support)
    }

    @discardableResult
    func write(_ name: String, _ data: Data, control: Bool = false) throws -> URL {
        let file = folder.appendingPathComponent(name)
        try data.write(to: file)
        if control { try Data([0x41, 0x32]).write(to: Aria2Leftover.controlFile(for: file)) }
        return file
    }

    /// Son yenilemenin gördüğü hâliyle kayıt: iniyor, yolu ve boyutu aria2'nin bildirdiği.
    @discardableResult
    func record(_ gid: String, file: URL, total: Int64?, completed: Int64 = 100_000,
                change: ((inout TransferRecord) -> Void)? = nil) -> TransferID {
        let id = TransferID(engine: .aria2, native: gid)
        var record = TransferRecord(id: id, name: file.lastPathComponent, status: .downloading, source: "https://example.invalid/\(file.lastPathComponent)",
                                    directory: folder.path, localPath: file.path, totalBytes: total, completedBytes: completed,
                                    addedAt: Date().addingTimeInterval(-120), sawIncomplete: true)
        change?(&record)
        model.records[id] = record
        return id
    }

    /// aria2 kaydı listelemeyen bir yenileme; denetimler, karantina ("İndirince aç" dahil) ve arşiv çıkarma biter.
    func refreshWithoutTheRecord() async {
        model.merge(live: [:], liveEngines: [.aria2])
        await model.waitForLeftoverChecks()
        for task in Array(model.quarantineTasks.values) { await task.value }
        await model.waitForAutoExtractions()
    }

    func finished(_ id: TransferID) -> [AppNotification] {
        notifications.filter { $0.title == settings.t(.notifyFinishedTitle) && $0.userInfo == ["transfer": id.description] }
    }

    func failed(_ id: TransferID) -> [AppNotification] {
        notifications.filter { $0.title == settings.t(.notifyFailedTitle) && $0.userInfo == ["transfer": id.description] }
    }
}

@Suite @MainActor struct UnlistedDownloadModelTests {
    static func bytes(_ count: Int, seed: UInt64) -> Data { AppModelTests.pseudoRandom(count: count, seed: seed) }

    /// Tam dosya, denetim dosyası yok: olağan bitiş yolu bir kez (karantina yalnızca bu dosyaya, bildirim, geçmiş,
    /// "İndirince aç"); kendiliğinden yeniden adlandırılan "rapor.1.pdf"in yanındaki başka "rapor.pdf"e dokunulmaz. Sonraki
    /// yenilemeler, kaydın yeniden okunması ve çıkışta yarıda kalan bir denetim hiçbir şeyi yinelemez.
    @Test func aCompleteFileFinishesOnceThroughTheNormalPath() async throws {
        let fixture = try UnlistedDownloadFixture()
        defer { fixture.cleanUp() }
        let model = fixture.model
        let data = Self.bytes(300_000, seed: 5901)
        let other = try fixture.write("rapor.pdf", Self.bytes(300_000, seed: 5902))
        let file = try fixture.write("rapor.1.pdf", data)
        let id = fixture.record("g-finished", file: file, total: 300_000) { $0.openWhenDone = true }

        model.merge(live: [:], liveEngines: [.aria2])
        // Dosya arka planda denetlenir: bu arada "denetleniyor".
        #expect(model.records[id]?.status == .checking && model.transfer(id)?.status == .checking)
        await fixture.refreshWithoutTheRecord()
        let record = try #require(model.records[id])
        #expect(record.status == .completed && record.note == nil && record.completedBytes == 300_000)
        #expect(record.quarantined && record.notified)
        let finishedAt = try #require(record.finishedAt)
        #expect(finishedAt >= record.addedAt && finishedAt <= Date())
        #expect(model.transfer(id)?.status == .completed)
        #expect(DownloadQuarantine.value(of: file) != nil)
        #expect(DownloadQuarantine.value(of: other) == nil, "aynı adlı başka dosyaya dokunulmadı")
        #expect(fixture.finished(id).count == 1 && fixture.finished(id).first?.category == NotificationActions.finishedCategory)
        // "İndirince aç" karantina görevinin sonunda, görev `quarantineTasks`'tan çıktıktan sonra ana aktörde çalışır: tam
        // koşunun yükünde `refreshWithoutTheRecord` görevi listede bulamayıp açılıştan önce dönebildi (2026-10-31).
        let openDeadline = Date().addingTimeInterval(30)
        while fixture.opened.isEmpty, Date() < openDeadline { try await Task.sleep(for: .milliseconds(50)) }
        #expect(fixture.opened.map(\.path) == [file.path])
        #expect(model.transferHistory.filter { $0.transferID == id.description }.map(\.result) == [.completed])
        #expect(model.transferHistory.first { $0.transferID == id.description }?.size == 300_000)
        #expect(model.appLog.entries.contains { $0.message == "aria2 no longer lists an unfinished download: finished (complete file, no control file)" })
        #expect(!model.appLog.entries.contains { $0.message.contains("rapor") || $0.message.contains("/") })

        for _ in 0..<2 { await fixture.refreshWithoutTheRecord() }
        let saved = try JSONDecoder().decode(TransferRecord.self, from: JSONEncoder().encode(try #require(model.records[id])))
        model.records[id] = saved
        await fixture.refreshWithoutTheRecord()
        #expect(model.records[id]?.status == .completed)
        #expect(fixture.finished(id).count == 1 && fixture.opened.count == 1, "bir kez")
        #expect(model.transferHistory.filter { $0.transferID == id.description }.count == 1)
        #expect(try Data(contentsOf: file) == data)

        // Çıkışta yarıda kalan denetim: kayıt "denetleniyor" kalır, sonraki açılış yeniden bakar ve bir kez bitirir.
        let second = try fixture.write("harita.bin", Self.bytes(200_000, seed: 5903))
        let secondID = fixture.record("g-cancelled", file: second, total: 200_000)
        model.merge(live: [:], liveEngines: [.aria2])
        model.cancelLeftoverChecks()
        await Task.yield()
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.records[secondID]?.status == .checking && fixture.finished(secondID).isEmpty)
        let reloaded = try JSONDecoder().decode(TransferRecord.self, from: JSONEncoder().encode(try #require(model.records[secondID])))
        #expect(reloaded.status == .checking)
        model.records[secondID] = reloaded
        await fixture.refreshWithoutTheRecord()
        #expect(model.records[secondID]?.status == .completed && fixture.finished(secondID).count == 1)
    }

    /// Bugünkü davranış: yarım dosya (denetim dosyasıyla), tam boyuta önceden ayrılmış ya da son parçası önce yazılmış yarım
    /// dosya (denetim dosyasıyla), dosyası olmayan, boyutu bilinmeyen, klasör ya da bağlantı olan kayıt "motorda yok" hatası
    /// olur: bildirim, karantina, geçmiş yok, dosyalara dokunulmaz, Yeniden Dene sunulur.
    @Test func anythingShortOfACompleteFileStaysMissingInEngine() async throws {
        let fixture = try UnlistedDownloadFixture()
        defer { fixture.cleanUp() }
        let model = fixture.model
        let full = Self.bytes(300_000, seed: 5904)
        let partial = try fixture.write("yarim.bin", full.prefix(120_000), control: true)
        let preallocated = try fixture.write("ayrilmis.bin", full.prefix(150_000) + Data(count: 150_000), control: true)
        let complete = try fixture.write("boyutsuz.bin", full)
        let directory = fixture.folder.appendingPathComponent("klasor.bin", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let link = fixture.folder.appendingPathComponent("baglanti.bin")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: complete)
        let ids = [
            fixture.record("g-partial", file: partial, total: 300_000),
            fixture.record("g-prealloc", file: preallocated, total: 300_000, completed: 150_000),
            fixture.record("g-missing", file: fixture.folder.appendingPathComponent("silinmis.bin"), total: 300_000),
            fixture.record("g-nosize", file: complete, total: nil, completed: 0),
            fixture.record("g-folder", file: directory, total: 300_000),
            fixture.record("g-link", file: link, total: 300_000),
            // Diski takılı olmayan klasör: dosya bulunamaz, bugünkü gibi.
            fixture.record("g-nodisk", file: URL(fileURLWithPath: "/Volumes/DescFakeNoDisk-\(UUID().uuidString.prefix(6))/x.bin"), total: 300_000),
        ]
        await fixture.refreshWithoutTheRecord()
        for id in ids {
            let record = try #require(model.records[id])
            #expect(record.status == .failed && record.note == .missingInEngine, "\(id): \(record.status) \(String(describing: record.note))")
            #expect(!record.quarantined && !record.notified && record.finishedAt == nil, "\(id)")
            #expect(AppModel.rowActions(for: try #require(model.transfer(id))).toggle == .retry, "\(id)")
        }
        #expect(fixture.notifications.isEmpty && fixture.opened.isEmpty)
        #expect(model.transferHistory.isEmpty)
        for file in [partial, preallocated, complete] { #expect(DownloadQuarantine.value(of: file) == nil) }
        #expect(try Data(contentsOf: partial) == full.prefix(120_000) && FileManager.default.fileExists(atPath: partial.path + ".aria2"))
        #expect(try Data(contentsOf: preallocated).count == 300_000 && FileManager.default.fileExists(atPath: preallocated.path + ".aria2"))
        #expect(model.appLog.entries.contains { $0.message == "aria2 no longer lists an unfinished download: missing in engine (control file present)" })
        // Bir kez karar verilir: hatalı kayda bir daha bakılmaz.
        await fixture.refreshWithoutTheRecord()
        #expect(model.leftoverChecks.isEmpty && ids.allSatisfy { model.records[$0]?.status == .failed })
    }

    /// Madde 67 önce gelir: diski bekleyen kayda (dosyası tam olsa da) bakılmaz; durumu, beklemesi ve notu değişmez.
    @Test func aDownloadWaitingForItsDiskIsLeftAlone() async throws {
        let fixture = try UnlistedDownloadFixture()
        defer { fixture.cleanUp() }
        let model = fixture.model
        let file = try fixture.write("bekleyen.bin", Self.bytes(300_000, seed: 5905))
        let wait = DiskWait(reason: .diskMissing, volume: DiskVolume(mountPath: "/Volumes/DescFakeWait", name: "USB", uuid: "FAKE-59"),
                            needed: 200_000, since: Date().addingTimeInterval(-30), notified: true)
        let id = fixture.record("g-wait", file: file, total: 300_000) { record in
            record.status = .waitingForDisk
            record.diskWait = wait
        }
        let before = try #require(model.records[id])
        await fixture.refreshWithoutTheRecord()
        #expect(model.records[id] == before)
        #expect(model.leftoverChecks.isEmpty)
        #expect(model.transfer(id)?.status == .waitingForDisk && model.transfer(id)?.diskWait == wait)
        #expect(fixture.notifications.isEmpty && DownloadQuarantine.value(of: file) == nil)
    }

    /// Madde 151: açılışta aria2'nin listelemediği indirmenin klasörünün diski takılı değil (sahte bağlama tablosu; diskin
    /// klasörü bu sırada başka yerdedir, yol gerçekten yoktur). Eskiden kayıt "motorda yok" hatası oluyor ve disk gelince
    /// dosyasına bir daha bakılmıyordu. Şimdi kayıt diski bekler (madde 67), disk gelince madde 59'un denetimi çalışır: tam
    /// dosya olağan yoldan bir kez biter (karantina, tek bitiş bildirimi, geçmiş), ikinci kopya yok, hiçbir şey yinelenmez.
    @Test func aDownloadWhoseDiskIsMissingAtLaunchWaitsAndFinishesWhenTheDiskIsBack() async throws {
        let fixture = try UnlistedDownloadFixture()
        defer { fixture.cleanUp() }
        let model = fixture.model
        let probe = FakeDiskProbe()
        model.diskProbe = probe
        let disk = fixture.support.appendingPathComponent("USB151", isDirectory: true)
        let away = fixture.support.appendingPathComponent("USB151-takili-degil", isDirectory: true)
        let folder = disk.appendingPathComponent("Descarcari", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = Self.bytes(300_000, seed: 15101)
        let file = folder.appendingPathComponent("rapor.bin")
        try data.write(to: file)
        let volume = DiskVolume(mountPath: disk.path, name: "USB Fake", uuid: "USB-UUID-151")
        let id = fixture.record("g-nodisk-151", file: file, total: 300_000) { record in
            record.directory = folder.path
            record.volume = volume
        }
        // Açılış: disk takılı değil.
        probe.eject(disk.path)
        try FileManager.default.moveItem(at: disk, to: away)
        for _ in 0..<2 {
            model.refreshDiskMounts()
            model.merge(live: [:], liveEngines: [.aria2])
            await model.waitForLeftoverChecks()
            await model.checkDisks(live: [:])
            model.rebuildTransfers(live: [:])
        }
        let waiting = try #require(model.records[id])
        #expect(waiting.status == .waitingForDisk && waiting.diskWait?.reason == .diskMissing && waiting.diskWait?.volume == volume
                && waiting.note == nil, "\(waiting.status) \(String(describing: waiting.note))")
        #expect(model.transfer(id)?.status == .waitingForDisk && model.leftoverChecks.isEmpty)
        #expect(fixture.finished(id).isEmpty && fixture.failed(id).isEmpty)
        #expect(fixture.notifications.map(\.title) == ["Waiting for disk “USB Fake”"])

        // Disk geri geldi.
        try FileManager.default.moveItem(at: away, to: disk)
        probe.attach(disk.path, name: "USB Fake", uuid: "USB-UUID-151")
        model.refreshDiskMounts()
        model.merge(live: [:], liveEngines: [.aria2])
        await model.checkDisks(live: [:])
        await fixture.refreshWithoutTheRecord()
        let record = try #require(model.records[id])
        #expect(record.status == .completed && record.note == nil && record.diskWait == nil && record.completedBytes == 300_000,
                "\(record.status) \(String(describing: record.note))")
        #expect(record.quarantined && record.notified && record.finishedAt != nil)
        #expect(DownloadQuarantine.value(of: file) != nil)
        #expect(fixture.finished(id).count == 1 && fixture.failed(id).isEmpty)
        #expect(model.transferHistory.filter { $0.transferID == id.description }.map(\.result) == [.completed])
        for _ in 0..<2 {
            model.refreshDiskMounts()
            await fixture.refreshWithoutTheRecord()
            await model.checkDisks(live: [:])
        }
        #expect(model.records[id]?.status == .completed && fixture.finished(id).count == 1)
        #expect(model.transferHistory.filter { $0.transferID == id.description }.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["rapor.bin"])
        #expect(try Data(contentsOf: file) == data)
    }

    /// Madde 69: beklenen özeti olan indirme yalnızca dosya okunup özeti uyunca biter ("doğrulandı" satırıyla); uymazsa
    /// özeti uymayan indirme gibi hatalıdır (not, doğrulama satırı, karantina, Yeniden Dene'li hata bildirimi, açılmaz).
    @Test func anExpectedChecksumIsVerifiedBeforeTheDownloadCountsAsFinished() async throws {
        let fixture = try UnlistedDownloadFixture()
        defer { fixture.cleanUp() }
        let model = fixture.model
        let right = Self.bytes(1_500_000, seed: 5906)
        let wrong = Self.bytes(1_500_000, seed: 5907)
        let good = try fixture.write("dogru.iso", right)
        let bad = try fixture.write("yanlis.iso", wrong)
        let goodID = fixture.record("g-good", file: good, total: 1_500_000) { $0.expectedChecksum = AppModelTests.expectedSHA256(right) }
        let badID = fixture.record("g-bad", file: bad, total: 1_500_000) { record in
            record.expectedChecksum = AppModelTests.expectedSHA256(right)
            record.openWhenDone = true
        }
        await fixture.refreshWithoutTheRecord()

        let verified = try #require(model.records[goodID])
        #expect(verified.status == .completed && verified.verification == .expectedChecksumMatched("sha-256"))
        #expect(model.transfer(goodID)?.verification == .expectedChecksumMatched("sha-256"))
        #expect(fixture.finished(goodID).count == 1 && DownloadQuarantine.value(of: good) != nil)
        #expect(model.appLog.entries.contains {
            $0.message == "aria2 no longer lists an unfinished download: finished (complete file, no control file, checksum matches)"
        })

        let mismatched = try #require(model.records[badID])
        #expect(mismatched.status == .failed && mismatched.note == .checksumMismatch)
        #expect(mismatched.verification == .expectedChecksumMismatch("sha-256"))
        #expect(model.transfer(badID)?.noteKey == .checksumMismatch)
        #expect(fixture.failed(badID).count == 1 && fixture.failed(badID).first?.category == NotificationActions.failedCategory)
        #expect(fixture.finished(badID).isEmpty && fixture.opened.isEmpty, "uymayan dosya açılmaz")
        #expect(DownloadQuarantine.value(of: bad) != nil, "uymayan dosya da karantinada")
        #expect(try Data(contentsOf: bad) == wrong)
        #expect(model.transferHistory.first { $0.transferID == badID.description }?.result == .failed)
        // Yeniden Dene, madde 69'daki gibi önce uymayan dosyayı Çöp Sepeti'ne taşır.
        var trashed: [String] = []
        model.moveToTrash = { trashed.append($0.lastPathComponent) }
        #expect(try model.trashChecksumMismatch(try #require(model.transfer(badID)), directory: fixture.folder) == "yanlis.iso")
        #expect(trashed == ["yanlis.iso"])
    }
}
