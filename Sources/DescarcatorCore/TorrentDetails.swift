// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorShared
import Foundation

/// Bir torrent dosyasının (ya da torrentin bant genişliğinin) önceliği; Transmission'daki değerler (-1, 0, 1).
public enum TorrentPriority: Int, Codable, CaseIterable, Sendable {
    case low = -1
    case normal = 0
    case high = 1

    /// `torrent-set` / `torrent-add` anahtarı (`priority-high`, `priority-normal`, `priority-low`).
    public var rpcKey: String {
        switch self {
        case .low: "priority-low"
        case .normal: "priority-normal"
        case .high: "priority-high"
        }
    }
}

/// Seçili torrentin bağlı eşi (`torrent-get` `peers`; transmission-daemon 4.1.4'ün alan adları).
public struct TorrentPeer: Hashable, Sendable {
    public var address: String
    public var port: Int
    /// Eşin bildirdiği istemci adı (ham metin; `OpenSafety.visibleName` ile gösterilir).
    public var clientName: String
    /// Eşin elindeki veri oranı (0…1).
    public var progress: Double
    /// Bayt/saniye: eşten alınan (`rateToClient`) ve eşe gönderilen (`rateToPeer`).
    public var downloadSpeed: Int64
    public var uploadSpeed: Int64
    /// Transmission'ın durum harfleri (ör. "TDE": µTP, indiriliyor, şifreli).
    public var flags: String
    public var isEncrypted: Bool
    public var isIncoming: Bool
    public var isUTP: Bool

    public init(address: String, port: Int, clientName: String = "", progress: Double = 0, downloadSpeed: Int64 = 0,
                uploadSpeed: Int64 = 0, flags: String = "", isEncrypted: Bool = false, isIncoming: Bool = false, isUTP: Bool = false) {
        self.address = address
        self.port = port
        self.clientName = clientName
        self.progress = progress
        self.downloadSpeed = downloadSpeed
        self.uploadSpeed = uploadSpeed
        self.flags = flags
        self.isEncrypted = isEncrypted
        self.isIncoming = isIncoming
        self.isUTP = isUTP
    }

    /// "127.0.0.1:51413" ya da "[::1]:51413".
    public var endpoint: String { address.contains(":") ? "[\(address)]:\(port)" : "\(address):\(port)" }
}

/// Torrentin izleyicisi (`torrent-get` `trackerStats`).
public struct TorrentTracker: Hashable, Sendable {
    /// Duyurunun durumu (`announceState`: 0 etkin değil, 1 bekliyor, 2 sırada, 3 duyuruluyor).
    public enum State: Int, Sendable {
        case inactive = 0
        case waiting = 1
        case queued = 2
        case active = 3
    }

    public var id: Int
    public var tier: Int
    public var announce: String
    /// İzleyicinin adı ve kapısı (`host`, ör. "tracker.example.org:443").
    public var host: String
    public var state: State
    public var hasAnnounced: Bool
    public var lastAnnounceSucceeded: Bool
    /// Son duyurunun sonucu ya da hatası (ham metin).
    public var lastAnnounceResult: String
    public var lastAnnounceTime: Date?
    public var nextAnnounceTime: Date?
    /// İzleyicinin bildirdiği gönderen ve alan sayıları (bilinmiyorsa nil; Transmission -1 yazar).
    public var seeders: Int?
    public var leechers: Int?
    /// Son duyuruda gelen eş sayısı.
    public var lastAnnouncePeerCount: Int
    public var isBackup: Bool

    public init(id: Int, tier: Int, announce: String, host: String, state: State = .inactive, hasAnnounced: Bool = false,
                lastAnnounceSucceeded: Bool = false, lastAnnounceResult: String = "", lastAnnounceTime: Date? = nil,
                nextAnnounceTime: Date? = nil, seeders: Int? = nil, leechers: Int? = nil, lastAnnouncePeerCount: Int = 0,
                isBackup: Bool = false) {
        self.id = id
        self.tier = tier
        self.announce = announce
        self.host = host
        self.state = state
        self.hasAnnounced = hasAnnounced
        self.lastAnnounceSucceeded = lastAnnounceSucceeded
        self.lastAnnounceResult = lastAnnounceResult
        self.lastAnnounceTime = lastAnnounceTime
        self.nextAnnounceTime = nextAnnounceTime
        self.seeders = seeders
        self.leechers = leechers
        self.lastAnnouncePeerCount = lastAnnouncePeerCount
        self.isBackup = isBackup
    }
}

