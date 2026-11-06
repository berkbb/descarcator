// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Yinelenen indirmeler (madde 456). Bağlantı Ekle sayfası eklemeden önce iki tür bağlantıyı işaretler: listede süren,
/// duraklatılmış ya da sırada bekleyen bir aktarımın bağlantısı ve dosyası hâlâ diskte duran, daha önce bitmiş bir indirme.
/// İşaret yalnızca bilgidir: bağlantılar yine eklenebilir, "Yinelenenleri Atla" onları metinden çıkarır.
///
/// Geçmiş (`history.json`, anayasa 11) tam adres saklamaz: geçmişteki bir indirme bağlantının sunucusu ve aria2'nin ona
/// vereceği dosya adıyla eşleşir; listede duran biten indirmeler tam adresle. Madde 501: kaydın tuzlu adres özeti varsa
/// (`LinkDigest`) ve bu kurulumun tuzu okunabildiyse eşleşme tamdır (yalnızca özetle); eski kayıtlar sunucu ve adla sürer. Dosya `lstat` ile, ana aktörün dışında ve en
/// çok `maxFileChecks` yol için denetlenir. Adresler günlüğe yazılmaz.
public enum DuplicateLinks {
    /// Bir hesaplamada en çok denetlenen yol: daha fazla aday varsa kalanlar işaretlenmez.
    public static let maxFileChecks = 300

    public enum Mark: String, Equatable, Sendable {
        /// Listede süren, duraklatılmış ya da sırada bekleyen bir aktarımın bağlantısı.
        case inList
        /// Daha önce indirildi ve dosyası hâlâ yerinde.
        case downloaded
    }

    /// Karşılaştırma biçimi: şema ve sunucu küçük harfle (`IncomingLinks.key`), parça ("#…") atılır. Yalnızca
    /// karşılaştırmada kullanılır; saklanmaz, günlüğe yazılmaz.
    public static func normalize(_ link: String) -> String {
        var text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.lowercased().hasPrefix("magnet:"), let hash = text.firstIndex(of: "#") { text = String(text[..<hash]) }
        return IncomingLinks.key(of: text)
    }

