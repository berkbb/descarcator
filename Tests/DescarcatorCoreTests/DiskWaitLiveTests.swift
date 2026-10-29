// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 67: gerçek motorlar ve gerçek bir birim (küçük disk görüntüsü, `TestDiskImage`). Görüntü geçici klasörde
/// oluşturulur, benzersiz bir adla `-nobrowse` bağlanır ve her durumda (hata olsa da) çıkarılır; başka hiçbir birime
/// dokunulmaz. Motorların disk hatalarının gerçek biçimleri burada doğrulanır (domain_wiki, madde 67).
extension TorrentLiveTests {
    /// Transmission 4.1.4: indirirken disk zorla çıkarılınca "Couldn't get '<dosya>': Permission denied (13)" (yerel hata 3,
    /// torrent durur: `/Volumes` altında yeni bir klasör oluşturulamaz); disk geri gelince yalnızca başlatmak "No data
    /// found!" der, doğrulayıp başlatmak kaldığı yerden sürer. Gönderirken disk çıkarılıp doğrulanınca "Paused torrent as
    /// no data was found!"; o hâlde başlatılan torrent yeniden indirmeye başlar (hata 0): uygulama diski takılı olmayan
    /// torrenti hiçbir zaman başlatmaz. Disk dolunca "No space left on device".
    @Test(.enabled(if: vendoredEngine(.transmission) != nil))
    func transmissionErrorShapesOnAnEjectedAndAFullDisk() async throws {
        let workspace = try Workspace("disk-torrent")
        let disk = try TestDiskImage(in: workspace.url("images"))
        defer { disk.cleanUp() }
        let payload = pseudoRandomData(count: 6_000_000, seed: 67)
        let torrent = TorrentFixture.make(name: "film.bin", data: payload, pieceLength: 64 << 10)
        let hash = TorrentFixture.infoHash(of: torrent, name: "film.bin", data: payload, pieceLength: 64 << 10)
        try await Self.withSwarm(workspace, leecherWritable: [try #require(disk.mountPoint)]) { seeder, leecher in
            try workspace.write("seeder/downloads/film.bin", payload)
            _ = try await seeder.client.add(metainfo: torrent, directory: seeder.downloads)
            #expect(await eventually { (try? await seeder.client.torrents())?.compactMap(TransmissionMapper.transfer).first?.status == .seeding })
            // Yavaş gönderim: yük altında indirme disk çıkarılmadan bitmesin (2026-10-29: bir kez "seeding" görüldü).
            try await seeder.client.setSession(["speed-limit-up": 150, "speed-limit-up-enabled": true])
            try LocalPeers.introduce(peerPort: seeder.peerPort, hash: hash, configDirectory: leecher.configDirectory)
            let target = try #require(disk.mountPoint).appendingPathComponent("dl", isDirectory: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            _ = try await leecher.client.add(metainfo: torrent, directory: target, paused: false)
            func raw(_ id: String = hash) async throws -> JSONValue { try #require(try await leecher.client.torrents(hashes: [id]).first) }
            func mapped(_ id: String = hash) async throws -> Transfer { try #require(TransmissionMapper.transfer(from: try await raw(id))) }
            #expect(await eventually(timeout: 60) { ((try? await raw())?["leftUntilDone"]?.int64 ?? Int64.max) < 4_000_000 })

            // Kablo çekildi: yerel hata, torrent durur.
            #expect(disk.detach(force: true))
            #expect(await eventually(timeout: 20) { (try? await raw())?["error"]?.int == 3 })
            let ejected = try await raw()
            #expect(ejected["status"]?.int == 0)
            // Transmission hatayı diske yazarken (G/Ç hatası) ya da dosyayı /Volumes altında yeniden açarken (izin) görür;
            // hangisinin önce geldiği zamanlamaya bağlıdır (tam koşularda ikisi de ölçüldü, 2026-10-29). İkisi de yazma hatasıdır.
            let ejectedText = ejected["errorString"]?.string ?? ""
            #expect(["Couldn't get 'film.bin': Permission denied (13)", "Input/output error"].contains(ejectedText), "\(ejectedText)")
            let ejectedTransfer = try await mapped()
            #expect(ejectedTransfer.status == .failed && ejectedTransfer.diskProblem == .writeFailed)

            // Disk geri geldi: yalnızca başlatmak yetmez ("No data found!"), doğrulayıp başlatmak sürer.
            try disk.attach()
            try await leecher.client.start([hash])
            // Yalnızca başlatılınca Transmission veriyi bulamaz ("No data found!"). G/Ç hatasıyla duran torrentte dosya diskte
            // kaldığı için bazen hatasız sürer; ikisinde de doğrulayıp başlatmak kaldığı yerden bitirir.
            let noData = await eventually(timeout: 20) {
                (try? await raw())?["errorString"]?.string?.hasPrefix("No data found! Ensure your drives are connected") == true
            }
            if noData {
                #expect(try await raw()["error"]?.int == 3)
                #expect(try await mapped().diskProblem == .writeFailed)
            } else {
                #expect(ejectedText == "Input/output error", "yalnızca G/Ç hatasından sonra hatasız sürebilir")
            }
            try await seeder.client.setSession(["speed-limit-up-enabled": false])
            try await leecher.client.verify([hash])
            try await leecher.client.start([hash])
            #expect(await eventually(timeout: 60) { (try? await raw())?["leftUntilDone"]?.int64 == 0 })
            #expect(try Data(contentsOf: target.appendingPathComponent("film.bin")) == payload, "kaldığı yerden, bayt bayt aynı")

            // Gönderirken disk çıkarıldı ve doğrulandı.
            #expect(disk.detach(force: true))
            try await leecher.client.verify([hash])
            #expect(await eventually(timeout: 20) { (try? await raw())?["error"]?.int == 3 })
            let seedGone = try await raw()
            #expect(seedGone["errorString"]?.string?.hasPrefix("Paused torrent as no data was found!") == true)
            #expect(try await mapped().diskProblem == .writeFailed)
            // Bu hâlde başlatılan torrent yeniden indirmeye başlar (hata yok): uygulama bunu hiç yapmaz.
            try await leecher.client.stop([hash])
            try await leecher.client.start([hash])
            let redownloads = await eventually(timeout: 10) {
                guard let torrent = try? await raw() else { return false }
                return torrent["status"]?.int == 4 && torrent["error"]?.int == 0
            }
            #expect(redownloads)
            try await leecher.client.stop([hash])
            try disk.attach()

            // Disk doldu.
            let other = pseudoRandomData(count: 6_000_000, seed: 68)
            let otherTorrent = TorrentFixture.make(name: "other.bin", data: other, pieceLength: 64 << 10)
            let otherHash = TorrentFixture.infoHash(of: otherTorrent, name: "other.bin", data: other, pieceLength: 64 << 10)
            try workspace.write("seeder/downloads/other.bin", other)
            _ = try await seeder.client.add(metainfo: otherTorrent, directory: seeder.downloads)
            #expect(await eventually { (try? await seeder.client.torrents(hashes: [otherHash]))?.first?["status"]?.int == 6 })
            try disk.fill(leaving: 2_000_000)
            try LocalPeers.introduce(peerPort: seeder.peerPort, hash: otherHash, configDirectory: leecher.configDirectory)
            _ = try await leecher.client.add(metainfo: otherTorrent, directory: target, paused: false)
            #expect(await eventually(timeout: 40) { (try? await raw(otherHash))?["error"]?.int == 3 })
            #expect(try await raw(otherHash)["errorString"]?.string == "No space left on device")
            #expect(try await mapped(otherHash).diskProblem == .noSpace)
            // Yer açılınca başlatmak sürer (veri yerinde: doğrulama gerekmez).
            disk.emptyFill()
            try await leecher.client.start([otherHash])
            #expect(await eventually(timeout: 60) { (try? await raw(otherHash))?["leftUntilDone"]?.int64 == 0 })
            #expect(try Data(contentsOf: target.appendingPathComponent("other.bin")) == other)
        }
        disk.cleanUp()
        #expect(!TestDiskImage.attachedTestImages().contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }
}

extension LiveEngineTests {
    /// aria2 1.37.0: indirme duraklatılınca dosyaları kapanır ve disk zorlanmadan çıkarılabilir (indirirken "Resource busy");
    /// disk geri gelince `unpause` kaldığı yerden bayt bayt aynı sürer. Zorla çıkarılınca hata 17 ("Write disk cache flush
    /// failure index=0", `completedLength` "0"); aynı bağlantı aynı klasöre yeniden eklenince `.aria2` denetim dosyasıyla
    /// aynı dosyaya sürer (".1" adı yok). Disk dolunca 9; klasörü olmayan (takılı olmayan) diske 18.
    @Test(.enabled(if: vendoredEngine(.aria2) != nil && vendoredEngine(.rclone) != nil))
    func aria2ErrorShapesOnAnEjectedAndAFullDisk() async throws {
        let workspace = try Workspace("disk-aria2")
        let disk = try TestDiskImage(in: workspace.url("images"))
        defer { disk.cleanUp() }
        let payload = pseudoRandomData(count: 5_000_000, seed: 671)
        let big = pseudoRandomData(count: 4_000_000, seed: 672)
        try workspace.write("www/payload.bin", payload)
        try workspace.write("www/big.bin", big)
        let server = try await LocalHTTPServer(serving: workspace.url("www"))
        let mount = try #require(disk.mountPoint)
        let service = Aria2Service(stateDirectory: workspace.url("state"))
        _ = try await service.start(executable: try #require(vendoredEngine(.aria2)), downloadDirectory: workspace.url("downloads"),
                                    settings: Aria2Configuration.Settings(), sandbox: testSandbox(workspace, writable: [mount]),
                                    onExit: { _ in })
        do {
            let client = try #require(await service.client)
            func transfer(_ gid: String) async throws -> Transfer? {
                try await client.statuses().compactMap(Aria2Mapper.transfer).first { $0.id.native == gid }
            }
            try await client.setSpeedLimits(SpeedLimits(download: 200_000))

            // Duraklat, zorlamadan çıkar, geri tak, sürdür. Disk, indirmenin dosyası diske yazılmaya başladıktan sonra meşguldür
            // (aria2'nin 16 MiB'lık disk önbelleği yüzünden ilerleme dosyadan önde olabilir).
            let paused = mount.appendingPathComponent("paused", isDirectory: true)
            let first = try await client.addURIs([server.url("payload.bin")], directory: paused)
            func onDisk(_ url: URL) -> Int64 { ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0 }
            #expect(await eventually(timeout: 30) { onDisk(paused.appendingPathComponent("payload.bin")) > 300_000 })
            #expect(try await transfer(first)?.status == .downloading)
            #expect(!disk.detach(), "indirirken disk meşguldür")
            try await client.pause(first)
            #expect(await eventually(timeout: 10) { (try? await transfer(first))?.status == .paused })
            #expect(disk.detach(), "duraklatılan indirme dosyalarını kapatır")
            try disk.attach()
            try await client.setSpeedLimits(SpeedLimits())
            try await client.unpause(first)
            #expect(await eventually(timeout: 30) { (try? await transfer(first))?.status == .completed })
            #expect(try Data(contentsOf: paused.appendingPathComponent("payload.bin")) == payload)

            // Kablo çekildi: hata 17; yeniden ekleme aynı dosyaya sürer.
            // aria2 hatayı diske yazmaya çalıştığında görür (önbelleği boşaltırken): indirme sürmelidir.
            try await client.setSpeedLimits(SpeedLimits(download: 300_000))
            let yanked = mount.appendingPathComponent("yanked", isDirectory: true)
            let second = try await client.addURIs([server.url("payload.bin")], directory: yanked)
            #expect(await eventually(timeout: 20) { ((try? await transfer(second))?.completedBytes ?? 0) > 500_000 })
            #expect(disk.detach(force: true))
            #expect(await eventually(timeout: 40) { (try? await transfer(second))?.status == .failed })
            let failed = try #require(try await transfer(second))
            let raw = try #require(try await client.statuses().first { $0["gid"]?.string == second })
            #expect(raw["errorCode"]?.string == "17")
            // disk-cache=0 (2026-10-28): aria2 yazamadığı bağlantıyı bırakır; ileti artık önbellekten söz etmez.
            #expect(raw["errorMessage"]?.string == "No URI available.")
            #expect(failed.diskProblem == .writeFailed)

            // Takılı olmayan diske ekleme: klasör oluşturulamaz (18).
            let missing = try await client.addURIs([server.url("big.bin")], directory: mount.appendingPathComponent("missing"))
            #expect(await eventually(timeout: 20) { (try? await transfer(missing))?.status == .failed })
            #expect(try await client.statuses().first { $0["gid"]?.string == missing }?["errorCode"]?.string == "18")
            #expect(try await transfer(missing)?.diskProblem == .writeFailed)
            #expect(!FileManager.default.fileExists(atPath: mount.path), "/Volumes altında sahte bir klasör oluşturulmaz")

            try disk.attach()
            try await client.setSpeedLimits(SpeedLimits())
            try await client.remove(second)
            let again = try await client.addURIs([server.url("payload.bin")], directory: yanked)
            #expect(await eventually(timeout: 30) { (try? await transfer(again))?.status == .completed })
            #expect(try FileManager.default.contentsOfDirectory(atPath: yanked.path).sorted() == ["payload.bin"])
            #expect(try Data(contentsOf: yanked.appendingPathComponent("payload.bin")) == payload)

            // Disk doldu: hata 9; yer açılıp yeniden eklenince biter.
            try disk.fill(leaving: 1_000_000)
            let full = mount.appendingPathComponent("full", isDirectory: true)
            let third = try await client.addURIs([server.url("big.bin")], directory: full)
            #expect(await eventually(timeout: 20) { (try? await transfer(third))?.status == .failed })
            let fullRaw = try #require(try await client.statuses().first { $0["gid"]?.string == third })
            #expect(fullRaw["errorCode"]?.string == "9")
            #expect(fullRaw["errorMessage"]?.string?.hasSuffix("cause: No space left on device") == true)
            #expect(try await transfer(third)?.diskProblem == .noSpace)
            disk.emptyFill()
            try await client.remove(third)
            let retried = try await client.addURIs([server.url("big.bin")], directory: full)
            #expect(await eventually(timeout: 30) { (try? await transfer(retried))?.status == .completed })
            #expect(try Data(contentsOf: full.appendingPathComponent("big.bin")) == big)
        } catch {
            await service.stop()
            await server.stop()
            throw error
        }
        await service.stop()
        await server.stop()
        disk.cleanUp()
        #expect(!TestDiskImage.attachedTestImages().contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }

    /// rclone v1.75.2 yerel klasöre indirirken: disk dolunca işin hatası "write <yol>.<crc32>.partial: no space left on
    /// device"; diski takılı olmayan klasöre indirme `/Volumes` altında klasör oluşturamaz ("mkdir /Volumes/<ad>: permission
    /// denied").
    @Test(.enabled(if: vendoredEngine(.rclone) != nil))
    func rcloneErrorShapesOnAFullAndAMissingDisk() async throws {
        let workspace = try Workspace("disk-rclone")
        let disk = try TestDiskImage(in: workspace.url("images"))
        defer { disk.cleanUp() }
        let payload = pseudoRandomData(count: 4_000_000, seed: 673)
        let source = try workspace.mkdir("source")
        try workspace.write("source/data.bin", payload)
        let mount = try #require(disk.mountPoint)
        let service = RcloneService(stateDirectory: workspace.url("state"))
        _ = try await service.start(executable: try #require(vendoredEngine(.rclone)), configFile: workspace.url("rclone.conf"),
                                    sandbox: testSandbox(workspace, writable: [mount], readable: [source]), onExit: { _ in })
        do {
            let client = try #require(await service.client)
            func run(to folder: URL) async throws -> RcloneClient.JobStatus {
                let job = try await client.copyFile(srcFs: source.path, srcRemote: "data.bin", dstFs: folder.path, dstRemote: "data.bin")
                var status = try await client.jobStatus(job)
                let deadline = Date().addingTimeInterval(60)
                while !status.finished, Date() < deadline {
                    try await Task.sleep(for: .milliseconds(200))
                    status = try await client.jobStatus(job)
                }
                return status
            }
            try disk.fill(leaving: 1_000_000)
            let full = try await run(to: mount.appendingPathComponent("full", isDirectory: true))
            #expect(full.finished && !full.success)
            // "write /Volumes/<ad>/full/data.bin.<crc32>.partial: no space left on device"
            #expect(full.error?.hasPrefix("write \(mount.path)/full/data.bin.") == true)
            #expect(full.error?.hasSuffix(".partial: no space left on device") == true)
            #expect(DiskProblem.rclone(message: full.error) == .noSpace)
            disk.emptyFill()
            #expect(disk.detach())
            let missing = try await run(to: mount.appendingPathComponent("missing", isDirectory: true))
            #expect(missing.finished && !missing.success)
            #expect(missing.error == "mkdir \(mount.path): permission denied")
            #expect(DiskProblem.rclone(message: missing.error) == .writeFailed)
            #expect(!FileManager.default.fileExists(atPath: mount.path), "/Volumes altında sahte bir klasör oluşturulmaz")
        } catch {
            await service.stop()
            throw error
        }
        await service.stop()
        disk.cleanUp()
        #expect(!TestDiskImage.attachedTestImages().contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }
}
