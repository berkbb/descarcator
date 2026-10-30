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

    /// - Parameter writable: Daemon'un kum havuzunda ayrıca yazabileceği klasörler (ör. testin disk görüntüsü, madde 67).
    static func startDaemon(_ workspace: Workspace, name: String, writable: [URL] = []) async throws -> Daemon {
        let downloads = try workspace.mkdir("\(name)/downloads")
        let config = workspace.url("\(name)/config")
        try LocalPeers.bindToLoopback(configDirectory: config)
        let peerPort = Int(try #require(LoopbackPort.free()))
        let service = TransmissionService(configDirectory: config)
        let settings = TransmissionConfiguration.Settings(peerPort: peerPort, portForwarding: false, dht: false, pex: false, lpd: false)
        _ = try await service.start(executable: try #require(vendoredEngine(.transmission)), downloadDirectory: downloads,
                                    settings: settings, sandbox: testSandbox(workspace, writable: writable), onExit: { _ in })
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
                                        bandwidthPriority: .low, honorsSessionLimits: false, peerLimit: 17)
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

    /// Madde 16: gönderim ve sıra ayarları settings.json'dan açılışta okunur, `session-set` ile çalışırken değişir; adlar
    /// paketteki daemon'un `session-get` çıktısıyla aynıdır.
    @Test(.enabled(if: vendoredEngine(.transmission) != nil))
    func seedingAndQueueSettingsReachTheDaemon() async throws {
        let workspace = try Workspace("torrent-queue-settings")
        let downloads = try workspace.mkdir("downloads")
        let config = workspace.url("config")
        try LocalPeers.bindToLoopback(configDirectory: config)
        let service = TransmissionService(configDirectory: config)
        var settings = TransmissionConfiguration.Settings(peerPort: Int(try #require(LoopbackPort.free())), portForwarding: false, dht: false,
                                                          pex: false, lpd: false, idleSeedingLimit: 45, seedQueueSize: 3, stalledMinutes: 12)
        _ = try await service.start(executable: try #require(vendoredEngine(.transmission)), downloadDirectory: downloads, settings: settings,
                                    sandbox: testSandbox(workspace), onExit: { _ in })
        do {
            let client = try #require(await service.client)
            func session() async throws -> JSONValue { try await client.call("session-get") }
            var read = try await session()
            #expect(read["idle-seeding-limit-enabled"] == true && read["idle-seeding-limit"]?.int == 45)
            #expect(read["seed-queue-enabled"] == true && read["seed-queue-size"]?.int == 3)
            #expect(read["queue-stalled-enabled"] == true && read["queue-stalled-minutes"]?.int == 12)

            settings.idleSeedingLimit = nil
            settings.seedQueueSize = 7
            settings.stalledMinutes = nil
            try await client.setSession(settings.sessionValues)
            read = try await session()
            #expect(read["idle-seeding-limit-enabled"] == false && read["idle-seeding-limit"]?.int == 30)
            #expect(read["seed-queue-enabled"] == true && read["seed-queue-size"]?.int == 7)
            #expect(read["queue-stalled-enabled"] == false)
        } catch {
            await service.stop()
            throw error
        }
        await service.stop()
    }

    /// Madde 17: uygulamanın seçtiği rastgele kapı (49152–65535) daemon'a verilir ve µTP gibi ayarlar değişince de kalır
    /// (Transmission'ın kendi rastgele kapısı bu değişikliklerde ayarlardaki kapıya dönerdi); µTP kapanınca yalnızca TCP kalır;
    /// eş sınırları okunur ve değişir. `port-test` çağrılmaz (dış hizmete bağlanır).
    @Test(.enabled(if: vendoredEngine(.transmission) != nil))
    func peerPortAndLimitsReachTheDaemon() async throws {
        let workspace = try Workspace("torrent-peers")
        let downloads = try workspace.mkdir("downloads")
        let config = workspace.url("config")
        try LocalPeers.bindToLoopback(configDirectory: config)
        let service = TransmissionService(configDirectory: config)
        let random = PeerPort.random()
        var settings = TransmissionConfiguration.Settings(peerPort: random, portForwarding: false, dht: false, pex: false, lpd: false,
                                                          utp: false, peerLimitGlobal: 321, peerLimitPerTorrent: 33)
        _ = try await service.start(executable: try #require(vendoredEngine(.transmission)), downloadDirectory: downloads, settings: settings,
                                    sandbox: testSandbox(workspace), onExit: { _ in })
        do {
            let client = try #require(await service.client)
            let port = try #require(try await client.peerPort())
            #expect(port == random && PeerPort.randomRange.contains(port))
            var read = try await client.call("session-get")
            #expect(read["peer-port-random-on-start"] == false && read["utp-enabled"] == false)
            #expect(read["preferred_transports"] == ["tcp"])
            #expect(read["peer-limit-global"]?.int == 321 && read["peer-limit-per-torrent"]?.int == 33)

            settings.utp = true
            settings.peerLimitGlobal = 400
            try await client.setSession(settings.sessionValues)
            read = try await client.call("session-get")
            #expect(read["peer-port"]?.int == port, "µTP değişince kapı değişmez")
            #expect(read["utp-enabled"] == true && read["peer-limit-global"]?.int == 400)

            // Rastgele kapı kapanınca ayarlanan kapı hemen kullanılır.
            let fixed = Int(try #require(LoopbackPort.free()))
            settings.peerPort = fixed
            try await client.setSession(settings.sessionValues)
            #expect(try await client.peerPort() == fixed)
        } catch {
            await service.stop()
            throw error
        }
        await service.stop()
    }

    /// Madde 15: `torrent-set-location` `move: true` veriyi taşır, `downloadDir` taşıma bitince değişir ve hedefte aynı adlı
    /// başka bir dosya varsa sormadan üzerine yazar (`rename(2)`). Bu yüzden uygulama hedefi taşımadan önce denetler.
    @Test(.enabled(if: vendoredEngine(.transmission) != nil))
    func movingDataOverwritesSameNamedFilesAtTheTarget() async throws {
        let workspace = try Workspace("torrent-move")
        let daemon = try await Self.startDaemon(workspace, name: "tek")
        do {
            let payload = pseudoRandomData(count: 200_000, seed: 31)
            let other = pseudoRandomData(count: 200_000, seed: 32)
            let source = try workspace.mkdir("tek/downloads/kaynak")
            let target = try workspace.mkdir("tek/downloads/hedef")
            try payload.write(to: source.appendingPathComponent("film.bin"))
            try other.write(to: target.appendingPathComponent("film.bin"))
            let torrent = TorrentFixture.make(name: "film.bin", data: payload)
            let hash = try await daemon.client.add(metainfo: torrent, directory: source).hash
            #expect(await eventually { (try? await daemon.client.torrents())?.compactMap(TransmissionMapper.transfer).first?.status == .seeding })
            try await daemon.client.setLocation([hash], to: target, move: true)
            let moved = await eventually {
                (try? await daemon.client.torrents(fields: ["hashString", "downloadDir"]).first?["downloadDir"]?.string) == target.path
            }
            #expect(moved)
            #expect(try Data(contentsOf: target.appendingPathComponent("film.bin")) == payload, "hedefteki başka dosyanın üzerine yazıldı")
            #expect(!FileManager.default.fileExists(atPath: source.appendingPathComponent("film.bin").path))
        } catch {
            await daemon.stop()
            throw error
        }
        await daemon.stop()
    }

    /// `AppModel.performNameCheck`'in sırası doğrulama işçisi meşgulken: duraklatılmış eklenen torrent eklenirken denetlenir
    /// ve işçi başka bir denetimdeyken bu denetim sırada bekler (durum 1). O sırada gönderilen `torrent-stop` ertelenir; denetim
    /// bitince durum durdurma uygulanmadan 0 olur, sonraki `torrent-start` ile torrent bir an gönderir ve bekleyen durdurma onu
    /// yeniden durdurur ("var olan veriyi kullan": veri tam, torrent durmuş; tam test koşularında
    /// `TorrentQueueAppTests.finishedSeedingLeavesTheListAndKeepsTheData` ve `AppModelTests.torrentLifecycleThroughTheModel`
    /// böyle kaldı). Ölçüldü: eski `stopAndWait` ile 12 eklemenin 8'i durmuş kaldı, biri yarım doğrulanmış; işçi boşken 0.
    /// `stopAndWait` denetimdeki torrente durdurma göndermez, denetimin bitmesini bekler: her ekleme gönderir ve öyle kalır.
    @Test(.enabled(if: vendoredEngine(.transmission) != nil))
    func aStopSentDuringTheAddCheckNeverCancelsTheStart() async throws {
        let workspace = try Workspace("torrent-stop-check")
        let daemon = try await Self.startDaemon(workspace, name: "tek")
        do {
            let client = daemon.client
            // İşçiyi meşgul tutan torrent: 256 MB seyrek dosya, özetleri tutmaz (her denetim yine bütün parçaları okur).
            let ballastFolder = try workspace.mkdir("tek/downloads/yuk")
            let (ballast, ballastHash) = TorrentFixture.makeUnchecked(name: "yuk.bin", length: 256 << 20)
            let ballastFile = ballastFolder.appendingPathComponent("yuk.bin")
            FileManager.default.createFile(atPath: ballastFile.path, contents: nil)
            let handle = try FileHandle(forWritingTo: ballastFile)
            try handle.truncate(atOffset: 256 << 20)
            try handle.close()
            _ = try await client.add(metainfo: ballast, directory: ballastFolder, paused: true)
            var checkedWhileQueued = 0
            for index in 0..<6 {
                let payload = pseudoRandomData(count: 294_912, seed: UInt64(200 + index))
                let target = try workspace.mkdir("tek/downloads/hedef-\(index)")
                try payload.write(to: target.appendingPathComponent("film-\(index).bin"))
                let staging = daemon.configDirectory.appendingPathComponent("adding/\(UUID().uuidString)", isDirectory: true)
                try await client.verify([ballastHash])
                let added = try await client.add(metainfo: TorrentFixture.make(name: "film-\(index).bin", data: payload),
                                                 directory: staging, paused: true)
                let early = try await client.torrents(fields: ["hashString", "status"], hashes: [added.hash]).first?["status"]?.int
                if early == 1 || early == 2 { checkedWhileQueued += 1 }
                // performNameCheck: durdur, hedefe al (taşımadan), doğrula, başlat.
                try await client.stopAndWait([added.hash])
                try await client.setLocation([added.hash], to: target)
                try await client.verify([added.hash])
                try await client.start([added.hash])
                #expect(await eventually(timeout: 30) {
                    (try? await client.torrents(fields: ["hashString", "status"], hashes: [added.hash]).first?["status"]?.int) == 6
                }, "ekleme \(index) göndermeye başlamadı")
                // Bekleyen bir durdurma bir sonraki 500 ms'lik turda gelirdi: birkaç tur sonra da gönderir.
                try await Task.sleep(for: .milliseconds(1_500))
                let final = try #require(try await client.torrents(fields: ["hashString", "status", "percentDone"], hashes: [added.hash]).first)
                #expect(final["status"]?.int == 6 && final["percentDone"]?.double == 1, "ekleme \(index): \(final)")
                try await client.remove([added.hash])
            }
            // Sınama gerçekten yarışı kurdu: eklemelerin çoğunda denetim işçinin arkasında bekliyordu.
            #expect(checkedWhileQueued >= 3, "the add check was queued in only \(checkedWhileQueued) of 6 adds")
        } catch {
            await daemon.stop()
            throw error
        }
        await daemon.stop()
    }

    /// Madde 22: Transmission'ın kendi yarım klasörü (`incomplete-dir`) kullanıcının dosyalarına dokunur, bu yüzden uygulama
    /// onu kapalı tutar ve yarım klasörü kendisi yönetir:
    /// eklenen torrentin dosyaları yarım klasörde de aranır (`tr_torrent::find_file`): hazırlık klasörüyle duraklatılmış
    /// eklenen torrent, yarım klasördeki aynı adlı başka bir dosyayı ".part" yapar. Bitince Transmission veriyi
    /// `set_location(download_dir, move: true)` ile taşır; bu yolun hedefteki aynı adlı dosyanın üzerine yazdığını
    /// `movingDataOverwritesSameNamedFilesAtTheTarget` gösterir.
    @Test(.enabled(if: vendoredEngine(.transmission) != nil))
    func transmissionIncompleteDirTouchesSameNamedFiles() async throws {
        let workspace = try Workspace("torrent-incomplete")
        try await Self.withSwarm(workspace) { seeder, leecher in
            let payload = pseudoRandomData(count: 300_000, seed: 41)
            let other = pseudoRandomData(count: 300_000, seed: 42)
            let torrent = TorrentFixture.make(name: "film.bin", data: payload)
            try workspace.write("seeder/downloads/film.bin", payload)
            _ = try await seeder.client.add(metainfo: torrent, directory: seeder.downloads)
            #expect(await eventually { (try? await seeder.client.torrents())?.compactMap(TransmissionMapper.transfer).first?.status == .seeding })
            func names(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

            // Yarım klasörde kullanıcının aynı adlı dosyası: hazırlık klasörüyle duraklatılmış ekleme onu ".part" yapar.
            let incomplete = leecher.downloads.appendingPathComponent("yarim", isDirectory: true)
            try FileManager.default.createDirectory(at: incomplete, withIntermediateDirectories: true)
            try other.write(to: incomplete.appendingPathComponent("film.bin"))
            try await leecher.client.setSession(["incomplete-dir-enabled": true, "incomplete-dir": .string(incomplete.path)])
            let staging = leecher.configDirectory.appendingPathComponent("adding/deneme", isDirectory: true)
            _ = try await leecher.client.add(metainfo: torrent, directory: staging, paused: true)
            #expect(await eventually { names(incomplete) == ["film.bin.part"] }, "yarım klasördeki dosya yeniden adlandırıldı")
            #expect(try Data(contentsOf: incomplete.appendingPathComponent("film.bin.part")) == other)
        }
    }

    /// Madde 18: sıra bütün torrentleri kapsar; `queue-move-*` ve `torrent-set` `queuePosition` sırayı uygulamanın planladığı
    /// gibi değiştirir; indirme sırası doluyken (1) bekleyen torrent `torrent-start-now` ile sırayı beklemeden başlar.
    /// Torrentlerin eşi yoktur (veri gelmez, ağa çıkılmaz).
    @Test(.enabled(if: vendoredEngine(.transmission) != nil))
    func queueOrderAndStartNow() async throws {
        let workspace = try Workspace("torrent-queue-order")
        let downloads = try workspace.mkdir("downloads")
        let config = workspace.url("config")
        try LocalPeers.bindToLoopback(configDirectory: config)
        let service = TransmissionService(configDirectory: config)
        let settings = TransmissionConfiguration.Settings(downloadQueueSize: 1, peerPort: Int(try #require(LoopbackPort.free())),
                                                          portForwarding: false, dht: false, pex: false, lpd: false)
        _ = try await service.start(executable: try #require(vendoredEngine(.transmission)), downloadDirectory: downloads, settings: settings,
                                    sandbox: testSandbox(workspace), onExit: { _ in })
        do {
            let client = try #require(await service.client)
            var hashes: [String] = []
            for index in 0..<4 {
                let torrent = TorrentFixture.make(name: "sira-\(index).bin", data: pseudoRandomData(count: 40_000, seed: UInt64(100 + index)))
                hashes.append(try await client.add(metainfo: torrent, directory: downloads, paused: false).hash)
            }
            #expect(try await client.queueOrder() == hashes)
            func statuses() async throws -> [String: Int] {
                Dictionary(uniqueKeysWithValues: try await client.torrents(fields: ["hashString", "status"]).compactMap { torrent in
                    torrent["hashString"]?.string.map { ($0, torrent["status"]?.int ?? -1) }
                })
            }
            // Sıra 1: ilki iner (4), öbürleri bekler (3).
            #expect(await eventually { (try? await statuses()) == [hashes[0]: 4, hashes[1]: 3, hashes[2]: 3, hashes[3]: 3] })

            try await client.moveInQueue([hashes[3]], .top)
            #expect(try await client.queueOrder() == [hashes[3], hashes[0], hashes[1], hashes[2]])
            try await client.moveInQueue([hashes[3]], .down)
            #expect(try await client.queueOrder() == [hashes[0], hashes[3], hashes[1], hashes[2]])
            try await client.setQueuePosition(hashes[0], 2)
            #expect(try await client.queueOrder() == [hashes[3], hashes[1], hashes[0], hashes[2]])
            // Uygulamanın planı (çıkar ve araya koy) daemon'da aynı sonucu verir.
            let target = [hashes[2], hashes[0], hashes[3], hashes[1]]
            let current = try await client.queueOrder()
            for change in QueueOrder.positionChanges(from: current, to: target) { try await client.setQueuePosition(change.id, change.position) }
            #expect(try await client.queueOrder() == target)

            // Hemen Sürdür: bekleyen torrent sıra dolu olsa da başlar.
            try await client.startNow([hashes[3]])
            #expect(await eventually { (try? await statuses())?[hashes[3]] == 4 })
            #expect(try await statuses()[hashes[0]] == 4, "sıradaki ilk torrent de iner")
        } catch {
            await service.stop()
            throw error
        }
        await service.stop()
    }

    /// Reflexion episode 46: hedef klasörde torrentle aynı adlı ama başka içerikli bir dosya varken Transmission 4.1.4
    /// - duraklatılmış eklemede onu hemen doğrular ve ".part" olarak yeniden adlandırır;
    /// - `torrent-rename-path` ile kullanıcının dosyasını da taşır;
    /// - `rename-partial-files` kapalıyken adını bırakır ama başlayan torrent içeriğinin üzerine yazar (ayar tek başına yetmez);
    /// - duraklatılmış magnette bilgi almaz (dosyaya dokunmaz), çalışan magnette bilgi gelir gelmez dosyayı ".part" yapar.
    /// Torrent önce boş bir hazırlık klasörüyle eklenip orada yeniden adlandırılır ve `move: false` ile hedefe alınırsa
    /// kullanıcının dosyasına hiç dokunulmaz, torrent yeni adla iner (uygulamanın yolu).
    @Test(.enabled(if: vendoredEngine(.transmission) != nil))
    func transmissionTouchesSameNamedFilesUnlessAddedElsewhere() async throws {
        let workspace = try Workspace("torrent-names")
        try await Self.withSwarm(workspace) { seeder, leecher in
            let payload = pseudoRandomData(count: 300_000, seed: 21)
            let other = pseudoRandomData(count: 300_000, seed: 22)
            let torrent = TorrentFixture.make(name: "film.bin", data: payload)
            let hash = try #require(try TorrentMetainfo.parse(torrent).infoHash)
            try workspace.write("seeder/downloads/film.bin", payload)
            _ = try await seeder.client.add(metainfo: torrent, directory: seeder.downloads)
            #expect(await eventually { (try? await seeder.client.torrents())?.compactMap(TransmissionMapper.transfer).first?.status == .seeding })
            // Her adım kendi alan daemon'uyla: aynı oturumda kaldırılıp yeniden eklenen torrent gönderenden bir dakikada
            // veri alamadı (ayrı daemon'la birkaç saniye).
            func step(_ name: String, _ body: (TransmissionClient, Daemon) async throws -> Void) async throws {
                let daemon = try await Self.startDaemon(workspace, name: name)
                do { try await body(daemon.client, daemon) } catch {
                    await daemon.stop()
                    throw error
                }
                await daemon.stop()
            }
            func folder(_ daemon: Daemon, _ name: String) throws -> URL {
                let url = daemon.downloads.appendingPathComponent(name, isDirectory: true)
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                try other.write(to: url.appendingPathComponent("film.bin"))
                return url
            }
            func names(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
            func metadata(_ client: TransmissionClient) async -> Double {
                (try? await client.torrents(fields: ["hashString", "metadataPercentComplete"]).first?["metadataPercentComplete"]?.double) ?? -1
            }
            let magnet = "magnet:?xt=urn:btih:\(hash)&dn=film.bin"

            // Duraklatılmış ekleme: kullanıcının dosyası ".part" olur (içerik aynı kalır); yeniden adlandırma onu da taşır.
            let client = leecher.client
            let paused = try folder(leecher, "duraklatilmis")
            _ = try await client.add(metainfo: torrent, directory: paused, paused: true)
            #expect(await eventually { names(paused) == ["film.bin.part"] })
            #expect(try Data(contentsOf: paused.appendingPathComponent("film.bin.part")) == other)
            #expect(try await client.renamePath(hash, path: "film.bin", to: "film 2.bin") == "film 2.bin")
            #expect(await eventually { names(paused) == ["film 2.bin.part"] })

            // `rename-partial-files` kapalı: ad kalır, başlayan torrent içeriğin üzerine yazar.
            try await step("ad-kalir") { client, daemon in
                try await client.setSession(["rename-partial-files": false])
                let kept = try folder(daemon, "ad-kalir")
                try LocalPeers.introduce(peerPort: seeder.peerPort, hash: hash, configDirectory: daemon.configDirectory)
                _ = try await client.add(metainfo: torrent, directory: kept, paused: true)
                try await Task.sleep(for: .seconds(1))
                let untouched = try Data(contentsOf: kept.appendingPathComponent("film.bin"))
                #expect(names(kept) == ["film.bin"] && untouched == other)
                try await client.start([hash])
                #expect(await eventually(timeout: 60) { (try? Data(contentsOf: kept.appendingPathComponent("film.bin"))) == payload },
                        "ad değişmese de içerik torrentinkiyle değişir")
            }

            // Magnet: duraklatılmışken bilgi gelmez; başlatılınca bilgiyle birlikte dosya ".part" olur.
            try await step("magnet") { client, daemon in
                let magnetFolder = try folder(daemon, "magnet")
                try LocalPeers.introduce(peerPort: seeder.peerPort, hash: hash, configDirectory: daemon.configDirectory)
                _ = try await client.add(link: magnet, directory: magnetFolder, paused: true)
                try await Task.sleep(for: .seconds(3))
                #expect(await metadata(client) == 0 && names(magnetFolder) == ["film.bin"])
                try await client.start([hash])
                #expect(await eventually { await metadata(client) == 1 })
                #expect(await eventually { names(magnetFolder).contains("film.bin.part") }, "bilgi gelince dosya yeniden adlandırılır")
            }

            // Hazırlık klasörüyle: bilgi gelince durdurulur, orada yeniden adlandırılır, `move: false` ile hedefe alınır.
            try await step("guvenli") { client, daemon in
                let safe = try folder(daemon, "guvenli")
                let staging = daemon.configDirectory.appendingPathComponent("adding/deneme", isDirectory: true)
                try LocalPeers.introduce(peerPort: seeder.peerPort, hash: hash, configDirectory: daemon.configDirectory)
                _ = try await client.add(link: magnet, directory: staging, paused: false)
                #expect(await eventually { await metadata(client) == 1 })
                // Durdurma ertelenir: beklenmeden gönderilen başlatma kaybolurdu.
                try await client.stopAndWait([hash])
                #expect(try await client.renamePath(hash, path: "film.bin", to: "film 2.bin") == "film 2.bin")
                try await client.setLocation([hash], to: safe)
                if FileManager.default.fileExists(atPath: staging.path) {
                    try FileManager.default.removeItem(at: staging)
                    try await client.verify([hash])
                }
                #expect(names(safe) == ["film.bin"])
                try await client.start([hash])
                #expect(await eventually(timeout: 60) { (try? Data(contentsOf: safe.appendingPathComponent("film 2.bin"))) == payload })
                #expect(names(safe) == ["film 2.bin", "film.bin"])
                #expect(try Data(contentsOf: safe.appendingPathComponent("film.bin")) == other, "kullanıcının dosyası bayt bayt aynı")
            }
        }
    }

    /// Gönderen ve alan daemon'u başlatır, gövdeyi çalıştırır ve gövde hata verse de ikisini durdurur (yetim kalmaz).
    static func withSwarm(_ workspace: Workspace, leecherWritable: [URL] = [], _ body: (Daemon, Daemon) async throws -> Void) async throws {
        let seeder = try await startDaemon(workspace, name: "seeder")
        let leecher: Daemon
        do { leecher = try await startDaemon(workspace, name: "leecher", writable: leecherWritable) } catch {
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
