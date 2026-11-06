// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 505, gerçek rclone ve yerel bir `alias` bağlantısıyla: var olan bir klasöre sürdürülen sunucu klasör indirmesi
/// ve bir indirme eşitlemesi, birkaç dosya geldikten sonra uygulama kapanınca yarıda kalır. Açılışta sürdüklerinde
/// çıkıştan önce gelen dosyalar hemen (çalışma bitmeden) karantinaya alınır, bitince gelen her dosya karantinalıdır;
/// çalışmadan önce klasörde duran dosyalar işaretlenmez ve kaydedilen önceki hâl silinir.
extension AppModelTests {
    @Test func filesReceivedBeforeAQuitAreQuarantinedWhenTheRunResumes() async throws {
        let fixture = try await Fixture(appLog: AppLog(directory: nil))
        defer { await fixture.cleanUp() }
        let settings = fixture.settings
        settings.language = .en
        settings.resumeInterruptedAtLaunch = true
        // Büyük dosyalar çıkışa kadar bitmesin (iki çalışma bu sınırı paylaşır).
        settings.downloadLimitKB = 250
        settings.uploadLimitKB = 250
        let server = fixture.root.appendingPathComponent("server", isDirectory: true)
        let big = Data((0..<1_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 / 3) })
        try Self.write("mic 1", to: server.appendingPathComponent("album/mic1.txt"))
        try Self.write("mic 2", to: server.appendingPathComponent("album/sub/mic2.txt"))
        try big.write(to: server.appendingPathComponent("album/mare1.bin"))
        try big.write(to: server.appendingPathComponent("album/mare2.bin"))
        try Self.write("site", to: server.appendingPathComponent("site/a.txt"))
        try big.write(to: server.appendingPathComponent("site/b.bin"))
        try FileManager.default.createDirectory(at: settings.rcloneConfigURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[srv]\ntype = alias\nremote = \(server.path)\n".utf8).write(to: settings.rcloneConfigURL)
        // Çalışmalardan önce klasörlerde duran dosyalar (sunucuda yoklar; hiçbir zaman işaretlenmemeli).
        let album = fixture.downloads.appendingPathComponent("album", isDirectory: true)
        let site = fixture.root.appendingPathComponent("Site", isDirectory: true)
        try Self.write("önceden", to: album.appendingPathComponent("eski.txt"))
        try Self.write("önceden", to: site.appendingPathComponent("eski.txt"))
        let pair = SyncPair(localPath: site.path, remote: "srv", remotePath: "site", mode: .download, confirmed: true)
        try FileManager.default.createDirectory(at: fixture.model.supportDirectory, withIntermediateDirectories: true)
        try fixture.model.syncPairStore.save([pair])

        let model = fixture.model
        await model.launch()
        #expect(model.engineStates[.rclone]?.isRunning == true)
        await model.enqueueSyncRun(pair.id)
        let runID = try #require(model.records.values.first { $0.rclone?.sync?.pairID == pair.id }?.id)
        // "Sürdür" seçimiyle var olan klasöre: yalnızca eksik dosyalar gelir (madde 39).
        let downloadID = TransferID(engine: .rclone, native: UUID().uuidString)
        model.insertRecord(TransferRecord(
            id: downloadID, name: "album", status: .queued, direction: .download, source: "srv:album",
            directory: fixture.downloads.path, localPath: album.path, sawIncomplete: true,
            rclone: RcloneSpec(srcFs: "srv:album", srcRemote: nil, dstFs: album.path, dstRemote: nil, isDirectory: true, onlyMissing: true)))
        let early = [album.appendingPathComponent("mic1.txt"), album.appendingPathComponent("sub/mic2.txt"), site.appendingPathComponent("a.txt")]
        #expect(await waitUntil(model, timeout: 60) { early.allSatisfy { FileManager.default.fileExists(atPath: $0.path) } },
                "\(String(describing: model.records[downloadID]?.status)) \(String(describing: model.records[runID]?.status))")
        #expect(model.records[downloadID]?.status == .downloading && model.records[runID]?.status == .downloading)
        #expect(FileManager.default.fileExists(atPath: model.runBeforeStates.url(for: downloadID)?.path ?? "/nonexistent"))
        #expect(FileManager.default.fileExists(atPath: model.runBeforeStates.url(for: runID)?.path ?? "/nonexistent"))

        // Çıkış (işler durur, kayıtlar "kesildi") ve yeniden açılış: ikisi de kendiliğinden sürer.
        await fixture.shutdown()
        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain, appLog: AppLog(directory: nil))
        defer { await reopened.cleanUp() }
        let again = reopened.model
        await again.launch()
        #expect(again.engineStates[.rclone]?.isRunning == true)
        // Çıkıştan önce gelenler sürdürülen kısım bitmeden işaretlenir (kalan 2 MB 250 KB/sn ile birkaç saniye sürer).
        #expect(await waitUntil(again, timeout: 60) { early.allSatisfy { DownloadQuarantine.value(of: $0) != nil } },
                "\(early.map { DownloadQuarantine.value(of: $0) ?? "-" })")
        #expect(again.records[downloadID]?.status != .completed, "quarantined at resume, not only at the end")
        reopened.settings.downloadLimitKB = 0
        reopened.settings.uploadLimitKB = 0
        again.applyEngineSettings()
        #expect(await waitUntil(again, timeout: 90) { [downloadID, runID].allSatisfy { again.records[$0]?.status == .completed } },
                "\(String(describing: again.records[downloadID]?.status)) \(String(describing: again.records[runID]?.status)) \(again.records[downloadID]?.errorMessage ?? "")")
        #expect(try Data(contentsOf: album.appendingPathComponent("mare2.bin")) == big)
        #expect(try Data(contentsOf: site.appendingPathComponent("b.bin")) == big)
        let received = early + [album.appendingPathComponent("mare1.bin"), album.appendingPathComponent("mare2.bin"),
                                album.appendingPathComponent("sub", isDirectory: true), site.appendingPathComponent("b.bin")]
        #expect(await waitUntil(again, timeout: 30) { again.quarantineTasks.isEmpty && received.allSatisfy { DownloadQuarantine.value(of: $0) != nil } },
                "\(received.map { "\($0.lastPathComponent): \(DownloadQuarantine.value(of: $0) ?? "-")" })")
        #expect(DownloadQuarantine.value(of: album.appendingPathComponent("eski.txt")) == nil, "a file present before the run is never marked")
        #expect(DownloadQuarantine.value(of: site.appendingPathComponent("eski.txt")) == nil)
        #expect(Self.text(album.appendingPathComponent("eski.txt")) == "önceden")
        // Biten çalışmaların kaydedilen önceki hâlleri silinir.
        #expect(await waitUntil(again, timeout: 10) {
            [downloadID, runID].allSatisfy { !FileManager.default.fileExists(atPath: again.runBeforeStates.url(for: $0)?.path ?? "/") }
        })
        #expect(again.records[downloadID]?.timeline?.map(\.kind).contains(.resumedAtLaunch) == true)
    }
}
