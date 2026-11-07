// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 111, gerçek aria2 ve 127.0.0.1'deki bir sunucuyla: verisi gelmiş, duraklatılmış bir bağlantı indirmesi "Verileri
/// Taşı…" ile `.aria2` denetim dosyasıyla birlikte başka bir klasöre taşınır, duraklatılmış kalır ve sürdürülünce kaldığı
/// yerden aynı dosyaya tamamlanır. Hedefte aynı adlı bir öğe varsa hiçbir şey taşınmaz.
@Suite(.serialized, .enabled(if: allEnginesAvailable))
@MainActor
struct MoveLinkDataAppTests {
    @Test func aPausedLinkDownloadWithDataMovesWithItsControlFileAndResumes() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)

        let body = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 5 &+ 1) })
        let server = try NamingHTTPServer(files: ["big.bin": body], redirects: [:], dispositions: [:])
        server.heldBytes = ["big.bin": 120_000]
        try await server.start()
        defer { server.stop() }
        let link = try #require(LinkClassifier.classify(server.url("files/big.bin")))
        #expect(await model.add([link], directory: fixture.downloads, labels: ["iş"]).isEmpty, "\(model.alert?.message ?? "-")")
        #expect(await waitUntil(model, timeout: 30) { model.transfers.first { $0.completedBytes > 0 } != nil })
        let id = try #require(model.transfers.first?.id)
        await model.pauseNow([id])
        #expect(await waitUntil(model, timeout: 20) { model.transfer(id)?.status == .paused })
        let paused = try #require(model.transfer(id))
        #expect(!model.canDownloadElsewhere(paused) && model.canMoveData(paused), "veri var: Başka Klasöre İndir değil, Taşı")

        let original = fixture.downloads.appendingPathComponent("big.bin")
        let elsewhere = fixture.root.appendingPathComponent("başka klasör", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let blocker = elsewhere.appendingPathComponent("big.bin.aria2")
        try Data("kullanıcının".utf8).write(to: blocker)
        #expect(await !model.prepareMoveData(id, to: elsewhere))
        #expect(model.alert?.title == fixture.settings.t(.moveDataConflictTitle, "big.bin"))
        #expect(FileManager.default.fileExists(atPath: original.path + ".aria2") && model.records[id] != nil, "hiçbir şey taşınmadı")
        #expect(try Data(contentsOf: blocker) == Data("kullanıcının".utf8))
        model.alert = nil
        try FileManager.default.removeItem(at: blocker)

        let control = try Data(contentsOf: URL(fileURLWithPath: original.path + ".aria2"))
        let partial = try Data(contentsOf: original)
        #expect(await model.prepareMoveData(id, to: elsewhere), "\(model.alert?.message ?? "-")")
        let moved = elsewhere.appendingPathComponent("big.bin")
        #expect(!FileManager.default.fileExists(atPath: original.path) && !FileManager.default.fileExists(atPath: original.path + ".aria2"))
        #expect(FileManager.default.fileExists(atPath: moved.path) && FileManager.default.fileExists(atPath: moved.path + ".aria2"))
        #expect(model.records[id] == nil)
        let record = try #require(model.records.values.first { $0.labels == ["iş"] })
        #expect(record.status == .paused && record.directory == elsewhere.path && record.localPath == moved.path)
        // Yarım veri ve denetim dosyası bayt bayt taşındı (aria2 duraklatılmış yeni indirmede denetim dosyasını sürünce okur).
        #expect(try Data(contentsOf: moved) == partial && Data(contentsOf: URL(fileURLWithPath: moved.path + ".aria2")) == control)
        #expect(record.source == link.text, "\(record.completedBytes) / \(paused.completedBytes)")
        #expect(model.shownToasts.contains(fixture.settings.t(.toastMovedData, "başka klasör")), "\(model.shownToasts)")
        #expect(await waitUntil(model, timeout: 10) { model.transfer(record.id)?.status == .paused }, "duraklatılmış kalır")
        // aria2 duraklatılmış yeniden eklenen indirmeye 0 der: satır sürülene kadar diskteki baytı gösterir (yenilemelerden sonra da).
        await model.refresh()
        await model.refresh()
        let shown = try #require(model.transfer(record.id))
        #expect(shown.completedBytes == Int64(partial.count) && shown.totalBytes == Int64(body.count),
                "\(shown.completedBytes) / \(String(describing: shown.totalBytes))")
        #expect(model.canMoveData(shown), "veri görünür: yeniden taşınabilir")

        server.heldBytes = [:]
        await model.resumeTransfers([record.id])
        #expect(await waitUntil(model, timeout: 30) { model.records[record.id]?.status == .completed },
                "\(String(describing: model.records[record.id]?.status))")
        #expect(try Data(contentsOf: moved) == body, "kaldığı yerden aynı dosyaya tamamlandı")
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: elsewhere.path)) ?? [])
        #expect(names == ["big.bin"], "\(names.sorted())")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: fixture.downloads.path)) ?? []).isEmpty)
        await fixture.shutdown()
    }

    /// Taşınan duraklatılmış indirmenin diskteki baytı yeniden açılışta da gösterilir: aria2 oturumundan gelen indirmeye
    /// sürülene kadar 0 der, uygulama yarım dosyayı açılışta yeniden ölçer (kayıttaki eski değere güvenmez).
    @Test func z601AMovedPausedLinkDownloadShowsItsBytesOnDiskAfterARelaunch() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let body = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) })
        let server = try NamingHTTPServer(files: ["z601.bin": body], redirects: [:], dispositions: [:])
        server.heldBytes = ["z601.bin": 120_000]
        try await server.start()
        defer { server.stop() }
        let link = try #require(LinkClassifier.classify(server.url("files/z601.bin")))
        #expect(await model.add([link], directory: fixture.downloads).isEmpty, "\(model.alert?.message ?? "-")")
        #expect(await waitUntil(model, timeout: 30) { model.transfers.first { $0.completedBytes > 0 } != nil })
        let id = try #require(model.transfers.first?.id)
        await model.pauseNow([id])
        #expect(await waitUntil(model, timeout: 20) { model.transfer(id)?.status == .paused })
        let elsewhere = fixture.root.appendingPathComponent("z601 klasör", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        #expect(await model.prepareMoveData(id, to: elsewhere), "\(model.alert?.message ?? "-")")
        let moved = elsewhere.appendingPathComponent("z601.bin")
        let partial = try Data(contentsOf: moved)
        let movedID = try #require(model.records.values.first { $0.localPath == moved.path }?.id)
        #expect(await waitUntil(model, timeout: 10) { model.transfer(movedID)?.completedBytes == Int64(partial.count) })
        await model.prepareForTermination()
        // Kayıttaki değer eskidir (ör. başka bir sürümün yazdığı): açılış ona değil diske bakar.
        model.records[movedID]?.completedBytes = 7
        model.saveRecords(force: true)

        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        let second = reopened.model
        await second.launch()
        #expect(await waitUntil(second, timeout: 15) { second.transfer(movedID)?.status == .paused })
        await second.refresh()
        await second.refresh()
        let shown = try #require(second.transfer(movedID))
        #expect(shown.completedBytes == Int64(partial.count) && shown.totalBytes == Int64(body.count),
                "\(shown.completedBytes) / \(String(describing: shown.totalBytes))")
        #expect(second.records[movedID]?.completedBytes == Int64(partial.count))
        #expect(second.canMoveData(shown), "veri görünür: yeniden taşınabilir")

        server.heldBytes = [:]
        await second.resumeTransfers([movedID])
        #expect(await waitUntil(second, timeout: 30) { second.records[movedID]?.status == .completed },
                "\(String(describing: second.records[movedID]?.status))")
        #expect(try Data(contentsOf: moved) == body, "kaldığı yerden aynı dosyaya tamamlandı")
        await reopened.shutdown()
    }
}
