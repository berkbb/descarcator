// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorShared
import Foundation

// MARK: - İstatistikler (madde 25)

/// transmission-daemon `session-stats` (4.1.4): bu oturum (daemon başladığından beri) ve tüm zamanlar (daemon kendi
/// `stats.json`'unda tutar), torrent sayıları ve anlık hızlar.
public struct TransmissionSessionStats: Equatable, Sendable {
    public struct Totals: Equatable, Sendable {
        public var downloadedBytes: Int64
        public var uploadedBytes: Int64
        public var filesAdded: Int
        public var sessionCount: Int
        public var secondsActive: Int

        public init(downloadedBytes: Int64 = 0, uploadedBytes: Int64 = 0, filesAdded: Int = 0, sessionCount: Int = 0, secondsActive: Int = 0) {
            self.downloadedBytes = downloadedBytes
            self.uploadedBytes = uploadedBytes
            self.filesAdded = filesAdded
            self.sessionCount = sessionCount
            self.secondsActive = secondsActive
        }

        init(_ value: JSONValue?) {
            self.init(downloadedBytes: max(0, value?["downloadedBytes"]?.int64 ?? 0), uploadedBytes: max(0, value?["uploadedBytes"]?.int64 ?? 0),
                      filesAdded: value?["filesAdded"]?.int ?? 0, sessionCount: value?["sessionCount"]?.int ?? 0,
                      secondsActive: value?["secondsActive"]?.int ?? 0)
        }

        /// `session-stats`'taki adlarla (uygulamanın `statistics.json`'unda da böyle saklanır).
        var json: JSONValue {
            ["downloadedBytes": .number(Double(downloadedBytes)), "uploadedBytes": .number(Double(uploadedBytes)),
             "filesAdded": .number(Double(filesAdded)), "sessionCount": .number(Double(sessionCount)),
             "secondsActive": .number(Double(secondsActive))]
        }

        public var isZero: Bool { self == Totals() }

        public static func + (lhs: Totals, rhs: Totals) -> Totals {
            func sum(_ a: Int, _ b: Int) -> Int { Int(clamping: Int64(a).saturatingAdding(Int64(b))) }
            return Totals(downloadedBytes: lhs.downloadedBytes.saturatingAdding(rhs.downloadedBytes),
                          uploadedBytes: lhs.uploadedBytes.saturatingAdding(rhs.uploadedBytes),
                          filesAdded: sum(lhs.filesAdded, rhs.filesAdded), sessionCount: sum(lhs.sessionCount, rhs.sessionCount),
                          secondsActive: sum(lhs.secondsActive, rhs.secondsActive))
        }
    }

    /// Madde 62: daemon `stats.json`'ı yalnızca `tr_sessionClose`'un sonunda, "stopped" duyurularından sonra yazar (ve
    /// 4.1.4'te arada belki kendi kaydetme zamanlayıcısıyla). Uygulamanın ikinci SIGTERM'i onu bundan önce bitirirse o
    /// oturumun sayıları tüm zamanlar toplamından düşer. Durdurmadan hemen önce okunan `stop` ile sonraki başlatmadaki
    /// ilk okuma `next` karşılaştırılır: daemon'un açılışta okuduğu dosya `cumulative - current`'tır. Dosya `stop`'un
    /// tüm zamanlar toplamına ulaştıysa (yazıldı) hiçbir şey eklenmez; ulaşmadıysa eksik kalan kısım (en çok `stop`'un
    /// oturumu) döner. Dosya `stop`'un oturum başındaki değerinden de küçükse (sayılar başka bir yolla sıfırlandı) o alan
    /// için hiçbir şey eklenmez. Böylece yazılan oturum iki kez sayılmaz.
    public static func unwritten(stop: TransmissionSessionStats, next: TransmissionSessionStats) -> Totals {
        // Taşmayan Int64 aritmetiği: motorun sayıları bozuk ya da uç değerli olabilir (madde 135).
        func missing(_ value: (Totals) -> Int64) -> Int64 {
            let base = value(stop.cumulative).saturatingSubtracting(value(stop.current))
            let file = value(next.cumulative).saturatingSubtracting(value(next.current))
            guard file >= base else { return 0 }
            return max(0, value(stop.cumulative).saturatingSubtracting(file))
        }
        return Totals(downloadedBytes: missing(\.downloadedBytes), uploadedBytes: missing(\.uploadedBytes),
                      filesAdded: Int(clamping: missing { Int64($0.filesAdded) }), sessionCount: Int(clamping: missing { Int64($0.sessionCount) }),
                      secondsActive: Int(clamping: missing { Int64($0.secondsActive) }))
    }