/// Torrentin kendi ayarları (madde 13; `torrent-get` / `torrent-set`). Hız sınırları KB/sn'dir (1000 bayt, Transmission'ın
/// `speed-units`'i), boşta kalma sınırı dakikadır.
public struct TorrentOptions: Codable, Equatable, Sendable {
    /// Oran ve boşta kalma sınırının kaynağı (`seedRatioMode`, `seedIdleMode`: 0 genel ayar, 1 bu torrentin değeri, 2 sınırsız).
    public enum LimitMode: Int, Codable, CaseIterable, Sendable {
        case global = 0
        case custom = 1
        case unlimited = 2
    }

    public static let speedRange = 1...1_000_000
    /// Sınır açılırken önerilen değer: yeni torrentler oturumun sınırını alır ve uygulama sınırsızken oturuma 1 KB/sn
    /// yazar (sınır kapalıdır); kutu işaretlenince 1 KB/sn yerine bu gösterilir.
    public static let suggestedSpeedLimitKB = 100

    /// Kutu işaretlenince kullanılacak sınır.
    public static func limitWhenEnabling(_ value: Int) -> Int { value <= speedRange.lowerBound ? suggestedSpeedLimitKB : value }
    public static let ratioRange = 0.1...10_000.0
    public static let idleRange = 1...40_320
    /// Torrentin en çok eş bağlantısı (`peer-limit`, madde 17).
    public static let peerLimitRange = 1...1_000

    public var downloadLimited: Bool
    public var downloadLimitKB: Int
    public var uploadLimited: Bool
    public var uploadLimitKB: Int
    public var ratioMode: LimitMode
    public var ratioLimit: Double
    public var idleMode: LimitMode
    public var idleMinutes: Int
    public var bandwidthPriority: TorrentPriority
    /// Genel (oturum) hız sınırlarına da uyar.
    public var honorsSessionLimits: Bool
    /// En çok eş bağlantısı; yeni torrent oturumun `peer-limit-per-torrent` değerini alır.
    public var peerLimit: Int

    public init(downloadLimited: Bool = false, downloadLimitKB: Int = 100, uploadLimited: Bool = false, uploadLimitKB: Int = 100,
                ratioMode: LimitMode = .global, ratioLimit: Double = 2, idleMode: LimitMode = .global, idleMinutes: Int = 30,
                bandwidthPriority: TorrentPriority = .normal, honorsSessionLimits: Bool = true, peerLimit: Int = 50) {
        self.downloadLimited = downloadLimited
        self.downloadLimitKB = downloadLimitKB
        self.uploadLimited = uploadLimited
        self.uploadLimitKB = uploadLimitKB
        self.ratioMode = ratioMode
        self.ratioLimit = ratioLimit
        self.idleMode = idleMode
        self.idleMinutes = idleMinutes
        self.bandwidthPriority = bandwidthPriority
        self.honorsSessionLimits = honorsSessionLimits
        self.peerLimit = peerLimit
    }

    /// `torrent-get` alanları.
    public static let fields: [JSONValue] = [
        "downloadLimit", "downloadLimited", "uploadLimit", "uploadLimited", "seedRatioMode", "seedRatioLimit", "seedIdleMode",
        "seedIdleLimit", "bandwidthPriority", "honorsSessionLimits", "peer-limit",
    ]

    /// Yanıtta ayar alanları yoksa nil.
    public init?(torrent: JSONValue) {
        guard torrent["downloadLimited"]?.bool != nil, torrent["seedRatioMode"]?.int != nil else { return nil }
        self.init(
            downloadLimited: torrent["downloadLimited"]?.bool ?? false,
            downloadLimitKB: torrent["downloadLimit"]?.int ?? 100,
            uploadLimited: torrent["uploadLimited"]?.bool ?? false,
            uploadLimitKB: torrent["uploadLimit"]?.int ?? 100,
            ratioMode: (torrent["seedRatioMode"]?.int).flatMap(LimitMode.init(rawValue:)) ?? .global,
            ratioLimit: torrent["seedRatioLimit"]?.double ?? 2,
            idleMode: (torrent["seedIdleMode"]?.int).flatMap(LimitMode.init(rawValue:)) ?? .global,
            idleMinutes: torrent["seedIdleLimit"]?.int ?? 30,
            bandwidthPriority: (torrent["bandwidthPriority"]?.int).flatMap(TorrentPriority.init(rawValue:)) ?? .normal,
            honorsSessionLimits: torrent["honorsSessionLimits"]?.bool ?? true,
            peerLimit: torrent["peer-limit"]?.int ?? 50
        )
    }

