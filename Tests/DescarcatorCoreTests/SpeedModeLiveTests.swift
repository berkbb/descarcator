// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Hız sınırları gerçek motorlarda (madde 14, reflexion episode 58): her motor sınırı kendi seçeneği olarak bildirir ve
/// 127.0.0.1'deki bir sunucudan yapılan aktarım sınırın izin verdiğinden hızlı bitmez. Süre yalnızca alttan sınanır
/// (yük testi yavaşlatabilir, hızlandıramaz): sınırsız bir yerel aktarım saniyenin onda birinde biter, sınırlı olan
/// en az sınırın yarı süresi kadar sürmelidir.
@Suite(.serialized) struct SpeedModeLiveTests {
    static let payload = pseudoRandomData(count: 600_000, seed: 14)

    /// aria2: `max-overall-download-limit` çalışırken değişir, `getGlobalOption` onu bildirir; 600 KB 100 KB/sn ile en az
    /// 3 sn sürer (aria2 sınırı ilk bayttan uygular; sınırsız aynı indirme ~0,1 sn).
    @Test(.enabled(if: vendoredEngine(.aria2) != nil && vendoredEngine(.rclone) != nil))
    func aria2LimitBoundsALoopbackDownload() async throws {
        let workspace = try Workspace("speed-aria2")
        try workspace.write("www/limited.bin", Self.payload)
        let downloads = try workspace.mkdir("downloads")
        let server = try await LiveEngineTests.LocalHTTPServer(serving: workspace.url("www"))
        let service = Aria2Service(stateDirectory: workspace.url("state"))
        do {
            _ = try await service.start(executable: try #require(vendoredEngine(.aria2)), downloadDirectory: downloads,
                                        settings: Aria2Configuration.Settings(), sandbox: testSandbox(workspace), onExit: { _ in })
            let client = try #require(await service.client)
            #expect(try await client.globalOptions()["max-overall-download-limit"] == "0")
            try await client.setSpeedLimits(SpeedLimits(download: 100_000, upload: 20_000))
            let options = try await client.globalOptions()
            #expect(options["max-overall-download-limit"] == "100000" && options["max-overall-upload-limit"] == "20000")

            let started = Date()
            let gid = try await client.addURIs([server.url("limited.bin")], directory: downloads)
            let finished = await eventually(timeout: 60) {
                (try? await client.statuses())?.compactMap(Aria2Mapper.transfer).first { $0.id.native == gid }?.status == .completed
            }
            let elapsed = Date().timeIntervalSince(started)
            #expect(finished)
            #expect(elapsed >= 3, "600 KB, 100 KB/sn sınırla \(elapsed) sn'de bitti")
            #expect(try Data(contentsOf: downloads.appendingPathComponent("limited.bin")) == Self.payload)

            try await client.setSpeedLimits(.unlimited)
            #expect(try await client.globalOptions()["max-overall-download-limit"] == "0")
        } catch {
            await service.stop()
            await server.stop()
            throw error
        }
        await service.stop()
        await server.stop()
    }

    /// Madde 112: tek indirmenin `max-download-limit`'i (`aria2.changeOption`) genel sınır yokken de o indirmeyi sınırlar;
    /// `aria2.getOption` onu bildirir. Duraklatılmış eklenir (127.0.0.1'de sınırsız indirme sınır verilmeden biterdi).
    @Test(.enabled(if: vendoredEngine(.aria2) != nil && vendoredEngine(.rclone) != nil))
    func aria2ItemLimitBoundsOneDownload() async throws {
        let workspace = try Workspace("speed-aria2-item")
        try workspace.write("www/item.bin", Self.payload)
        let downloads = try workspace.mkdir("downloads")
        let server = try await LiveEngineTests.LocalHTTPServer(serving: workspace.url("www"))
        let service = Aria2Service(stateDirectory: workspace.url("state"))
        do {
            _ = try await service.start(executable: try #require(vendoredEngine(.aria2)), downloadDirectory: downloads,
                                        settings: Aria2Configuration.Settings(), sandbox: testSandbox(workspace), onExit: { _ in })
            let client = try #require(await service.client)
            let gid = try await client.addURIs([server.url("item.bin")], directory: downloads, paused: true)
            try await client.changeOptions(gid, Aria2Configuration.itemLimitOptions(kilobytes: 100))
            #expect(try await client.options(gid)["max-download-limit"] == "100000")
            #expect(try await client.globalOptions()["max-overall-download-limit"] == "0")
            let started = Date()
            try await client.unpause(gid)
            let finished = await eventually(timeout: 60) {
                (try? await client.statuses())?.compactMap(Aria2Mapper.transfer).first { $0.id.native == gid }?.status == .completed
            }
            let elapsed = Date().timeIntervalSince(started)
            #expect(finished)
            #expect(elapsed >= 3, "600 KB, indirme başına 100 KB/sn sınırla \(elapsed) sn'de bitti")
            #expect(try Data(contentsOf: downloads.appendingPathComponent("item.bin")) == Self.payload)
        } catch {
            await service.stop()
            await server.stop()
            throw error
        }
        await service.stop()
        await server.stop()
    }

