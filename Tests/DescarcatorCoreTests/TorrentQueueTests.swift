// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Grup 7 (madde 16, 18, 17, 20, 22): gönderim ve sıra ayarları, sıra düzeni, eş kapısı ve sınırları, engelleme listesi.
/// Daemon'a gitmeyen denetimler; gerçek daemon `TorrentLiveTests`'tedir.
@Suite struct TorrentQueueTests {
    /// transmission-daemon 4.1.4'ün `torrent-get` çıktısından (2026-10-26): gönderim sırasında bekleyen (5), durgun
    /// (`isStalled`) ve oran sınırına ulaşıp duran (`isFinished`) torrentler.
    static func torrent(_ values: [String: JSONValue]) -> JSONValue {
        var torrent: [String: JSONValue] = [
            "hashString": "6a5a8fb2c4f5d0e1a3b4c5d6e7f8091a2b3c4d5e", "name": "film.bin", "status": 6, "error": 0, "errorString": "",
            "totalSize": 294_912, "sizeWhenDone": 294_912, "leftUntilDone": 0, "percentDone": 1.0, "metadataPercentComplete": 1.0,
            "rateDownload": 0, "rateUpload": 0, "eta": -1, "uploadedEver": 0, "uploadRatio": 0.0, "peersConnected": 0,
            "peersSendingToUs": 0, "peersGettingFromUs": 0, "downloadDir": "/tmp/dl", "addedDate": 1_792_990_000, "doneDate": 0,
            "magnetLink": "magnet:?xt=urn:btih:6a5a8fb2c4f5d0e1a3b4c5d6e7f8091a2b3c4d5e&dn=film.bin", "queuePosition": 0,
            "isFinished": false, "downloadedEver": 0, "isStalled": false,
        ]
        torrent.merge(values) { _, new in new }
        return .object(torrent)
    }

