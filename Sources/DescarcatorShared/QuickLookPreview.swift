// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Finder Hızlı Bakış önizlemesinin gösterdiği bilgi (madde 123). .torrent ve Metalink dosyaları uygulamanın kendi
/// okuyucularıyla (`TorrentMetainfo`, `MetalinkDocument`) süreç içinde okunur: eklentinin kum havuzu alt süreç başlatmayı
/// ve ağı yasaklar. Model yalnızca gösterilecek değerleri tutar: adlar `OpenSafety.visibleName`'den, adresler
/// `AddressMask`'ten geçmiştir; listeler ve metinler sınırlıdır. Boyutlar ve tarihler görünümde dile göre biçimlenir.
public enum QuickLookPreview {
    public enum Kind: Equatable, Sendable {
        case torrent
        case metalink
    }

    public enum Failure: Error, Equatable, Sendable {
        /// `TorrentMetainfo.maxFileBytes`'tan büyük.
        case tooLarge
        /// Sıradan bir dosya değil ya da okunamadı.
        case unreadable
        /// Bozuk ya da o türden değil.
        case damaged(Kind)
    }

    public enum Content: Equatable, Sendable {
        case torrent(TorrentPreview)
        case metalink(MetalinkPreview)
        case failure(Failure)
    }

    /// Dosya listesinin en çok satırı (klasörler ve dosyalar); gösterilen en çok izleyici ve web kaynağı (dosya listesi uzun bir
    /// izleyici listesinin altında kalmasın); adların, başlığın, yorumun ve kısa metinlerin en çok karakteri; yorumun en çok
    /// satırı.
    public static let maxRows = 1_000
    public static let maxAddresses = 20
    public static let maxNameLength = 300
    public static let maxTitleLength = 1_000
    public static let maxCommentLength = 2_000
    public static let maxCommentLines = 20
    public static let maxShortTextLength = 200

    // MARK: Okuma

    /// Önizlenen dosya: türü uzantısından (`torrent`, `metalink`, `meta4`; başka bir uzantıda içeriğinden) anlaşılır, en çok
    /// `TorrentMetainfo.maxFileBytes` okunur.
    public static func load(_ url: URL) -> Content {
        let data: Data
        do {
            data = try read(url)
        } catch {
            return .failure(error)
        }
        return content(of: data, kind: kind(of: url) ?? sniffedKind(of: data), fileName: url.lastPathComponent)
    }

    public static func kind(of url: URL) -> Kind? {
        switch url.pathExtension.lowercased() {
        case "torrent": .torrent
        case "metalink", "meta4": .metalink
        default: nil
        }
    }

    /// Bencode sözlüğü "d" ile, XML "<" ile başlar (baştaki boşluk ve UTF-8 BOM atlanır).
    static func sniffedKind(of data: Data) -> Kind {
        let first = data.drop { [0xEF, 0xBB, 0xBF, 0x20, 0x09, 0x0A, 0x0D].contains($0) }.first
        return first == UInt8(ascii: "<") ? .metalink : .torrent
    }

    static func read(_ url: URL) throws(Failure) -> Data {
        let target = url.resolvingSymlinksInPath()
        let values = try? target.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else { throw Failure.unreadable }
        if let size = values?.fileSize, size > TorrentMetainfo.maxFileBytes { throw Failure.tooLarge }
        guard let handle = try? FileHandle(forReadingFrom: target) else { throw Failure.unreadable }
        defer { try? handle.close() }
        // Boyut denetiminden sonra büyüyen dosya da sınırı aşamaz.
        guard let data = try? handle.read(upToCount: TorrentMetainfo.maxFileBytes + 1) ?? Data() else { throw Failure.unreadable }
        guard data.count <= TorrentMetainfo.maxFileBytes else { throw Failure.tooLarge }
        return data
    }

