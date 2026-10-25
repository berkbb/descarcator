// SPDX-License-Identifier: GPL-3.0-or-later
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

/// Seçili torrentin ayrıntıları (Ayrıntılar'ın Dosyalar, Eşler ve İzleyiciler sekmeleri).
public struct TorrentDetail: Equatable, Sendable {
    public var files: [TransferFile]
    public var peers: [TorrentPeer]
    public var trackers: [TorrentTracker]
    /// Torrentin bilgisi (dosya listesi) geldi mi; magnet bağlantılarında gelene kadar dosya seçilemez.
    public var hasMetadata: Bool

    public init(files: [TransferFile] = [], peers: [TorrentPeer] = [], trackers: [TorrentTracker] = [], hasMetadata: Bool = true) {
        self.files = files
        self.peers = peers
        self.trackers = trackers
        self.hasMetadata = hasMetadata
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
                             hasMetadata: (torrent["metadataPercentComplete"]?.double ?? 1) >= 1)
    }
}