    /// 5 gönderim sırası (gönderiliyor sayılır, notla); durgun torrent notu; sınıra ulaşıp duran torrent bitti ve işaretli.
    @Test func mapsSeedQueueStalledAndFinishedTorrents() throws {
        let queued = try #require(TransmissionMapper.transfer(from: Self.torrent(["status": 5])))
        #expect(queued.status == .seeding && queued.noteKey == .queuedToSeed && !queued.seedLimitReached)
        let stalled = try #require(TransmissionMapper.transfer(from: Self.torrent(["status": 4, "leftUntilDone": 100, "percentDone": 0.5,
                                                                                    "isStalled": true])))
        #expect(stalled.status == .downloading && stalled.noteKey == .stalled)
        // Duraklatılmış torrent durgun sayılmaz (Transmission yalnızca etkin torrentte hesaplar; yine de not gösterilmez).
        #expect(TransmissionMapper.transfer(from: Self.torrent(["status": 0, "isStalled": true]))?.noteKey == nil)
        let finished = try #require(TransmissionMapper.transfer(from: Self.torrent(["status": 0, "isFinished": true])))
        #expect(finished.status == .completed && finished.seedLimitReached && finished.noteKey == nil)
        // Elle durdurulan gönderim sınıra ulaşmamıştır.
        #expect(TransmissionMapper.transfer(from: Self.torrent(["status": 0]))?.seedLimitReached == false)
        // Hatalı torrentte not gösterilmez (hata metni gösterilir).
        #expect(TransmissionMapper.transfer(from: Self.torrent(["status": 4, "error": 3, "isStalled": true]))?.noteKey == nil)
        #expect(TransmissionClient.listFields.contains("isStalled") && TransmissionClient.listFields.contains("isFinished"))
    }

    /// Boşta kalma sınırı, gönderim sırası ve durgun torrentler settings.json'a ve `session-set`'e aynı adlarla yazılır;
    /// kapalıyken değer korunur, sınırlar dışındaki değerler oturtulur.
    @Test func seedingAndQueueSettingsAreWrittenAndClamped() {
        let on = TransmissionConfiguration.Settings(idleSeedingLimit: 45, seedQueueSize: 3, stalledMinutes: 12).sessionValues
        #expect(on["idle-seeding-limit-enabled"] == true && on["idle-seeding-limit"]?.int == 45)
        #expect(on["seed-queue-enabled"] == true && on["seed-queue-size"]?.int == 3)
        #expect(on["queue-stalled-enabled"] == true && on["queue-stalled-minutes"]?.int == 12)

        let off = TransmissionConfiguration.Settings(idleSeedingLimit: nil, seedQueueSize: nil, stalledMinutes: nil).sessionValues
        #expect(off["idle-seeding-limit-enabled"] == false && off["idle-seeding-limit"]?.int == 30)
        #expect(off["seed-queue-enabled"] == false && off["seed-queue-size"]?.int == 10)
        #expect(off["queue-stalled-enabled"] == false && off["queue-stalled-minutes"]?.int == 30)

        let wild = TransmissionConfiguration.Settings(idleSeedingLimit: 0, seedQueueSize: 500, stalledMinutes: 99_999).sessionValues
        #expect(wild["idle-seeding-limit"]?.int == 1 && wild["seed-queue-size"]?.int == 50 && wild["queue-stalled-minutes"]?.int == 1_440)

        // Transmission'ın varsayılanı: durgun torrentler 30 dakikada sıradan çıkar.
        #expect(TransmissionConfiguration.Settings().stalledMinutes == 30)
        let file = TransmissionConfiguration.settings(existing: nil, port: 5000, user: "u", password: "p",
                                                      downloadDirectory: URL(fileURLWithPath: "/tmp/dl"),
                                                      settings: TransmissionConfiguration.Settings(idleSeedingLimit: 45, seedQueueSize: 3))
        #expect(file["idle-seeding-limit-enabled"] == true && file["idle-seeding-limit"]?.int == 45)
        #expect(file["seed-queue-enabled"] == true && file["seed-queue-size"]?.int == 3)
        #expect(file["queue-stalled-enabled"] == true)
    }

    // MARK: Madde 17

    /// µTP ve eş sınırları settings.json'a ve `session-set`'e aynı adlarla yazılır, sınırlar oturtulur. Transmission'ın kendi
    /// rastgele kapısı hep kapalıdır: rastgele kapıyı uygulama seçer (`PeerPort.random`) ve `peer-port` olarak verir.
    @Test func peerSettingsAreWrittenAndClamped() {
        let values = TransmissionConfiguration.Settings(peerPort: 51_515, utp: false, peerLimitGlobal: 321, peerLimitPerTorrent: 33).sessionValues
        #expect(values["peer-port"]?.int == 51_515 && values["peer-port-random-on-start"] == nil)
        #expect(values["utp-enabled"] == false && values["peer-limit-global"]?.int == 321 && values["peer-limit-per-torrent"]?.int == 33)
        let wild = TransmissionConfiguration.Settings(peerLimitGlobal: 0, peerLimitPerTorrent: 99_999).sessionValues
        #expect(wild["peer-limit-global"]?.int == 1 && wild["peer-limit-per-torrent"]?.int == 1_000)
        let file = TransmissionConfiguration.settings(existing: ["peer-port-random-on-start": true], port: 5000, user: "u", password: "p",
                                                      downloadDirectory: URL(fileURLWithPath: "/tmp/dl"),
                                                      settings: TransmissionConfiguration.Settings(peerPort: 50_001))
        #expect(file["peer-port-random-on-start"] == false && file["peer-port"]?.int == 50_001)
        #expect(file["peer-limit-global"]?.int == 200 && file["peer-limit-per-torrent"]?.int == 50 && file["utp-enabled"] == true)

        // Rastgele kapı Transmission'ın aralığından ve boş olanlardan seçilir.
        var tried: [Int] = []
        let picked = PeerPort.random { port in
            tried.append(port)
            return tried.count == 3
        }
        #expect(PeerPort.randomRange.contains(picked) && tried.count == 3 && picked == tried.last)
        #expect(PeerPort.randomRange.contains(PeerPort.random { _ in false }))
        #expect(!PeerPort.isAvailable(0) && !PeerPort.isAvailable(70_000))
    }

    /// `port-test`: yanıttaki `port-is-open` okunur; hizmete ulaşılamazsa Transmission'ın hata metni gelir. Gerçek sınama
    /// testlerde hiç yapılmaz (Transmission'ın dış hizmetine bağlanır).
    @Test func portTestReadsTheDaemonAnswer() async throws {
        let transport = FakeTransport([
            FakeTransport.json(["result": "success", "arguments": ["port-is-open": true, "ip_protocol": "ipv4"]]),
            FakeTransport.json(["result": "success", "arguments": ["port-is-open": false, "ip_protocol": "ipv6"]]),
            FakeTransport.json(["result": "Couldn't test port: Couldn't resolve host name (6)", "arguments": [:]]),
            FakeTransport.json(["result": "success", "arguments": [:]]),
            FakeTransport.json(["result": "success", "arguments": ["peer-port": 61_234]]),
        ])
        let client = TransmissionClient(port: 9091, user: "u", password: "p", transport: transport)
        #expect(try await client.portTest())
        #expect(try await !client.portTest())
        await #expect(throws: RPCError.engine("Couldn't test port: Couldn't resolve host name (6)")) { try await client.portTest() }
        await #expect(throws: RPCError.invalidResponse) { try await client.portTest() }
        #expect(try await client.peerPort() == 61_234)
        let bodies = transport.recorded.map(\.body)
        #expect(bodies[0]["method"] == "port-test" && bodies[0]["arguments"] == [:])
        #expect(bodies[4]["method"] == "session-get" && bodies[4]["arguments"]?["fields"] == ["peer-port"])
    }

    /// Torrentin eş sınırı (`peer-limit`) gerçek çıktıdan okunur, `torrent-set`'e yazılır ve oturtulur.
    @Test func perTorrentPeerLimit() throws {
        let options = try #require(TransmissionMapper.detail(from: try TransmissionFixtures.torrent(TransmissionFixtures.leecher)).options)
        #expect(options.peerLimit == 50 && TorrentOptions.fields.contains("peer-limit"))
        #expect(TorrentOptions(peerLimit: 17).values["peer-limit"]?.int == 17)
        #expect(TorrentOptions(peerLimit: 0).clamped.peerLimit == 1 && TorrentOptions(peerLimit: 5_000).values["peer-limit"]?.int == 1_000)
    }

    // MARK: Madde 513

    /// Ek izleyiciler: yalnızca http, https ve udp adresleri, kullanıcı adı ve parola olmadan; yinelenenler bir kez,
    /// kullanılmayan satırlar adıyla. Transmission'a ayrı katmanlar olarak (aralarında boş satır) yazılır; boş liste siler.
    @Test func extraTrackersKeepOnlyValidAddresses() {
        let text = """
          udp://tracker.example.org:1337/announce
        https://tracker.example.net/announce

        udp://tracker.example.org:1337/announce
        ftp://tracker.example.org/announce
        https://user:secret@tracker.example.net/announce
        http://
        not an address
        HTTP://tracker.example.com:6969/announce
        """
        let parsed = ExtraTrackers.parse(text)
        #expect(parsed.addresses == ["udp://tracker.example.org:1337/announce", "https://tracker.example.net/announce",
                                     "HTTP://tracker.example.com:6969/announce"])
        #expect(parsed.rejected == ["ftp://tracker.example.org/announce", "https://user:secret@tracker.example.net/announce",
                                    "http://", "not an address"])
        #expect(ExtraTrackers.parse("").addresses.isEmpty && ExtraTrackers.parse(" \n\n").rejected.isEmpty)

        let many = (0..<(ExtraTrackers.maxCount + 5)).map { "udp://t\($0).example.org:6969/announce" }
        let capped = ExtraTrackers.parse(many.joined(separator: "\n"))
        #expect(capped.addresses.count == ExtraTrackers.maxCount && capped.rejected.count == 5)
        #expect(ExtraTrackers.parse("udp://" + String(repeating: "a", count: ExtraTrackers.maxAddressLength) + ".example.org/").addresses.isEmpty)

        let on = TransmissionConfiguration.Settings(extraTrackers: parsed.addresses + ["ftp://bad.example.org/"]).sessionValues
        #expect(on["default-trackers"] == "udp://tracker.example.org:1337/announce\n\nhttps://tracker.example.net/announce\n\nHTTP://tracker.example.com:6969/announce")
        #expect(TransmissionConfiguration.Settings().sessionValues["default-trackers"] == "")
        #expect(SettingsTransfer.isNeverExported("extraTrackers"))
    }

    // MARK: Madde 20

    /// Engelleme listesinin adresi yalnızca https olabilir: düz http, başka şemalar, sunucusuz adresler, kullanıcı adı ya da
    /// parola içeren adresler ve satır sonu reddedilir; geçersiz adres Transmission'a hiç yazılmaz (liste kapalı kalır).
    @Test func blocklistAcceptsOnlyHTTPSAddresses() {
        #expect(Blocklist.validatedURL(" https://lists.example.org/level1.gz ")?.absoluteString == "https://lists.example.org/level1.gz")
        #expect(Blocklist.validatedURL("HTTPS://lists.example.org/p2p?list=bt_level1&fileformat=p2p&archiveformat=gz") != nil)
        for bad in ["http://lists.example.org/level1.gz", "ftp://lists.example.org/l.gz", "https://", "https:///yol", "lists.example.org/l.gz",
                    "https://user:secret@lists.example.org/l.gz", "https://lists.example.org/a b", "https://lists.example.org/a\nb", "",
                    "file:///etc/hosts", "https://" + String(repeating: "a", count: 2_100) + ".org"] {
            #expect(Blocklist.validatedURL(bad) == nil, "\(bad)")
        }
        let on = TransmissionConfiguration.Settings(blocklistURL: URL(string: "https://lists.example.org/level1.gz")).sessionValues
        #expect(on["blocklist-enabled"] == true && on["blocklist-url"] == "https://lists.example.org/level1.gz")
        let plain = TransmissionConfiguration.Settings(blocklistURL: URL(string: "http://lists.example.org/level1.gz"))
        #expect(plain.blocklistURL == nil && plain.sessionValues["blocklist-enabled"] == false && plain.sessionValues["blocklist-url"] == nil)

        let now = Date(timeIntervalSince1970: 1_793_000_000)
        #expect(Blocklist.isDue(lastUpdate: nil, now: now))
        #expect(!Blocklist.isDue(lastUpdate: now.addingTimeInterval(-6 * 86_400), now: now))
        #expect(Blocklist.isDue(lastUpdate: now.addingTimeInterval(-7 * 86_400), now: now))
        #expect(Blocklist.isDue(lastUpdate: now.addingTimeInterval(86_400), now: now), "saat geri alındıysa yeniden güncellenir")
    }

    /// `blocklist-update` yüklenen kural sayısını döndürür; indirme hatası Transmission'ın metniyle gelir.
    @Test func blocklistUpdateReadsTheRuleCount() async throws {
        let transport = FakeTransport([
            FakeTransport.json(["result": "success", "arguments": ["blocklist-size": 3]]),
            FakeTransport.json(["result": "Couldn't fetch blocklist: Couldn't connect to server (7)", "arguments": [:]]),
        ])
        let client = TransmissionClient(port: 9091, user: "u", password: "p", transport: transport)
        #expect(try await client.updateBlocklist() == 3)
        await #expect(throws: RPCError.engine("Couldn't fetch blocklist: Couldn't connect to server (7)")) { try await client.updateBlocklist() }
        #expect(transport.recorded.first?.body["method"] == "blocklist-update")
    }

    // MARK: Madde 18

    /// En üst, yukarı, aşağı, en alt: seçilenler kendi aralarındaki sırayı korur; sınırda olan yerinde kalır.
    @Test func movesKeepTheSelectionTogether() {
        let list = ["a", "b", "c", "d", "e"]
        #expect(QueueOrder.moving(["c", "e"], in: list, .top) == ["c", "e", "a", "b", "d"])
        #expect(QueueOrder.moving(["c", "e"], in: list, .bottom) == ["a", "b", "d", "c", "e"])
        #expect(QueueOrder.moving(["c", "e"], in: list, .up) == ["a", "c", "b", "e", "d"])
        #expect(QueueOrder.moving(["a", "c"], in: list, .up) == ["a", "c", "b", "d", "e"])
        #expect(QueueOrder.moving(["d", "e"], in: list, .down) == list)
        #expect(QueueOrder.moving(["b", "d"], in: list, .down) == ["a", "c", "b", "e", "d"])
        #expect(QueueOrder.moving(["x"], in: list, .top) == list)
        // Sürükleme: SwiftUI `onMove` dizinleri (hedef taşımadan önceki dizindir).
        #expect(QueueOrder.moving(fromOffsets: IndexSet([4]), toOffset: 0, in: list) == ["e", "a", "b", "c", "d"])
        #expect(QueueOrder.moving(fromOffsets: IndexSet([0]), toOffset: 5, in: list) == ["b", "c", "d", "e", "a"])
        #expect(QueueOrder.moving(fromOffsets: IndexSet([0, 2]), toOffset: 4, in: list) == ["b", "d", "a", "c", "e"])
        #expect(QueueOrder.moving(fromOffsets: IndexSet([1]), toOffset: 2, in: list) == list)
    }

    /// Süzgeçte yapılan taşıma bütün listede yalnızca görünenlerin yerlerini yeniden doldurur.
    @Test func filteredMovesOnlyRefillTheShownSlots() {
        let full = ["t1", "a1", "t2", "r1", "t3"]
        // "Gönderiliyor" süzgecinde yalnızca torrentler görünür; t3 en üste.
        let shown = QueueOrder.moving(["t3"], in: ["t1", "t2", "t3"], .top)
        #expect(QueueOrder.merging(shown, into: full) == ["t3", "a1", "t1", "r1", "t2"])
        #expect(QueueOrder.merging([], into: full) == full)
    }

    /// Motor sırasını hedefe getiren adımlar (çıkar ve araya koy) en azdır ve uygulanınca hedefi verir; hedefte olmayan
    /// öğeler (başka motorların ya da listede olmayan torrentler) yerinde kalır.
    @Test func positionChangesReachTheTargetWithFewSteps() {
        func apply(_ current: [String], _ changes: [(id: String, position: Int)]) -> [String] {
            var state = current
            for change in changes {
                state.removeAll { $0 == change.id }
                state.insert(change.id, at: change.position)
            }
            return state
        }
        let current = ["a", "b", "c", "d", "e"]
        let bottomToTop = QueueOrder.positionChanges(from: current, to: ["e", "a", "b", "c", "d"])
        #expect(bottomToTop.map(\.id) == ["e"] && bottomToTop.map(\.position) == [0])
        let topToBottom = QueueOrder.positionChanges(from: current, to: ["b", "c", "d", "e", "a"])
        #expect(apply(current, topToBottom) == ["b", "c", "d", "e", "a"])
        #expect(topToBottom.count <= 4)
        #expect(QueueOrder.positionChanges(from: current, to: current).isEmpty)
        // Hedef yalnızca bir kısmı söyler; motorda olmayan "x" atlanır, "c" ile "e" yerlerinde.
        let partial = QueueOrder.positionChanges(from: current, to: ["d", "x", "a"])
        #expect(apply(current, partial) == ["d", "b", "c", "a", "e"])
        let shuffled = ["c", "e", "a", "d", "b"]
        #expect(apply(current, QueueOrder.positionChanges(from: current, to: shuffled)) == shuffled)
    }

    /// İstemciler sıra yöntemlerini gerçek adlarla çağırır: `queue-move-top`, `torrent-set` `queuePosition`,
    /// `torrent-start-now`; aria2 `changePosition` (`POS_SET`) ve `tellWaiting`.
    @Test func queueRequestsUseTheEngineMethods() async throws {
        let ok = FakeTransport.json(["result": "success", "arguments": [:]])
        let transport = FakeTransport([ok, ok, ok])
        let client = TransmissionClient(port: 9091, user: "u", password: "p", transport: transport)
        try await client.moveInQueue(["h1", "h2"], .top)
        try await client.setQueuePosition("h1", 3)
        try await client.startNow(["h2"])
        try await client.startNow([])
        let bodies = transport.recorded.map(\.body)
        #expect(bodies.count == 3)
        #expect(bodies[0]["method"] == "queue-move-top" && bodies[0]["arguments"]?["ids"] == ["h1", "h2"])
        #expect(bodies[1]["method"] == "torrent-set" && bodies[1]["arguments"]?["queuePosition"]?.int == 3)
        #expect(bodies[2]["method"] == "torrent-start-now" && bodies[2]["arguments"]?["ids"] == ["h2"])
        #expect(QueueMove.allCases.map(\.transmissionMethod) == ["queue-move-top", "queue-move-up", "queue-move-down", "queue-move-bottom"])

        let aria2 = FakeTransport([FakeTransport.json(["jsonrpc": "2.0", "id": "1", "result": 0]),
                                   FakeTransport.json(["jsonrpc": "2.0", "id": "2", "result": [["gid": "g2"], ["gid": "g1"]]])])
        let links = Aria2Client(port: 6800, secret: "s", transport: aria2)
        #expect(try await links.changePosition("g2", to: 0) == 0)
        #expect(try await links.waitingOrder() == ["g2", "g1"])
        let calls = aria2.recorded.map(\.body)
        #expect(calls[0]["method"] == "aria2.changePosition" && calls[0]["params"] == ["token:s", "g2", 0, "POS_SET"])
        #expect(calls[1]["method"] == "aria2.tellWaiting" && calls[1]["params"]?.array?.count == 4)
    }

    /// Eski kayıtlarda yer yoktur (eklenme zamanı kullanılır); yer kaydedilir ve geri okunur.
    @Test func queueOrderIsPersistedAndOptional() throws {
        let added = Date(timeIntervalSince1970: 1_792_000_000)
        var record = TransferRecord(id: TransferID(engine: .aria2, native: "g"), name: "n", status: .queued, addedAt: added)
        #expect(record.queueKey == added.timeIntervalSince1970)
        record.queueOrder = 2
        record.finalDirectory = "/Users/biri/İndirilenler"
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(TransferRecord.self, from: encoder.encode(record))
        #expect(decoded.queueOrder == 2 && decoded.queueKey == 2 && decoded.finalDirectory == "/Users/biri/İndirilenler")
        let old = try decoder.decode(TransferRecord.self, from: Data(#"{"id":{"engine":"aria2","native":"g"},"addedAt":"2026-10-20T10:00:00Z"}"#.utf8))
        #expect(old.queueOrder == nil && old.finalDirectory == nil)
    }
}
