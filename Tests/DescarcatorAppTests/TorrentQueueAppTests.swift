// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Grup 7 (madde 16, 18, 17, 15, 20, 22) uygulama üzerinden: paketteki gerçek motorlar, geçici klasörler, ağ yok
/// (torrentler izleyicisiz, DHT/PEX/LPD kapalı, gönderen yalnızca 127.0.0.1'de).
@Suite(.serialized, .enabled(if: allEnginesAvailable))
@MainActor
struct TorrentQueueAppTests {
    static let payload = Data((0..<294_912).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })

    static func names(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    static func daemonHashes(_ model: AppModel) async -> [String] {
        ((try? await model.transmission.client?.torrents(fields: ["hashString"])) ?? []).compactMap { $0["hashString"]?.string }
    }

    /// Madde 16: diskte verisi olan torrent ("var olan veriyi kullan") gönderirken oran sınırına (0) ulaşır ve Transmission onu
    /// durdurur. "Gönderim bitince listeden kaldır" açıkken listeden ve Transmission'dan kalkar, dosyası yerinde kalır;
    /// kapalıyken bitti olarak listede kalır.
    @Test func finishedSeedingLeavesTheListAndKeepsTheData() async throws {
        // Kendi günlüğü: zaman aşımı dökümü yalnızca bu koşunun başlama denetimi kayıtlarını gösterir (madde 146).
        let fixture = try await Fixture(appLog: AppLog(directory: nil))
        defer { await fixture.cleanUp() }
        let model = fixture.model
        // Balon 3 sn sonra kalkar; kaldırma beklemesi uzun sürebildiğinden gösterilen her balon kaydedilir (madde 157).
        var toasts: [String] = []
        model.toastObserver = { toasts.append($0.message) }
        fixture.settings.removeFinishedSeeding = true
        await model.launch()
        let client = try #require(await model.transmission.client)

        func seedUntilTheLimit(_ name: String, _ data: Data) async throws -> TransferID {
            try data.write(to: fixture.downloads.appendingPathComponent(name))
            let torrent = makeTorrent(name: name, data: data)
            let outcome = try await model.addTorrentChecked(.metainfo(torrent), to: fixture.downloads, starts: true, choice: .useExisting)
            guard case .added(let id, .placed) = outcome else {
                Issue.record("eklenemedi: \(outcome)")
                return TransferID(engine: .transmission, native: "")
            }
            // Oran sınırı 0: gönderen torrent bir sonraki denetimde (10 sn'de bir) sınıra ulaşır. Gönderirken verilir:
            // Transmission 4.1.4, sınırına zaten ulaşmış bir torrent başlarken oranını sınırsız yapar ("Restarted manually").
            #expect(await waitUntil(model, timeout: 30) { model.transfer(id)?.status == .seeding })
            try await client.set([id.native], ["seedRatioMode": 1, "seedRatioLimit": 0])
            return id
        }

        let removed = try await seedUntilTheLimit("film.bin", Self.payload)
        #expect(await waitUntil(model, timeout: 60) { model.transfer(removed) == nil && model.records[removed] == nil })
        #expect(toasts.contains(fixture.settings.t(.toastSeedingFinishedRemoved, "film.bin")), "\(toasts)")
        #expect(await !Self.daemonHashes(model).contains(removed.native))
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("film.bin")) == Self.payload, "veri yerinde kalır")

        fixture.settings.removeFinishedSeeding = false
        let kept = try await seedUntilTheLimit("klip.bin", Self.payload + Data("klip".utf8))
        #expect(await waitUntil(model, timeout: 60) { model.transfer(kept)?.status == .completed && model.transfer(kept)?.seedLimitReached == true })
        try await Task.sleep(for: .seconds(1))
        await model.refresh()
        #expect(model.transfer(kept)?.status == .completed)
        #expect(await Self.daemonHashes(model).contains(kept.native))
    }

    /// Madde 146: "var olan veriyi kullan" ile eklenen torrent tam test koşularında ara sıra verisi tam, durmuş kaldı.
    /// Başlama denetimi torrenti çalışır gördükten sonra test onu durdurur: hemen (ilk çalışır bakıştan sonra) ve geç (sabit
    /// bakışların sonuncusundan sonra, ~17,5 sn; denetim önceden burada biterdi). Denetim pencere boyunca baktığından ikisini de
    /// yeniden başlatır, uygulama günlüğüne adsız, özetsiz bir kayıt yazar ve pencere bitince biter. Kullanıcının hemen
    /// duraklattığı torrent ise durmuş kalır.
    @Test func aTorrentStoppedAfterItsStartIsStartedAgainButNeverAPausedOne() async throws {
        let log = AppLog(directory: nil)
        let fixture = try await Fixture(appLog: log)
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let client = try #require(await model.transmission.client)
        func status(_ id: TransferID) async -> Int? {
            try? await client.torrents(fields: ["hashString", "status"], hashes: [id.native]).first?["status"]?.int
        }
        func restartCount() -> Int { log.entries.filter { $0.category == .torrent && $0.message.contains("starting it again") }.count }
        // Denetimin torrenti çalışır gördüğü bakışlar: durdurma ancak denetim torrenti çalışır gördükten sonra gönderilir.
        var runningLooks: [TransferID: Int] = [:]
        model.startLookObserver = { id, running in if running { runningLooks[id, default: 0] += 1 } }
        func add(_ name: String, _ data: Data) async throws -> TransferID? {
            try data.write(to: fixture.downloads.appendingPathComponent(name))
            guard case .added(let id, .placed) = try await model.addTorrentChecked(.metainfo(makeTorrent(name: name, data: data)),
                                                                                     to: fixture.downloads, starts: true, choice: .useExisting)
            else { Issue.record("eklenemedi: \(name)"); return nil }
            return id
        }
        /// Denetim torrenti `looks` kez çalışır görünce durdurur; denetim onu yeniden başlatır. - Returns: Yeniden başlatmanın
        /// görüldüğü an (gerçek andan biraz sonra).
        func stopAfterRunningLooks(_ id: TransferID, _ looks: Int) async -> ContinuousClock.Instant {
            #expect(await Self.eventually(timeout: 120) { runningLooks[id, default: 0] >= looks }, "denetim \(looks) kez çalışır görmedi")
            let before = restartCount()
            try? await client.stop([id.native])
            #expect(await waitUntil(model, timeout: 30) { restartCount() == before + 1 }, "denetim yeniden başlatmadı")
            let restarted = ContinuousClock.now
            #expect(await waitUntil(model, timeout: 30) { model.transfer(id)?.status == .seeding })
            #expect(await Self.eventually(timeout: 10) { await status(id) == 6 })
            return restarted
        }

        guard let early = try await add("film.bin", Self.payload) else { return }
        _ = await stopAfterRunningLooks(early, 1)
        guard let late = try await add("klip.bin", Self.payload + Data("klip".utf8)) else { return }
        let lateRestart = await stopAfterRunningLooks(late, AppModel.startConfirmationDelays.count)
        #expect(model.startConfirmations[late] != nil, "yeniden başlatılan torrent çalışır görülse de denetim pencere boyunca sürer")

        // Kullanıcı duraklattı: denetim bir daha başlatmaz (bekleme sabit bakışların toplamından uzun).
        let other = Self.payload + Data("ikinci".utf8)
        guard let paused = try await add("ses.bin", other) else { return }
        // Duraklat yalnızca listedeki satırlara uygulanır (kullanıcı da yalnızca gördüğünü duraklatır); liste yenilemede kurulur
        // ve tam koşuda eklemeden sonra henüz yenilenmemiş olabilir.
        #expect(await waitUntil(model) { model.transfer(paused) != nil })
        model.pause([paused])
        #expect(await waitUntil(model) { model.transfer(paused)?.status == .completed })
        let window = AppModel.startConfirmationDelays.reduce(Duration.seconds(2), +)
        try await Task.sleep(for: window + .seconds(1))
        await model.refresh()
        #expect(model.transfer(paused)?.status == .completed)
        #expect(await status(paused) == 0)
        #expect(model.startConfirmations[paused] == nil)

        // Pencere son başlatmadan `startConfirmationCap` sonra biter; o süre içinde başka yeniden başlatma olmaz.
        let end = lateRestart + AppModel.startConfirmationCap + AppModel.startConfirmationInterval + .seconds(10)
        let remaining = Double((end - ContinuousClock.now).components.seconds)
        #expect(await Self.eventually(timeout: max(remaining, 1)) {
            model.startConfirmations[early] == nil && model.startConfirmations[late] == nil
        }, "denetim pencere bitince biter")
        #expect(restartCount() == 2)
        let entries = log.entries.filter { $0.category == .torrent && $0.message.contains("torrent the app started") }
        #expect(entries.count == 2 && entries.allSatisfy {
            !$0.message.contains("film") && !$0.message.contains("klip") && !$0.message.contains(early.native)
                && !$0.message.contains(late.native) && $0.detail == nil
        })
        #expect(await status(early) == 6)
        #expect(await status(late) == 6)
    }

    /// Madde 15: gönderen torrentin verisi kum havuzunun henüz kapsamadığı klasörlere taşınır (motor boşta: izinle yeniden
    /// başlar). Boş hedefe doğrudan; aynı adlı başka bir dosya olan hedefe soru ve "ikisini de tut" ile "film 2.bin" olarak
    /// (var olan dosyaya dokunulmaz); "yerine koy" ile var olan öğe önce (testin) Çöp Sepeti'ne. Taşınan verinin genişletilmiş
    /// öznitelikleri (karantina) korunur, torrent gönderimi sürer.
    @Test func moveDataNeverOverwritesAtTheTarget() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let trash = AppModelTests.FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = { try trash.move($0) }
        await model.launch()
        let other = Data((0..<294_912).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) })
        try Self.payload.write(to: fixture.downloads.appendingPathComponent("film.bin"))
        _ = DownloadQuarantine.apply(to: fixture.downloads.appendingPathComponent("film.bin"), agent: "Descarcator", origin: nil)
        guard case .added(let id, .placed) = try await model.addTorrentChecked(.metainfo(makeTorrent(name: "film.bin", data: Self.payload)),
                                                                                 to: fixture.downloads, starts: true, choice: .useExisting)
        else { Issue.record("eklenemedi"); return }
        #expect(await waitUntil(model, timeout: 30) { model.transfer(id)?.status == .seeding })

        // Boş hedef: sorulmadan taşınır.
        let first = fixture.root.appendingPathComponent("birinci", isDirectory: true)
        #expect(await model.prepareMoveData(id, to: first))
        #expect(model.alert == nil, "\(model.alert?.message ?? "")")
        #expect(try Data(contentsOf: first.appendingPathComponent("film.bin")) == Self.payload)
        #expect(!FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("film.bin").path))
        #expect(DownloadQuarantine.value(of: first.appendingPathComponent("film.bin")) != nil, "karantina korunur")
        #expect(model.records[id]?.directory == first.path)
        #expect(await waitUntil(model, timeout: 30) { model.transfer(id)?.status == .seeding && model.transfer(id)?.directory?.path == first.path })

        // Aynı adlı başka dosya: önce sorulur, "ikisini de tut" yeni adla taşır.
        let second = fixture.root.appendingPathComponent("ikinci", isDirectory: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        try other.write(to: second.appendingPathComponent("film.bin"))
        #expect(await !model.prepareMoveData(id, to: second))
        #expect(model.alert?.title == fixture.settings.t(.moveDataConflictTitle, "film.bin"))
        #expect(model.alert?.message == fixture.settings.t(.moveDataConflictMessage, "film 2.bin"))
        model.alert = nil
        #expect(await model.moveTorrentData(id, to: second, choice: .keepBoth))
        #expect(try Data(contentsOf: second.appendingPathComponent("film.bin")) == other, "var olan dosya bayt bayt aynı")
        #expect(try Data(contentsOf: second.appendingPathComponent("film 2.bin")) == Self.payload)
        #expect(model.shownToasts.last == fixture.settings.t(.toastTorrentKeptBoth, "film.bin", "film 2.bin"))
        #expect(await waitUntil(model, timeout: 30) { model.transfer(id)?.status == .seeding && model.transfer(id)?.name == "film 2.bin" })

        // Yerine koy: var olan "film 2.bin" önce Çöp Sepeti'ne.
        let third = fixture.root.appendingPathComponent("ucuncu", isDirectory: true)
        try FileManager.default.createDirectory(at: third, withIntermediateDirectories: true)
        try other.write(to: third.appendingPathComponent("film 2.bin"))
        #expect(await model.moveTorrentData(id, to: third, choice: .replace))
        #expect(trash.items.map(\.lastPathComponent) == ["film 2.bin"])
        #expect(try Data(contentsOf: third.appendingPathComponent("film 2.bin")) == Self.payload)
        #expect(Self.names(third) == ["film 2.bin"] && Self.names(second) == ["film.bin"])
        #expect(await waitUntil(model, timeout: 30) { model.transfer(id)?.status == .seeding })
    }

    /// Madde 513: ek izleyiciler çalışan Transmission'a yazılır, saklanır ve boş listeyle silinir; yeniden açılan
    /// ayarlar aynı listeyi verir. Adresler 127.0.0.1'dedir ve listede torrent yoktur: hiçbir duyuru yapılmaz.
    @Test func extraTrackersReachTheRunningEngine() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let client = try #require(await model.transmission.client)
        #expect(try await client.defaultTrackers() == "")

        let trackers = ["udp://127.0.0.1:9/announce", "http://127.0.0.1:9/announce"]
        fixture.settings.extraTrackers = trackers
        model.applyEngineSettings()
        #expect(await Self.eventually(timeout: 20) { (try? await client.defaultTrackers()) == trackers.joined(separator: "\n\n") })
        #expect(fixture.settings.transmissionSettings.extraTrackers == trackers)

        fixture.settings.extraTrackers = []
        model.applyEngineSettings()
        #expect(await Self.eventually(timeout: 20) { (try? await client.defaultTrackers()) == "" })
    }

    /// Madde 529: Ayarlar'da yazılıp bir saniye dolmadan çıkılırsa bekleyen ek izleyici metni çıkış yolunda ayara yazılır
    /// (geçerli adresler; geçersiz satırlar elenir) ve bir daha yazılmaz; bekleyen metin yoksa ayar değişmez.
    @Test func aPendingExtraTrackerEditIsStoredWhenTheAppQuits() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let stored = ["udp://127.0.0.1:9/announce"]
        fixture.settings.extraTrackers = stored
        model.flushPendingExtraTrackers()
        #expect(fixture.settings.extraTrackers == stored)

        model.pendingExtraTrackerText = "udp://127.0.0.1:9/announce\nhttp://127.0.0.1:9/announce\nbozuk satır"
        model.flushPendingExtraTrackers()
        #expect(fixture.settings.extraTrackers == ["udp://127.0.0.1:9/announce", "http://127.0.0.1:9/announce"])
        #expect(model.pendingExtraTrackerText == nil)

        fixture.settings.extraTrackers = stored
        model.flushPendingExtraTrackers()
        #expect(fixture.settings.extraTrackers == stored)
    }

    /// Madde 20 (ağa çıkmadan): liste kapalıyken hiç güncellenmez; http adresi uygulamada reddedilir ve daemon'a gitmez.
    /// Daemon'un indirme ve yükleme yolu (kum havuzundaki uygulama daemon'u, `blocklists/` kendi klasöründe) yalnızca bu test
    /// için doğrudan `session-set` ile verilen 127.0.0.1 http adresinden sınanır: Transmission https'te sertifikayı sistem
    /// güven deposuyla doğrular ve testin sertifikasına güvenmez. Haftalık güncelleme zamanı gelince başlar.
    @Test func blocklistUpdatesOnlyWhenEnabled() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let client = try #require(await model.transmission.client)
        await model.refresh()
        #expect(model.blocklistLastAttempt == nil && model.blocklistState == .idle, "kapalı liste hiç indirilmez")

        let www = fixture.root.appendingPathComponent("www", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        let rules = "Belge ağı 1:192.0.2.0-192.0.2.255\nBelge ağı 2:198.51.100.0-198.51.100.255\nBelge ağı 3:203.0.113.0-203.0.113.255\n"
        try Data(rules.utf8).write(to: www.appendingPathComponent("liste.p2p"))
        let (_, port) = try await fixture.serve(www)
        let plain = "http://127.0.0.1:\(port)/liste.p2p"

        fixture.settings.blocklistEnabled = true
        fixture.settings.blocklistURL = plain
        await model.updateBlocklist()
        #expect(model.blocklistState == .failed(fixture.settings.t(.settingsBlocklistInvalid)))
        #expect(try await client.blocklistSize() == 0 && fixture.settings.blocklistLastUpdate == nil)
        #expect(fixture.settings.transmissionSettings.blocklistURL == nil)

        try await client.setSession(["blocklist-enabled": true, "blocklist-url": .string(plain)])
        #expect(try await client.updateBlocklist() == 3)
        #expect(try await client.blocklistSize() == 3)
        let lists = model.transmission.configDirectory.appendingPathComponent("blocklists", isDirectory: true)
        #expect(!Self.names(lists).isEmpty, "liste daemon'un kendi klasöründe")

        // Haftalık: son güncelleme yeniyse beklenir; bir hafta geçince başlar (127.0.0.1:9, kapalı kapı: hata).
        fixture.settings.blocklistURL = "https://127.0.0.1:9/liste.p2p"
        fixture.settings.blocklistLastUpdate = Date()
        model.blocklistLastAttempt = nil
        model.updateBlocklistIfDue()
        #expect(model.blocklistLastAttempt == nil)
        fixture.settings.blocklistLastUpdate = Date().addingTimeInterval(-8 * 86_400)
        model.updateBlocklistIfDue()
        #expect(model.blocklistLastAttempt != nil)
        #expect(await Self.eventually(timeout: 60) { if case .failed = model.blocklistState { true } else { false } })
    }

    /// Madde 22: ekleme penceresi adı yarım indirme klasöründe de denetler ("ikisini de tut" ikisinde de boş bir ad seçer);
    /// hedef yarım klasörün kendisiyse yalnızca orası denetlenir. Motor gerekmez.
    @Test func addWindowChecksTheIncompleteFolderToo() throws {
        let root = DownloadTrash.resolved(FileManager.default.temporaryDirectory.appendingPathComponent("yarim-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: root) }
        let downloads = root.appendingPathComponent("indirilenler", isDirectory: true)
        let incomplete = root.appendingPathComponent("yarim", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: incomplete, withIntermediateDirectories: true)
        try Data("kullanıcının".utf8).write(to: incomplete.appendingPathComponent("film.bin"))
        try Data("ikinci".utf8).write(to: downloads.appendingPathComponent("film 2.bin"))
        let info = TorrentMetainfo(name: "film.bin", files: [TorrentMetainfo.File(path: "film.bin", length: 10)], isPrivate: false)
        var item = PendingTorrent(source: .file(root.appendingPathComponent("film.torrent"), Data(), info), destination: downloads,
                                  startNow: true, incompleteDirectory: incomplete)
        #expect(item.conflict?.name == "film.bin" && item.keptBothName == "film 3.bin")
        item.destination = incomplete
        item.checkNames()
        #expect(item.conflict?.name == "film.bin" && item.keptBothName == "film 2.bin")
        item.incompleteDirectory = nil
        item.destination = downloads
        item.checkNames()
        #expect(item.conflict == nil)
    }

    /// Madde 22: yarım indirme klasörü açıkken torrent orada iner (adı orada kullanılıyor: "film 2.bin"), indirme sürerken
    /// hedefte o adla bir dosya oluşur; bitince ad hedefte yeniden denetlenir ve veri "film 2 2.bin" olarak taşınır. Kullanıcının
    /// iki dosyası bayt bayt aynı kalır; karantina ve bitiş, taşındıktan sonra hedefteki öğeye uygulanır. Klasör kum havuzu
    /// izinlerine eklenir (motor boşken izinle yeniden başlar).
    @Test func incompleteFolderHoldsDownloadsUntilTheyFinish() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        try bindAppTransmissionToLoopback(fixture)
        await model.launch()
        let seeder = try await LocalSeeder(root: fixture.root)
        defer { await seeder.stop() }
        let torrent = makeTorrent(name: "film.bin", data: Self.payload)
        let hash = try #require(try TorrentMetainfo.parse(torrent).infoHash)
        try await seeder.seed(torrent, files: [("film.bin", Self.payload)])

        let incomplete = fixture.root.appendingPathComponent("yarim", isDirectory: true)
        try FileManager.default.createDirectory(at: incomplete, withIntermediateDirectories: true)
        let mine = Data((0..<1_000).map { UInt8(truncatingIfNeeded: $0 &* 3) })
        try mine.write(to: incomplete.appendingPathComponent("film.bin"))
        model.setIncompleteFolder(incomplete)
        #expect(model.requiredWritableFolders(for: .transmission).map(\.path).contains(incomplete.path))

        try seeder.introduce(hash, to: model)
        // Duraklatılmış eklenir: adlar denetlenip torrent yarım klasöre alındıktan sonra, indirme başlamadan hedefte aynı adlı
        // bir dosya oluşur (indirme sürerken oluşmasıyla aynı durum, zamanlamaya bağlı değil).
        guard case .added(let id, .placed(let renamed, _, _)) = try await model.addTorrentChecked(.metainfo(torrent), to: fixture.downloads, starts: false)
        else { Issue.record("eklenemedi"); return }
        #expect(renamed?.new == "film 2.bin")
        #expect(model.records[id]?.directory == incomplete.path && model.records[id]?.finalDirectory == fixture.downloads.path)
        let late = Data("indirme sürerken oluşan dosya".utf8)
        try late.write(to: fixture.downloads.appendingPathComponent("film 2.bin"))
        model.resume([id])

        #expect(await waitUntil(model, timeout: 90) { model.records[id]?.finalDirectory == nil && model.transfer(id)?.name == "film 2 2.bin" })
        #expect(await waitUntil(model, timeout: 30) { model.transfer(id)?.status == .seeding && model.transfer(id)?.directory?.path == fixture.downloads.path })
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("film 2 2.bin")) == Self.payload)
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("film 2.bin")) == late, "hedefteki dosya bayt bayt aynı")
        #expect(try Data(contentsOf: incomplete.appendingPathComponent("film.bin")) == mine, "yarım klasördeki dosya bayt bayt aynı")
        #expect(Self.names(incomplete) == ["film.bin"])
        #expect(model.shownToasts.contains(fixture.settings.t(.toastTorrentKeptBoth, "film 2.bin", "film 2 2.bin")))
        #expect(await waitUntil(model, timeout: 10) { DownloadQuarantine.value(of: fixture.downloads.appendingPathComponent("film 2 2.bin")) != nil })
        // Transmission'ın kendi yarım klasörü hep kapalıdır.
        #expect(try await model.transmission.client?.call("session-get")["incomplete-dir-enabled"] == false)
    }

    /// Koşul gerçekleşene kadar bekler (motor sorguları için).
    static func eventually(timeout: TimeInterval = 20, _ condition: () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return await condition()
    }

    /// Madde 18: iki duraklatılmış torrent ve iki duraklatılmış bağlantı (aria2, 127.0.0.1:9; hiç bağlanılmaz). Menüden ve
    /// sürükleyerek taşımak listeyi değiştirir, kaydedilir; her motor yalnızca kendi aktarımlarının sırasını görünen sıraya
    /// göre alır. Hemen Sürdür torrenti `torrent-start-now` ile başlatır, bağlantıyı listenin ve aria2'nin en üstüne alır.
    @Test func listOrderDrivesEachEngineQueue() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let torrents = try #require(await model.transmission.client)
        let links = try #require(await model.aria2.client)
        var ids: [TransferID] = []
        for index in 0..<2 {
            let torrent = makeTorrent(name: "sira-\(index).bin", data: Self.payload + Data([UInt8(index)]))
            guard case .added(let id, .placed) = try await model.addTorrentChecked(.metainfo(torrent), to: fixture.downloads, starts: false)
            else { Issue.record("torrent eklenemedi"); return }
            ids.append(id)
        }
        for index in 0..<2 {
            let source = "http://127.0.0.1:9/bag-\(index).bin"
            let gid = try await links.addURIs([source], directory: fixture.downloads, paused: true)
            let id = TransferID(engine: .aria2, native: gid)
            model.insertRecord(TransferRecord(id: id, name: "bag-\(index).bin", status: .paused, source: source,
                                              directory: fixture.downloads.path, sawIncomplete: true))
            ids.append(id)
        }
        let (t0, t1, g0, g1) = (ids[0], ids[1], ids[2], ids[3])
        await model.refresh()
        #expect(model.transfers.map(\.id) == [t0, t1, g0, g1])

        // Bağlantı en üste: aria2'nin sırası değişir, Transmission'ınki değişmez.
        model.moveInQueue([g1], .top)
        #expect(model.transfers.map(\.id) == [g1, t0, t1, g0])
        #expect(await Self.eventually { (try? await links.waitingOrder()) == [g1.native, g0.native] })
        #expect(try await torrents.queueOrder() == [t0.native, t1.native])
        #expect(!model.canMove([g1], .top) && !model.canMove([g1], .up) && model.canMove([g1], .down))

        // Torrent bir yukarı: yalnızca torrentlerin sırası değişir.
        model.moveInQueue([t1], .up)
        #expect(model.transfers.map(\.id) == [g1, t1, t0, g0])
        #expect(await Self.eventually { (try? await torrents.queueOrder()) == [t1.native, t0.native] })

        // Sürükleme: son satır en üste.
        model.moveVisibleTransfers(fromOffsets: IndexSet([3]), toOffset: 0)
        #expect(model.transfers.map(\.id) == [g0, g1, t1, t0])
        #expect(await Self.eventually { (try? await links.waitingOrder()) == [g0.native, g1.native] })

        // Sıra kaydedilir: yeniden açılan liste aynı sırada.
        guard case .loaded(let saved) = TransferRecordStore(url: model.supportDirectory.appendingPathComponent("transfers.json")).load()
        else { Issue.record("kayıtlar okunamadı"); return }
        #expect(saved.sorted { $0.queueKey < $1.queueKey }.map(\.id) == [g0, g1, t1, t0])

        // Süzgeçte taşıma: yalnızca torrentler görünürken t0 en üste; bağlantılar yerinde kalır.
        model.searchText = "sira"
        model.moveInQueue([t0], .top)
        model.searchText = ""
        #expect(model.transfers.map(\.id) == [g0, g1, t0, t1])
        #expect(await Self.eventually { (try? await torrents.queueOrder()) == [t0.native, t1.native] })

        // Hemen Sürdür: torrent sırayı beklemeden başlar; bağlantı listenin ve aria2'nin en üstüne geçer.
        model.resumeNow([t1, g1])
        #expect(model.transfers.first?.id == g1)
        #expect(await waitUntil(model) { model.transfer(t1)?.status == .downloading })
        #expect(model.records[g1]?.queueKey == 0)
    }
}
