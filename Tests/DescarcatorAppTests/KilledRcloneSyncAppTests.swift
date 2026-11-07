// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 410, gerçek rclone ve sınamanın kendi klasörüyle: iki yönlü çalışma sürerken rclone ölür (motor beklenmedik biçimde
/// kapanır). Kayıt kesilmiş olur, çift rclone'un yarım dosya desenini bundan sonra dışlar ve balon bunu söyler. Sürdürülen
/// çalışma kendiliğinden yeniden çalışmaz (kilidi kalmıştır): karşılaştırma ister. Karşılaştırma, sunucuda kalan
/// `<ad>.<8 onaltılık>.partial`'ı Mac'e getirmeyi planlamaz; kullanıcının `notes.partial`'ı eskisi gibi gelir. Hiçbir şey silinmez.
extension AppModelTests {
    @Test func z410KilledRcloneLeavesServerPartialsOutAndTheTwoWaySyncWaitsForACompare() async throws {
        let fixture = try await Self.shortFixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let server = try await Self.localServer(fixture, files: ["site/a.txt": "sunucu"])
        let site = server.appendingPathComponent("site", isDirectory: true)
        let local = fixture.root.appendingPathComponent("Site", isDirectory: true)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        model.beginSyncPair(remote: "yerel", path: "site")
        model.updateSyncDraft {
            $0.localPath = local.path
            $0.mode = .twoWay
        }
        _ = try #require(await Self.compare(model))
        model.saveSyncDraft(runNow: true)
        let id = try #require(model.syncPairs.first?.id)
        #expect(await waitUntil(model, timeout: 60) { Self.syncRun(model)?.status == .completed }, "\(Self.syncRun(model)?.errorMessage ?? "")")

        // Yavaş bir çalışma sürerken rclone ölür.
        let payload = Data((0..<2_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        try payload.write(to: local.appendingPathComponent("big.bin"))
        // Sunucu yerel bir klasördür (`alias`): rclone yerelden yerele kopyayı yalnızca yükleme ("Tx") sınırıyla her zaman
        // yavaşlatmaz, 2 MB anında biter ve öldürülecek iş kalmazdı (2026-11-07'de görüldü). İki yön de sınırlanır ve
        // `applyEngineSettings` arka planda gönderdiği için sınır çalışmadan önce beklenerek verilir.
        fixture.settings.uploadLimitKB = 100
        fixture.settings.downloadLimitKB = 100
        model.applyEngineSettings()
        try await (await model.rclone.client)?.setBandwidth(download: 100 * 1024, upload: 100 * 1024)
        model.syncNow(id)
        #expect(await waitUntil(model, timeout: 30) { Self.syncRun(model).map { $0.status.isActive && $0.rclone?.jobID != nil } == true })
        let run = try #require(Self.syncRun(model))
        model.engineExited(.rclone, diagnostic: "z410")
        #expect(model.records[run.id]?.status == .paused && model.records[run.id]?.note == .interrupted)
        #expect(model.records[run.id]?.rclone?.sync?.killed == true && model.syncPair(id)?.excludesServerPartials == true)
        #expect(model.shownToasts.contains(fixture.settings.t(.toastServerPartialsExcluded, model.syncRunName(try #require(model.syncPair(id))))),
                "\(model.shownToasts)")
        await model.stopEngine(.rclone)
        fixture.settings.uploadLimitKB = 0
        fixture.settings.downloadLimitKB = 0
        model.applyEngineSettings()
        await model.startEngine(.rclone)
        #expect(model.engineStates[.rclone]?.isRunning == true)

        // Öldürülen rclone'un bıraktığı yarım dosya (ölçülen ad biçimi) ve kullanıcının kendi ".partial" dosyası sunucuda.
        try Data("yarım".utf8).write(to: site.appendingPathComponent("big.bin.57ef4182.partial"))
        try Data("benim".utf8).write(to: site.appendingPathComponent("notes.partial"))
        await model.resumeTransfers([run.id])
        #expect(await waitUntil(model, timeout: 30) { model.records[run.id]?.status == .failed })
        let message = fixture.settings.t(.syncErrorLocked)
        #expect(model.records[run.id]?.errorMessage == message, "\(model.records[run.id]?.errorMessage ?? "")")
        let pair = try #require(model.syncPair(id))
        #expect(pair.lastError == message && pair.needsBaseline && !pair.isReady, "the pair waits for the user's Compare")
        for _ in 0..<2 { await model.refresh() }
        #expect(model.records.values.filter { $0.rclone?.sync != nil }.count == 2, "nothing runs again by itself")

        model.beginEditSyncPair(id)
        let plan = try #require(await Self.compare(model))
        let paths = Set(plan.items.map(\.path))
        #expect(paths.contains("notes.partial") && !paths.contains { $0.hasSuffix(".57ef4182.partial") }, "\(plan.items)")
        #expect(FileManager.default.fileExists(atPath: site.appendingPathComponent("big.bin.57ef4182.partial").path), "nothing is deleted")
        #expect(!FileManager.default.fileExists(atPath: local.appendingPathComponent("big.bin.57ef4182.partial").path))
    }
}
