// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import UniformTypeIdentifiers

/// Biten indirmenin öğesi çıkarılacak bir arşiv mi (madde 70)? Yalnızca dosyanın kendi adına (gerçek uzantısına) bakılır,
/// diske dokunulmaz. Arhivar'ın bildirdiği arşiv türlerinden (Support/Info.plist › CFBundleDocumentTypes) çıkarılacak
/// olanlar sayılır; disk görüntüleri (dmg, iso, img, vhd…), yükleyici ve uygulama paketleri (pkg, deb, rpm, xip, apk, ipa)
/// ve zip tabanlı belgeler (docx, jar, epub…) sayılmaz: onlar çıkarılmaz, kendi uygulamalarıyla açılır.
public enum ArchiveKinds {
    /// Çıkarılan arşivlerin uzantıları (küçük harf). Sıkıştırılmış tek dosyalar (gz, bz2, xz, zst, lz, lz4, lzma, z) da
    /// arşiv sayılır: Arhivar ve Arşiv İzlencesi onları da yanlarına açar.
    public static let fileExtensions: Set<String> = [
        "zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "tbz", "tbz2", "xz", "txz", "zst", "tzst", "lz", "tlz", "lz4", "lzma",
        "z", "taz", "cab", "cpio", "arj", "lzh", "lha", "001",
    ]

    /// Adın gerçek uzantısı bir arşivinki mi? Çok parçalı arşivlerde yalnızca ilk parça (".part1.rar", ".001") sayılır;
    /// sonraki parçalar (".part2.rar", ".002", ".r00", ".z01") arşiv değildir: arşiv uygulaması onları ilk parçadan açar.
    public static func isArchive(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard fileExtensions.contains(ext) else { return false }
        if ext == "rar", let part = partNumber(url) { return part == 1 }
        return true
    }

    /// Çok parçalı bir arşivin ilk parçası mı (".part1.rar", ".part01.rar", ".7z.001")? Kendiliğinden çıkarılmaz: öbür
    /// parçalar henüz inmemiş olabilir; menüden çıkarılabilir.
    public static func isSplitFirstVolume(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "001" { return true }
        return ext == "rar" && partNumber(url) == 1
    }

    /// Çok parçalı bir arşivin herhangi bir parçası (".part2.rar", ".r00", ".z01", ".7z.002", ".002"). Çıkarılmaz ve menüde
    /// sunulmaz; indirme klasörü kurallarında (madde 71) arşiv sayılır: bütün parçalar ilk parçayla aynı klasöre iner.
    public static func isArchiveVolume(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "rar", partNumber(url) != nil { return true }
        let scalars = Array(ext.unicodeScalars)
        guard scalars.count == 3 else { return false }
        let digits = scalars.dropFirst().allSatisfy { CharacterSet.decimalDigits.contains($0) && $0.isASCII }
        if digits, scalars[0] == "r" || scalars[0] == "z" { return true }
        return digits && CharacterSet.decimalDigits.contains(scalars[0]) && scalars[0].isASCII
    }

    /// İndirme bitince kendiliğinden çıkarılabilecek arşiv: arşiv ve çok parçalı değil.
    public static func isAutoExtractable(_ url: URL) -> Bool {
        isArchive(url) && !isSplitFirstVolume(url)
    }

    /// ".partN.rar" adındaki N (yoksa nil).
    static func partNumber(_ url: URL) -> Int? {
        let stem = url.deletingPathExtension().pathExtension.lowercased()
        guard stem.hasPrefix("part") else { return nil }
        let digits = stem.dropFirst(4)
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(digits)
    }

    /// Dosya adının uzantısından türü (Launch Services aramaları için). Bilinmeyen uzantı dinamik bir türe çözülür;
    /// ona hiçbir uygulama bağlı değildir.
    public static func contentType(of url: URL) -> UTType? {
        UTType(filenameExtension: url.pathExtension.lowercased())
    }
}

