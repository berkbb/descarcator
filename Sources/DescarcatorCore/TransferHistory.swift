// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// MARK: - Aktarım geçmişi (madde 72)

/// Geçmişteki bir aktarımın sonucu. Değer düz metin olarak saklanır: daha yeni bir sürümün yazdığı bilinmeyen sonuç
/// okunur, "diğer" gösterilir ve dosya yeniden yazılırken olduğu gibi korunur.
public struct HistoryResult: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// İndirme (torrentlerde indirme kısmı) ya da yükleme bitti.
    public static let completed = HistoryResult(rawValue: "completed")
    /// Motor hata bildirdi (nedeni `HistoryFailure`).
    public static let failed = HistoryResult(rawValue: "failed")
    /// Kullanıcı durdurdu (iptal).
    public static let stopped = HistoryResult(rawValue: "stopped")
    /// Bitmeden (etkin, sırada, duraklatılmış) listeden kaldırıldı.
    public static let removed = HistoryResult(rawValue: "removed")

    public static let known: [HistoryResult] = [.completed, .failed, .stopped, .removed]
    public var isKnown: Bool { Self.known.contains(self) }
}

/// Aktarımın türü: bağlantı (aria2), torrent (Transmission), sunucu aktarımı (rclone) ya da klasör eşitlemesi.
public struct HistoryKind: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let link = HistoryKind(rawValue: "link")
    public static let torrent = HistoryKind(rawValue: "torrent")
    public static let server = HistoryKind(rawValue: "server")
    public static let folderSync = HistoryKind(rawValue: "folderSync")
}

/// Hatanın türü (iletinin kendisi saklanmaz: motor iletileri adres, sorgu ve yol taşıyabilir).
public struct HistoryFailure: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// İndirilen dosya eklerken verilen özete uymadı (madde 69).
    public static let checksumMismatch = HistoryFailure(rawValue: "checksumMismatch")
    /// Disk doldu (madde 67; disk beklemesine dönüşmeyen durumlar).
    public static let diskFull = HistoryFailure(rawValue: "diskFull")
    /// Diske yazılamadı ya da veri bulunamadı.
    public static let diskWrite = HistoryFailure(rawValue: "diskWrite")
    /// Motor aktarımı artık tanımıyor.
    public static let missingInEngine = HistoryFailure(rawValue: "missingInEngine")
    /// Motorun bildirdiği başka bir hata.
    public static let engineError = HistoryFailure(rawValue: "engineError")
}