    /// Uygulamanın `statistics.json`'unda saklanan biçim (`session-stats` adlarıyla).
    var storedJSON: JSONValue { ["current-stats": current.json, "cumulative-stats": cumulative.json] }

    public var current: Totals
    public var cumulative: Totals
    public var torrentCount: Int
    public var activeTorrentCount: Int
    public var pausedTorrentCount: Int
    /// Bayt/saniye.
    public var downloadSpeed: Int64
    public var uploadSpeed: Int64

    public init(current: Totals = Totals(), cumulative: Totals = Totals(), torrentCount: Int = 0, activeTorrentCount: Int = 0,
                pausedTorrentCount: Int = 0, downloadSpeed: Int64 = 0, uploadSpeed: Int64 = 0) {
        self.current = current
        self.cumulative = cumulative
        self.torrentCount = torrentCount
        self.activeTorrentCount = activeTorrentCount
        self.pausedTorrentCount = pausedTorrentCount
        self.downloadSpeed = downloadSpeed
        self.uploadSpeed = uploadSpeed
    }

    public init(_ value: JSONValue) {
        self.init(current: Totals(value["current-stats"]), cumulative: Totals(value["cumulative-stats"]),
                  torrentCount: value["torrentCount"]?.int ?? 0, activeTorrentCount: value["activeTorrentCount"]?.int ?? 0,
                  pausedTorrentCount: value["pausedTorrentCount"]?.int ?? 0, downloadSpeed: max(0, value["downloadSpeed"]?.int64 ?? 0),
                  uploadSpeed: max(0, value["uploadSpeed"]?.int64 ?? 0))
    }
}

extension TransmissionClient {
    public func sessionStats(timeout: TimeInterval = 15) async throws -> TransmissionSessionStats {
        TransmissionSessionStats(try await call("session-stats", timeout: timeout))
    }
}

/// aria2 1.37.0 `aria2.getGlobalStat`: yalnızca anlık hızlar ve indirme sayıları. aria2 bayt toplamı bildirmez.
public struct Aria2GlobalStat: Equatable, Sendable {
    /// Bayt/saniye.
    public var downloadSpeed: Int64
    public var uploadSpeed: Int64
    public var numActive: Int
    public var numWaiting: Int
    /// Bellekteki bitmiş indirmeler (`numStopped`, `max-download-result` ile sınırlı) ve oturumdaki toplamları.
    public var numStopped: Int
    public var numStoppedTotal: Int

    public init(downloadSpeed: Int64 = 0, uploadSpeed: Int64 = 0, numActive: Int = 0, numWaiting: Int = 0, numStopped: Int = 0,
                numStoppedTotal: Int = 0) {
        self.downloadSpeed = downloadSpeed
        self.uploadSpeed = uploadSpeed
        self.numActive = numActive
        self.numWaiting = numWaiting
        self.numStopped = numStopped
        self.numStoppedTotal = numStoppedTotal
    }

    /// aria2 sayıları dize olarak verir.
    public init(_ value: JSONValue) {
        func number(_ key: String) -> Int64 { max(0, value[key]?.int64 ?? Int64(value[key]?.string ?? "") ?? 0) }
        self.init(downloadSpeed: number("downloadSpeed"), uploadSpeed: number("uploadSpeed"), numActive: Int(number("numActive")),
                  numWaiting: Int(number("numWaiting")), numStopped: Int(number("numStopped")), numStoppedTotal: Int(number("numStoppedTotal")))
    }
}

extension Aria2Client {
    public func globalStat() async throws -> Aria2GlobalStat {
        Aria2GlobalStat(try await call("aria2.getGlobalStat"))
    }
}

/// rclone v1.75.2 `core/stats` (grup verilmeden): rcd başladığından beri bütün işlerin toplamı. rclone yeniden başlayınca
/// sıfırlanır; yön (indirme, yükleme) ayrılmaz.
public struct RcloneCoreStats: Equatable, Sendable {
    public var bytes: Int64
    public var transfers: Int
    public var checks: Int
    public var errors: Int
    public var deletes: Int
    public var renames: Int
    public var serverSideCopies: Int
    public var serverSideMoves: Int
    /// Saniye.
    public var elapsedTime: Double
    /// Bayt/saniye.
    public var speed: Int64