/// Numaralı parçalardan oluşan çok parçalı bir arşiv (madde 77): ".partN.rar" ya da ".7z.001" biçimindeki adlar (eski
/// ".rar" + ".r00" biçimi sayılmaz). Adlar büyük-küçük harf gözetilmeden karşılaştırılır.
public struct SplitArchiveSet: Equatable, Sendable {
    public enum Style: Sendable {
        /// "film.part1.rar", "film.part01.rar"
        case rarParts
        /// "film.7z.001", "film.zip.001", "film.001"
        case numbered
    }

    public let style: Style
    /// Parça numarası ve uzantısı olmadan ad (küçük harf): "film" ya da "film.7z".
    public let stem: String

    /// Adın ait olduğu takım; numaralı bir parça değilse nil.
    public init?(name: String) {
        guard let parsed = Self.parse(name) else { return nil }
        style = parsed.style
        stem = parsed.stem
    }

    /// Adın bu takımdaki parça numarası; takımdan değilse nil.
    public func partNumber(of name: String) -> Int? {
        guard let parsed = Self.parse(name), parsed.style == style, parsed.stem == stem else { return nil }
        return parsed.number
    }

    private static func parse(_ name: String) -> (style: Style, stem: String, number: Int)? {
        let lower = name.lowercased()
        let ext = (lower as NSString).pathExtension
        let rest = (lower as NSString).deletingPathExtension
        if ext == "rar" {
            let part = (rest as NSString).pathExtension
            let stem = (rest as NSString).deletingPathExtension
            guard part.hasPrefix("part"), !stem.isEmpty else { return nil }
            let digits = part.dropFirst(4)
            guard !digits.isEmpty, digits.count <= 6, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(digits),
                  number > 0 else { return nil }
            return (.rarParts, stem, number)
        }
        guard ext.count == 3, ext.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(ext), number > 0, !rest.isEmpty else { return nil }
        return (.numbered, rest, number)
    }

    /// Takım tamam mı: klasördeki parçaların numaraları tam olarak 1…n (n ≥ 2, aynı numara iki kez yok), her parça biten bir
    /// indirmenin dosyası ve takımın hiçbir parçası bitmemiş bir indirmenin hedefi değil. Tamamsa parçalar numara sırasıyla.
    /// - Parameters:
    ///   - firstPart: Birinci parçanın adı.
    ///   - folderNames: Klasördeki bütün adlar (`DirectoryEntries.names`).
    ///   - finished: Biten indirmelerin bu klasördeki dosyalarının adları.
    ///   - pending: Bitmemiş indirmelerin bu klasördeki hedeflerinin adları.
    public static func completeParts(firstPart: String, folderNames: [String], finished: Set<String>, pending: Set<String>) -> [String]? {
        guard let set = SplitArchiveSet(name: firstPart), set.partNumber(of: firstPart) == 1 else { return nil }
        guard !pending.contains(where: { set.partNumber(of: $0) != nil }) else { return nil }
        var byNumber: [Int: String] = [:]
        for name in folderNames {
            guard let number = set.partNumber(of: name) else { continue }
            guard byNumber[number] == nil else { return nil }
            byNumber[number] = name
        }
        let count = byNumber.count
        guard count >= 2 else { return nil }
        let finishedNames = Set(finished.map { $0.lowercased() })
        var parts: [String] = []
        for number in 1...count {
            guard let name = byNumber[number], finishedNames.contains(name.lowercased()) else { return nil }
            parts.append(name)
        }
        return parts
    }
}

/// Bir arşivi açacak uygulama ve onunla neler yapılabileceği.
public struct ArchiveApp: Equatable, Hashable, Sendable {
    public var url: URL
    /// Menüde gösterilen ad (ör. "Arhivar", "Arşiv İzlencesi").
    public var name: String
    public var bundleIdentifier: String?

    public init(url: URL, name: String, bundleIdentifier: String?) {
        self.url = url
        self.name = name
        self.bundleIdentifier = bundleIdentifier
    }

