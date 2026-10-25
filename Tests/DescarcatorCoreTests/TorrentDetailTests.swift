// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Paketteki transmission-daemon 4.1.4'ün gerçek `torrent-get` çıktısı (2026-10-25, iki yerel daemon: biri gönderen,
/// öbürü yalnızca `big.bin`'i yüksek öncelikle isteyen alan; izleyici adresi 127.0.0.1:9, ulaşılamaz). Alan adları ve
/// değer biçimleri olduğu gibi korunmuştur (`begin_piece`, `bytes_to_client`, `downloader_count`, -1 sayılar).
enum TransmissionFixtures {
    static let leecher = #"""
    {"bandwidthPriority": 1, "downloadLimit": 1200, "downloadLimited": true, "fileStats": [{"bytesCompleted": 600000, "priority": 1, "wanted": true}, {"bytesCompleted": 6208, "priority": 0, "wanted": false}], "files": [{"begin_piece": 0, "bytesCompleted": 600000, "end_piece": 37, "length": 600000, "name": "probe/big.bin"}, {"begin_piece": 36, "bytesCompleted": 6208, "end_piece": 39, "length": 30000, "name": "probe/sub/small.txt"}], "hashString": "20d3d61581e864ba61f1b0d82322c69f54e5cca1", "honorsSessionLimits": false, "leftUntilDone": 0, "metadataPercentComplete": 1.0, "name": "probe", "peer-limit": 50, "peers": [{"address": "127.0.0.1", "bytes_to_client": 606208, "bytes_to_peer": 0, "clientIsChoked": false, "clientIsInterested": true, "clientName": "Transmission 4.1.4", "flagStr": "TDE", "isDownloadingFrom": true, "isEncrypted": true, "isIncoming": false, "isUTP": true, "isUploadingTo": false, "peerIsChoked": true, "peerIsInterested": false, "peer_id": "LVRSNDE0MC1yYnA5c2VjZDVhazY=", "port": 51738, "progress": 1.0, "rateToClient": 303104, "rateToPeer": 0}], "percentDone": 1.0, "priorities": [1, 0], "seedIdleLimit": 45, "seedIdleMode": 1, "seedRatioLimit": 1.5, "seedRatioMode": 1, "sizeWhenDone": 606208, "status": 4, "totalSize": 630000, "trackerStats": [{"announce": "http://127.0.0.1:9/announce", "announceState": 1, "downloadCount": -1, "downloader_count": -1, "hasAnnounced": true, "hasScraped": true, "host": "127.0.0.1:9", "id": 0, "isBackup": false, "lastAnnouncePeerCount": 0, "lastAnnounceResult": "Could not connect to tracker", "lastAnnounceStartTime": 0, "lastAnnounceSucceeded": false, "lastAnnounceTime": 1792957737, "lastAnnounceTimedOut": false, "lastScrapeResult": "Could not connect to tracker", "lastScrapeStartTime": 0, "lastScrapeSucceeded": false, "lastScrapeTime": 1792957740, "lastScrapeTimedOut": false, "leecherCount": -1, "nextAnnounceTime": 1792957757, "nextScrapeTime": 1792958090, "scrape": "http://127.0.0.1:9/scrape", "scrapeState": 1, "seederCount": -1, "sitename": "127.0.0.1", "tier": 0}], "uploadLimit": 80, "uploadLimited": true, "wanted": [1, 0]}
    """#

    static let seeder = #"""
    {"bandwidthPriority": 0, "downloadLimit": 100, "downloadLimited": false, "fileStats": [{"bytesCompleted": 600000, "priority": 0, "wanted": true}, {"bytesCompleted": 30000, "priority": 0, "wanted": true}], "files": [{"begin_piece": 0, "bytesCompleted": 600000, "end_piece": 37, "length": 600000, "name": "probe/big.bin"}, {"begin_piece": 36, "bytesCompleted": 30000, "end_piece": 39, "length": 30000, "name": "probe/sub/small.txt"}], "hashString": "20d3d61581e864ba61f1b0d82322c69f54e5cca1", "honorsSessionLimits": true, "leftUntilDone": 0, "metadataPercentComplete": 1.0, "name": "probe", "peer-limit": 50, "peers": [{"address": "127.0.0.1", "bytes_to_client": 0, "bytes_to_peer": 606689, "clientIsChoked": true, "clientIsInterested": false, "clientName": "Transmission 4.1.4", "flagStr": "TUEI", "isDownloadingFrom": false, "isEncrypted": true, "isIncoming": true, "isUTP": true, "isUploadingTo": true, "peerIsChoked": false, "peerIsInterested": true, "peer_id": "LVRSNDE0MC1hdHJxMGhrNnkxZ3U=", "port": 51740, "progress": 0.9230769276618958, "rateToClient": 0, "rateToPeer": 303344}], "percentDone": 1.0, "priorities": [0, 0], "seedIdleLimit": 30, "seedIdleMode": 0, "seedRatioLimit": 2.0, "seedRatioMode": 0, "sizeWhenDone": 630000, "status": 6, "totalSize": 630000, "trackerStats": [{"announce": "http://127.0.0.1:9/announce", "announceState": 0, "downloadCount": -1, "downloader_count": -1, "hasAnnounced": false, "hasScraped": false, "host": "127.0.0.1:9", "id": 0, "isBackup": false, "lastAnnouncePeerCount": 0, "lastAnnounceResult": "", "lastAnnounceStartTime": 0, "lastAnnounceSucceeded": false, "lastAnnounceTime": 0, "lastAnnounceTimedOut": false, "lastScrapeResult": "", "lastScrapeStartTime": 0, "lastScrapeSucceeded": false, "lastScrapeTime": 0, "lastScrapeTimedOut": false, "leecherCount": -1, "nextAnnounceTime": 0, "nextScrapeTime": 1792957740, "scrape": "http://127.0.0.1:9/scrape", "scrapeState": 1, "seederCount": -1, "sitename": "127.0.0.1", "tier": 0}], "uploadLimit": 100, "uploadLimited": false, "wanted": [1, 1]}
    """#

    static func torrent(_ text: String) throws -> JSONValue { try JSONValue.decode(Data(text.utf8)) }
}

@Suite struct TorrentDetailTests {
    /// Dosyalar, seçimler ve öncelikler `fileStats`'tan; eşler ve izleyiciler gerçek alan adlarıyla okunur.
    @Test func mapsTheRealDaemonOutput() throws {
        let leecher = TransmissionMapper.detail(from: try TransmissionFixtures.torrent(TransmissionFixtures.leecher))
        #expect(leecher.hasMetadata)
        #expect(leecher.files.map(\.path) == ["probe/big.bin", "probe/sub/small.txt"])
        #expect(leecher.files.map(\.isWanted) == [true, false])
        #expect(leecher.files.map(\.priority) == [.high, .normal])
        #expect(leecher.files.map(\.completed) == [600_000, 6_208])
        #expect(leecher.files.map(\.length) == [600_000, 30_000])

        let peer = try #require(leecher.peers.first)
        #expect(peer.endpoint == "127.0.0.1:51738")
        #expect(peer.clientName == "Transmission 4.1.4")
        #expect(peer.progress == 1 && peer.downloadSpeed == 303_104 && peer.uploadSpeed == 0)
        #expect(peer.isEncrypted && peer.isUTP && !peer.isIncoming && peer.flags == "TDE")

        let tracker = try #require(leecher.trackers.first)
        #expect(tracker.host == "127.0.0.1:9" && tracker.tier == 0 && tracker.state == .waiting)
        #expect(tracker.hasAnnounced && !tracker.lastAnnounceSucceeded)
        #expect(tracker.lastAnnounceResult == "Could not connect to tracker")
        #expect(tracker.lastAnnounceTime == Date(timeIntervalSince1970: 1_792_957_737))
        #expect(tracker.nextAnnounceTime == Date(timeIntervalSince1970: 1_792_957_757))
        // -1: izleyici sayı bildirmedi.
        #expect(tracker.seeders == nil && tracker.leechers == nil)

        let seeder = TransmissionMapper.detail(from: try TransmissionFixtures.torrent(TransmissionFixtures.seeder))
        #expect(seeder.peers.first?.isIncoming == true)
        #expect(seeder.peers.first?.uploadSpeed == 303_344)
        #expect(seeder.trackers.first?.hasAnnounced == false && seeder.trackers.first?.lastAnnounceTime == nil)

        // Aktarımın dosyaları da önceliği taşır.
        let transfer = try #require(TransmissionMapper.transfer(from: try TransmissionFixtures.torrent(TransmissionFixtures.leecher)))
        #expect(transfer.files.map(\.priority) == [.high, .normal])
    }

    /// Torrent ayarları (madde 13) gerçek çıktıdan okunur; `torrent-set` değerleri sınırlara oturtulur.
    @Test func optionsMapAndClamp() throws {
        let leecher = try #require(TransmissionMapper.detail(from: try TransmissionFixtures.torrent(TransmissionFixtures.leecher)).options)
        #expect(leecher == TorrentOptions(downloadLimited: true, downloadLimitKB: 1_200, uploadLimited: true, uploadLimitKB: 80,
                                          ratioMode: .custom, ratioLimit: 1.5, idleMode: .custom, idleMinutes: 45,
                                          bandwidthPriority: .high, honorsSessionLimits: false))
        let seeder = try #require(TransmissionMapper.detail(from: try TransmissionFixtures.torrent(TransmissionFixtures.seeder)).options)
        #expect(seeder == TorrentOptions())
        #expect(TransmissionMapper.detail(from: ["hashString": "x"]).options == nil)

        let values = leecher.values
        #expect(values["downloadLimit"] == 1_200 && values["downloadLimited"] == true && values["uploadLimit"] == 80)
        #expect(values["seedRatioMode"] == 1 && values["seedRatioLimit"] == 1.5 && values["seedIdleMode"] == 1 && values["seedIdleLimit"] == 45)
        #expect(values["bandwidthPriority"] == 1 && values["honorsSessionLimits"] == false)

        // 0 KB/sn torrenti tamamen durdururdu; sınırlar ve sonlu olmayan oran düzeltilir.
        let wild = TorrentOptions(downloadLimitKB: 0, uploadLimitKB: -5, ratioLimit: .infinity, idleMinutes: 0).values
        #expect(wild["downloadLimit"] == 1 && wild["uploadLimit"] == 1 && wild["seedRatioLimit"] == 2 && wild["seedIdleLimit"] == 1)
        #expect(TorrentOptions(ratioLimit: 0.01).clamped.ratioLimit == 0.1)
        #expect(TorrentOptions.limitWhenEnabling(1) == 100 && TorrentOptions.limitWhenEnabling(250) == 250)
    }

    /// .torrent dosyası eklemeden önce okunur: ad, dosyalar (Transmission'daki gibi "ad/yol"), boyut ve bilgi özeti.
    @Test func parsesTorrentFilesBeforeAdding() throws {
        let single = pseudoRandomData(count: 50_000, seed: 3)
        let singleTorrent = TorrentFixture.make(name: "tek.iso", data: single)
        let one = try TorrentMetainfo.parse(singleTorrent)
        #expect(one.name == "tek.iso" && one.files == [.init(path: "tek.iso", length: 50_000)])
        #expect(one.infoHash == TorrentFixture.infoHash(of: singleTorrent, name: "tek.iso", data: single))
        #expect(!one.isPrivate)

        let (multi, hash) = TorrentFixture.makeMultiFile(name: "albüm", files: [("1.flac", Data(count: 10)), ("Disk 2/2.flac", Data(count: 20))],
                                                         trackers: ["http://127.0.0.1:9/announce"])
        let many = try TorrentMetainfo.parse(multi)
        #expect(many.files.map(\.path) == ["albüm/1.flac", "albüm/Disk 2/2.flac"])
        #expect(many.totalSize == 30 && many.infoHash == hash)

        // Yalnızca v2: dosya ağacı (sıralı anahtarlar); tek dosyada yol yalnızca ad.
        let v2 = try TorrentMetainfo.parse(Data("d4:infod9:file treed1:ad1:cd0:d6:lengthi7eeee1:bd0:d6:lengthi5eeee12:meta versioni2e4:name1:t7:privatei1eee".utf8))
        #expect(v2.files.map(\.path) == ["t/a/c", "t/b"] && v2.files.map(\.length) == [7, 5])
        #expect(v2.infoHash == nil && v2.isPrivate)

        // Bozuk, bilgisiz ve aşırı iç içe dosyalar reddedilir; yığın taşmaz.
        #expect(throws: TorrentMetainfo.ParseError.self) { try TorrentMetainfo.parse(Data("d4:infod4:name".utf8)) }
        #expect(throws: TorrentMetainfo.ParseError.noInfo) { try TorrentMetainfo.parse(Data("d3:fooi1ee".utf8)) }
        #expect(throws: TorrentMetainfo.ParseError.self) { try TorrentMetainfo.parse(Data("d4:info99999999:xe".utf8)) }
        let deep = Data("d4:info".utf8) + Data(repeating: UInt8(ascii: "l"), count: 10_000) + Data(repeating: UInt8(ascii: "e"), count: 10_001)
        #expect(throws: TorrentMetainfo.ParseError.tooDeep) { try TorrentMetainfo.parse(deep) }

        let magnet = MagnetInfo("magnet:?xt=urn:btih:ABCDEF0123456789ABCDEF0123456789ABCDEF01&dn=Bir%20ad&tr=udp://x")
        #expect(magnet.name == "Bir ad" && magnet.infoHash == "abcdef0123456789abcdef0123456789abcdef01")
        #expect(MagnetInfo("magnet:?xt=urn:btih:abc").name == nil)
    }

    /// Penceredeki seçim daemon'un listesine sırayla, sayılar tutmazsa yola göre taşınır.
    @Test func mapsTheChoiceOntoTheDaemonList() {
        let same = TorrentFileChoice.mapped(paths: ["t/a", "t/b"], wanted: [false, true], priorities: [.high, .low], onto: ["t/a", "t/b_"])
        #expect(same.wanted == [false, true] && same.priorities == [.high, .low])
        let other = TorrentFileChoice.mapped(paths: ["t/a", "t/b", "t/c"], wanted: [true, false, true], priorities: [.normal, .low, .high],
                                             onto: ["t/c", "t/b"])
        #expect(other.wanted == [true, false] && other.priorities == [.high, .low])
    }

    /// "Eklenen torrentleri hemen başlat" daemon'a yazılır; `torrent-add` duraklatmayı her zaman açıkça gönderir.
    @Test func startAddedTorrentsIsASettingAndAddAlwaysSendsPaused() {
        let off = TransmissionConfiguration.Settings(startAddedTorrents: false)
        #expect(off.sessionValues["start-added-torrents"] == false)
        let file = TransmissionConfiguration.settings(existing: ["start-added-torrents": true], port: 1, user: "u", password: "p",
                                                      downloadDirectory: URL(fileURLWithPath: "/tmp"), settings: off)
        #expect(file["start-added-torrents"] == false)
        #expect(TransmissionConfiguration.Settings().sessionValues["start-added-torrents"] == true)
        let directory = URL(fileURLWithPath: "/tmp")
        #expect(TransmissionClient.addArguments(["filename": "x"], directory, paused: false)["paused"] == false)
        #expect(TransmissionClient.addArguments(["filename": "x"], directory, paused: true)["paused"] == true)
    }

    /// Boş bir `files-wanted` / `files-unwanted` dizisi Transmission'da "bütün dosyalar" demektir: hiç gönderilmez.
    @Test func fileChoiceNeverSendsEmptyLists() {
        let all = TorrentFileChoice.arguments(wanted: [true, true, true])
        #expect(all["files-wanted"] == [0, 1, 2])
        #expect(all["files-unwanted"] == nil)
        #expect(all["priority-high"] == nil && all["priority-low"] == nil && all["priority-normal"] == nil)

        let some = TorrentFileChoice.arguments(wanted: [true, false, true], priorities: [.high, .normal, .low])
        #expect(some["files-wanted"] == [0, 2])
        #expect(some["files-unwanted"] == [1])
        #expect(some["priority-high"] == [0] && some["priority-normal"] == [1] && some["priority-low"] == [2])

        #expect(TorrentFileChoice.arguments(wanted: []).isEmpty)
    }

    /// `torrent-set` torrentin özetiyle gönderilir; boş dosya listesi hiçbir istek göndermez.
    @Test func clientSendsTorrentSet() async throws {
        let ok = FakeTransport.json(["result": "success", "arguments": [:]])
        let transport = FakeTransport([ok, ok, FakeTransport.json(["result": "file index out of range", "arguments": [:]])])
        let client = TransmissionClient(port: 9091, user: "u", password: "p", transport: transport)
        try await client.setFiles("abc", indices: [1, 3], wanted: false)
        try await client.setFiles("abc", indices: [], wanted: true)
        try await client.setPriority("abc", indices: [0], priority: .low)
        await #expect(throws: RPCError.engine("file index out of range")) {
            try await client.setFiles("abc", indices: [7], wanted: true)
        }
        let bodies = transport.recorded.map(\.body)
        #expect(bodies.count == 3)
        #expect(bodies[0]["method"] == "torrent-set")
        #expect(bodies[0]["arguments"]?["ids"] == ["abc"])
        #expect(bodies[0]["arguments"]?["files-unwanted"] == [1, 3])
        #expect(bodies[0]["arguments"]?["files-wanted"] == nil)
        #expect(bodies[1]["arguments"]?["priority-low"] == [0])
    }
}