    public init(bytes: Int64 = 0, transfers: Int = 0, checks: Int = 0, errors: Int = 0, deletes: Int = 0, renames: Int = 0,
                serverSideCopies: Int = 0, serverSideMoves: Int = 0, elapsedTime: Double = 0, speed: Int64 = 0) {
        self.bytes = bytes
        self.transfers = transfers
        self.checks = checks
        self.errors = errors
        self.deletes = deletes
        self.renames = renames
        self.serverSideCopies = serverSideCopies
        self.serverSideMoves = serverSideMoves
        self.elapsedTime = elapsedTime
        self.speed = speed
    }

    public init(_ value: JSONValue) {
        self.init(bytes: max(0, value["bytes"]?.int64 ?? 0), transfers: value["transfers"]?.int ?? 0, checks: value["checks"]?.int ?? 0,
                  errors: value["errors"]?.int ?? 0, deletes: value["deletes"]?.int ?? 0, renames: value["renames"]?.int ?? 0,
                  serverSideCopies: value["serverSideCopies"]?.int ?? 0, serverSideMoves: value["serverSideMoves"]?.int ?? 0,
                  // Hız sınıra çekilir: Double hız Int64'e sığmazsa `Int64(_:)` çökertirdi (madde 135'in bulanıklık testi).
                  elapsedTime: max(0, value["elapsedTime"]?.double ?? 0), speed: max(0, value["speed"]?.int64 ?? 0))
    }
}

extension RcloneClient {
    /// Bütün işlerin toplamı (`core/stats`, grupsuz). Yanıttaki `lastError` kullanılmaz (adres içerebilir).
    public func coreStats() async throws -> RcloneCoreStats {
        RcloneCoreStats(try await call("core/stats"))
    }
}

/// İndirilen ve gönderilen bayt.
public struct ByteTotals: Equatable, Sendable {
    public var downloaded: Int64
    public var uploaded: Int64

    public init(downloaded: Int64 = 0, uploaded: Int64 = 0) {
        self.downloaded = downloaded
        self.uploaded = uploaded
    }

    public var isZero: Bool { downloaded == 0 && uploaded == 0 }

    public static func + (lhs: ByteTotals, rhs: ByteTotals) -> ByteTotals {
        ByteTotals(downloaded: lhs.downloaded.saturatingAdding(rhs.downloaded), uploaded: lhs.uploaded.saturatingAdding(rhs.uploaded))
    }
}

/// aria2 ve rclone tüm zamanlar toplamı bildirmez: uygulama her aktarımın ilerlemesinden kendisi sayar. Her yenilemede
/// aktarımın tamamlanan ve gönderilen baytlarının artışı eklenir. İlk kez görülen aktarım bu açılışta eklendiyse sıfırdan,
/// değilse (önceki oturumdan kalan, motorun sürdürdüğü) o anki değerden sayılır; değer düşerse (rclone yarım dosyayı baştan
/// aktarır) yeni değer yeniden aktarılmış bayttır. Transmission kendi toplamını tutar ve sayılmaz.
public struct TransferByteCounter: Sendable {
    public static let countedEngines: Set<EngineKind> = [.aria2, .rclone]

    private var seen: [TransferID: ByteTotals] = [:]

    public init() {}

    /// - Parameter isNew: Aktarım bu açılışta mı eklendi (ilk görülüşünde baştan sayılır).
    /// - Returns: Motor başına bu yenilemedeki artış.
    public mutating func count(_ transfers: [Transfer], isNew: (TransferID) -> Bool) -> [EngineKind: ByteTotals] {
        var added: [EngineKind: ByteTotals] = [:]
        for transfer in transfers where Self.countedEngines.contains(transfer.id.engine) {
            // rclone'da tamamlanan bayt aktarımın yönündedir; aria2'de indirilen ve (Metalink/BitTorrent dışında 0) gönderilen.
            let now: ByteTotals = switch (transfer.id.engine, transfer.direction) {
            case (.rclone, .upload): ByteTotals(uploaded: max(0, transfer.completedBytes))
            case (.rclone, _): ByteTotals(downloaded: max(0, transfer.completedBytes))
            default: ByteTotals(downloaded: max(0, transfer.completedBytes), uploaded: max(0, transfer.uploadedBytes))
            }
            let before = seen[transfer.id] ?? (isNew(transfer.id) ? ByteTotals() : now)
            seen[transfer.id] = now
            let delta = ByteTotals(downloaded: now.downloaded >= before.downloaded ? now.downloaded - before.downloaded : now.downloaded,
                                   uploaded: now.uploaded >= before.uploaded ? now.uploaded - before.uploaded : now.uploaded)
            if !delta.isZero { added[transfer.id.engine] = (added[transfer.id.engine] ?? ByteTotals()) + delta }
        }
        return added
    }
}