/// Geçmişin bir kaydı: aktarımın bir çalışması (eklenmesinden bitişine ya da listeden kalkmasına kadar).
///
/// Kaynağın yalnızca sunucu adı tutulur (bağlantılarda adresin ana makinesi, sunucu aktarımlarında rclone bağlantısının
/// adı); tam adres, sorgu, kullanıcı adı, parola, magnet izleyicileri ve rclone bağlantı ayrıntıları hiç saklanmaz.
/// Yerel klasör ve dosya yolu yalnızca biten indirmelerde tutulur (Finder'da Göster).
public struct TransferHistoryEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// Aktarımın kimliği (`aria2:<gid>`, `transmission:<özet>`, `rclone:<uuid>`): aynı çalışmanın ikinci kez yazılmaması için.
    public var transferID: String
    public var name: String
    public var kind: HistoryKind
    public var direction: TransferDirection
    public var result: HistoryResult
    public var failure: HistoryFailure?
    public var totalBytes: Int64?
    public var completedBytes: Int64
    /// Aktarımın eklendiği an.
    public var startedAt: Date
    /// Bittiği, hata verdiği, durdurulduğu ya da (bitmeden) kaldırıldığı an.
    public var endedAt: Date
    /// Uygulamanın gördüğü veri taşıma süresi (indirirken, gönderirken ya da magnet bilgisi alınırken; saniye). nil: bilinmiyor
    /// (madde 72'den önce eklenmiş aktarımlar): süre eklenmeden bitişe kadardır.
    public var activeSeconds: Double?
    /// Kaynağın yalnızca sunucu adı (bkz. `TransferHistory.sourceHost`).
    public var host: String?
    /// Biten indirmenin klasörü ve en üst öğesi (yalnızca `completed` indirmelerde).
    public var folder: String?
    public var path: String?
    /// Biten indirmenin çıkarılabilen diski (UUID'siyle; madde 330): disk "USB 1" olarak bağlanınca Finder'da Göster öğeyi
    /// orada bulur, eski yolda aynı adla takılı başka bir diske bakmaz. Eski kayıtlarda ve başlangıç diskinde nil.
    public var volume: DiskVolume?
    /// Kaldırılırken ya da durdurulurken verisi Çöp Sepeti'ne taşındı.
    public var dataTrashed: Bool
    /// Aktarım listeden kaldırıldı (bitmiş ya da hatalı olarak).
    public var removedAt: Date?
    /// Çöp Sepeti'ne taşınan öğelerin geldiği ve Çöp Sepeti'nde düştüğü yollar (madde 454, Geri Koy). Eski kayıtlarda,
    /// Çöp Sepeti'siz sonuçlarda ve geri konunca nil.
    public var trashedItems: [TrashedItem]?
    /// Bağlantının tam adresinin tuzlu özeti (madde 501, `LinkDigest`; adres değil). Eski kayıtlarda nil: onlar sunucu adıyla
    /// eşleşir.
    public var urlDigest: String?

    public init(id: UUID = UUID(), transferID: String, name: String, kind: HistoryKind, direction: TransferDirection = .download,
                result: HistoryResult, failure: HistoryFailure? = nil, totalBytes: Int64? = nil, completedBytes: Int64 = 0,
                startedAt: Date, endedAt: Date, activeSeconds: Double? = nil, host: String? = nil, folder: String? = nil,
                path: String? = nil, dataTrashed: Bool = false, removedAt: Date? = nil, volume: DiskVolume? = nil,
                trashedItems: [TrashedItem]? = nil, urlDigest: String? = nil) {
        self.urlDigest = urlDigest
        self.id = id
        self.transferID = transferID
        self.name = name
        self.kind = kind
        self.direction = direction
        self.result = result
        self.failure = failure
        self.totalBytes = totalBytes
        self.completedBytes = completedBytes
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.activeSeconds = activeSeconds
        self.host = host
        self.folder = folder
        self.path = path
        self.dataTrashed = dataTrashed
        self.removedAt = removedAt
        self.volume = volume
        self.trashedItems = trashedItems
    }

    /// Kayıttan (aktarımın bittiği, hata verdiği, durdurulduğu ya da kaldırıldığı an).
    public init(record: TransferRecord, result: HistoryResult, failure: HistoryFailure? = nil, endedAt: Date, dataTrashed: Bool = false) {
        let keepsPath = result == .completed && record.direction == .download
        self.init(transferID: record.id.description, name: record.name, kind: TransferHistory.kind(of: record), direction: record.direction,
                  result: result, failure: result == .failed ? failure : nil, totalBytes: record.totalBytes.flatMap { $0 >= 0 ? $0 : nil },
                  completedBytes: max(0, record.completedBytes), startedAt: TransferHistory.wholeSecond(record.addedAt),
                  endedAt: TransferHistory.wholeSecond(endedAt),
                  activeSeconds: record.activeSeconds > 0 ? record.activeSeconds : nil, host: TransferHistory.sourceHost(of: record),
                  folder: keepsPath ? record.directory : nil, path: keepsPath ? record.localPath : nil,
                  dataTrashed: dataTrashed && record.direction == .download, volume: keepsPath ? record.volume : nil)
    }

    private enum CodingKeys: String, CodingKey {
        case id, transferID, name, kind, direction, result, failure, totalBytes, completedBytes, startedAt, endedAt, activeSeconds
        case host, folder, path, dataTrashed, removedAt, volume, trashedItems, urlDigest
    }

    /// Eksik ve bilinmeyen değerler varsayılanlarla okunur; yalnızca bitiş zamanı olmayan kayıt okunamaz sayılır.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        endedAt = try container.decode(Date.self, forKey: .endedAt)
        id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        transferID = (try? container.decodeIfPresent(String.self, forKey: .transferID)) ?? ""
        name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? ""
        kind = (try? container.decodeIfPresent(HistoryKind.self, forKey: .kind)) ?? HistoryKind(rawValue: "")
        direction = (try? container.decodeIfPresent(TransferDirection.self, forKey: .direction)) ?? .download
        result = (try? container.decodeIfPresent(HistoryResult.self, forKey: .result)) ?? HistoryResult(rawValue: "")
        failure = (try? container.decodeIfPresent(HistoryFailure.self, forKey: .failure)) ?? nil
        totalBytes = (try? container.decodeIfPresent(Int64.self, forKey: .totalBytes)).flatMap { $0 >= 0 ? $0 : nil }
        completedBytes = max(0, (try? container.decodeIfPresent(Int64.self, forKey: .completedBytes)) ?? 0)
        startedAt = (try? container.decodeIfPresent(Date.self, forKey: .startedAt)) ?? endedAt
        activeSeconds = (try? container.decodeIfPresent(Double.self, forKey: .activeSeconds)).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        host = (try? container.decodeIfPresent(String.self, forKey: .host)) ?? nil
        folder = (try? container.decodeIfPresent(String.self, forKey: .folder)) ?? nil
        path = (try? container.decodeIfPresent(String.self, forKey: .path)) ?? nil
        dataTrashed = (try? container.decodeIfPresent(Bool.self, forKey: .dataTrashed)) ?? false
        removedAt = (try? container.decodeIfPresent(Date.self, forKey: .removedAt)) ?? nil
        volume = (try? container.decodeIfPresent(DiskVolume.self, forKey: .volume)) ?? nil
        let trashed = ((try? container.decodeIfPresent([TrashedItem].self, forKey: .trashedItems)) ?? nil)?.filter(\.isValid)
        trashedItems = trashed?.isEmpty == false ? trashed : nil
        urlDigest = ((try? container.decodeIfPresent(String.self, forKey: .urlDigest)) ?? nil).flatMap { LinkDigest.isValid($0) ? $0 : nil }
    }

    /// Süre: uygulamanın ölçtüğü veri taşıma süresi; bilinmiyorsa eklenmeden bitişe kadar geçen zaman.
    public var duration: TimeInterval {
        if let activeSeconds, activeSeconds > 0 { return activeSeconds }
        return max(0, endedAt.timeIntervalSince(startedAt))
    }

    /// Gösterilen boyut: biten aktarımda toplam, öbürlerinde aktarılan bayt.
    public var size: Int64 { result == .completed ? max(totalBytes ?? 0, completedBytes) : completedBytes }

    /// Ortalama hız (bayt/sn): aktarılan bayt / süre; süre bir saniyeden kısaysa ya da veri yoksa nil.
    public var averageSpeed: Int64? {
        let duration = duration
        guard duration >= 1, size > 0 else { return nil }
        let speed = Double(size) / duration
        return speed.isFinite && speed < Double(Int64.max) ? Int64(speed) : nil
    }

    // Tablo sıralaması (KeyPathComparator) için.
    public var sortName: String { name }
    public var sortResult: String { result.rawValue }
    public var sortSpeed: Int64 { averageSpeed ?? -1 }
    public var sortHost: String { host ?? "" }
}

