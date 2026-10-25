// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Paketteki transmission-daemon 4.1.4 ile torrent ayrıntıları, dosya seçimi ve torrent ayarları. Ağa çıkılmaz: iki
/// daemon yalnızca 127.0.0.1'de konuşur (gönderenin adresi alanın `.resume` dosyasından, bkz. `LocalPeers`), torrentler
/// izleyicisizdir, DHT/PEX/LPD kapalıdır; daemon'lar testlerin kum havuzunda çalışır.
@Suite(.serialized) struct TorrentLiveTests {
    struct Daemon {
        let service: TransmissionService
        let client: TransmissionClient
        let peerPort: Int
        let downloads: URL
        var configDirectory: URL { service.configDirectory }

        func stop() async { await service.stop() }
    }

    static func startDaemon(_ workspace: Workspace, name: String) async throws -> Daemon {
        let downloads = try workspace.mkdir("\(name)/downloads")
        let config = workspace.url("\(name)/config")
        try LocalPeers.bindToLoopback(configDirectory: config)
        let peerPort = Int(try #require(LoopbackPort.free()))
        let service = TransmissionService(configDirectory: config)
        let settings = TransmissionConfiguration.Settings(peerPort: peerPort, portForwarding: false, dht: false, pex: false, lpd: false)
        _ = try await service.start(executable: try #require(vendoredEngine(.transmission)), downloadDirectory: downloads,
                                    settings: settings, sandbox: testSandbox(workspace), onExit: { _ in })
        return Daemon(service: service, client: try #require(await service.client), peerPort: peerPort, downloads: downloads)
    }

    static let big = pseudoRandomData(count: 420_000, seed: 11)
    static let small = Data(String(repeating: "küçük dosya ", count: 10_000).utf8)

    static func sampleTorrent() -> (torrent: Data, hash: String) {
        TorrentFixture.makeMultiFile(name: "örnek", files: [("big.bin", big), ("alt/small.txt", small)])
    }

    /// Gönderen ve alan daemon: alan torrenti duraklatılmış ekler, yalnızca büyük dosyayı yüksek öncelikle seçer ve
    /// başlatır; seçilmeyen dosyanın parçaları istenmez. İndirme sürerken küçük dosya da seçilir ve ikisi de tamamlanır. Eşler sekmesinin verisi gerçek bağlantıdan okunur.
    @Test(.enabled(if: vendoredEngine(.transmission) != nil))
    func fileSelectionAndPrioritiesBeforeAndDuringDownload() async throws {
        let workspace = try Workspace("torrent-files")
        try await Self.withSwarm(workspace) { seeder, leecher in try await Self.selectFiles(workspace, seeder: seeder, leecher: leecher) }
    }

    /// Torrentin kendi ayarları (madde 13) `torrent-set` ile yazılır ve `torrent-get` ile aynı geri okunur; daemon yeniden
    /// başlayınca da kalır (Transmission onları `.resume` dosyasına yazar).
    @Test(.enabled(if: vendoredEngine(.transmission) != nil))
    func perTorrentOptionsRoundTripThroughTheDaemon() async throws {
        let workspace = try Workspace("torrent-options")
        let (torrent, hash) = Self.sampleTorrent()
        var daemon = try await Self.startDaemon(workspace, name: "single")
        do {
            _ = try await daemon.client.add(metainfo: torrent, directory: daemon.downloads, paused: true)
            let initial = TransmissionMapper.detail(from: try #require(try await daemon.client.torrents(fields: TransmissionClient.detailFields,
                                                                                                         hashes: [hash]).first))
            // Yeni torrent oturumun sınır değerlerini alır (uygulama sınırsızken 1 KB/sn yazar; sınır kapalı).
            #expect(initial.options == TorrentOptions(downloadLimitKB: 1, uploadLimitKB: 1))
            let chosen = TorrentOptions(downloadLimited: true, downloadLimitKB: 750, uploadLimited: true, uploadLimitKB: 40,
                                        ratioMode: .custom, ratioLimit: 3.25, idleMode: .unlimited, idleMinutes: 90,
                                        bandwidthPriority: .low, honorsSessionLimits: false)
            try await daemon.client.setOptions(hash, chosen)
            let read = TransmissionMapper.detail(from: try #require(try await daemon.client.torrents(fields: TransmissionClient.detailFields,
                                                                                                      hashes: [hash]).first))
            #expect(read.options == chosen)

