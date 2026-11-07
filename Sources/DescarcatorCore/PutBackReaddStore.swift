// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// MARK: - Geri Koy'dan sonra yeniden ekleme, yeniden açılıştan sonra da (madde 501)

/// "Kaldır ve Verileri Çöp Sepeti'ne Taşı" ile kaldırılan aktarımın kaydının diskteki küçük kopyası: uygulama yeniden
/// açılınca da Aktarım Geçmişi'nin Geri Koy'u aktarımı listeye geri ekleyebilir. Kayıt `transfers.json`'daki gibi
/// yazılır (aynı alanlar: bağlantı ve klasör kayıtta zaten saklananlardır, başka bir belirteç eklenmez); dosya 0600'dür
/// ve destek klasöründedir (Transmission'ın kendi .torrent kopyaları da oradadır). Ayar dışa aktarımına ve tanılama
/// raporuna girmez.
public struct PutBackKeptRecord: Codable, Equatable, Sendable {
    public var record: TransferRecord
    /// Aktarımın Çöp Sepeti'ne giden öğeleri (geçmiş kaydının `trashedItems`'ıyla aynı yollar).
    public var items: [TrashedItem]
    /// Torrentin .torrent dosyası (en çok `PutBackReaddStore.maxMetainfoBytes`); yoksa torrent yeniden eklenmez.
    public var metainfo: Data?
    /// Torrentin dosya seçimi ve öncelikleri (daemon sırasıyla).
    public var files: KeptTorrentFiles?
    /// Torrentin kendi ayarları.
    public var options: TorrentOptions?

    public init(record: TransferRecord, items: [TrashedItem], metainfo: Data? = nil, files: KeptTorrentFiles? = nil,
                options: TorrentOptions? = nil) {
        self.record = record
        self.items = items
        self.metainfo = metainfo
        self.files = files
        self.options = options
    }

    enum CodingKeys: String, CodingKey {
        case record, items, metainfo, files, options
    }

    /// Kayıt ve öğeler gerekir; geçersiz (göreli) öğeler, sınırı aşan .torrent ve okunamayan seçim ya da ayarlar düşer.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        record = try container.decode(TransferRecord.self, forKey: .record)
        items = try container.decode([TrashedItem].self, forKey: .items).filter(\.isValid)
        let data = (try? container.decodeIfPresent(Data.self, forKey: .metainfo)) ?? nil
        metainfo = data.flatMap { $0.count <= PutBackReaddStore.maxMetainfoBytes ? $0 : nil }
        files = (try? container.decodeIfPresent(KeptTorrentFiles.self, forKey: .files)) ?? nil
        options = (try? container.decodeIfPresent(TorrentOptions.self, forKey: .options)) ?? nil
    }

    public var isTorrent: Bool { record.id.engine == .transmission }
}

/// Torrentin dosya seçimi (`AppModel.TorrentFileSelection`'ın saklanan biçimi).
public struct KeptTorrentFiles: Codable, Equatable, Sendable {
    public var paths: [String]
    public var wanted: [Bool]
    public var priorities: [TorrentPriority]

    public init(paths: [String], wanted: [Bool], priorities: [TorrentPriority]) {
        self.paths = paths
        self.wanted = wanted
        self.priorities = priorities
    }
}

/// `<destek>/put-back-records.json`: en çok `limit` kayıt (en yeniler), torrentlerin .torrent dosyaları tek tek en çok
/// `maxMetainfoBytes`, hepsi birlikte en çok `maxTotalMetainfoBytes` (eskilerinki önce düşer; .torrent'i kalmayan torrent
/// yazılmaz). Okunamayan dosya kenara alınır (silinmez); dosya `maxFileBytes`'tan büyükse okunmaz.
public struct PutBackReaddStore: Sendable {
    public static let fileName = "put-back-records.json"
    public static let limit = 50
    public static let maxMetainfoBytes = 2 * 1024 * 1024
    public static let maxTotalMetainfoBytes = 8 * 1024 * 1024
    public static let maxFileBytes = 16 * 1024 * 1024
    public static let currentVersion = 1

    struct Envelope: Codable {
        var version: Int
        var records: [PutBackKeptRecord]
    }

    public let url: URL

    public init(url: URL) { self.url = url }

    /// Sınırlar uygulanır; sıra korunur (eskiden yeniye).
    public static func compact(_ kept: [PutBackKeptRecord]) -> [PutBackKeptRecord] {
        var budget = maxTotalMetainfoBytes
        var result: [PutBackKeptRecord] = []
        for var entry in kept.reversed() where !entry.items.isEmpty {
            if entry.isTorrent {
                guard let data = entry.metainfo, data.count <= maxMetainfoBytes, data.count <= budget else { continue }
                budget -= data.count
            } else {
                entry.metainfo = nil
                entry.files = nil
                entry.options = nil
            }
            result.append(entry)
            if result.count == limit { break }
        }
        return result.reversed()
    }

    /// Yalnızca geçmişte hâlâ Çöp Sepeti'ndeki yeriyle duran öğesi olan kayıtlar kalır: geçmiş kaydı silinince (ya da
    /// öğeleri geri konunca) kopya da gider.
    public static func pruned(_ kept: [PutBackKeptRecord], history: [TransferHistoryEntry]) -> [PutBackKeptRecord] {
        let listed = Set(history.flatMap { $0.trashedItems ?? [] })
        return kept.filter { entry in entry.items.contains { listed.contains($0) } }
    }

    public func load() -> [PutBackKeptRecord] {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 0 else { return [] }
        guard size <= Self.maxFileBytes, let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let envelope = try? decoder.decode(Envelope.self, from: data) { return Self.compact(envelope.records) }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        try? FileManager.default.moveItem(at: url, to: url.deletingLastPathComponent()
            .appendingPathComponent("\(url.lastPathComponent).corrupt-\(stamp)"))
        return []
    }

    /// Boş liste, dosya hiç yoksa yazılmaz; varsa boş liste olarak yazılır.
    public func save(_ kept: [PutBackKeptRecord]) throws {
        let compacted = Self.compact(kept)
        if compacted.isEmpty, !FileManager.default.fileExists(atPath: url.path) { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Envelope(version: Self.currentVersion, records: compacted))
        try PrivateFiles.directory(url.deletingLastPathComponent())
        try PrivateFiles.write(data, to: url)
    }
}
