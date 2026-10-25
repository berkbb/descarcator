// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation

/// .torrent dosyasının eklemeden önce gösterilen bilgisi (madde 23): ad, dosyalar ve boyutları, bilgi özeti. Dosya
/// motora gönderilmeden uygulamada okunur. Transmission dosyaları aynı sırayla listeler (yolları ise temizleyebilir); seçim
/// eklendikten sonra daemon'un listesine sırayla, sayılar tutmazsa yola göre eşlenir (`TorrentFileChoice.mapped`).
public struct TorrentMetainfo: Equatable, Sendable {
    public struct File: Equatable, Sendable {
        /// Transmission'daki gibi: çok dosyalı torrentte "ad/alt/dosya", tek dosyada "ad".
        public var path: String
        public var length: Int64

        public init(path: String, length: Int64) {
            self.path = path
            self.length = length
        }
    }

    public var name: String
    public var files: [File]
    /// v1 bilgi özeti (40 onaltılık); yalnızca v2 olan torrentlerde nil.
    public var infoHash: String?
    public var isPrivate: Bool

    public init(name: String, files: [File], infoHash: String? = nil, isPrivate: Bool = false) {
        self.name = name
        self.files = files
        self.infoHash = infoHash
        self.isPrivate = isPrivate
    }

    public var totalSize: Int64 { files.map(\.length).saturatingSum() }

    public enum ParseError: Error, Equatable {
        case invalid
        case tooDeep
        case noInfo
    }

    /// Bencode: en çok `maxDepth` iç içe liste/sözlük, en çok `maxFiles` dosya (bozuk ya da kötü niyetli dosyalar
    /// belleği ve yığını tüketmesin; boyut zaten `AppModel.maxMetadataFileBytes` ile sınırlıdır).
    public static let maxDepth = 64
    public static let maxFiles = 200_000

    public static func parse(_ data: Data) throws -> TorrentMetainfo {
        var reader = Reader(bytes: [UInt8](data))
        guard case .dictionary(let root) = try reader.value(depth: 0) else { throw ParseError.invalid }
        guard let infoValue = root["info"], case .dictionary(let info) = infoValue else { throw ParseError.noInfo }
        let name = info["name.utf-8"]?.text ?? info["name"]?.text ?? ""
        var files: [File] = []
        if case .list(let list)? = info["files"] {
            for item in list {
                guard case .dictionary(let file) = item else { continue }
                // BEP 47 dolgu dosyaları da listelenir: Transmission 4.1.4 onları da dosya sayar (sıra aynı kalsın).
                guard case .list(let components)? = file["path.utf-8"] ?? file["path"] else { continue }
                let parts = components.compactMap(\.text)
                guard !parts.isEmpty else { continue }
                files.append(File(path: ([name] + parts).joined(separator: "/"), length: max(0, file["length"]?.integer ?? 0)))
                if files.count > maxFiles { throw ParseError.invalid }
            }
        } else if let length = info["length"]?.integer {
            files = [File(path: name, length: max(0, length))]
        } else if case .dictionary(let tree)? = info["file tree"] {
            // Yalnızca v2: dosya ağacı (sözlük anahtarları sıralıdır).
            func walk(_ node: [String: Bencode], _ prefix: [String], depth: Int) throws {
                guard depth < maxDepth else { throw ParseError.tooDeep }
                for key in node.keys.sorted() {
                    guard case .dictionary(let child)? = node[key] else { continue }
                    if key.isEmpty {
                        files.append(File(path: prefix.joined(separator: "/"), length: max(0, child["length"]?.integer ?? 0)))
                        if files.count > maxFiles { throw ParseError.invalid }
                    } else {
                        try walk(child, prefix + [key], depth: depth + 1)
                    }
                }
            }
            try walk(tree, [name], depth: 0)
            // Tek dosyalı v2 torrentte ağaç "ad" → dosyadır; Transmission yolu "ad" olarak gösterir.
            if files.count == 1, files[0].path == "\(name)/\(name)" { files[0].path = name }
        }
        guard !files.isEmpty else { throw ParseError.noInfo }
        let hash = reader.infoRange.map { Insecure.SHA1.hash(data: data[data.startIndex + $0.lowerBound..<data.startIndex + $0.upperBound]) }
            .map { $0.map { String(format: "%02x", $0) }.joined() }
        return TorrentMetainfo(name: name, files: files, infoHash: info["meta version"]?.integer == 2 && info["pieces"] == nil ? nil : hash,
                               isPrivate: info["private"]?.integer == 1)
    }