public enum TransferHistory {
    /// Geçmişin en çok tuttuğu kayıt: sınır aşılınca en eski biten kayıtlar silinir.
    public static let capacity = 10_000
    /// Aynı çalışmanın başlangıç zamanı (kayıtlar saniye duyarlılığıyla yazılır).
    static let startTolerance: TimeInterval = 1

    /// Zamanlar saniyeye yuvarlanır: dosyaya ISO 8601 (saniye) yazılır, yeniden okunan kayıt bellektekiyle aynı kalır.
    public static func wholeSecond(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    public static func kind(of record: TransferRecord) -> HistoryKind {
        switch record.id.engine {
        case .aria2: .link
        case .transmission: .torrent
        case .rclone: record.rclone?.sync != nil ? .folderSync : .server
        }
    }

    /// Saklanan kaynak: bağlantılarda (aria2, torrent bağlantıları) http, https, ftp ya da sftp adresinin yalnızca ana
    /// makinesi (kullanıcı adı, parola, kapı, yol ve sorgu atılır; magnet ve yerel dosyalarda nil); sunucu aktarımlarında
    /// ve eşitlemelerde rclone bağlantısının adı (yalnızca düz bir adsa; `:sftp,host=…:` gibi ayrıntılı yazımlar atılır).
    public static func sourceHost(of record: TransferRecord) -> String? {
        switch record.id.engine {
        case .aria2, .transmission:
            return linkHost(record.source)
        case .rclone:
            if let spec = record.rclone { return remoteName(record.direction == .upload ? spec.dstFs : spec.srcFs) }
            return remoteName(record.source)
        }
    }

    public static func linkHost(_ text: String?) -> String? {
        guard let text, let components = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), ["http", "https", "ftp", "sftp"].contains(scheme),
              let host = components.host?.lowercased(), !host.isEmpty, host.count <= 253,
              host.unicodeScalars.allSatisfy({ hostCharacters.contains($0) }) else { return nil }
        return host
    }