    public var isArhivar: Bool { ArchiveApps.isArhivar(bundleIdentifier) }
    /// "Buraya Çıkar" yalnızca Arhivar'da: arşivi yanına çıkaran gerçek bir giriş noktası (penceresiz istek, madde 76; eski
    /// Arhivar'da Finder hizmeti) yalnızca onda var. Başka bir uygulamada yalnızca "… ile Aç" sunulur (Arşiv İzlencesi açınca
    /// çıkarır, başkaları pencere açabilir).
    public var canExtractHere: Bool { isArhivar }
    /// Arhivar penceresinde tek arşiv gösterir (birden çok arşiv verilince yalnızca ilkini açar, `handleOpenRequest`):
    /// birden çok arşivle "Aç" sunulmaz.
    public var opensOneArchiveAtATime: Bool { isArhivar }
    /// Kendiliğinden çıkarmada kullanılabilir mi: Arhivar (Buraya Çıkar) ya da Arşiv İzlencesi (açınca arşivi kendi
    /// ayarına göre genişletir). Başka bir varsayılan uygulama (ör. rar için VLC) açınca çıkarmayabilir: yalnızca menüde.
    public var extractsWhenDone: Bool { isArhivar || bundleIdentifier == ArchiveApps.archiveUtilityBundleIdentifier }
}

/// Launch Services aramaları (testler sahtesini verir; gerçek arama hiçbir uygulamayı başlatmaz).
public protocol ArchiveAppLookup {
    /// Paket kimliğiyle kurulu uygulama.
    func application(bundleIdentifier: String) -> URL?
    /// Bu türü açabilen uygulamalar.
    func applications(toOpen type: UTType) -> [URL]
    /// Bu türün varsayılan uygulaması.
    func defaultApplication(toOpen type: UTType) -> URL?
    func displayName(ofApplication url: URL) -> String
    func bundleIdentifier(ofApplication url: URL) -> String?
}

public enum ArchiveApps {
    /// Arhivar'ın paket kimlikleri, yenisi önce: Arhivar 1.5.2 `net.babadogan.arhivar`'dan `com.babadogantech.arhivar`'a
    /// geçti (1.5.4 eski tercih alanını siler); eskisi Arhivar ≤ 1.5.1 için.
    public static let arhivarBundleIdentifiers = ["com.babadogantech.arhivar", "net.babadogan.arhivar"]
    /// Arhivar'ın bugünkü paket kimliği.
    public static var arhivarBundleIdentifier: String { arhivarBundleIdentifiers[0] }
    public static let archiveUtilityBundleIdentifier = "com.apple.archiveutility"

    /// Paket kimliği Arhivar'ın (yeni ya da eski) kimliği mi.
    public static func isArhivar(_ bundleIdentifier: String?) -> Bool {
        bundleIdentifier.map(arhivarBundleIdentifiers.contains) ?? false
    }
    /// Arhivar'ın Finder hizmeti (Info.plist › NSServices › NSMenuItem › default; ileti `extractHere`). Arşivleri yanlarına
    /// çıkarır, arşive dokunmaz, karantina işaretini çıkanlara aktarır (Arhivar `AppModel.extractHere` → `runExtract`).
    public static let arhivarExtractService = "Extract Here with Arhivar"

    /// Arşivi açacak uygulama: kuruluysa ve bu türü açabiliyorsa Arhivar (önce yeni kimliğiyle, sonra eskisiyle; bulunan
    /// kimlik saklanır, tercihleri o alandan okunur), değilse türün varsayılan uygulaması (Descarcator kendisi sayılmaz);
    /// ikisi de yoksa nil (menüde gösterilmez).
    public static func resolve(for url: URL, lookup: any ArchiveAppLookup, excluding own: String? = nil) -> ArchiveApp? {
        guard ArchiveKinds.isArchive(url), let type = ArchiveKinds.contentType(of: url) else { return nil }
        var handlers: [URL]?
        for identifier in arhivarBundleIdentifiers {
            guard let arhivar = lookup.application(bundleIdentifier: identifier) else { continue }
            let known = handlers ?? lookup.applications(toOpen: type).map(\.standardizedFileURL)
            handlers = known
            if known.contains(arhivar.standardizedFileURL) {
                return ArchiveApp(url: arhivar, name: lookup.displayName(ofApplication: arhivar), bundleIdentifier: identifier)
            }
        }
        guard let app = lookup.defaultApplication(toOpen: type) else { return nil }
        let identifier = lookup.bundleIdentifier(ofApplication: app)
        if let own, identifier == own { return nil }
        return ArchiveApp(url: app, name: lookup.displayName(ofApplication: app), bundleIdentifier: identifier)
    }

