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
    /// "Buraya Çıkar" yalnızca Arhivar'da: arşivi yanına çıkaran gerçek bir giriş noktası (Finder hizmeti) yalnızca onda
    /// var. Başka bir uygulamada yalnızca "… ile Aç" sunulur (Arşiv İzlencesi açınca çıkarır, başkaları pencere açabilir).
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

    public init(kind: Kind, app: ArchiveApp, transfers: [TransferID]) {
        self.kind = kind
        self.app = app
        self.transfers = transfers
    }

    public var id: String { kind.rawValue + "|" + app.url.path }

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
}