    /// Sınırlara oturtulmuş değerler (0 KB/sn sınır bir torrenti tamamen durdururdu).
    public var clamped: TorrentOptions {
        var copy = self
        copy.downloadLimitKB = min(max(downloadLimitKB, Self.speedRange.lowerBound), Self.speedRange.upperBound)
        copy.uploadLimitKB = min(max(uploadLimitKB, Self.speedRange.lowerBound), Self.speedRange.upperBound)
        copy.ratioLimit = ratioLimit.isFinite ? min(max(ratioLimit, Self.ratioRange.lowerBound), Self.ratioRange.upperBound) : 2
        copy.idleMinutes = min(max(idleMinutes, Self.idleRange.lowerBound), Self.idleRange.upperBound)
        copy.peerLimit = min(max(peerLimit, Self.peerLimitRange.lowerBound), Self.peerLimitRange.upperBound)
        return copy
    }

    /// `torrent-set` değerleri.
    public var values: [String: JSONValue] {
        let value = clamped
        return [
            "downloadLimited": .bool(value.downloadLimited), "downloadLimit": .number(Double(value.downloadLimitKB)),
            "uploadLimited": .bool(value.uploadLimited), "uploadLimit": .number(Double(value.uploadLimitKB)),
            "seedRatioMode": .number(Double(value.ratioMode.rawValue)), "seedRatioLimit": .number(value.ratioLimit),
            "seedIdleMode": .number(Double(value.idleMode.rawValue)), "seedIdleLimit": .number(Double(value.idleMinutes)),
            "bandwidthPriority": .number(Double(value.bandwidthPriority.rawValue)),
            "honorsSessionLimits": .bool(value.honorsSessionLimits),
            "peer-limit": .number(Double(value.peerLimit)),
        ]
    }
}

/// Seçili torrentin ayrıntıları (Ayrıntılar'ın Dosyalar, Eşler, İzleyiciler ve Ayarlar sekmeleri).
public struct TorrentDetail: Equatable, Sendable {
    public var files: [TransferFile]
    public var peers: [TorrentPeer]
    public var trackers: [TorrentTracker]
    /// Torrentin bilgisi (dosya listesi) geldi mi; magnet bağlantılarında gelene kadar dosya seçilemez.
    public var hasMetadata: Bool
    /// Torrentin kendi ayarları (yanıtta yoksa nil).
    public var options: TorrentOptions?
    /// Parçalar ve bulunabilirlik (madde 26; `pieces`, `pieceCount`, `availability`).
    public var pieces: PieceSummary?

    public init(files: [TransferFile] = [], peers: [TorrentPeer] = [], trackers: [TorrentTracker] = [], hasMetadata: Bool = true,
                options: TorrentOptions? = nil, pieces: PieceSummary? = nil) {
        self.pieces = pieces
        self.files = files
        self.peers = peers
        self.trackers = trackers
        self.hasMetadata = hasMetadata
        self.options = options
    }
}

/// Dosya seçimi ve öncelikleri → `torrent-set` / `torrent-add` değerleri.
///
/// Transmission'da boş bir `files-wanted` ya da `files-unwanted` dizisi "bütün dosyalar" demektir (RPC belgesi): bir
/// dosyanın seçimi kaldırılırken boş `files-wanted` göndermek bütün dosyaları yeniden seçerdi. Bu yüzden boş diziler hiç
/// gönderilmez.
public enum TorrentFileChoice {
    /// - Parameters:
    ///   - wanted: Dosya sırasına göre indirilecek mi.
    ///   - priorities: Dosya sırasına göre öncelik (eksikse normal).
    public static func arguments(wanted: [Bool], priorities: [TorrentPriority] = []) -> [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        let chosen = wanted.indices.filter { wanted[$0] }
        let skipped = wanted.indices.filter { !wanted[$0] }
        if !chosen.isEmpty { values["files-wanted"] = indices(chosen) }
        if !skipped.isEmpty { values["files-unwanted"] = indices(skipped) }
        for priority in TorrentPriority.allCases {
            let files = priorities.indices.filter { priorities[$0] == priority }
            if !files.isEmpty { values[priority.rpcKey] = indices(files) }
        }
        return values
    }

    static func indices(_ values: [Int]) -> JSONValue { .array(values.map { .number(Double($0)) }) }

