// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Metalink 3 (metalinker.org, `<files><file name>`) ve 4 (RFC 5854, `<file name>`) dosyalarının okunan bilgisi: dosyalar
/// ve boyutları, dosya özetlerinin türleri, yansı adresleri ve yayım bilgisi. Uygulama (madde 71: klasör kuralları dosya
/// adlarına ve boyutlarına bakar) ve Finder Hızlı Bakış eklentisi (madde 123) aynı okuyucuyu kullanır.
///
/// DTD içeren belgeler okunmaz: Metalink'in DTD'si yoktur, dış varlıklar zaten çözülmez, iç varlıkların açılımı ("milyarlarca
/// gülüş") ise belleği tüketebilirdi. Yalnızca UTF-8 (ya da ASCII) belgeler okunur, böylece DTD denetimi baytlar üzerinde
/// güvenle yapılır.
public struct MetalinkDocument: Equatable, Sendable {
    public struct File: Equatable, Sendable {
        public var name: String
        /// `<size>`; yoksa, sayı değilse ya da eksiyse nil.
        public var length: Int64?
        /// Bütün dosyanın özet türleri (`<hash type>`; küçük harf, ilk görülme sırasıyla, tekrarsız, en çok `maxHashTypes`).
        public var hashTypes: [String]
        /// Parça özetlerinin türü (`<pieces type>`).
        public var pieceHashType: String?
        /// Yansı adreslerinin sayısı (`<url>`; Metalink 3'te bittorrent, magnet ve ed2k kaynakları yansı değildir, Metalink
        /// 4'ün `<metaurl>`'leri de sayılmaz: Descarcator aria2'yi `follow-torrent=false` ile çalıştırır).
        public var mirrorCount: Int
        /// Yansıların sunucu adları (`AddressMask.host`: küçük harf, kullanıcı adı ve parola olmadan; tekrarsız, en çok
        /// `maxHosts`).
        public var mirrorHosts: [String]

        public init(name: String, length: Int64? = nil, hashTypes: [String] = [], pieceHashType: String? = nil,
                    mirrorCount: Int = 0, mirrorHosts: [String] = []) {
            self.name = name
            self.length = length
            self.hashTypes = hashTypes
            self.pieceHashType = pieceHashType
            self.mirrorCount = mirrorCount
            self.mirrorHosts = mirrorHosts
        }
    }

    /// 3 ya da 4; ad alanı ve `version` özelliğinden anlaşılmazsa nil.
    public var version: Int?
    public var files: [File]
    /// Metalink 4 `<published>`, Metalink 3 `pubdate` (metin olarak; biçimleri sürüme göre değişir).
    public var published: String?
    /// Metalink 4 `<updated>`, Metalink 3 `refreshdate`.
    public var updated: String?
    /// Metalink 4 `<origin>`, Metalink 3 `origin`: belgenin yeniden indirilebileceği adres.
    public var origin: String?
    /// Metalink 4 `<generator>`, Metalink 3 `generator`.
    public var generator: String?
    /// Metalink 3 `<publisher><name>`.
    public var publisher: String?

    public init(version: Int? = nil, files: [File] = [], published: String? = nil, updated: String? = nil, origin: String? = nil,
                generator: String? = nil, publisher: String? = nil) {
        self.version = version
        self.files = files
        self.published = published
        self.updated = updated
        self.origin = origin
        self.generator = generator
        self.publisher = publisher
    }

    public enum ParseError: Error, Equatable {
        /// XML değil, kök öğe `metalink` değil ya da belge bozuk.
        case invalid
        /// DTD ya da varlık bildirimi, UTF-8 olmayan kodlama.
        case unsupported
        /// `maxFiles`'tan çok dosya ya da `maxDepth`'ten derin öğeler.
        case tooLarge
    }

