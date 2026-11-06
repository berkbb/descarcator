// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Uzak bir öğenin bilgisi (madde 30; `operations/stat` `metadata` ve isteğe bağlı `showHash`): boyut, değişiklik zamanı,
/// MIME türü, arka ucun bildirdiği izinler ve sahip (salt okunur; rclone bunları değiştiremez) ve özetler.
public struct RemoteItemInfo: Equatable, Sendable {
    public let entry: RemoteEntry
    /// Özet türü → değer (küçük harf onaltılık; rclone'un adlarıyla: "md5", "sha1", "sha256", "quickxor"…).
    public let hashes: [String: String]
    /// Arka ucun üst verisi (yerel ve SFTP'de "mode", "uid", "gid", "btime"…; S3'te "content-type"…).
    public let metadata: [String: String]

    public init(entry: RemoteEntry, hashes: [String: String] = [:], metadata: [String: String] = [:]) {
        self.entry = entry
        self.hashes = hashes
        self.metadata = metadata
    }

    init?(_ item: JSONValue) {
        guard let entry = RcloneClient.entry(item) else { return nil }
        self.entry = entry
        hashes = (item["Hashes"]?.object ?? [:]).compactMapValues { $0.string.flatMap { $0.isEmpty ? nil : $0 } }
        metadata = (item["Metadata"]?.object ?? [:]).compactMapValues { $0.string }
    }

    /// Unix izinleri ("-rw-r--r--"); arka uç `mode` bildirmiyorsa nil. `mode` sekizlik bir sayıdır ("100644", "40755").
    public var permissions: String? {
        metadata["mode"].flatMap { Self.permissions(octal: $0) }
    }

    /// Sahibin ve grubun kimlikleri (rclone yalnızca sayıları bildirir).
    public var owner: String? { metadata["uid"].flatMap { $0.isEmpty ? nil : $0 } }
    public var group: String? { metadata["gid"].flatMap { $0.isEmpty ? nil : $0 } }

    /// Oluşturulma zamanı (`btime`), arka uç bildiriyorsa.
    public var created: Date? { metadata["btime"].flatMap(RcloneClient.parseDate) }

    /// Özetler gösterim sırasıyla: önce yaygın türler, sonra arka uca özgü olanlar (alfabetik).
    public var orderedHashes: [(type: String, value: String)] {
        hashes.sorted { lhs, rhs in
            let left = Self.commonHashes.firstIndex(of: lhs.key) ?? Int.max
            let right = Self.commonHashes.firstIndex(of: rhs.key) ?? Int.max
            return left != right ? left < right : lhs.key < rhs.key
        }.map { ($0.key, $0.value) }
    }

    /// Yavaş özetli arka uçlarda istenen türler (dosya bir kez okunur, her tür ayrıca hesaplanır).
    public static let commonHashes = ["md5", "sha1", "sha256"]

    static func permissions(octal: String) -> String? {
        guard let mode = Int(octal, radix: 8) else { return nil }
        let type: Character = switch mode & 0o170000 {
        case 0o040000: "d"
        case 0o120000: "l"
        default: "-"
        }
        let bits: [(Int, Character)] = [(0o400, "r"), (0o200, "w"), (0o100, "x"), (0o040, "r"), (0o020, "w"), (0o010, "x"),
                                        (0o004, "r"), (0o002, "w"), (0o001, "x")]
        return String(type) + String(bits.map { mode & $0.0 != 0 ? $0.1 : "-" })
    }
}

/// Bağlantının özet desteği (`operations/fsinfo`): türleri ve hesaplamanın pahalı olup olmadığı.
public struct RemoteHashSupport: Equatable, Sendable {
    /// rclone'un bu arka uçta bildirebildiği özet türleri.
    public let types: [String]
    /// Özetler dosyanın okunmasıyla hesaplanır (yerel diskler, SFTP sunucusunda `md5sum`): istenince hesaplanır.
    public let isSlow: Bool

    public init(types: [String], isSlow: Bool) {
        self.types = types
        self.isSlow = isSlow
    }

    /// Bilgi panelinde kendiliğinden istenecek türler: yalnızca sunucunun hazır sakladığı özetler (S3, Drive, OneDrive…).
    public var freeTypes: [String] { isSlow ? [] : types }

    /// "Özetleri Hesapla" düğmesinin istediği türler: yaygın olanlar, yoksa arka ucun ilk türü.
    public var onDemandTypes: [String] {
        let common = RemoteItemInfo.commonHashes.filter(types.contains)
        return common.isEmpty ? Array(types.prefix(1)) : common
    }

    init(_ fsinfo: JSONValue) {
        types = (fsinfo["Hashes"]?.array ?? []).compactMap(\.string)
        isSlow = fsinfo["Features"]?["SlowHash"]?.bool ?? false
    }
}