    private static let hostCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_:[]%"))
    private static let remoteNameCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " _-.+@"))

    /// "ad:yol" biçimindeki rclone yolunun bağlantı adı.
    public static func remoteName(_ fs: String?) -> String? {
        guard let fs, let colon = fs.firstIndex(of: ":") else { return nil }
        let name = String(fs[..<colon])
        guard !name.isEmpty, name.count <= 64, name.first != " ", name.last != " ",
              name.unicodeScalars.allSatisfy({ remoteNameCharacters.contains($0) }) else { return nil }
        return name
    }

    /// Hatanın türü: notlar (özet uymadı, motor tanımıyor), sonra motorun disk sorunu (aria2 hata kodundan, Transmission ve
    /// rclone iletisinin yalnızca hata kısmından: dosya adları okunmaz, madde 87), yoksa motor hatası.
    public static func failure(of record: TransferRecord, problem: DiskProblem? = nil) -> HistoryFailure {
        if record.note == .checksumMismatch { return .checksumMismatch }
        if record.note == .missingInEngine { return .missingInEngine }
        switch problem ?? DiskProblem.from(message: record.errorMessage, engine: record.id.engine) {
        case .noSpace: return .diskFull
        case .writeFailed: return .diskWrite
        case nil: return .engineError
        }
    }

    /// Aktarımın süren çalışmasının kaydı: aynı kimlik, aynı ekleme zamanı ve listeden henüz kaldırılmamış.
    public static func runIndex(of id: TransferID, startedAt: Date, in entries: [TransferHistoryEntry]) -> Int? {
        let key = id.description
        return entries.lastIndex { entry in
            entry.transferID == key && entry.removedAt == nil && abs(entry.startedAt.timeIntervalSince(startedAt)) < startTolerance
        }
    }

    /// Sınır aşıldıysa en eski biten kayıtlar silinir (öbürlerinin sırası değişmez). - Returns: Silinen kayıt sayısı.
    @discardableResult
    public static func trim(_ entries: inout [TransferHistoryEntry], capacity: Int = capacity) -> Int {
        let excess = entries.count - max(0, capacity)
        guard excess > 0 else { return 0 }
        let oldest = Set(entries.indices.sorted { (entries[$0].endedAt, $0) < (entries[$1].endedAt, $1) }.prefix(excess))
        entries = entries.indices.filter { !oldest.contains($0) }.map { entries[$0] }
        return excess
    }

    /// Arama: ad ya da sunucu adı (büyük küçük harf ve aksan duyarsız).
    public static func matches(_ entry: TransferHistoryEntry, query: String) -> Bool {
        guard !query.isEmpty else { return true }
        return contains(entry.name, query) || entry.host.map { contains($0, query) } ?? false
    }

    /// `range(of:options:)` ile aynı sonuç; metin de arama da yalnızca ASCII ise Foundation'a gitmeden bayt karşılaştırır
    /// (10.000 kayıtlı geçmişte her çizimde ~45 ms tutuyordu). ASCII olmayan bir karakter varsa eski çağrı kullanılır: aksan
    /// ve harf katlama oradadır ("e" ile "é" eşleşir).
    private static func contains(_ text: String, _ query: String) -> Bool {
        let needle = Array(query.utf8)
        if let found = text.utf8.withContiguousStorageIfAvailable({ asciiContains($0, needle) }), let result = found { return result }
        return text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// nil: metin ya da arama ASCII değil.
    private static func asciiContains(_ text: UnsafeBufferPointer<UInt8>, _ needle: [UInt8]) -> Bool? {
        func lower(_ byte: UInt8) -> UInt8 { byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte }
        guard needle.allSatisfy({ $0 < 0x80 }), text.allSatisfy({ $0 < 0x80 }) else { return nil }
        guard needle.count <= text.count else { return false }
        let first = lower(needle[0])
        for start in 0...(text.count - needle.count) where lower(text[start]) == first {
            if (1..<needle.count).allSatisfy({ lower(text[start + $0]) == lower(needle[$0]) }) { return true }
        }
        return false
    }
}