    public static func content(of data: Data, kind: Kind, fileName: String) -> Content {
        switch kind {
        case .torrent:
            guard let metainfo = try? TorrentMetainfo.parse(data) else { return .failure(.damaged(.torrent)) }
            return .torrent(TorrentPreview(metainfo))
        case .metalink:
            guard let document = try? MetalinkDocument.parse(data, detailedFiles: maxRows) else { return .failure(.damaged(.metalink)) }
            return .metalink(MetalinkPreview(document, fileName: fileName))
        }
    }

    // MARK: Metinler

    /// Gösterilecek ad: en çok `limit` karakter, gizli ve yön değiştiren karakterler görünür yer tutucularla.
    static func displayName(_ raw: String, limit: Int) -> String {
        let cut = raw.prefix(limit + 1).count > limit ? String(raw.prefix(limit)) + "…" : raw
        let visible = OpenSafety.visibleName(cut)
        return visible.prefix(limit * 2 + 1).count > limit * 2 ? String(visible.prefix(limit * 2)) + "…" : visible
    }

    /// Yorum: satırlar korunur (en çok `maxCommentLines`), sekmeler boşluk olur, öbür gizli karakterler görünür.
    static func displayComment(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cut = raw.prefix(maxCommentLength + 1).count > maxCommentLength ? String(raw.prefix(maxCommentLength)) + "…" : raw
        var lines = cut.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
            .map { OpenSafety.visibleName(String($0).replacingOccurrences(of: "\t", with: " ")).trimmingCharacters(in: .whitespaces) }
        while lines.last?.isEmpty == true { lines.removeLast() }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        if lines.count > maxCommentLines { lines = Array(lines.prefix(maxCommentLines)) + ["…"] }
        let text = lines.joined(separator: "\n")
        return text.isEmpty ? nil : text
    }

    /// Adresleri gizleyerek gösterir (`AddressMask`); gizlendikten sonra aynı görünenler bir kez.
    static func addresses(_ raw: [String], more: Int) -> AddressList {
        var seen = Set<String>()
        var shown: [String] = []
        var hidden = 0
        var hides = false
        for address in raw {
            let masked = AddressMask.masked(address)
            hides = hides || masked.hidesSomething
            guard seen.insert(masked.text).inserted else { continue }
            if shown.count < maxAddresses { shown.append(masked.text) } else { hidden += 1 }
        }
        return AddressList(shown: shown, more: hidden + max(0, more), hidesSomething: hides)
    }
}

/// Gösterilen adresler (izleyiciler, web kaynakları).
public struct AddressList: Equatable, Sendable {
    public var shown: [String]
    /// Gösterilmeyen adres sayısı.
    public var more: Int
    /// Adreslerin birinde bir şey gizlendi mi (önizleme bunu bir notla söyler).
    public var hidesSomething: Bool

    public init(shown: [String] = [], more: Int = 0, hidesSomething: Bool = false) {
        self.shown = shown
        self.more = more
        self.hidesSomething = hidesSomething
    }

    public var isEmpty: Bool { shown.isEmpty && more == 0 }
}

/// Önizlemenin dosya listesi: klasörler ağaç olarak (her klasör ve dosya ilk göründüğü sırada; torrentteki sıra), en çok
/// `QuickLookPreview.maxRows` satır.
public struct PreviewFileList: Equatable, Sendable {
    public struct Row: Equatable, Sendable, Identifiable {
        public var id: Int
        /// Görünür ad (boş olabilir: görünüm "bilinmiyor" yazar).
        public var name: String
        public var depth: Int
        public var isFolder: Bool
        /// Klasörde içindeki dosyaların toplamı; boyutu bilinmeyen dosyada nil.
        public var size: Int64?
        /// Yalnızca Metalink dosyalarında: özet türleri, parça özeti, yansı sayısı ve sunucuları.
        public var hashTypes: [String] = []
        public var pieceHashType: String?
        public var mirrorCount: Int?
        public var mirrorHosts: [String] = []
    }

    public var rows: [Row]
    /// Gösterilmeyen satırlar (klasörler ve dosyalar).
    public var more: Int

    public init(rows: [Row] = [], more: Int = 0) {
        self.rows = rows
        self.more = more
    }