/// Bağlantının alanı (madde 102; `operations/about`): arka ucun bildirdiği değerler, bildirmediği nil.
public struct RemoteSpace: Equatable, Sendable {
    public var total: Int64?
    public var used: Int64?
    public var free: Int64?

    public init(total: Int64? = nil, used: Int64? = nil, free: Int64? = nil) {
        self.total = total
        self.used = used
        self.free = free
    }

    init(_ about: JSONValue) {
        func value(_ key: String) -> Int64? { about[key]?.int64.flatMap { $0 >= 0 ? $0 : nil } }
        total = value("total")
        used = value("used")
        free = value("free")
    }

    /// Hiçbir değer yok (arka uç alanı bildirmiyor).
    public var isEmpty: Bool { total == nil && used == nil && free == nil }
}

/// Bir klasörün toplam boyutu ve dosya sayısı (madde 102; `operations/size`, yalnızca istenince: bütün ağaç listelenir).
public struct RemoteFolderSize: Equatable, Sendable {
    public var count: Int64
    public var bytes: Int64
    /// Boyutu bilinmeyen dosyalar (Google Docs belgeleri gibi); toplam bunları saymaz.
    public var sizeless: Int64

    public init(count: Int64, bytes: Int64, sizeless: Int64 = 0) {
        self.count = count
        self.bytes = bytes
        self.sizeless = sizeless
    }
}

extension RcloneClient {
    /// Bağlantının alanı (`operations/about`); arka uç desteklemiyorsa rclone hata verir.
    public func space(_ remote: RemoteConnection) async throws -> RemoteSpace {
        RemoteSpace(try await call("operations/about", ["fs": .string(remote.fs)], timeout: 60))
    }

    /// Klasörün toplam boyutu ve dosya sayısı (`operations/size`). Bütün alt klasörler listelenir: iş olarak çalışır,
    /// görev iptal edilince durur.
    public func folderSize(_ remote: RemoteConnection, path: String) async throws -> RemoteFolderSize {
        let (_, status) = try await runJobStatus("operations/size", ["fs": .string(remote.fs + RemotePath.normalized(path))])
        guard status.success else { throw RPCError.engine(status.error ?? "") }
        guard let output = status.output, let count = output["count"]?.int64, let bytes = output["bytes"]?.int64 else {
            throw RPCError.invalidResponse
        }
        return RemoteFolderSize(count: max(0, count), bytes: max(0, bytes), sizeless: max(0, output["sizeless"]?.int64 ?? 0))
    }
}

extension RcloneClient {
    /// Öğenin bilgisi (`operations/stat` `metadata`). `hashTypes` boş değilse bu özetler de istenir (yavaş arka uçlarda
    /// dosya okunur); yoksa nil.
    public func info(_ remote: RemoteConnection, path: String, hashTypes: [String] = []) async throws -> RemoteItemInfo? {
        var options: [String: JSONValue] = ["metadata": true]
        if !hashTypes.isEmpty {
            options["showHash"] = true
            options["hashTypes"] = .array(hashTypes.map(JSONValue.string))
        }
        // Özet hesaplamak uzun sürebilir (büyük dosya, yavaş sunucu): iş olarak çalışır, görev iptal edilince durur.
        let (_, status) = try await runJobStatus("operations/stat", [
            "fs": .string(remote.fs), "remote": .string(RemotePath.normalized(path)), "opt": .object(options),
        ])
        guard status.success else { throw RPCError.engine(status.error ?? "") }
        guard let item = status.output?["item"], item.object != nil else { return nil }
        return RemoteItemInfo(item)
    }

    /// Bağlantının özet türleri ve hızları (`operations/fsinfo`).
    public func hashSupport(_ remote: RemoteConnection) async throws -> RemoteHashSupport {
        RemoteHashSupport(try await call("operations/fsinfo", ["fs": .string(remote.fs)], timeout: 60))
    }

    /// Özeti olmayan arka uçlarda (FTP, WebDAV…) dosyayı indirerek özet hesaplar (`operations/hashsum` `download`). Bütün
    /// dosya okunur; yalnızca kullanıcı isteyince çağrılır. Görev iptal edilince iş durur.
    public func hashByDownloading(_ remote: RemoteConnection, path: String, type: String = "sha256") async throws -> String {
        let (_, status) = try await runJobStatus("operations/hashsum", [
            "fs": .string(remote.fs + RemotePath.normalized(path)), "hashType": .string(type), "download": true,
        ])
        guard status.success else { throw RPCError.engine(status.error ?? "") }
        // "f55f…d114  a.txt": özet, iki boşluk, ad.
        guard let line = status.output?["hashsum"]?.array?.first?.string,
              let hash = line.split(separator: " ", maxSplits: 1).first, !hash.isEmpty else { throw RPCError.invalidResponse }
        return String(hash)
    }
}