            await daemon.stop()
            daemon = try await Self.startDaemon(workspace, name: "single")
            let reopened = await eventually {
                guard let torrent = try? await daemon.client.torrents(fields: TransmissionClient.detailFields, hashes: [hash]).first else { return false }
                return TransmissionMapper.detail(from: torrent).options == chosen
            }
            #expect(reopened)
        } catch {
            await daemon.stop()
            throw error
        }
        await daemon.stop()
    }

    /// Gönderen ve alan daemon'u başlatır, gövdeyi çalıştırır ve gövde hata verse de ikisini durdurur (yetim kalmaz).
    static func withSwarm(_ workspace: Workspace, _ body: (Daemon, Daemon) async throws -> Void) async throws {
        let seeder = try await startDaemon(workspace, name: "seeder")
        let leecher: Daemon
        do { leecher = try await startDaemon(workspace, name: "leecher") } catch {
            await seeder.stop()
            throw error
        }
        do { try await body(seeder, leecher) } catch {
            await seeder.stop()
            await leecher.stop()
            throw error
        }
        await seeder.stop()
        await leecher.stop()
    }

    static func selectFiles(_ workspace: Workspace, seeder: Daemon, leecher: Daemon) async throws {
        let (torrent, hash) = sampleTorrent()
        try workspace.write("seeder/downloads/örnek/big.bin", big)
        try workspace.write("seeder/downloads/örnek/alt/small.txt", small)
        _ = try await seeder.client.add(metainfo: torrent, directory: seeder.downloads)
        #expect(await eventually { (try? await seeder.client.torrents())?.compactMap(TransmissionMapper.transfer).first?.status == .seeding })

        try LocalPeers.introduce(peerPort: seeder.peerPort, hash: hash, configDirectory: leecher.configDirectory)
        let added = try await leecher.client.add(metainfo: torrent, directory: leecher.downloads, paused: true)
        #expect(added.hash == hash && !added.isDuplicate)
        // Duraklatılmış eklenen torrentin dosya listesi hemen vardır (.torrent dosyası); hepsi seçili, öncelik normal.
        let detail = TransmissionMapper.detail(from: try #require(try await leecher.client.torrents(fields: TransmissionClient.detailFields,
                                                                                                    hashes: [hash]).first))
        #expect(detail.files.map(\.path) == ["örnek/big.bin", "örnek/alt/small.txt"])
        #expect(detail.files.allSatisfy { $0.isWanted && $0.priority == .normal })
        #expect(try await leecher.client.torrents().compactMap(TransmissionMapper.transfer).first?.status == .paused)

        try await leecher.client.setFiles(hash, indices: [1], wanted: false)
        try await leecher.client.setPriority(hash, indices: [0], priority: .high)
        await #expect(throws: RPCError.engine("file index out of range")) {
            try await leecher.client.setFiles(hash, indices: [5], wanted: true)
        }
        // Gönderen yavaşlatılır (40 KB/sn): seçim, indirme gerçekten sürerken değişir; eşler de bu sırada okunur (seçilen
        // dosyalar bitince iki taraf gönderen olur ve bağlantı kapanır, yeniden bağlanma zamanlayıcıya kalır).
        try await seeder.client.setSession(["speed-limit-up": 40, "speed-limit-up-enabled": true])
        try await leecher.client.start([hash])
        var peers: [TorrentPeer] = []
        var midway: TorrentDetail?
        let progressed = await eventually(timeout: 60) {
            guard let torrent = try? await leecher.client.torrents(fields: TransmissionClient.detailFields, hashes: [hash]).first else { return false }
            let detail = TransmissionMapper.detail(from: torrent)
            if peers.isEmpty { peers = detail.peers }
            guard let first = detail.files.first, first.completed >= Int64(big.count * 6 / 10) else { return false }
            midway = detail
            return true
        }
        #expect(progressed)
        let half = try #require(midway)
        #expect(half.files.map(\.isWanted) == [true, false])
        #expect(half.files.map(\.priority) == [.high, .normal])
        // Seçilmeyen dosyanın yalnızca büyük dosyayla paylaştığı parça gelir (en çok bir parça, 16 KiB); seçilseydi o da
        // aşağı yukarı büyük dosya kadar ilerlemiş olurdu.
        #expect(half.files[1].completed <= Int64(16 << 10), "seçilmeyen dosyanın kendi parçaları istenmez")
        // Eş gönderendir: adres ve kapısı, istemci adı ve elindeki oran gerçek bağlantıdan.
        let peer = try #require(peers.first)
        #expect(peer.address == "127.0.0.1" && peer.port == seeder.peerPort)
        #expect(peer.clientName.hasPrefix("Transmission 4.1.4"))
        #expect(peer.progress == 1)
        #expect(half.trackers.isEmpty)

        // İndirme sürerken seçim değişir: küçük dosya da indirilir.
        try await leecher.client.setFiles(hash, indices: [1], wanted: true)
        try await seeder.client.setSession(["speed-limit-up-enabled": false])
        let allDone = await eventually(timeout: 60) {
            (try? Data(contentsOf: leecher.downloads.appendingPathComponent("örnek/alt/small.txt"))) == small
                && (try? Data(contentsOf: leecher.downloads.appendingPathComponent("örnek/big.bin"))) == big
        }
        #expect(allDone)
    }
}