    /// Eklemeden önce .torrent dosyasından okunan listedeki seçimi daemon'un listesine taşır. Transmission dosyaları aynı
    /// sırayla listeler; sayılar tutmazsa yola göre eşlenir, eşlenemeyen dosya seçili ve normal öncelikli kalır.
    /// - Returns: Daemon sırasıyla seçim ve öncelikler.
    public static func mapped(paths: [String], wanted: [Bool], priorities: [TorrentPriority], onto daemon: [String])
        -> (wanted: [Bool], priorities: [TorrentPriority]) {
        if paths.count == daemon.count {
            return (daemon.indices.map { wanted[safe: $0] ?? true }, daemon.indices.map { priorities[safe: $0] ?? .normal })
        }
        var byPath: [String: Int] = [:]
        for (index, path) in paths.enumerated() where byPath[path] == nil { byPath[path] = index }
        return (daemon.map { byPath[$0].flatMap { wanted[safe: $0] } ?? true },
                daemon.map { byPath[$0].flatMap { priorities[safe: $0] } ?? .normal })
    }
}

extension TransmissionMapper {
    /// `torrent-get` yanıtındaki bir torrentin ayrıntıları (`TransmissionClient.detailFields`).
    public static func detail(from torrent: JSONValue) -> TorrentDetail {
        let stats = torrent["fileStats"]?.array ?? []
        let files = (torrent["files"]?.array ?? []).enumerated().map { index, file in
            let stat = stats[safe: index]
            return TransferFile(
                path: file["name"]?.string ?? "",
                length: file["length"]?.int64 ?? 0,
                completed: stat?["bytesCompleted"]?.int64 ?? file["bytesCompleted"]?.int64 ?? 0,
                isWanted: stat?["wanted"]?.bool ?? true,
                priority: (stat?["priority"]?.int).flatMap(TorrentPriority.init(rawValue:)) ?? .normal
            )
        }
        let peers = (torrent["peers"]?.array ?? []).map { peer in
            TorrentPeer(
                address: peer["address"]?.string ?? "",
                port: peer["port"]?.int ?? 0,
                clientName: peer["clientName"]?.string ?? "",
                progress: min(1, max(0, peer["progress"]?.double ?? 0)),
                downloadSpeed: max(0, peer["rateToClient"]?.int64 ?? 0),
                uploadSpeed: max(0, peer["rateToPeer"]?.int64 ?? 0),
                flags: peer["flagStr"]?.string ?? "",
                isEncrypted: peer["isEncrypted"]?.bool ?? false,
                isIncoming: peer["isIncoming"]?.bool ?? false,
                isUTP: peer["isUTP"]?.bool ?? false
            )
        }
        let trackers = (torrent["trackerStats"]?.array ?? []).map { tracker in
            let count = { (key: String) -> Int? in tracker[key]?.int.flatMap { $0 >= 0 ? $0 : nil } }
            return TorrentTracker(
                id: tracker["id"]?.int ?? 0,
                tier: tracker["tier"]?.int ?? 0,
                announce: tracker["announce"]?.string ?? "",
                host: tracker["host"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? tracker["announce"]?.string ?? "",
                state: (tracker["announceState"]?.int).flatMap(TorrentTracker.State.init(rawValue:)) ?? .inactive,
                hasAnnounced: tracker["hasAnnounced"]?.bool ?? false,
                lastAnnounceSucceeded: tracker["lastAnnounceSucceeded"]?.bool ?? false,
                lastAnnounceResult: tracker["lastAnnounceResult"]?.string ?? "",
                lastAnnounceTime: date(tracker["lastAnnounceTime"]),
                nextAnnounceTime: date(tracker["nextAnnounceTime"]),
                seeders: count("seederCount"),
                leechers: count("leecherCount"),
                lastAnnouncePeerCount: max(0, tracker["lastAnnouncePeerCount"]?.int ?? 0),
                isBackup: tracker["isBackup"]?.bool ?? false
            )
        }
        return TorrentDetail(files: files, peers: peers, trackers: trackers,
                             hasMetadata: (torrent["metadataPercentComplete"]?.double ?? 1) >= 1, options: TorrentOptions(torrent: torrent),
                             pieces: PieceSummary(torrent: torrent))
    }

    /// Listedeki parça çubuğu için yalnızca bit alanı istenir (`availability` parça sayısı kadar uzundur).
    public static let pieceFields: [JSONValue] = ["hashString", "pieces", "pieceCount"]
}