    /// Bencode değeri.
    indirect enum Bencode: Equatable {
        case integer(Int64)
        case bytes([UInt8])
        case list([Bencode])
        case dictionary([String: Bencode])

        var integer: Int64? { if case .integer(let value) = self { value } else { nil } }
        /// UTF-8 metin (geçersiz baytlar yerine � konur).
        var text: String? { if case .bytes(let bytes) = self { String(decoding: bytes, as: UTF8.self) } else { nil } }
    }

    struct Reader {
        let bytes: [UInt8]
        var index = 0
        /// Kök sözlüğün "info" değerinin bayt aralığı (özet için).
        var infoRange: Range<Int>?

        init(bytes: [UInt8]) { self.bytes = bytes }

        mutating func value(depth: Int) throws -> Bencode {
            guard depth < TorrentMetainfo.maxDepth else { throw ParseError.tooDeep }
            guard index < bytes.count else { throw ParseError.invalid }
            switch bytes[index] {
            case UInt8(ascii: "i"):
                index += 1
                let number = try digits(until: UInt8(ascii: "e"), allowsSign: true)
                return .integer(number)
            case UInt8(ascii: "l"):
                index += 1
                var items: [Bencode] = []
                while true {
                    guard index < bytes.count else { throw ParseError.invalid }
                    if bytes[index] == UInt8(ascii: "e") { index += 1; return .list(items) }
                    items.append(try value(depth: depth + 1))
                }
            case UInt8(ascii: "d"):
                index += 1
                var items: [String: Bencode] = [:]
                while true {
                    guard index < bytes.count else { throw ParseError.invalid }
                    if bytes[index] == UInt8(ascii: "e") { index += 1; return .dictionary(items) }
                    guard case .bytes(let keyBytes) = try string() else { throw ParseError.invalid }
                    let key = String(decoding: keyBytes, as: UTF8.self)
                    let start = index
                    let item = try value(depth: depth + 1)
                    if depth == 0, key == "info" { infoRange = start..<index }
                    items[key] = item
                }
            case UInt8(ascii: "0")...UInt8(ascii: "9"):
                return try string()
            default:
                throw ParseError.invalid
            }
        }

        mutating func string() throws -> Bencode {
            let length = try digits(until: UInt8(ascii: ":"), allowsSign: false)
            guard length >= 0, length <= Int64(bytes.count - index) else { throw ParseError.invalid }
            let end = index + Int(length)
            defer { index = end }
            return .bytes(Array(bytes[index..<end]))
        }

        mutating func digits(until terminator: UInt8, allowsSign: Bool) throws -> Int64 {
            var negative = false
            if allowsSign, index < bytes.count, bytes[index] == UInt8(ascii: "-") {
                negative = true
                index += 1
            }
            var value: Int64 = 0
            var count = 0
            while index < bytes.count, bytes[index] != terminator {
                let byte = bytes[index]
                guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte), count < 19 else { throw ParseError.invalid }
                value = value * 10 + Int64(byte - UInt8(ascii: "0"))
                count += 1
                index += 1
            }
            guard index < bytes.count, count > 0 else { throw ParseError.invalid }
            index += 1
            return negative ? -value : value
        }
    }
}

/// Magnet bağlantısının eklemeden önce gösterilen bilgisi: görünen ad (`dn`) ve bilgi özeti (`xt`).
public struct MagnetInfo: Equatable, Sendable {
    public var name: String?
    public var infoHash: String?

    public init(_ link: String) {
        let items = URLComponents(string: link)?.queryItems ?? []
        name = items.first { $0.name == "dn" }?.value.flatMap { $0.isEmpty ? nil : $0 }
        infoHash = items.first { $0.name == "xt" }?.value.flatMap { value -> String? in
            for prefix in ["urn:btih:", "urn:btmh:"] where value.lowercased().hasPrefix(prefix) {
                return String(value.dropFirst(prefix.count)).lowercased()
            }
            return nil
        }
    }
}