    /// Yollar "/" ile ayrılır; boş öğeler yok sayılır. `details`, dosyanın sırasıyla Metalink bilgisini verir.
    static func build(paths: [(path: String, length: Int64?)], limit: Int = QuickLookPreview.maxRows,
                      details: (Int) -> MetalinkDocument.File? = { _ in nil }) -> PreviewFileList {
        struct Folder {
            var name: String
            var size: Int64 = 0
            var sizeKnown = true
            var children: [Child] = []
            var lookup: [String: Int] = [:]
        }
        enum Child {
            case folder(Int)
            case file(Int)
        }
        var folders = [Folder(name: "")]
        for (fileIndex, entry) in paths.enumerated() {
            var folder = 0
            let components = entry.path.split(separator: "/")
            for component in components.dropLast() {
                let key = String(component)
                if let existing = folders[folder].lookup[key] {
                    folder = existing
                } else {
                    folders.append(Folder(name: key))
                    let created = folders.count - 1
                    folders[folder].lookup[key] = created
                    folders[folder].children.append(.folder(created))
                    folder = created
                }
                if let length = entry.length {
                    folders[folder].size = folders[folder].size.saturatingAdding(length)
                } else {
                    folders[folder].sizeKnown = false
                }
            }
            folders[folder].children.append(.file(fileIndex))
        }
        var rows: [Row] = []
        // Derinlik öncelikli gezinti, `limit` satıra kadar (yığın: klasör, sıradaki çocuk, derinlik).
        var stack: [(folder: Int, next: Int, depth: Int)] = [(0, 0, 0)]
        while rows.count < limit, let top = stack.last {
            guard top.next < folders[top.folder].children.count else {
                stack.removeLast()
                continue
            }
            stack[stack.count - 1].next += 1
            switch folders[top.folder].children[top.next] {
            case .folder(let index):
                let folder = folders[index]
                rows.append(Row(id: rows.count, name: QuickLookPreview.displayName(folder.name, limit: QuickLookPreview.maxNameLength),
                                depth: top.depth, isFolder: true, size: folder.sizeKnown ? folder.size : nil))
                stack.append((index, 0, top.depth + 1))
            case .file(let index):
                let entry = paths[index]
                let name = entry.path.split(separator: "/").last.map(String.init) ?? ""
                var row = Row(id: rows.count, name: QuickLookPreview.displayName(name, limit: QuickLookPreview.maxNameLength),
                              depth: top.depth, isFolder: false, size: entry.length)
                if let file = details(index) {
                    row.hashTypes = file.hashTypes
                    row.pieceHashType = file.pieceHashType
                    row.mirrorCount = file.mirrorCount
                    row.mirrorHosts = file.mirrorHosts.map { QuickLookPreview.displayName($0, limit: QuickLookPreview.maxShortTextLength) }
                }
                rows.append(row)
            }
        }
        let total = folders.count - 1 + paths.count
        return PreviewFileList(rows: rows, more: max(0, total - rows.count))
    }
}

/// Bir .torrent dosyasının önizlemesi.
public struct TorrentPreview: Equatable, Sendable {
    public var name: String
    public var totalSize: Int64
    public var fileCount: Int
    public var isPrivate: Bool
    public var pieceLength: Int64?
    public var pieceCount: Int64?
    public var infoHash: String?
    public var createdAt: Date?
    public var creator: String?
    public var comment: String?
    public var webSeeds: AddressList
    public var trackers: AddressList
    public var files: PreviewFileList
    /// Torrentin adında ya da gösterilen bir dosya adında gizli ya da yön değiştiren karakter var mı.
    public var hasDeceptiveNames: Bool