    /// aria2'nin bir http, https ya da ftp bağlantısına verdiği dosya adı: yolun son bileşeni (yüzde kodları çözülmüş),
    /// klasör adresinde "index.html". Sunucunun Content-Disposition'la verdiği ad bilinmez; başka şemalarda nil.
    public static func fileName(of link: String) -> String? {
        guard let components = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), ["http", "https", "ftp"].contains(scheme) else { return nil }
        let path = components.percentEncodedPath
        let last = path.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        guard !last.isEmpty else { return "index.html" }
        let decoded = last.removingPercentEncoding ?? last
        guard !decoded.isEmpty, !decoded.contains("/"), decoded != ".", decoded != ".." else { return nil }
        return decoded
    }

    /// aria2'nin `auto-file-renaming` adı mı (aria2 1.37.0 `RequestGroup::tryAutoFileRenaming`): uzantıdan (son noktadan)
    /// önce bir nokta ve 1…9999 arası bir sayı ("ad.1.uzantı", uzantısız adda "ad.1"). - Returns: Özgün ad ya da nil.
    public static func autoRenamedOriginal(name: String, expected: String) -> String? {
        guard name != expected else { return nil }
        let dot = expected.lastIndex(of: ".")
        let stem = dot.map { String(expected[..<$0]) } ?? expected
        let ext = dot.map { String(expected[$0...]) } ?? ""
        guard name.hasPrefix(stem + "."), name.hasSuffix(ext), name.count > stem.count + 1 + ext.count else { return nil }
        let number = name.dropFirst(stem.count + 1).dropLast(ext.count)
        guard (1...4).contains(number.count), number.first != "0", number.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return expected
    }

    /// Biten tek dosyalık bir aria2 indirmesi aria2 tarafından yeniden adlandırıldıysa (aynı adlı bir dosya vardı) özgün ad.
    public static func autoRenamedOriginal(of transfer: Transfer) -> String? {
        guard transfer.engine == .aria2, transfer.direction == .download, transfer.status == .completed, transfer.files.count <= 1,
              let source = transfer.source, let expected = fileName(of: source) else { return nil }
        return autoRenamedOriginal(name: transfer.name, expected: expected)
    }

    /// Daha önce biten bir indirme: listede duranlar tam adresiyle, geçmiştekiler sunucu ve dosya adıyla.
    public struct Download: Equatable, Sendable {
        public var link: String?
        public var host: String?
        public var name: String?
        /// Geçmiş kaydının tuzlu adres özeti (madde 501; eski kayıtlarda nil).
        public var digest: String?
        public var path: String

        public init(link: String, path: String) {
            self.link = DuplicateLinks.normalize(link)
            self.path = path
        }

        public init(host: String, name: String, path: String, digest: String? = nil) {
            self.host = host.lowercased()
            self.name = name
            self.digest = digest
            self.path = path
        }
    }

    /// Eşleştirme dizini (ana aktörde, disk okumadan kurulur; hesaplama ana aktörün dışında yapılır).
    public struct Index: Equatable, Sendable {
        var listed: Set<String>
        var byLink: [String: [String]] = [:]
        var byHostName: [String: [String]] = [:]
        var byDigest: [String: [String]] = [:]
        let digester: LinkDigest?

        /// - Parameters:
        ///   - listed: Listede süren, duraklatılmış ya da sırada bekleyen aktarımların kaynakları.
        ///   - downloads: Biten indirmeler (en yenisi önce gelirse önce denetlenir).
        ///   - digester: Bu kurulumun özeti (madde 501): özeti olan kayıtlar yalnızca onunla eşleşir. nil: sunucu ve adla.
        public init(listed: some Sequence<String>, downloads: [Download], digester: LinkDigest? = nil) {
            self.listed = Set(listed.map(DuplicateLinks.normalize))
            self.digester = digester
            for download in downloads {
                if let link = download.link { byLink[link, default: []].append(download.path) }
                if let digest = download.digest, digester != nil {
                    byDigest[digest, default: []].append(download.path)
                } else if let host = download.host, let name = download.name {
                    byHostName[host + "/" + name, default: []].append(download.path)
                }
            }
        }

        public var isEmpty: Bool { listed.isEmpty && byLink.isEmpty && byHostName.isEmpty && byDigest.isEmpty }

        /// Bağlantının dosyası olabilecek yollar (tekrarsız).
        func candidates(for link: ClassifiedLink) -> [String] {
            guard link.kind == .web else { return [] }
            var paths = byLink[DuplicateLinks.normalize(link.text)] ?? []
            if let digest = digester?.digest(of: link.text) { paths += byDigest[digest] ?? [] }
            if let host = TransferHistory.linkHost(link.text), let name = DuplicateLinks.fileName(of: link.text) {
                paths += byHostName[host + "/" + name] ?? []
            }
            var seen = Set<String>()
            return paths.filter { seen.insert($0).inserted }
        }
    }

    /// Bağlantıların işaretleri (satır numarasına göre). Önce liste, sonra biten indirmeler; en çok `limit` yol denetlenir.
    /// - Parameter exists: Yolun yerinde olup olmadığı (testler için; varsayılan `lstat`).
    public static func marks(for links: [ClassifiedLink], index: Index, limit: Int = maxFileChecks,
                             exists: (String) -> Bool = fileExists) -> [Int: Mark] {
        var marks: [Int: Mark] = [:]
        var checked: [String: Bool] = [:]
        for link in links where link.kind != .unsupported {
            if index.listed.contains(normalize(link.text)) {
                marks[link.line] = .inList
                continue
            }
            for path in index.candidates(for: link) {
                if checked[path] == nil {
                    guard checked.count < limit else { break }
                    checked[path] = exists(path)
                }
                if checked[path] == true {
                    marks[link.line] = .downloaded
                    break
                }
            }
        }
        return marks
    }

    /// `lstat` (sembolik bağlantı izlenmez): yol yerinde mi.
    public static func fileExists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    /// Metinden verilen satırları (1'den başlayan numaralar) çıkarır; öbür satırların sırası ve içeriği değişmez.
    public static func removingLines(_ lines: Set<Int>, from text: String) -> String {
        guard !lines.isEmpty else { return text }
        return text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated()
            .filter { !lines.contains($0.offset + 1) }
            .map { String($0.element) }
            .joined(separator: "\n")
    }
}