    /// rclone: `core/bwlimit` sınırı bildirir (indirme "Rx"); 127.0.0.1'deki HTTP sunucusundan 600 KB 100 KB/sn ile en az
    /// 3 sn sürer. rclone'un kovası boşken başlar; boşta kaldıkça 4 MiB'a kadar dolar (ilk megabaytlar hızlı gelebilir),
    /// bu yüzden sınır indirmeden hemen önce verilir.
    @Test(.enabled(if: vendoredEngine(.rclone) != nil))
    func rcloneLimitBoundsALoopbackDownload() async throws {
        let workspace = try Workspace("speed-rclone")
        try workspace.write("www/limited.bin", Self.payload)
        let downloads = try workspace.mkdir("downloads")
        let server = try await LiveEngineTests.LocalHTTPServer(serving: workspace.url("www"))
        let service = RcloneService(stateDirectory: workspace.url("state"))
        do {
            _ = try await service.start(executable: try #require(vendoredEngine(.rclone)), configFile: workspace.url("config/rclone.conf"),
                                        sandbox: testSandbox(workspace, writable: [downloads]), onExit: { _ in })
            let client = try #require(await service.client)
            try await client.createRemote(name: "web", type: "http", parameters: ["url": server.url("")])
            let remote = RemoteConnection(name: "web", type: "http")
            let entry = try #require(try await client.list(remote, path: "").first { $0.name == "limited.bin" })
            let unlimited = try await client.bandwidth()
            #expect(unlimited.download == -1 && unlimited.upload == -1)

            try await client.setBandwidth(SpeedLimits(download: 100_000, upload: 0))
            let reported = try await client.bandwidth()
            #expect(reported.download == 100_000 && reported.upload == -1)
            let started = Date()
            let (spec, target) = RcloneSpec.download(entry, from: remote, to: downloads)
            let job = try await spec.start(with: client)
            let done = await eventually(timeout: 60) { (try? await client.jobStatus(job))?.finished == true }
            let elapsed = Date().timeIntervalSince(started)
            #expect(done)
            #expect(try await client.jobStatus(job).success)
            #expect(elapsed >= 3, "600 KB, 100 KB/sn sınırla \(elapsed) sn'de bitti")
            #expect(try Data(contentsOf: target) == Self.payload)

            try await client.setBandwidth(.unlimited)
            let cleared = try await client.bandwidth()
            #expect(cleared.download == -1 && cleared.upload == -1)
        } catch {
            await service.stop()
            await server.stop()
            throw error
        }
        await service.stop()
        await server.stop()
    }
}