    public init(_ metainfo: TorrentMetainfo) {
        name = QuickLookPreview.displayName(metainfo.name, limit: QuickLookPreview.maxTitleLength)
        totalSize = metainfo.totalSize
        fileCount = metainfo.files.count
        isPrivate = metainfo.isPrivate
        pieceLength = metainfo.pieceLength
        pieceCount = metainfo.pieceCount
        infoHash = metainfo.infoHash
        createdAt = metainfo.createdAt
        creator = metainfo.createdBy.map { QuickLookPreview.displayName($0, limit: QuickLookPreview.maxShortTextLength) }
        comment = QuickLookPreview.displayComment(metainfo.comment)
        webSeeds = QuickLookPreview.addresses(metainfo.webSeeds, more: metainfo.moreWebSeeds)
        trackers = QuickLookPreview.addresses(metainfo.trackers.flatMap { $0 }, more: metainfo.moreTrackers)
        let paths = metainfo.files.map { (path: $0.path, length: Optional($0.length)) }
        files = PreviewFileList.build(paths: paths)
        let shownFiles = metainfo.files.prefix(QuickLookPreview.maxRows)
        hasDeceptiveNames = OpenSafety.hasDeceptiveCharacters(metainfo.name)
            || shownFiles.contains { OpenSafety.hasDeceptiveCharacters($0.path) }
    }
}

/// Bir Metalink dosyasının (sürüm 3 ya da 4) önizlemesi.
public struct MetalinkPreview: Equatable, Sendable {
    /// Önizlenen dosyanın adı (Metalink'in kendi adı yoktur).
    public var title: String
    public var version: Int?
    public var fileCount: Int
    /// Boyutu bilinen dosyaların toplamı; hiçbirinin boyutu bilinmiyorsa nil.
    public var totalSize: Int64?
    /// Boyutu bilinmeyen dosya sayısı.
    public var unknownSizes: Int
    /// Listelenen dosyalardaki bütün özet türleri (ilk görülme sırasıyla).
    public var hashTypes: [String]
    public var published: PreviewDate?
    public var updated: PreviewDate?
    public var origin: AddressMask.Masked?
    public var generator: String?
    public var publisher: String?
    public var files: PreviewFileList
    public var hasDeceptiveNames: Bool

    public init(_ document: MetalinkDocument, fileName: String) {
        title = QuickLookPreview.displayName(fileName, limit: QuickLookPreview.maxTitleLength)
        version = document.version
        fileCount = document.files.count
        let known = document.files.compactMap(\.length)
        totalSize = known.isEmpty ? nil : known.saturatingSum()
        unknownSizes = document.files.count - known.count
        var types: [String] = []
        for type in document.files.prefix(QuickLookPreview.maxRows).flatMap(\.hashTypes) where !types.contains(type) {
            types.append(type)
        }
        hashTypes = types
        published = PreviewDate(document.published)
        updated = PreviewDate(document.updated)
        origin = document.origin.map(AddressMask.masked)
        generator = document.generator.map { QuickLookPreview.displayName($0, limit: QuickLookPreview.maxShortTextLength) }
        publisher = document.publisher.map { QuickLookPreview.displayName($0, limit: QuickLookPreview.maxShortTextLength) }
        let files = document.files
        self.files = PreviewFileList.build(paths: files.map { (path: $0.name, length: $0.length) }) { index in
            index < files.count ? files[index] : nil
        }
        hasDeceptiveNames = OpenSafety.hasDeceptiveCharacters(fileName)
            || files.prefix(QuickLookPreview.maxRows).contains { OpenSafety.hasDeceptiveCharacters($0.name) }
    }
}

/// Metalink'in yayım ve güncelleme zamanı: Metalink 4'te RFC 3339, Metalink 3'te RFC 822 biçimi; okunamazsa metin olarak
/// (görünür karakterlerle, kısaltılmış) gösterilir.
public enum PreviewDate: Equatable, Sendable {
    case date(Date)
    case text(String)

    public init?(_ raw: String?) {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if let date = Self.parse(raw) {
            self = .date(date)
        } else {
            self = .text(QuickLookPreview.displayName(raw, limit: QuickLookPreview.maxShortTextLength))
        }
    }

    static func parse(_ text: String) -> Date? {
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]] {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = options
            if let date = formatter.date(from: text) { return date }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEE, dd MMM yyyy HH:mm:ss Z", "dd MMM yyyy HH:mm:ss zzz", "dd MMM yyyy HH:mm:ss Z"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }
}
