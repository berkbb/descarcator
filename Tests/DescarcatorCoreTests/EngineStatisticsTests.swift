// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// İstatistikler (madde 25): motorların yanıtları (paketteki motorlardan alındı, 2026-10-27), uygulamanın saydığı aria2 ve
/// rclone toplamları ve geriye uyumlu kayıt dosyası.
@Suite struct EngineStatisticsTests {
    @Test func transmissionSessionStatsAreRead() throws {
        let json = try JSONValue.decode(Data(#"""
        {"activeTorrentCount":1,"cumulative-stats":{"downloadedBytes":5368709120,"filesAdded":12,"secondsActive":86400,"sessionCount":7,"uploadedBytes":1073741824},"current-stats":{"downloadedBytes":300000,"filesAdded":1,"secondsActive":10,"sessionCount":1,"uploadedBytes":0},"downloadSpeed":2048,"pausedTorrentCount":0,"torrentCount":1,"uploadSpeed":0}
        """#.utf8))
        let stats = TransmissionSessionStats(json)
        #expect(stats.current == .init(downloadedBytes: 300_000, uploadedBytes: 0, filesAdded: 1, sessionCount: 1, secondsActive: 10))
        #expect(stats.cumulative.downloadedBytes == 5_368_709_120 && stats.cumulative.sessionCount == 7 && stats.cumulative.secondsActive == 86_400)
        #expect(stats.torrentCount == 1 && stats.activeTorrentCount == 1 && stats.downloadSpeed == 2_048)
        #expect(TransmissionSessionStats([:]) == TransmissionSessionStats())
    }

    @Test func aria2GlobalStatReadsStringNumbers() throws {
        let json = try JSONValue.decode(Data(#"{"downloadSpeed":"15384615","numActive":"0","numStopped":"1","numStoppedTotal":"1","numWaiting":"0","uploadSpeed":"0"}"#.utf8))
        #expect(Aria2GlobalStat(json) == Aria2GlobalStat(downloadSpeed: 15_384_615, numStopped: 1, numStoppedTotal: 1))
    }

    @Test func rcloneCoreStatsIgnoreTheLastError() throws {
        let json = try JSONValue.decode(Data(#"""
        {"bytes":1048576,"checks":3,"deletedDirs":0,"deletes":1,"elapsedTime":12.5,"errors":2,"eta":null,"fatalError":false,"lastError":"Get \"http://127.0.0.1:9/dir/?token=URLTOKEN999\": refused","listed":0,"renames":0,"retryError":true,"serverSideCopies":1,"serverSideCopyBytes":0,"serverSideMoveBytes":0,"serverSideMoves":0,"speed":4096.7,"totalBytes":0,"totalChecks":0,"totalTransfers":0,"transferTime":0,"transfers":4}
        """#.utf8))
        let stats = RcloneCoreStats(json)
        #expect(stats == RcloneCoreStats(bytes: 1_048_576, transfers: 4, checks: 3, errors: 2, deletes: 1, serverSideCopies: 1, elapsedTime: 12.5, speed: 4_096))
    }

    /// rclone'un hızı Int64'e sığmasa da okunur (madde 135'in bulanıklık testi buldu): `core/stats`'ın `speed`'i bir Double'dır ve
    /// `Int64(_:)` ile çevriliyordu; 1e19 uygulamayı taşma tuzağıyla çökertiyordu. Hız şimdi sınıra çekilir.
    @Test func rcloneSpeedsOutsideInt64NeverTrap() async throws {
        #expect(RcloneCoreStats(["speed": 1e19, "bytes": 5]).speed == .max)
        #expect(RcloneCoreStats(["speed": -3.5]).speed == 0 && RcloneCoreStats(["speed": 1234.9]).speed == 1_234)
        let transport = FakeTransport([FakeTransport.json(["speed": 1e300, "bytes": 1, "totalBytes": 2])])
        let client = RcloneClient(port: 1, user: "u", password: "p", transport: transport)
        let stats = try await client.stats(job: 7)
        #expect(stats.speed == .max && stats.bytes == 1 && stats.totalBytes == 2)
    }

    /// Yeni aktarım baştan, önceki oturumdan kalan o anki değerden sayılır; düşen değer (rclone dosyayı baştan aktarır)
    /// yeniden aktarılan bayttır; rclone yönü izler; Transmission sayılmaz.
    @Test func counterAddsOnlyNewBytes() {
        var counter = TransferByteCounter()
        let fresh = TransferID(engine: .aria2, native: "a")
        let old = TransferID(engine: .aria2, native: "b")
        let upload = TransferID(engine: .rclone, native: "u")
        let torrent = TransferID(engine: .transmission, native: "t")
        func transfers(_ a: Int64, _ b: Int64, _ u: Int64) -> [Transfer] {
            [Transfer(id: fresh, name: "a", status: .downloading, completedBytes: a),
             Transfer(id: old, name: "b", status: .downloading, completedBytes: b),
             Transfer(id: upload, name: "u", status: .uploading, direction: .upload, completedBytes: u),
             Transfer(id: torrent, name: "t", status: .seeding, completedBytes: 9_999, uploadedBytes: 9_999)]
        }
        let isNew: (TransferID) -> Bool = { $0 != old }
        var first = counter.count(transfers(100, 5_000, 30), isNew: isNew)
        #expect(first[.aria2] == ByteTotals(downloaded: 100) && first[.rclone] == ByteTotals(uploaded: 30) && first[.transmission] == nil)
        first = counter.count(transfers(150, 5_200, 10), isNew: isNew)
        #expect(first[.aria2] == ByteTotals(downloaded: 250) && first[.rclone] == ByteTotals(uploaded: 10))
        #expect(counter.count(transfers(150, 5_200, 10), isNew: isNew).isEmpty)
    }

    /// Kayıt dosyası: eksik anahtarlar varsayılan alır, bilinmeyen anahtarlar korunur, bozuk dosya bir kenara konur.
    @Test func statisticsFileIsBackwardCompatible() throws {
        let workspace = try Workspace("statistics")
        let url = workspace.url("support/statistics.json")
        let store = AppStatisticsStore(url: url)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(store.load(now: now) == AppStatistics(since: now))
        try workspace.write("support/statistics.json", Data(#"{"since":1790000000,"aria2":{"downloaded":42},"future":{"x":[1,2]},"rclone":{}}"#.utf8))
        var loaded = store.load(now: now)
        #expect(loaded.since == Date(timeIntervalSince1970: 1_790_000_000))
        #expect(loaded.total(.aria2) == ByteTotals(downloaded: 42) && loaded.total(.rclone) == ByteTotals())
        loaded.add([.rclone: ByteTotals(downloaded: 5, uploaded: 7)])
        try store.save(loaded)
        let written = try JSONValue.decode(Data(contentsOf: url))
        #expect(written["future"] == ["x": [1, 2]], "bilinmeyen anahtar korunur")
        #expect(written["rclone"]?["uploaded"]?.int64 == 7 && written["aria2"]?["downloaded"]?.int64 == 42)
        #expect((try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(store.load(now: now) == loaded)

        try workspace.write("support/statistics.json", Data("not json".utf8))
        #expect(store.load(now: now) == AppStatistics(since: now))
        let names = try FileManager.default.contentsOfDirectory(atPath: workspace.url("support").path)
        #expect(names.contains { $0.hasPrefix("statistics.json.corrupt-") }, "\(names)")
    }

    /// Madde 62: durdurmadan önceki okuma ile sonraki başlatmanın ilk okuması. Daemon `stats.json`'ı yazdıysa hiçbir şey,
    /// yazmadıysa oturumun tamamı, arada kendi zamanlayıcısıyla bir kısmını yazdıysa kalanı eklenir; sayılar başka bir yolla
    /// sıfırlandıysa hiçbir şey. Kayıt dosyasında saklanır ve okunur.
    @Test func transmissionStatisticsTheDaemonDidNotWriteAreKeptOnce() throws {
        typealias Totals = TransmissionSessionStats.Totals
        let old = Totals(downloadedBytes: 1_000, uploadedBytes: 50, filesAdded: 2, sessionCount: 4, secondsActive: 600)
        let session = Totals(downloadedBytes: 700, uploadedBytes: 30, filesAdded: 1, sessionCount: 1, secondsActive: 90)
        let stop = TransmissionSessionStats(current: session, cumulative: old + session)
        let fresh = Totals(sessionCount: 1, secondsActive: 2)
        func next(file: Totals) -> TransmissionSessionStats { TransmissionSessionStats(current: fresh, cumulative: file + fresh) }
        #expect(TransmissionSessionStats.unwritten(stop: stop, next: next(file: old + session)).isZero, "yazıldı: iki kez sayılmaz")
        #expect(TransmissionSessionStats.unwritten(stop: stop, next: next(file: old)) == session, "yazılmadı: oturumun tamamı")
        let partial = Totals(downloadedBytes: 400, uploadedBytes: 30, filesAdded: 1, sessionCount: 0, secondsActive: 60)
        #expect(TransmissionSessionStats.unwritten(stop: stop, next: next(file: old + partial))
                == Totals(downloadedBytes: 300, sessionCount: 1, secondsActive: 30), "arada yazılan kısım çıkarılır")
        #expect(TransmissionSessionStats.unwritten(stop: stop, next: next(file: Totals())).isZero, "sıfırlanan sayılara eklenmez")
        let extreme = Totals(downloadedBytes: .max, uploadedBytes: .max, filesAdded: .min, sessionCount: .max, secondsActive: .min)
        _ = TransmissionSessionStats.unwritten(stop: TransmissionSessionStats(current: extreme, cumulative: fresh), next: next(file: extreme))

        let workspace = try Workspace("statistics-transmission")
        let store = AppStatisticsStore(url: workspace.url("support/statistics.json"))
        var statistics = AppStatistics(since: Date(timeIntervalSince1970: 1_800_000_000))
        statistics.transmissionUnwritten = session
        statistics.transmissionAtStop = stop
        try store.save(statistics)
        #expect(store.load() == statistics)
        statistics.transmissionAtStop = nil
        try store.save(statistics)
        let written = try JSONValue.decode(Data(contentsOf: store.url))
        #expect(written["transmissionAtStop"] == nil && written["transmissionUnwritten"]?["downloadedBytes"]?.int64 == 700)
    }
}
