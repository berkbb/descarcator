// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 505, gerçek rclone ve yerel bir `alias` bağlantısıyla: var olan bir klasöre sürdürülen sunucu klasör indirmesi,
/// sunucudaki okunamayan bir dosya yüzünden birkaç dosya geldikten sonra hatayla biter (`complete()`'e hiç varmaz).
/// Gelen dosyalar karantinaya alınır, önceden duran dosya işaretlenmez, önceki hâl Yeniden Dene için kalır ve kayıt
/// listeden kaldırılınca silinir. Büyük bir dosyayı indirirken durdurulan ikinci indirmenin gelenleri de karantinaya
/// alınır; önceki hâli silinir.
extension AppModelTests {
    @Test func filesReceivedBeforeARunFailsOrIsStoppedAreQuarantined() async throws {
        let fixture = try await Fixture(appLog: AppLog(directory: nil))
        defer { await fixture.cleanUp() }
        let settings = fixture.settings
        settings.language = .en
        // Büyük dosya durdurulana kadar bitmesin (yerelden yerele kopyayı yalnızca indirme sınırı yavaşlatmadı).
        settings.downloadLimitKB = 250
        settings.uploadLimitKB = 250
        let server = fixture.root.appendingPathComponent("server", isDirectory: true)
        try Self.write("mic 1", to: server.appendingPathComponent("album/mic1.txt"))
        try Self.write("mic 2", to: server.appendingPathComponent("album/sub/mic2.txt"))
        let locked = server.appendingPathComponent("album/kilitli.txt")
        try Self.write("okunamaz", to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path) }
        try Self.write("site", to: server.appendingPathComponent("site/a.txt"))
        let big = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 / 3) })
        try big.write(to: server.appendingPathComponent("site/b.bin"))
        try FileManager.default.createDirectory(at: settings.rcloneConfigURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[srv]\ntype = alias\nremote = \(server.path)\n".utf8).write(to: settings.rcloneConfigURL)
        // Çalışmalardan önce klasörlerde duran dosyalar (sunucuda yoklar; hiçbir zaman işaretlenmemeli).
        let album = fixture.downloads.appendingPathComponent("album", isDirectory: true)
        let site = fixture.downloads.appendingPathComponent("site", isDirectory: true)
        try Self.write("önceden", to: album.appendingPathComponent("eski.txt"))
        try Self.write("önceden", to: site.appendingPathComponent("eski.txt"))

        let model = fixture.model
        await model.launch()
        #expect(model.engineStates[.rclone]?.isRunning == true)
        func folderDownload(_ name: String, into folder: URL) -> TransferID {
            let id = TransferID(engine: .rclone, native: UUID().uuidString)
            model.insertRecord(TransferRecord(
                id: id, name: name, status: .queued, direction: .download, source: "srv:\(name)",
                directory: fixture.downloads.path, localPath: folder.path, sawIncomplete: true,
                rclone: RcloneSpec(srcFs: "srv:\(name)", srcRemote: nil, dstFs: folder.path, dstRemote: nil, isDirectory: true, onlyMissing: true)))
            return id
        }
        func stateExists(_ id: TransferID) -> Bool {
            FileManager.default.fileExists(atPath: model.runBeforeStates.url(for: id)?.path ?? "/nonexistent")
        }

        // Hatayla biten indirme: okunabilen dosyalar gelir, okunamayan gelmez; iş başarısız biter.
        let albumID = folderDownload("album", into: album)
        #expect(await waitUntil(model, timeout: 120) { model.records[albumID]?.status == .failed },
                "\(String(describing: model.records[albumID]?.status)) \(model.records[albumID]?.errorMessage ?? "")")
        #expect(!FileManager.default.fileExists(atPath: album.appendingPathComponent("kilitli.txt").path))
        let received = [album.appendingPathComponent("mic1.txt"), album.appendingPathComponent("sub", isDirectory: true),
                        album.appendingPathComponent("sub/mic2.txt")]
        #expect(received.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        #expect(await waitUntil(model, timeout: 30) {
            model.quarantineTasks[albumID] == nil && received.allSatisfy { DownloadQuarantine.value(of: $0) != nil }
        }, "\(received.map { "\($0.lastPathComponent): \(DownloadQuarantine.value(of: $0) ?? "-")" })")
        #expect(DownloadQuarantine.value(of: album.appendingPathComponent("eski.txt")) == nil, "a file present before the run is never marked")
        #expect(DownloadQuarantine.value(of: album) == nil, "the folder was there before: only what the run brought is marked")
        #expect(stateExists(albumID), "kept for Retry: without it the retried run's end would mark the whole folder")

        // Listeden kaldırılınca önceki hâl silinir; önceden duran dosyaya yine dokunulmaz.
        model.clearList(.failed)
        #expect(await waitUntil(model, timeout: 30) { model.records[albumID] == nil && model.quarantineTasks[albumID] == nil && !stateExists(albumID) })
        #expect(DownloadQuarantine.value(of: album.appendingPathComponent("eski.txt")) == nil)
        #expect(Self.text(album.appendingPathComponent("eski.txt")) == "önceden")

        // Durdurulan indirme: küçük dosya geldikten sonra büyük dosya inerken.
        let siteID = folderDownload("site", into: site)
        let early = site.appendingPathComponent("a.txt")
        #expect(await waitUntil(model, timeout: 60) {
            FileManager.default.fileExists(atPath: early.path) && model.transfer(siteID)?.status == .downloading
        }, "\(String(describing: model.records[siteID]?.status))")
        #expect(stateExists(siteID))
        // Sıradaki başka uyarılar (ör. açılıştan kalan) önce kapanır: Durdur'un uyarısı sıranın başında olmalı.
        while model.alert != nil { model.alert = nil }
        model.requestStop([siteID])
        let alert = try #require(model.alert)
        #expect(alert.actionTitle == settings.t(.stopButton), "\(alert.title)")
        let stop = try #require(alert.action)
        model.alert = nil
        stop()
        #expect(model.records[siteID]?.status == .stopped)
        #expect(await waitUntil(model, timeout: 60) { model.records[siteID]?.status == .stopped && model.records[siteID]?.rclone?.jobID == nil },
                "\(String(describing: model.records[siteID]?.status)) \(String(describing: model.records[siteID]?.note))")
        #expect(await waitUntil(model, timeout: 30) {
            model.quarantineTasks[siteID] == nil && DownloadQuarantine.value(of: early) != nil && !stateExists(siteID)
        }, "\(DownloadQuarantine.value(of: early) ?? "-") \(stateExists(siteID))")
        #expect((try? Data(contentsOf: site.appendingPathComponent("b.bin"))) != big, "stopped before the big file finished")
        #expect(DownloadQuarantine.value(of: site.appendingPathComponent("eski.txt")) == nil)
        #expect(DownloadQuarantine.value(of: site) == nil)
        #expect(Self.text(site.appendingPathComponent("eski.txt")) == "önceden")
    }
}