    /// Uygulama paketinin gösterilen adı ".app" olmadan.
    public static func appName(fromDisplayName name: String) -> String {
        name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}

/// Satır menüsündeki bir arşiv eylemi: "… ile Aç" ya da "… ile Buraya Çıkar", uygulaması ve listedeki sırayla aktarımları.
public struct ArchiveAction: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case open
        case extractHere
    }

    public var kind: Kind
    public var app: ArchiveApp
    public var transfers: [TransferID]
    /// Madde 77: biten bir klasör indirmesinin (tek aktarım) en üstteki arşivlerinin adları; boşsa aktarımların kendi öğeleri.
    public var folderItems: [String]

    public init(kind: Kind, app: ArchiveApp, transfers: [TransferID], folderItems: [String] = []) {
        self.kind = kind
        self.app = app
        self.transfers = transfers
        self.folderItems = folderItems
    }

    public var id: String { kind.rawValue + "|" + app.url.path + (folderItems.isEmpty ? "" : "|folder") }

    /// Arşivlerden menü eylemleri: aynı uygulamaya düşenler birlikte (uygulamalar ilk görüldükleri sırayla), her grupta
    /// önce Aç (Arhivar'da yalnızca tek arşivle), sonra Arhivar'da Buraya Çıkar.
    public static func actions(for archives: [(id: TransferID, app: ArchiveApp)]) -> [ArchiveAction] {
        var order: [ArchiveApp] = []
        var groups: [ArchiveApp: [TransferID]] = [:]
        for archive in archives {
            if groups[archive.app] == nil { order.append(archive.app) }
            groups[archive.app, default: []].append(archive.id)
        }
        var result: [ArchiveAction] = []
        for app in order {
            let ids = groups[app] ?? []
            if !app.opensOneArchiveAtATime || ids.count == 1 { result.append(ArchiveAction(kind: .open, app: app, transfers: ids)) }
            if app.canExtractHere { result.append(ArchiveAction(kind: .extractHere, app: app, transfers: ids)) }
        }
        return result
    }

    /// Madde 77: bir klasör indirmesinin en üstteki arşivlerinden menü eylemleri (`actions(for:)` gibi gruplanır).
    public static func folderActions(transfer: TransferID, archives: [(name: String, app: ArchiveApp)]) -> [ArchiveAction] {
        var order: [ArchiveApp] = []
        var groups: [ArchiveApp: [String]] = [:]
        for archive in archives {
            if groups[archive.app] == nil { order.append(archive.app) }
            groups[archive.app, default: []].append(archive.name)
        }
        var result: [ArchiveAction] = []
        for app in order {
            let names = groups[app] ?? []
            if !app.opensOneArchiveAtATime || names.count == 1 {
                result.append(ArchiveAction(kind: .open, app: app, transfers: [transfer], folderItems: names))
            }
            if app.canExtractHere { result.append(ArchiveAction(kind: .extractHere, app: app, transfers: [transfer], folderItems: names)) }
        }
        return result
    }
}

/// Kendiliğinden çıkarmanın (madde 70) yapılmadığı durumlar; uygulama günlüğünde dilden bağımsız adıyla yazılır.
public enum AutoExtractSkip: String, Error, Equatable, Sendable {
    case settingOff = "the setting was turned off"
    case transferGone = "the transfer is no longer in the list"
    case notFinished = "the download is no longer finished"
    case itemMissing = "the file was moved or deleted"
    case notAnArchive = "the item is not an archive that is extracted automatically"
    case checksumMismatch = "the file did not match its checksum"
    case notQuarantined = "the file is not quarantined"
    case risky = "the file could run code or hides its real extension"
    case noApp = "no app opens this archive type"
    case defaultAppDoesNotExtract = "the default app for this type is not one that extracts archives"
    case arhivarReplaces = "Arhivar is set to replace existing items"
    case torrentNeedsArhivar = "torrents are extracted only with Arhivar"
    case splitPartsPending = "not every part of the split archive is a finished download yet"
}