    /// En çok dosya (`TorrentMetainfo.maxFiles` ile aynı), öğe derinliği, dosya başına özet türü ve sunucu adı, bir öğenin
    /// metninin en çok karakteri.
    public static let maxFiles = TorrentMetainfo.maxFiles
    public static let maxDepth = 32
    public static let maxHashTypes = 8
    public static let maxHosts = 20
    public static let maxTextLength = 4_096

    /// - Parameter detailedFiles: Özet türleri, yansı sayısı ve sunucu adları yalnızca ilk bu kadar dosya için toplanır
    ///   (Hızlı Bakış ilk 1 000 satırı gösterir; klasör kuralları yalnızca ad ve boyut ister).
    public static func parse(_ data: Data, detailedFiles: Int = .max) throws -> MetalinkDocument {
        guard isPlainUTF8(data) else { throw ParseError.unsupported }
        for marker in ["<!DOCTYPE", "<!ENTITY"] where data.range(of: Data(marker.utf8)) != nil { throw ParseError.unsupported }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        let collector = Collector(detailedFiles: detailedFiles)
        parser.delegate = collector
        let parsed = parser.parse()
        if let failure = collector.failure { throw failure }
        guard parsed, collector.sawRoot else { throw ParseError.invalid }
        return collector.document
    }

    /// UTF-16 ve UTF-32 belgeleri (BOM ya da ilk karakterlerdeki sıfır baytlar) okunmaz; UTF-8 BOM serbesttir.
    static func isPlainUTF8(_ data: Data) -> Bool {
        let head = [UInt8](data.prefix(4))
        if head.starts(with: [0xFE, 0xFF]) || head.starts(with: [0xFF, 0xFE]) { return false }
        return !head.contains(0)
    }

    private final class Collector: NSObject, XMLParserDelegate {
        var document = MetalinkDocument()
        var failure: ParseError?
        var sawRoot = false
        private let detailedFiles: Int
        /// Açık öğelerin yerel adları (ad alanı öneki atılmış).
        private var stack: [String] = []
        private var current: File?
        /// `current`'ın `<file>` öğesinin yığındaki derinliği (içindeki başka bir `<file>` onu bitirmesin).
        private var currentDepth = 0
        private var currentHosts = Set<String>()
        private var inPieces = false
        /// Metni toplanan öğe ve metni.
        private var capturing: String?
        private var text = ""
        private var textLength = 0
        private var urlIsMirror = false

        init(detailedFiles: Int) { self.detailedFiles = detailedFiles }

        private var detailed: Bool { document.files.count < detailedFiles }

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            let name = Self.localName(element)
            let parent = stack.last
            stack.append(name)
            guard stack.count <= MetalinkDocument.maxDepth else { return stop(parser, .tooLarge) }
            guard sawRoot else {
                guard name == "metalink" else { return stop(parser, .invalid) }
                sawRoot = true
                readRoot(attributes)
                return
            }
            switch name {
            case "file" where current == nil && (parent == "metalink" || parent == "files"):
                current = File(name: attributes["name"] ?? "")
                currentDepth = stack.count
                currentHosts = []
            case "size" where current != nil && stack.count == currentDepth + 1:
                begin(name)
            case "pieces" where current != nil:
                inPieces = true
                if detailed, let type = Self.typeName(attributes["type"]) { current?.pieceHashType = type }
            case "hash" where current != nil && !inPieces:
                if detailed, let type = Self.typeName(attributes["type"]), current?.hashTypes.contains(type) == false,
                   (current?.hashTypes.count ?? 0) < MetalinkDocument.maxHashTypes {
                    current?.hashTypes.append(type)
                }
            case "url" where current != nil:
                // Metalink 3: `type` "http", "ftp"…; bittorrent, magnet ve ed2k kaynakları yansı değildir.
                let type = attributes["type"]?.lowercased() ?? ""
                urlIsMirror = !["bittorrent", "magnet", "ed2k"].contains(type)
                begin(name)
            // Not: çok desenli bir `case`'teki `where` yalnızca son desene uygulanır; koşul bu yüzden gövdededir.
            case "published", "updated", "origin", "generator":
                if parent == "metalink", current == nil { begin(name) }
            case "name":
                if parent == "publisher", stack.count == 3 { begin("publisher") }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard capturing != nil, textLength < MetalinkDocument.maxTextLength else { return }
            let piece = string.prefix(MetalinkDocument.maxTextLength - textLength)
            text += piece
            textLength += piece.count
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            let name = stack.popLast() ?? Self.localName(element)
            if let field = capturing, field == name || (field == "publisher" && name == "name") {
                finish(field)
            }
            switch name {
            case "pieces": inPieces = false
            case "file" where current != nil && stack.count + 1 == currentDepth:
                if let file = current, !file.name.isEmpty {
                    document.files.append(file)
                    if document.files.count > MetalinkDocument.maxFiles { return stop(parser, .tooLarge) }
                }
                current = nil
            default:
                break
            }
        }

