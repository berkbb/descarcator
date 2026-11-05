// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 73, gerçek aria2 ve Transmission ile madde 67'nin sahte bağlama tablosu: "diskler" sınamanın kendi klasörleridir
/// (`FakeDiskProbe`), gerçek bir diske ya da birime dokunulmaz. Diski bekleyen indirme ve torrent, disk aynı adlı başka bir
/// disk takılıyken "USB 1" olarak geri gelince oraya taşınır ve sürer.
extension AppModelTests {
    /// aria2 indirmesi (yarıda, `.aria2` denetim dosyasıyla) ve gönderen torrent "USB"yi bekler. "USB"de aynı adlı başka bir
    /// disk takılınca beklemeye devam ederler ve ona hiçbir şey yazılmaz; aynı UUID "USB 1"de görülünce indirme yeni klasörde
    /// kaldığı yerden biter (baytlar, ikinci kopya yok), torrent `torrent-set-location` (`move: false`) ve doğrulamayla yeni
    /// klasörde tam veriyle gönderir. Eskiden ikisi de "USB 1"i görmeden beklemeye devam ediyordu.
    @Test func waitingTransfersFollowTheirDiskBackUnderAnotherMountPath() async throws {
        let fixture = try await Fixture(appLog: AppLog(directory: nil))
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let probe = FakeDiskProbe()
        let disk = fixture.root.appendingPathComponent("USB", isDirectory: true)
        let folder = disk.appendingPathComponent("Descarcari", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        probe.attach(disk.path, name: "USB", uuid: "DESC73-UUID")
        model.diskProbe = probe
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true && model.engineStates[.transmission]?.isRunning == true)

        // aria2: yavaş sunucu, indirme yarıda.
        let www = fixture.root.appendingPathComponent("www-73", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        let payload = Self.pseudoRandom(count: 2_400_000, seed: 7301)
        try payload.write(to: www.appendingPathComponent("indir.bin"))
        let (_, port) = try await fixture.serve(www, extra: ["--bwlimit", "400k"])
        #expect(await model.add([try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/indir.bin"))], directory: folder).isEmpty)
        let download = try #require(model.transfers.first { $0.name == "indir.bin" }?.id)
        #expect(await waitUntil(model, timeout: 30) {
            let record = model.records[download]
            return record?.status == .downloading && (record?.completedBytes ?? 0) > 0 && record?.volume?.uuid == "DESC73-UUID"
        })
        // Torrent: verisi diskte, gönderiyor.
        let seedData = Self.pseudoRandom(count: 400_000, seed: 7302)
        try seedData.write(to: folder.appendingPathComponent("film.bin"))
        let torrent = fixture.root.appendingPathComponent("film.torrent")
        try makeTorrent(name: "film.bin", data: seedData).write(to: torrent)
        try await addSeeding(model, torrent, directory: folder)
        let film = try #require(model.transfers.first { $0.name == "film.bin" }?.id)
        #expect(await waitUntil(model, timeout: 30) {
            model.transfer(film)?.status == .seeding && model.records[film]?.volume?.uuid == "DESC73-UUID"
        })

        // Disk çıkarıldı: ikisi de bekler, motorlar durdurur (aria2 dosyalarını kapatır).
        probe.eject(disk.path)
        #expect(await waitUntil(model, timeout: 15) {
            model.records[download]?.status == .waitingForDisk && model.records[film]?.status == .waitingForDisk
        })
        let client = try #require(await model.aria2.client)
        var paused = false
        for _ in 0..<100 where !paused {
            paused = ((try? await client.statuses()) ?? []).contains { $0["gid"]?.string == download.native && $0["status"]?.string == "paused" }
            if !paused { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(paused, "aria2 paused the download")
        let partial = try #require(model.records[download]?.completedBytes)
        #expect(partial > 0 && partial < Int64(payload.count))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("indir.bin.aria2").path))

        // Aynı disk "USB 1" olarak geri gelecek; önce "USB"de aynı adlı başka bir disk takılır.
        let moved = fixture.root.appendingPathComponent("USB 1", isDirectory: true)
        try FileManager.default.moveItem(at: disk, to: moved)
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: true)
        probe.attach(disk.path, name: "USB", uuid: "OTHER-UUID")
        for _ in 0..<3 { await model.refresh() }
        #expect(model.records[download]?.status == .waitingForDisk && model.records[film]?.status == .waitingForDisk,
                "another disk named USB is not used")
        #expect(try FileManager.default.contentsOfDirectory(atPath: disk.path).isEmpty, "nothing is written to the other disk")

        probe.attach(moved.path, name: "USB", uuid: "DESC73-UUID")
        let movedFolder = moved.appendingPathComponent("Descarcari", isDirectory: true)
        #expect(await waitUntil(model, timeout: 60) {
            model.transfers.first { $0.name == "indir.bin" }?.status == .completed && model.transfer(film)?.status == .seeding
        }, "\(model.transfers.map { "\($0.name) \($0.status) \($0.errorMessage ?? "")" })")
        let finished = try #require(model.transfers.first { $0.name == "indir.bin" })
        let record = try #require(model.records[finished.id])
        #expect(DiskVolumes.kernelPath(record.directory ?? "") == DiskVolumes.kernelPath(movedFolder.path))
        #expect(record.volume.map { DiskVolumes.kernelPath($0.mountPath) } == DiskVolumes.kernelPath(moved.path))
        #expect(try Data(contentsOf: movedFolder.appendingPathComponent("indir.bin")) == payload)
        #expect(model.appLog.entries.contains { $0.message.hasPrefix("aria2 no longer lists an unfinished download: added again") },
                "the partial file was checked first and resumed through its control file")
        let seeding = try #require(model.transfer(film))
        #expect(seeding.directory.map { DiskVolumes.kernelPath($0.path) } == DiskVolumes.kernelPath(movedFolder.path))
        #expect(DiskVolumes.kernelPath(model.records[film]?.directory ?? "") == DiskVolumes.kernelPath(movedFolder.path))
        #expect(seeding.completedBytes == Int64(seedData.count) && seeding.errorMessage == nil)
        #expect(try Data(contentsOf: movedFolder.appendingPathComponent("film.bin")) == seedData)
        #expect(try FileManager.default.contentsOfDirectory(atPath: movedFolder.path).sorted() == ["film.bin", "indir.bin"], "no second copy")
        #expect(try FileManager.default.contentsOfDirectory(atPath: disk.path).isEmpty, "nothing is created at the old mount path")
        #expect(model.appLog.entries.filter { $0.message.hasPrefix("Transfer waiting for its disk: the disk is connected under another") }.count == 2)
    }
}