/// Transmission'ın sınır testi `TorrentLiveTests`'in sırasında (`.serialized`) koşar: öbür torrent testleriyle aynı anda
/// çalışan iki ek daemon, yük altında onların yeniden bağlanmasını geciktiriyordu.
extension TorrentLiveTests {
    /// Transmission: alan daemon alternatif kipte (`alt-speed-enabled`, 40 KB/sn indirme) başlar ve bunu `session-get` ile
    /// bildirir; kendi zamanlayıcısı kapalıdır. 127.0.0.1'deki sınırsız gönderenden 400 KB, ilk bayttan sonra en az 5 sn
    /// sürer (episode 51: sınırlar yerel eşlerde de geçerlidir; gönderen yeni eşe ancak bir sonraki "rechoke"ta, ~10 sn
    /// sonra veri gönderir, bu yüzden süre ilk bayttan ölçülür).
    @Test(.enabled(if: vendoredEngine(.transmission) != nil))
    func transmissionAlternativeLimitBoundsALoopbackDownload() async throws {
        let workspace = try Workspace("speed-transmission")
        let data = pseudoRandomData(count: 400_000, seed: 51)
        let torrent = TorrentFixture.make(name: "yavaş.bin", data: data)
        let hash = TorrentFixture.infoHash(of: torrent, name: "yavaş.bin", data: data)
        try workspace.write("seeder/downloads/yavaş.bin", data)
        let seeder = try await Self.daemon(workspace, name: "seeder", settings: .init(portForwarding: false, dht: false, pex: false, lpd: false))
        let leecherSettings = TransmissionConfiguration.Settings(portForwarding: false, dht: false, pex: false, lpd: false,
                                                                 altSpeedEnabled: true, altDownloadLimit: 40_000, altUploadLimit: 10_000)
        let leecher: (service: TransmissionService, client: TransmissionClient, port: Int, downloads: URL)
        do { leecher = try await Self.daemon(workspace, name: "leecher", settings: leecherSettings) } catch {
            await seeder.service.stop()
            throw error
        }
        func stopBoth() async {
            await seeder.service.stop()
            await leecher.service.stop()
        }
        do {
            let session = try await leecher.client.call("session-get", timeout: 60)
            #expect(session["alt-speed-enabled"] == true && session["alt-speed-down"]?.int == 40 && session["alt-speed-up"]?.int == 10)
            #expect(session["alt-speed-time-enabled"] == false && session["speed-limit-down-enabled"] == false)

            try await Self.add(torrent, to: seeder.client, directory: seeder.downloads)
            #expect(await eventually { (try? await seeder.client.torrents())?.compactMap(TransmissionMapper.transfer).first?.status == .seeding })
            try LocalPeers.introduce(peerPort: seeder.port, hash: hash, configDirectory: leecher.service.configDirectory)
            try await Self.add(torrent, to: leecher.client, directory: leecher.downloads)
            var firstByte: Date?
            let done = await eventually(timeout: 90) {
                guard let item = (try? await leecher.client.torrents())?.compactMap(TransmissionMapper.transfer).first else { return false }
                if firstByte == nil, item.completedBytes > 0 { firstByte = Date() }
                return item.status == .seeding || item.status == .completed
            }
            #expect(done)
            let elapsed = Date().timeIntervalSince(try #require(firstByte))
            #expect(elapsed >= 5, "400 KB, 40 KB/sn alternatif sınırla ilk bayttan \(elapsed) sn'de bitti")
            #expect(try Data(contentsOf: leecher.downloads.appendingPathComponent("yavaş.bin")) == data)

            var off = leecherSettings
            off.altSpeedEnabled = false
            try await leecher.client.call("session-set", .object(off.speedValues), timeout: 60)
            #expect(try await leecher.client.call("session-get", timeout: 60)["alt-speed-enabled"] == false)
        } catch {
            await stopBoth()
            throw error
        }
        await stopBoth()
    }

    /// `torrent-add` uzun bir zaman aşımıyla: paketin bütün testleri birlikte koşarken (birimler, kum havuzları) daemon
    /// 15 sn'den geç yanıt verebiliyordu.
    static func add(_ torrent: Data, to client: TransmissionClient, directory: URL) async throws {
        let arguments = TransmissionClient.addArguments(["metainfo": .string(torrent.base64EncodedString())], directory, paused: false)
        _ = try TransmissionClient.added(try await client.call("torrent-add", arguments, timeout: 60))
    }

    static func daemon(_ workspace: Workspace, name: String, settings: TransmissionConfiguration.Settings) async throws
        -> (service: TransmissionService, client: TransmissionClient, port: Int, downloads: URL) {
        let downloads = try workspace.mkdir("\(name)/downloads")
        let config = workspace.url("\(name)/config")
        try LocalPeers.bindToLoopback(configDirectory: config)
        let port = Int(try #require(LoopbackPort.free()))
        var settings = settings
        settings.peerPort = port
        let service = TransmissionService(configDirectory: config)
        _ = try await service.start(executable: try #require(vendoredEngine(.transmission)), downloadDirectory: downloads,
                                    settings: settings, sandbox: testSandbox(workspace), onExit: { _ in })
        return (service, try #require(await service.client), port, downloads)
    }
}
