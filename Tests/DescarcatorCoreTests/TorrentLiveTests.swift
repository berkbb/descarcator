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
    static let small = Data(String(repeating: "küçük dosya ", count: 2_500).utf8)

    static func sampleTorrent() -> (torrent: Data, hash: String) {
        TorrentFixture.makeMultiFile(name: "örnek", files: [("big.bin", big), ("alt/small.txt", small)])
    }

    /// Gönderen ve alan daemon: alan torrenti duraklatılmış ekler, yalnızca büyük dosyayı yüksek öncelikle seçer ve
    /// başlatır; seçilmeyen dosya tamamlanmaz. Sonra indirme sürerken (seçilen dosya bitmiş, torrent açıkken) küçük dosya
    /// da seçilir ve tamamlanır. Eşler sekmesinin verisi gerçek bağlantıdan okunur.
    @Test(.enabled(if: vendoredEngine(.transmission) != nil))
    func fileSelectionAndPrioritiesBeforeAndDuringDownload() async throws {
        let workspace = try Workspace("torrent-files")
        try await Self.withSwarm(workspace) { seeder, leecher in try await Self.selectFiles(workspace, seeder: seeder, leecher: leecher) }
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
        var detail = TransmissionMapper.detail(from: try #require(try await leecher.client.torrents(fields: TransmissionClient.detailFields,
                                                                                                    hashes: [hash]).first))
        #expect(detail.files.map(\.path) == ["örnek/big.bin", "örnek/alt/small.txt"])
        #expect(detail.files.allSatisfy { $0.isWanted && $0.priority == .normal })
        #expect(try await leecher.client.torrents().compactMap(TransmissionMapper.transfer).first?.status == .paused)

        try await leecher.client.setFiles(hash, indices: [1], wanted: false)
        try await leecher.client.setPriority(hash, indices: [0], priority: .high)
        await #expect(throws: RPCError.engine("file index out of range")) {
            try await leecher.client.setFiles(hash, indices: [5], wanted: true)
        }
        try await leecher.client.start([hash])

        // Eşler indirme sürerken okunur: seçilen dosyalar bitince iki taraf da gönderen olur ve bağlantı kapanır.
        var peers: [TorrentPeer] = []
        let bigDone = await eventually(timeout: 60) {
            guard let torrent = try? await leecher.client.torrents(fields: TransmissionClient.detailFields, hashes: [hash]).first else { return false }
            let detail = TransmissionMapper.detail(from: torrent)
            if peers.isEmpty { peers = detail.peers }
            return detail.files.first?.completed == Int64(big.count)
        }
        #expect(bigDone)
        detail = TransmissionMapper.detail(from: try #require(try await leecher.client.torrents(fields: TransmissionClient.detailFields,
                                                                                                hashes: [hash]).first))
        #expect(detail.files.map(\.isWanted) == [true, false])
        #expect(detail.files.map(\.priority) == [.high, .normal])
        #expect(detail.files[1].completed < Int64(small.count), "seçilmeyen dosya tamamlanmaz")
        #expect(try Data(contentsOf: leecher.downloads.appendingPathComponent("örnek/big.bin")) == big)
        #expect(!FileManager.default.fileExists(atPath: leecher.downloads.appendingPathComponent("örnek/alt/small.txt").path))
        // Eş gönderendir: adres ve kapısı, istemci adı ve elindeki oran gerçek bağlantıdan.
        let peer = try #require(peers.first)
        #expect(peer.address == "127.0.0.1" && peer.port == seeder.peerPort)
        #expect(peer.clientName.hasPrefix("Transmission 4.1.4"))
        #expect(peer.progress == 1)
        #expect(detail.trackers.isEmpty)

        // İndirme sürerken seçim değişir: küçük dosya da indirilir.
        try await leecher.client.setFiles(hash, indices: [1], wanted: true)
        let smallDone = await eventually(timeout: 60) {
            (try? Data(contentsOf: leecher.downloads.appendingPathComponent("örnek/alt/small.txt"))) == small
        }
        #expect(smallDone)
    }
}