/// Geçmişin dosyası (`<destek>/history.json`, 0600, atomik yazılır). Bozuk bir dosya silinmez: ".corrupt-<zaman>" adıyla
/// kenara alınır; yalnızca bazı kayıtları okunamayan dosyanın bir kopyası ".unreadable-<zaman>" adıyla saklanır.
public struct TransferHistoryStore: Sendable {
    public static let fileName = "history.json"
    public static let currentVersion = 1
    public let url: URL

    public init(url: URL) { self.url = url }

    public struct Loaded: Equatable, Sendable {
        public var entries: [TransferHistoryEntry]
        /// Kenara alınan dosya ya da kopyası (nil: dosya olduğu gibi okundu).
        public var setAside: URL?
        /// Okunamayan kayıt sayısı.
        public var skipped: Int
    }

    private struct Envelope: Encodable {
        var version: Int
        var entries: [TransferHistoryEntry]
    }

    private struct LossyEnvelope: Decodable {
        var entries: [LossyEntry]
    }

    private struct LossyEntry: Decodable {
        var entry: TransferHistoryEntry?
        init(from decoder: Decoder) throws { entry = try? TransferHistoryEntry(from: decoder) }
    }

    public func load(now: Date = Date()) -> Loaded {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return Loaded(entries: [], setAside: nil, skipped: 0) }
        guard let envelope = try? Self.decoder.decode(LossyEnvelope.self, from: data) else {
            let aside = asideURL("corrupt", now: now)
            try? FileManager.default.moveItem(at: url, to: aside)
            return Loaded(entries: [], setAside: aside, skipped: 0)
        }
        let entries = envelope.entries.compactMap(\.entry)
        let skipped = envelope.entries.count - entries.count
        guard skipped > 0 else { return Loaded(entries: entries, setAside: nil, skipped: 0) }
        // Okunabilenler sürer; dosyanın kendisi bir sonraki kayıtta yeniden yazılacağı için önce kopyası saklanır.
        let aside = asideURL("unreadable", now: now)
        try? FileManager.default.copyItem(at: url, to: aside)
        chmod(aside.path, 0o600)
        return Loaded(entries: entries, setAside: aside, skipped: skipped)
    }

    public func save(_ entries: [TransferHistoryEntry]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(Envelope(version: Self.currentVersion, entries: entries))
        try PrivateFiles.directory(url.deletingLastPathComponent())
        try PrivateFiles.write(data, to: url)
    }

    private func asideURL(_ reason: String, now: Date) -> URL {
        let stamp = now.formatted(Date.ISO8601FormatStyle()).replacingOccurrences(of: ":", with: "-")
        return url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).\(reason)-\(stamp)")
    }

    /// Tarihler ISO 8601 (kesirli saniyeli de) ya da 1970'ten bu yana saniye olarak okunur.
    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let seconds = try? container.decode(Double.self) { return Date(timeIntervalSince1970: seconds) }
            let text = try container.decode(String.self)
            if let date = try? Date(text, strategy: Date.ISO8601FormatStyle()) { return date }
            if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "date")
        }
        return decoder
    }
}