/// Uygulamanın açılışlar arasında tuttuğu toplamlar (`<destek>/statistics.json`, 0600): aria2 ve rclone için indirilen ve
/// gönderilen bayt, sayımın başladığı an. Geriye uyumlu: eksik anahtarlar varsayılan değer alır, bilinmeyen ve eski
/// anahtarlar yazarken korunur; bozuk dosya bir kenara konur, silinmez.
public struct AppStatistics: Equatable, Sendable {
    public var since: Date
    public var totals: [EngineKind: ByteTotals]
    /// Madde 62: Transmission'ın `stats.json`'una yazılmadan biten oturumlarının sayıları; uygulama onları Transmission'ın
    /// tüm zamanlar toplamına ekleyerek gösterir.
    public var transmissionUnwritten = TransmissionSessionStats.Totals()
    /// Madde 62: Transmission durdurulmadan hemen önce okunan `session-stats`; sonraki başlatmada `unwritten` ile karara
    /// bağlanıp silinir.
    public var transmissionAtStop: TransmissionSessionStats?
    /// Dosyada bulunan, bu sürümün bilmediği anahtarlar (yazarken aynen korunur).
    var extra: [String: JSONValue] = [:]

    public init(since: Date = Date(), totals: [EngineKind: ByteTotals] = [:]) {
        self.since = since
        self.totals = totals
    }

    public func total(_ engine: EngineKind) -> ByteTotals { totals[engine] ?? ByteTotals() }

    public mutating func add(_ added: [EngineKind: ByteTotals]) {
        for (engine, value) in added { totals[engine] = total(engine) + value }
    }

    static let knownKeys: Set<String> = ["version", "since", "aria2", "transmission", "rclone", "transmissionUnwritten", "transmissionAtStop"]

    public init(json: JSONValue) {
        let object = json.object ?? [:]
        since = object["since"]?.double.map { Date(timeIntervalSince1970: $0) } ?? Date()
        totals = [:]
        for engine in EngineKind.allCases {
            guard let value = object[engine.rawValue] else { continue }
            totals[engine] = ByteTotals(downloaded: max(0, value["downloaded"]?.int64 ?? 0), uploaded: max(0, value["uploaded"]?.int64 ?? 0))
        }
        transmissionUnwritten = TransmissionSessionStats.Totals(object["transmissionUnwritten"])
        transmissionAtStop = object["transmissionAtStop"].flatMap { $0.object != nil ? TransmissionSessionStats($0) : nil }
        extra = object.filter { !Self.knownKeys.contains($0.key) }
    }

    public var json: JSONValue {
        var object = extra
        object["version"] = 1
        object["since"] = .number(since.timeIntervalSince1970)
        for (engine, value) in totals {
            object[engine.rawValue] = ["downloaded": .number(Double(value.downloaded)), "uploaded": .number(Double(value.uploaded))]
        }
        if !transmissionUnwritten.isZero { object["transmissionUnwritten"] = transmissionUnwritten.json }
        if let transmissionAtStop { object["transmissionAtStop"] = transmissionAtStop.storedJSON }
        return .object(object)
    }
}

public struct AppStatisticsStore: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    /// Dosya yoksa yeni toplamlar (sayım şimdi başlar); okunamıyorsa dosya `.corrupt-<zaman>` adıyla bir kenara konur.
    public func load(now: Date = Date()) -> AppStatistics {
        guard let data = try? Data(contentsOf: url) else { return AppStatistics(since: now) }
        guard let json = try? JSONValue.decode(data), json.object != nil else {
            let aside = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).corrupt-\(Int(now.timeIntervalSince1970))")
            try? FileManager.default.moveItem(at: url, to: aside)
            return AppStatistics(since: now)
        }
        return AppStatistics(json: json)
    }

    public func save(_ statistics: AppStatistics) throws {
        try PrivateFiles.directory(url.deletingLastPathComponent())
        try PrivateFiles.write(try statistics.json.data(), to: url)
    }
}