        // DTD bildirimleri baytlarda zaten aranır; yine de görülürse okuma durur.
        func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
            stop(parser, .unsupported)
        }

        func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
            stop(parser, .unsupported)
        }

        func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
            stop(parser, .unsupported)
            return nil
        }

        private func readRoot(_ attributes: [String: String]) {
            let namespaces = attributes.filter { $0.key == "xmlns" || $0.key.hasPrefix("xmlns:") }.map(\.value)
            if namespaces.contains("urn:ietf:params:xml:ns:metalink") {
                document.version = 4
            } else if namespaces.contains(where: { $0.hasPrefix("http://www.metalinker.org") }) || attributes["version"]?.hasPrefix("3") == true {
                document.version = 3
            }
            document.origin = Self.clean(attributes["origin"])
            document.published = Self.clean(attributes["pubdate"])
            document.updated = Self.clean(attributes["refreshdate"])
            document.generator = Self.clean(attributes["generator"])
        }

        private func begin(_ field: String) {
            capturing = field
            text = ""
            textLength = 0
        }

        private func finish(_ field: String) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            capturing = nil
            text = ""
            textLength = 0
            switch field {
            case "size":
                current?.length = Int64(value).flatMap { $0 >= 0 ? $0 : nil }
            case "url":
                guard urlIsMirror, !value.isEmpty, current != nil else { return }
                current?.mirrorCount += 1
                guard detailed, let host = AddressMask.host(of: value), (current?.mirrorHosts.count ?? 0) < MetalinkDocument.maxHosts,
                      currentHosts.insert(host).inserted else { return }
                current?.mirrorHosts.append(host)
            case "published": document.published = Self.clean(value)
            case "updated": document.updated = Self.clean(value)
            case "origin": document.origin = Self.clean(value)
            case "generator": document.generator = Self.clean(value)
            case "publisher": document.publisher = Self.clean(value)
            default: break
            }
        }

        private func stop(_ parser: XMLParser, _ error: ParseError) {
            if failure == nil { failure = error }
            parser.abortParsing()
        }

        private static func localName(_ element: String) -> String {
            element.split(separator: ":").last.map(String.init) ?? element
        }

        /// Özet türü: küçük harf, harf, rakam ve `-`, en çok 32 karakter.
        private static func typeName(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespaces).lowercased(), !value.isEmpty, value.count <= 32,
                  value.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "-" }) else { return nil }
            return value
        }

        private static func clean(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return String(value.prefix(MetalinkDocument.maxTextLength))
        }
    }
}

/// Metalink dosyasındaki dosyalar (madde 71: kural dosya adlarına ve boyutlarına bakar); `MetalinkDocument`'ın
/// okuyucusuyla. Okunamayan belge boş liste verir.
public enum MetalinkFiles {
    public struct File: Equatable, Sendable {
        public var name: String
        public var length: Int64?

        public init(name: String, length: Int64?) {
            self.name = name
            self.length = length
        }
    }

    public static func parse(_ data: Data) -> [File] {
        ((try? MetalinkDocument.parse(data, detailedFiles: 0))?.files ?? []).map { File(name: $0.name, length: $0.length) }
    }
}
