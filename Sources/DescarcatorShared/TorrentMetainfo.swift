// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Foundation

/// .torrent dosyasının eklemeden önce gösterilen bilgisi (madde 23): ad, dosyalar ve boyutları, bilgi özeti. Dosya
/// motora gönderilmeden uygulamada okunur. Transmission dosyaları aynı sırayla listeler (yolları ise temizleyebilir); seçim
/// eklendikten sonra daemon'un listesine sırayla, sayılar tutmazsa yola göre eşlenir (`TorrentFileChoice.mapped`). Finder
/// Hızlı Bakış eklentisi (madde 123) aynı okuyucuyu kullanır; parça, oluşturma, yorum, web kaynağı ve izleyici alanları
/// onun içindir ve bozuksa yok sayılır (dosya bunlar yüzünden reddedilmez).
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
    /// Parça boyutu (`piece length`, bayt); sıfır ya da eksi ise nil.
    public var pieceLength: Int64?
    /// Parça sayısı: v1'de `pieces` / 20, yalnızca v2 olan torrentte dosya başına parçaların toplamı.
    public var pieceCount: Int64?
    /// `creation date` (Unix zamanı); 1970 ile 3000 yılı arasında değilse nil.
    public var createdAt: Date?
    /// `created by` (oluşturan program), en çok `maxTextBytes` bayt.
    public var createdBy: String?
    /// `comment`, en çok `maxTextBytes` bayt.
    public var comment: String?
    /// İzleyiciler katman katman (BEP 12 `announce-list`; yoksa `announce`), tekrarsız, toplam en çok `maxAddresses`.
    public var trackers: [[String]]
    /// Web kaynakları (BEP 19 `url-list`, BEP 17 `httpseeds`), tekrarsız, en çok `maxAddresses`.
    public var webSeeds: [String]
    /// `maxAddresses` sınırı yüzünden alınmayan izleyici ve web kaynağı adresleri (tekrarlar dahil sayılır).
    public var moreTrackers: Int
    public var moreWebSeeds: Int

    public init(name: String, files: [File], infoHash: String? = nil, isPrivate: Bool = false, pieceLength: Int64? = nil,
                pieceCount: Int64? = nil, createdAt: Date? = nil, createdBy: String? = nil, comment: String? = nil,
                trackers: [[String]] = [], webSeeds: [String] = [], moreTrackers: Int = 0, moreWebSeeds: Int = 0) {
        self.name = name
        self.files = files
        self.infoHash = infoHash
        self.isPrivate = isPrivate
        self.pieceLength = pieceLength
        self.pieceCount = pieceCount
        self.createdAt = createdAt
        self.createdBy = createdBy
        self.comment = comment
        self.trackers = trackers
        self.webSeeds = webSeeds
        self.moreTrackers = moreTrackers
        self.moreWebSeeds = moreWebSeeds
    }

    public var totalSize: Int64 { files.map(\.length).saturatingSum() }

    /// .torrent ve Metalink dosyaları küçüktür; daha büyükleri okunmaz (uygulama ve Hızlı Bakış eklentisi aynı sınırı
    /// kullanır).
    public static let maxFileBytes = 16 << 20

    public enum ParseError: Error, Equatable {
        case invalid
        case tooDeep
        case noInfo
    }

    /// Bencode: en çok `maxDepth` iç içe liste/sözlük, en çok `maxFiles` dosya (bozuk ya da kötü niyetli dosyalar
    /// belleği ve yığını tüketmesin; boyut zaten `maxFileBytes` ile sınırlıdır).
    public static let maxDepth = 64
    public static let maxFiles = 200_000
    /// Saklanan en çok izleyici ve web kaynağı adresi; yorum ve oluşturan programın en çok baytı.
    public static let maxAddresses = 1_000
    public static let maxTextBytes = 64 << 10
    /// Dosya yollarının toplam baytı. Her yol torrentin adıyla (v2 ağacında üst klasörlerin adlarıyla) başlar; ad ya da
    /// klasör adı dosyada bir kez yazılır ama her dosyanın yolunda yinelenir: 10 MiB'lık bir ad ve 200 000 boş dosya
    /// 16 MiB'lık bir dosyadan 2 TB'lık yol üretirdi.
    public static let maxPathBytes = 4 * maxFileBytes

    /// Dosya ağaç kurulmadan okunur (`Scanner`): yalnızca gereken alanlar metne çevrilir, öbür her değer sözdizimi
    /// denetlenerek atlanır, bellek girdinin yapısıyla değil sonuçla büyür. Değer ağacı kuran eski okuyucu 16 MiB'lık
    /// düşmanca bir girdide (8 milyon boş sözlük) 475 MB, 200 000 dosyalı gerçek bir torrentte 156 MB tutuyordu; Hızlı
    /// Bakış eklentileri bundan çok daha azında sonlandırılabilir (madde 123).
    public static func parse(_ data: Data) throws -> TorrentMetainfo {
        var fields = try data.withUnsafeBytes { raw -> Scanner.Fields in
            var scanner = Scanner(bytes: raw)
            return try scanner.root()
        }
        guard var info = fields.info else { throw ParseError.noInfo }
        fields.info = nil
        let name = info.nameUTF8 ?? info.name ?? ""
        // Yollar yerinde tamamlanır (dizinin ikinci bir kopyası olmasın: 200 000 dosyada fark onlarca MB).
        var files: [File] = []
        if info.files != nil {
            files = info.files ?? []
            info.files = nil
            info.fileTree = nil
            guard (name.utf8.count + 1) * files.count <= maxPathBytes else { throw ParseError.invalid }
            prefix(&files, with: name, topLevelIsName: false)
        } else if let length = info.length {
            files = [File(path: name, length: max(0, length))]
        } else if info.fileTree != nil {
            files = info.fileTree ?? []
            info.fileTree = nil
            guard (name.utf8.count + 1) * files.count <= maxPathBytes else { throw ParseError.invalid }
            prefix(&files, with: name, topLevelIsName: true)
            // Tek dosyalı v2 torrentte ağaç "ad" → dosyadır; Transmission yolu "ad" olarak gösterir.
            if files.count == 1, files[0].path == "\(name)/\(name)" { files[0].path = name }
        }
        guard !files.isEmpty else { throw ParseError.noInfo }
        let hash = fields.infoRange.map { Insecure.SHA1.hash(data: data[data.startIndex + $0.lowerBound..<data.startIndex + $0.upperBound]) }
            .map { $0.map { String(format: "%02x", $0) }.joined() }
        var metainfo = TorrentMetainfo(name: name, files: files, infoHash: info.metaVersion == 2 && !info.hasPieces ? nil : hash,
                                       isPrivate: info.privateFlag == 1)
        metainfo.pieceLength = info.pieceLength.flatMap { $0 > 0 ? $0 : nil }
        if let bytes = info.piecesByteCount, bytes > 0, bytes % 20 == 0 {
            metainfo.pieceCount = Int64(bytes / 20)
        } else if let pieceLength = metainfo.pieceLength, info.metaVersion == 2 {
            // v2: her dosya kendi parçalarından oluşur (boş dosyaların parçası yoktur).
            metainfo.pieceCount = files.map { $0.length / pieceLength + ($0.length % pieceLength == 0 ? 0 : 1) }.saturatingSum()
        }
        if let seconds = fields.creationDate, seconds > 0, seconds < 32_503_680_000 {
            metainfo.createdAt = Date(timeIntervalSince1970: TimeInterval(seconds))
        }
        metainfo.createdBy = fields.createdBy
        metainfo.comment = fields.comment
        // BEP 12: `announce-list` varsa `announce` kullanılmaz.
        metainfo.trackers = fields.announceList.isEmpty ? (fields.announce.map { [[$0]] } ?? []) : fields.announceList
        metainfo.moreTrackers = fields.announceList.isEmpty ? 0 : fields.moreTrackers
        metainfo.webSeeds = fields.webSeeds
        metainfo.moreWebSeeds = fields.moreWebSeeds
        return metainfo
    }

    /// Göreli yolların önüne torrentin adı konur ("ad/alt/dosya"). v2 ağacının en üstündeki dosyanın göreli yolu boştur ve
    /// yolu yalnızca addır; v1 listesinde boş göreli yol tek öğesi boş olan bir yoldur ("ad/", ağaç kuran okuyucudaki gibi).
    private static func prefix(_ files: inout [File], with name: String, topLevelIsName: Bool) {
        for index in files.indices {
            let relative = files[index].path
            files[index].path = relative.isEmpty && topLevelIsName ? name : name + "/" + relative
        }
    }

    /// .torrent dosyasının izleyicilerini ve yorumunu değiştirir (`announce`, `announce-list`); bilgi sözlüğü bayt bayt korunur, bilgi
    /// özeti değişmez. Torrent oluştururken izleyici adresleri (özel izleyicilerin parola anahtarı, "passkey") komut
    /// satırına yazılmasın diye transmission-create'e verilmez, sonra burada eklenir.
    /// - Parameters:
    ///   - trackers: Her katman bir liste; boşsa izleyici alanları kaldırılır.
    ///   - comment: Boş değilse yorum ("comment") olarak yazılır.
    public static func rewritingTopLevel(of data: Data, trackers tiers: [[String]], comment: String = "") throws -> Data {
        var reader = Reader(bytes: [UInt8](data))
        guard case .dictionary(var root) = try reader.value(depth: 0), let range = reader.infoRange, reader.index == reader.bytes.count else {
            throw ParseError.invalid
        }
        root["info"] = nil
        root["announce"] = nil
        root["announce-list"] = nil
        let comment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !comment.isEmpty { root["comment"] = .bytes(Array(comment.utf8)) }
        let tiers = tiers.map { $0.filter { !$0.isEmpty } }.filter { !$0.isEmpty }
        if let first = tiers.first?.first {
            root["announce"] = .bytes(Array(first.utf8))
            if tiers.flatMap({ $0 }).count > 1 {
                root["announce-list"] = .list(tiers.map { .list($0.map { .bytes(Array($0.utf8)) }) })
            }
        }
        var output: [UInt8] = [UInt8(ascii: "d")]
        let keys = (Array(root.keys) + ["info"]).sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
        for key in keys {
            Bencode.bytes(Array(key.utf8)).encode(into: &output)
            if key == "info" { output += reader.bytes[range] } else { root[key]?.encode(into: &output) }
        }
        output.append(UInt8(ascii: "e"))
        return Data(output)
    }

    /// Bencode değeri.
    indirect enum Bencode: Equatable {
        /// Sözlük anahtarları bayt sırasıyla yazılır (bencode kuralı).
        func encode(into output: inout [UInt8]) {
            switch self {
            case .integer(let value): output += Array("i\(value)e".utf8)
            case .bytes(let bytes): output += Array("\(bytes.count):".utf8) + bytes
            case .list(let items):
                output.append(UInt8(ascii: "l"))
                for item in items { item.encode(into: &output) }
                output.append(UInt8(ascii: "e"))
            case .dictionary(let items):
                output.append(UInt8(ascii: "d"))
                for key in items.keys.sorted(by: { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }) {
                    Bencode.bytes(Array(key.utf8)).encode(into: &output)
                    items[key]?.encode(into: &output)
                }
                output.append(UInt8(ascii: "e"))
            }
        }

        case integer(Int64)
        case bytes([UInt8])
        case list([Bencode])
        case dictionary([String: Bencode])

        var integer: Int64? { if case .integer(let value) = self { value } else { nil } }
        /// UTF-8 metin (geçersiz baytlar yerine � konur).
        var text: String? { if case .bytes(let bytes) = self { String(decoding: bytes, as: UTF8.self) } else { nil } }
    }

    /// Değer ağacı kuran okuyucu: yalnızca `rewritingTopLevel` kullanır (uygulamanın kendi oluşturduğu torrentler; kök
    /// sözlüğün bilinmeyen anahtarları olduğu gibi yazılır). Testlerde `Scanner`'ın başvuru okuyucusudur.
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
            var cursor = Cursor(index: index)
            let value = try cursor.number(in: bytes.count, until: terminator, allowsSign: allowsSign) { bytes[$0] }
            index = cursor.index
            return value
        }
    }

    /// Sayı okuma (tamsayılar ve dize uzunlukları); iki okuyucu da kullanır. Taşma bir hatadır: 19 basamaklı bir sayı
    /// (ör. `i9999999999999999999e`) Int64'ü taşırıp uygulamayı çökertiyordu (madde 123'te bulundu).
    struct Cursor {
        var index: Int

        mutating func number(in count: Int, until terminator: UInt8, allowsSign: Bool, byte: (Int) -> UInt8) throws -> Int64 {
            var negative = false
            if allowsSign, index < count, byte(index) == UInt8(ascii: "-") {
                negative = true
                index += 1
            }
            var value: Int64 = 0
            var digits = 0
            while index < count, byte(index) != terminator {
                let current = byte(index)
                guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(current) else { throw ParseError.invalid }
                let (shifted, overflowed) = value.multipliedReportingOverflow(by: 10)
                let (sum, carried) = shifted.addingReportingOverflow(Int64(current - UInt8(ascii: "0")))
                guard !overflowed, !carried else { throw ParseError.invalid }
                value = sum
                digits += 1
                index += 1
            }
            guard index < count, digits > 0 else { throw ParseError.invalid }
            index += 1
            return negative ? -value : value
        }
    }

    /// Ağaç kurmadan okuyan bencode tarayıcısı: `parse`'ın kullandığı alanları toplar, öbür değerleri sözdizimini
    /// denetleyerek atlar. Derinlik `Reader` ile aynı sayılır (kök 0, kökün değerleri 1…); aynı anahtar bir sözlükte iki kez
    /// geçerse sonuncusu geçerlidir (`Reader`'daki sözlük gibi).
    struct Scanner {
        struct Info {
            var name: String?
            var nameUTF8: String?
            /// Son `files` değeri bir listeyse dosyaları (boş olabilir). Yollar torrentin adından sonraki kısımdır ("alt/dosya");
            /// v2 ağacının en üstündeki dosyada boştur. Ad, `parse` sonunda eklenir (sözlükte `files`, `name`'den önce gelir).
            var files: [File]?
            var length: Int64?
            /// Son `file tree` değeri bir sözlükse dosyaları.
            var fileTree: [File]?
            var pieceLength: Int64?
            var hasPieces = false
            var piecesByteCount: Int?
            var privateFlag: Int64?
            var metaVersion: Int64?
        }

        struct Fields {
            var info: Info?
            var infoRange: Range<Int>?
            var announce: String?
            var announceList: [[String]] = []
            var moreTrackers = 0
            var creationDate: Int64?
            var createdBy: String?
            var comment: String?
            var webSeeds: [String] = []
            var moreWebSeeds = 0
        }

        /// Tekrarsız, sınırlı adres listesi (izleyiciler ya da web kaynakları).
        struct Addresses {
            var seen = Set<String>()
            var more = 0

            /// Boş ve tekrarlanan adres atlanır; `maxAddresses` doluysa yalnızca sayılır.
            mutating func add(_ address: String, to list: inout [String]) {
                guard !address.isEmpty, !seen.contains(address) else { return }
                guard seen.count < TorrentMetainfo.maxAddresses else {
                    more += 1
                    return
                }
                seen.insert(address)
                list.append(address)
            }
        }

        let bytes: UnsafeRawBufferPointer
        var index = 0

        init(bytes: UnsafeRawBufferPointer) { self.bytes = bytes }

        // MARK: Kök ve bilgi sözlüğü

        mutating func root() throws -> Fields {
            var fields = Fields()
            guard try peek() == UInt8(ascii: "d") else {
                try skip(depth: 0)
                throw ParseError.invalid
            }
            try open(depth: 0)
            var createdBy: (plain: String?, utf8: String?) = (nil, nil)
            var comment: (plain: String?, utf8: String?) = (nil, nil)
            var webSeeds = Addresses()
            while let key = try nextKey() {
                let limit = TorrentMetainfo.maxTextBytes
                switch keyText(key) {
                case "info":
                    let start = index
                    fields.info = try info(depth: 1)
                    fields.infoRange = start..<index
                case "announce": fields.announce = try textOrSkip(depth: 1, limit: limit).flatMap { $0.isEmpty ? nil : $0 }
                case "announce-list": (fields.announceList, fields.moreTrackers) = try tiers(depth: 1)
                case "creation date": fields.creationDate = try integerOrSkip(depth: 1)
                case "created by": createdBy.plain = try textOrSkip(depth: 1, limit: limit)
                case "created by.utf-8": createdBy.utf8 = try textOrSkip(depth: 1, limit: limit)
                case "comment": comment.plain = try textOrSkip(depth: 1, limit: limit)
                case "comment.utf-8": comment.utf8 = try textOrSkip(depth: 1, limit: limit)
                case "url-list", "httpseeds": try addresses(depth: 1, into: &fields.webSeeds, unique: &webSeeds)
                default: try skip(depth: 1)
                }
            }
            fields.moreWebSeeds = webSeeds.more
            fields.createdBy = [createdBy.utf8, createdBy.plain].compactMap { $0 }.first { !$0.isEmpty }
            fields.comment = [comment.utf8, comment.plain].compactMap { $0 }.first { !$0.isEmpty }
            return fields
        }

        /// Bilgi sözlüğü; değer sözlük değilse atlanır ve nil döner.
        mutating func info(depth: Int) throws -> Info? {
            guard try peek() == UInt8(ascii: "d") else {
                try skip(depth: depth)
                return nil
            }
            try open(depth: depth)
            var info = Info()
            while let key = try nextKey() {
                let inner = depth + 1
                switch keyText(key) {
                case "name": info.name = try textOrSkip(depth: inner)
                case "name.utf-8": info.nameUTF8 = try textOrSkip(depth: inner)
                case "files": info.files = try fileList(depth: inner)
                case "length": info.length = try integerOrSkip(depth: inner)
                case "file tree": info.fileTree = try fileTree(depth: inner)
                case "piece length": info.pieceLength = try integerOrSkip(depth: inner)
                case "pieces":
                    info.hasPieces = true
                    info.piecesByteCount = try stringOrSkip(depth: inner)?.count
                case "private": info.privateFlag = try integerOrSkip(depth: inner)
                case "meta version": info.metaVersion = try integerOrSkip(depth: inner)
                default: try skip(depth: inner)
                }
            }
            return info
        }

        /// v1 dosya listesi (`files`): sözlük olmayan öğeler ve yolu olmayanlar atlanır. BEP 47 dolgu dosyaları da
        /// listelenir: Transmission 4.1.4 onları da dosya sayar (sıra aynı kalsın).
        mutating func fileList(depth: Int) throws -> [File]? {
            guard try peek() == UInt8(ascii: "l") else {
                try skip(depth: depth)
                return nil
            }
            try open(depth: depth)
            var entries: [File] = []
            while try !close() {
                let itemDepth = depth + 1
                guard try peek() == UInt8(ascii: "d") else {
                    try skip(depth: itemDepth)
                    continue
                }
                try open(depth: itemDepth)
                var length: Int64?
                // `path.utf-8` varsa (türü ne olursa olsun) o kullanılır; liste değilse dosya atlanır.
                var utf8Path: PathValue?
                var plainPath: PathValue?
                while let key = try nextKey() {
                    switch keyText(key) {
                    case "length": length = try integerOrSkip(depth: itemDepth + 1)
                    case "path": plainPath = try components(depth: itemDepth + 1).map(PathValue.list) ?? .other
                    case "path.utf-8": utf8Path = try components(depth: itemDepth + 1).map(PathValue.list) ?? .other
                    default: try skip(depth: itemDepth + 1)
                    }
                }
                guard case .list(let parts)? = utf8Path ?? plainPath, !parts.isEmpty else { continue }
                entries.append(File(path: parts.joined(separator: "/"), length: max(0, length ?? 0)))
                if entries.count > TorrentMetainfo.maxFiles { throw ParseError.invalid }
            }
            return entries
        }

        enum PathValue {
            case list([String])
            case other
        }

        /// Bir yolun öğeleri (dize olmayanlar atlanır); değer liste değilse nil.
        mutating func components(depth: Int) throws -> [String]? {
            guard try peek() == UInt8(ascii: "l") else {
                try skip(depth: depth)
                return nil
            }
            try open(depth: depth)
            var parts: [String] = []
            while try !close() {
                if let part = try textOrSkip(depth: depth + 1) { parts.append(part) }
            }
            return parts
        }

        /// Yalnızca v2: dosya ağacı (`file tree`); boş anahtar bir dosyadır. Değer sözlük değilse nil.
        mutating func fileTree(depth: Int) throws -> [File]? {
            guard try peek() == UInt8(ascii: "d") else {
                try skip(depth: depth)
                return nil
            }
            var entries: [File] = []
            var prefix: [String] = []
            var pathBytes = 0
            try walk(depth: depth, prefix: &prefix, pathBytes: &pathBytes, into: &entries)
            return entries
        }

        mutating func walk(depth: Int, prefix: inout [String], pathBytes: inout Int, into entries: inout [File]) throws {
            try open(depth: depth)
            while let key = try nextKey() {
                let childDepth = depth + 1
                guard try peek() == UInt8(ascii: "d") else {
                    try skip(depth: childDepth)
                    continue
                }
                if key.isEmpty {
                    try open(depth: childDepth)
                    var length: Int64?
                    while let field = try nextKey() {
                        if keyText(field) == "length" { length = try integerOrSkip(depth: childDepth + 1) } else { try skip(depth: childDepth + 1) }
                    }
                    pathBytes += prefix.reduce(0) { $0 + $1.utf8.count + 1 }
                    guard pathBytes <= TorrentMetainfo.maxPathBytes else { throw ParseError.invalid }
                    entries.append(File(path: prefix.joined(separator: "/"), length: max(0, length ?? 0)))
                    if entries.count > TorrentMetainfo.maxFiles { throw ParseError.invalid }
                } else {
                    prefix.append(text(key))
                    try walk(depth: childDepth, prefix: &prefix, pathBytes: &pathBytes, into: &entries)
                    prefix.removeLast()
                }
            }
        }

        /// `announce-list`: katmanlar (liste olmayan katmanlar ve dize olmayan adresler atlanır), bütün katmanlarda
        /// tekrarsız; `maxAddresses`'tan sonrası yalnızca sayılır. Değer liste değilse boş.
        mutating func tiers(depth: Int) throws -> (tiers: [[String]], more: Int) {
            guard try peek() == UInt8(ascii: "l") else {
                try skip(depth: depth)
                return ([], 0)
            }
            try open(depth: depth)
            var unique = Addresses()
            var tiers: [[String]] = []
            while try !close() {
                guard try peek() == UInt8(ascii: "l") else {
                    try skip(depth: depth + 1)
                    continue
                }
                var tier: [String] = []
                try addresses(depth: depth + 1, into: &tier, unique: &unique)
                if !tier.isEmpty { tiers.append(tier) }
            }
            return (tiers, unique.more)
        }

        /// Bir adres ya da adres listesi (web kaynakları, bir izleyici katmanı); dize olmayan öğeler atlanır.
        mutating func addresses(depth: Int, into list: inout [String], unique: inout Addresses) throws {
            let limit = TorrentMetainfo.maxTextBytes
            switch try peek() {
            case UInt8(ascii: "l"):
                try open(depth: depth)
                while try !close() {
                    if let range = try stringOrSkip(depth: depth + 1) { unique.add(text(range, limit: limit), to: &list) }
                }
            default:
                if let range = try stringOrSkip(depth: depth) { unique.add(text(range, limit: limit), to: &list) }
            }
        }

        // MARK: Değerler

        func peek() throws -> UInt8 {
            guard index < bytes.count else { throw ParseError.invalid }
            return bytes[index]
        }

        /// Bir liste ya da sözlük açar (`l`/`d` geçilir).
        mutating func open(depth: Int) throws {
            guard depth < TorrentMetainfo.maxDepth else { throw ParseError.tooDeep }
            index += 1
        }

        /// Açık liste ya da sözlük bitti mi (öyleyse `e` geçilir).
        mutating func close() throws -> Bool {
            guard try peek() == UInt8(ascii: "e") else { return false }
            index += 1
            return true
        }

        /// Sözlüğün sıradaki anahtarı; sözlük bittiyse nil.
        mutating func nextKey() throws -> Range<Int>? {
            try close() ? nil : try string()
        }

        mutating func string() throws -> Range<Int> {
            let length = try number(until: UInt8(ascii: ":"), allowsSign: false)
            guard length >= 0, length <= Int64(bytes.count - index) else { throw ParseError.invalid }
            let range = index..<index + Int(length)
            index = range.upperBound
            return range
        }

        mutating func number(until terminator: UInt8, allowsSign: Bool) throws -> Int64 {
            var cursor = Cursor(index: index)
            let bytes = self.bytes
            let value = try cursor.number(in: bytes.count, until: terminator, allowsSign: allowsSign) { bytes[$0] }
            index = cursor.index
            return value
        }

        /// Sıradaki değer bir tamsayıysa okunur; değilse atlanır ve nil döner.
        mutating func integerOrSkip(depth: Int) throws -> Int64? {
            guard depth < TorrentMetainfo.maxDepth else { throw ParseError.tooDeep }
            guard try peek() == UInt8(ascii: "i") else {
                try skip(depth: depth)
                return nil
            }
            index += 1
            return try number(until: UInt8(ascii: "e"), allowsSign: true)
        }

        /// Sıradaki değer bir dizeyse bayt aralığı; değilse atlanır ve nil döner.
        mutating func stringOrSkip(depth: Int) throws -> Range<Int>? {
            guard depth < TorrentMetainfo.maxDepth else { throw ParseError.tooDeep }
            guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(try peek()) else {
                try skip(depth: depth)
                return nil
            }
            return try string()
        }

        mutating func textOrSkip(depth: Int, limit: Int = .max) throws -> String? {
            try stringOrSkip(depth: depth).map { text($0, limit: limit) }
        }

        /// Değeri okumadan geçer; sözdizimi ve derinlik denetlenir.
        mutating func skip(depth: Int) throws {
            guard depth < TorrentMetainfo.maxDepth else { throw ParseError.tooDeep }
            switch try peek() {
            case UInt8(ascii: "i"):
                index += 1
                _ = try number(until: UInt8(ascii: "e"), allowsSign: true)
            case UInt8(ascii: "l"):
                index += 1
                while try !close() { try skip(depth: depth + 1) }
            case UInt8(ascii: "d"):
                index += 1
                while try nextKey() != nil { try skip(depth: depth + 1) }
            case UInt8(ascii: "0")...UInt8(ascii: "9"):
                _ = try string()
            default:
                throw ParseError.invalid
            }
        }

        /// UTF-8 metin (geçersiz baytlar yerine � konur); `limit` bayttan sonrası alınmaz, çok baytlı bir karakter ortasından
        /// bölünmez.
        func text(_ range: Range<Int>, limit: Int = .max) -> String {
            var end = range.lowerBound + min(range.count, limit)
            if end < range.upperBound {
                while end > range.lowerBound, bytes[end] & 0xC0 == 0x80 { end -= 1 }
            }
            return String(decoding: UnsafeRawBufferPointer(rebasing: bytes[range.lowerBound..<end]), as: UTF8.self)
        }

        /// Anahtar yalnızca bilinen kısa adlarla karşılaştırılır; uzun anahtarlar metne çevrilmez.
        func keyText(_ range: Range<Int>) -> String { range.count <= 32 ? text(range) : "" }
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
