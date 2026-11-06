// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorShared
import Foundation
import UniformTypeIdentifiers

/// İndirme klasörü kurallarının dosya türleri (madde 71; Copiator'ın rutinlerindeki türlerin küçük bir kopyası). Tür
/// yalnızca adın uzantısından belirlenir, diske dokunulmaz: önce macOS'in türüne (UTType uyumu), sonra yerleşik uzantı
/// listesine bakılır. Liste, türü kurulu uygulamalara bağlı uzantıları (ör. mkv, webm yalnızca VLC ya da IINA
/// kuruluyken bildirilir) her Mac'te aynı türe koyar.
public enum FileKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case video, audio, image, archive, diskImage, document, application

    public var id: String { rawValue }

    /// Bir adın türü bu sırayla aranır: disk görüntüleri ve paketler arşivlerden önce (dmg, iso, pkg, deb `public.archive`'a
    /// uyar), arşivler belgelerden önce gelir. Her ad en çok bir türdedir.
    public static let classificationOrder: [FileKind] = [.diskImage, .application, .archive, .video, .audio, .image, .document]

    /// Türü macOS'te kurulu uygulamalara bağlı olabilen yaygın uzantılar (küçük harf).
    static let builtInExtensions: [FileKind: Set<String>] = [
        .video: ["mp4", "m4v", "mkv", "webm", "avi", "mov", "wmv", "flv", "mpg", "mpeg", "m2ts", "mts", "ts", "3gp", "ogv", "rmvb",
                 "vob", "divx"],
        .audio: ["mp3", "m4a", "m4b", "aac", "flac", "wav", "ogg", "oga", "opus", "wma", "aif", "aiff", "alac", "ape", "mka"],
        .image: ["jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "avif", "tif", "tiff", "bmp", "svg", "psd", "dng", "cr2", "cr3",
                 "nef", "arw", "raf", "orf"],
        .diskImage: ["dmg", "iso", "img", "sparseimage", "sparsebundle", "cdr", "toast", "vhd", "vhdx", "vmdk", "qcow2"],
        .document: ["pdf", "epub", "mobi", "azw3", "djvu", "doc", "docx", "odt", "rtf", "txt", "md", "pages", "xls", "xlsx", "ods",
                    "csv", "numbers", "ppt", "pptx", "odp", "key"],
        .application: ["app", "pkg", "mpkg", "xip", "exe", "msi", "apk", "ipa", "deb", "rpm", "appimage"],
    ]

    /// macOS'in türleri: bunlardan birine uyan ad bu türdendir. Arşivler türle değil ArchiveKinds'in açık listesiyle
    /// bilinir (madde 70: `public.archive` disk görüntülerini ve paketleri de kapsar).
    var systemTypes: [UTType] {
        switch self {
        case .video: [.movie, .video]
        case .audio: [.audio]
        case .image: [.image]
        case .archive: []
        case .diskImage: [.diskImage]
        // HTML, JSON ve kaynak kodu metindir ama belge sayılmaz: yalnızca düz metin ve zengin içerikli belgeler.
        case .document: [.pdf, .epub, .rtf, .rtfd, .plainText, .presentation, .spreadsheet, .compositeContent]
        case .application: [.application, .applicationBundle]
        }
    }

    /// Adın (ya da yolun son öğesinin) türü; bilinmiyorsa nil.
    public static func of(name: String) -> FileKind? {
        let last = (name as NSString).lastPathComponent
        let url = URL(fileURLWithPath: "/" + last)
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { return nil }
        let type = UTType(filenameExtension: ext)
        return classificationOrder.first { $0.matches(url: url, extension: ext, type: type) }
    }

    func matches(url: URL, extension ext: String, type: UTType?) -> Bool {
        if self == .archive { return ArchiveKinds.isArchive(url) || ArchiveKinds.isArchiveVolume(url) }
        if Self.builtInExtensions[self]?.contains(ext) == true { return true }
        guard let type, !type.isDynamic else { return false }
        return systemTypes.contains { type.conforms(to: $0) }
    }
}

/// Bir indirme klasörü kuralı (madde 71): yerleşik bir tür ya da bir uzantı listesi → klasör. Kurallar sıralıdır; açık
/// olanlardan uyan ilki kazanır. Yalnızca varsayılan indirme klasörünün yerine geçer: eklerken seçilen klasör ve bir
/// etiketin klasörü her zaman önce gelir.
public struct DownloadFolderRule: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var isEnabled: Bool
    /// Yerleşik türün ham değeri; nil: uzantı listesi. Bilinmeyen bir değer (daha yeni bir sürümden) olduğu gibi saklanır,
    /// hiçbir şeye uymaz ve bu sürüm kaydederken silinmez.
    public var kindName: String?
    /// Küçük harf, noktasız ("mkv", "tar.gz"); yalnızca `kindName` nil iken kullanılır.
    public var extensions: [String]
    /// Mutlak yol.
    public var folder: String
    /// Klasörün altında indirmenin eklendiği yıl ve ay için `{year}/{month}` alt klasörü (madde 117; Copiator
    /// `Placement.folderTemplate`'in "{year}/{month}" hazır şablonu). Eski ayarlarda yoktur: kapalı.
    public var dateSubfolders: Bool

    public init(id: UUID = UUID(), isEnabled: Bool = true, kind: FileKind?, extensions: [String] = [], folder: String,
                dateSubfolders: Bool = false) {
        self.id = id
        self.isEnabled = isEnabled
        kindName = kind?.rawValue
        self.extensions = DownloadFolderRules.cleanedExtensions(extensions)
        self.folder = folder
        self.dateSubfolders = dateSubfolders
    }

    private enum CodingKeys: String, CodingKey { case id, isEnabled = "enabled", kindName = "kind", extensions, folder, dateSubfolders }

    /// Eksik değerler varsayılanlarla okunur (eski ya da elle düzenlenmiş ayarlar); yolu olmayan kural `decode`'da atılır.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        isEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? true
        kindName = (try? container.decodeIfPresent(String.self, forKey: .kindName)).flatMap { $0.isEmpty ? nil : $0 }
        extensions = DownloadFolderRules.cleanedExtensions((try? container.decodeIfPresent([String].self, forKey: .extensions)) ?? [])
        folder = (try? container.decodeIfPresent(String.self, forKey: .folder)) ?? ""
        dateSubfolders = (try? container.decodeIfPresent(Bool.self, forKey: .dateSubfolders)) ?? false
    }

    /// Kural klasörünün altındaki tarih klasörlerinin gösterilen şablonu.
    public static let dateSubfolderTemplate = "{year}/{month}"

    /// İndirmenin klasörü: kuralın klasörü, alt klasör açıksa altında `2026/11` (yıl dört, ay iki haneli; Gregoryen
    /// takvim ve Mac'in saat dilimi, arayüz dilinden bağımsız). Klasör yalnızca seçilir; oluşturma, kum havuzu izni ve disk
    /// beklemesi kural klasörününki gibidir (`prepareFolderAccess`).
    public func targetURL(at date: Date, timeZone: TimeZone = .current) -> URL {
        guard dateSubfolders else { return folderURL }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month], from: date)
        let year = String(format: "%04d", parts.year ?? 1970)
        let month = String(format: "%02d", parts.month ?? 1)
        return folderURL.appendingPathComponent(year, isDirectory: true).appendingPathComponent(month, isDirectory: true)
    }

    public var kind: FileKind? { kindName.flatMap(FileKind.init(rawValue:)) }
    public var usesExtensions: Bool { kindName == nil }
    /// Daha yeni bir sürümün türü: gösterilir, hiçbir şeye uymaz.
    public var hasUnknownKind: Bool { kindName != nil && kind == nil }
    public var folderURL: URL { URL(fileURLWithPath: folder, isDirectory: true) }

    /// Ad (ya da yolun son öğesi) bu kurala uyuyor mu (açık olup olmadığına bakılmaz).
    public func matches(_ name: String) -> Bool {
        let last = (name as NSString).lastPathComponent.lowercased()
        if usesExtensions { return extensions.contains { last.count > $0.count + 1 && last.hasSuffix("." + $0) } }
        guard let kind else { return false }
        return FileKind.of(name: last) == kind
    }
}

/// Kuralların uygulanması ve saklanması (madde 71).
public enum DownloadFolderRules {
    /// Bir kuralın en çok uzantısı ve bir uzantının en çok karakteri.
    public static let maxExtensions = 64
    public static let maxExtensionLength = 32
    /// En çok kural.
    public static let maxRules = 100

    /// Bir dosya adına uyan ilk açık kural.
    public static func firstMatch(for name: String, in rules: [DownloadFolderRule]) -> DownloadFolderRule? {
        rules.first { $0.isEnabled && !$0.folder.isEmpty && $0.matches(name) }
    }

    /// Çok dosyalı indirmeler (torrentler, Metalink): her dosya ilk uyan kurala sayılır; verinin yarısından çoğu (boyutlar
    /// bilinmiyorsa dosyaların yarısından çoğu) aynı kurala düşüyorsa o kural, yoksa nil (varsayılan klasör). Tek dosyada
    /// o dosyanın kuralı.
    public static func dominantMatch(files: [(name: String, length: Int64)], in rules: [DownloadFolderRule]) -> DownloadFolderRule? {
        guard !files.isEmpty else { return nil }
        let total = files.map { max(0, $0.length) }.saturatingSum()
        let bySize = total > 0
        var shares: [UUID: Int64] = [:]
        var matched: [UUID: DownloadFolderRule] = [:]
        for file in files {
            guard let rule = firstMatch(for: file.name, in: rules) else { continue }
            matched[rule.id] = rule
            shares[rule.id, default: 0] = shares[rule.id, default: 0].saturatingAdding(bySize ? max(0, file.length) : 1)
        }
        let whole = bySize ? total : Int64(files.count)
        guard let best = shares.max(by: { $0.value < $1.value }), best.value > whole - best.value else { return nil }
        return matched[best.key]
    }

    /// Bağlantının eklenirken bilinen adı: adresin yolunun son öğesi (sorgu ve sunucu adı sayılmaz). Sunucu başka bir ad
    /// verirse (Content-Disposition, yönlendirme) o ancak indirme başladıktan sonra bilinir; kural ona bakmaz.
    public static func nameInLink(_ link: String) -> String? {
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased(), ["http", "https", "ftp"].contains(scheme) else { return nil }
        let last = url.lastPathComponent
        guard !last.isEmpty, last != "/" else { return nil }
        return last.removingPercentEncoding ?? last
    }

    /// Madde 78: adı büyük olasılıkla sunucunun verdiği (`Content-Disposition`) bağlantıların uzantıları: sunucu betikleri.
    public static let serverScriptExtensions: Set<String> = ["php", "asp", "aspx", "jsp", "cgi", "pl", "py", "do", "action", "ashx"]
    /// Bir eklemede kural için sunucuya adı sorulan en çok bağlantı (HEAD, `ServerFileName.timeout` ile; ekleme beklemesin).
    public static let maxServerNameProbes = 20

    /// Madde 78: http/https bağlantısının adresinde bir dosya adı yok (yol boş, ad uzantısız ya da bir sunucu betiği):
    /// kural, eklemeden önce sunucunun verdiği ada bakar. Adresinde uzantılı bir ad olan bağlantıya sorulmaz (yönlendirmenin
    /// hedefinin adı bilinmez; kural adresteki adla seçilir).
    public static func needsServerName(_ link: String) -> Bool {
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return false }
        guard let name = nameInLink(link) else { return true }
        let ext = (name as NSString).pathExtension.lowercased()
        return ext.isEmpty || serverScriptExtensions.contains(ext)
    }

    /// Kullanıcının yazdığı uzantılar ("mkv, .MP4; *.avi tar.gz"): virgül, noktalı virgül ya da boşlukla ayrılır, baştaki
    /// "*." ve "." atılır, küçük harfe çevrilir; geçersizler ayrı döner.
    public static func parseExtensions(_ text: String) -> (extensions: [String], invalid: [String]) {
        var valid: [String] = []
        var invalid: [String] = []
        let separators = CharacterSet(charactersIn: ",;").union(.whitespacesAndNewlines)
        for token in text.components(separatedBy: separators) where !token.isEmpty {
            if let value = normalizedExtension(token) {
                if !valid.contains(value) { valid.append(value) }
            } else {
                invalid.append(token)
            }
        }
        if valid.count > maxExtensions {
            invalid += valid[maxExtensions...]
            valid = Array(valid.prefix(maxExtensions))
        }
        return (valid, invalid)
    }

    static func normalizedExtension(_ token: String) -> String? {
        var value = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("*") { value.removeFirst() }
        while value.hasPrefix(".") { value.removeFirst() }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789._-+")
        guard !value.isEmpty, value.count <= maxExtensionLength, !value.hasSuffix("."), !value.contains(".."),
              value.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return value
    }

    static func cleanedExtensions(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.compactMap(normalizedExtension).filter { seen.insert($0).inserted }.prefix(maxExtensions).map { $0 }
    }

    /// Saklanan kurallar: yolu mutlak olmayanlar atılır, her kimlik bir kez.
    public static func cleaned(_ rules: [DownloadFolderRule]) -> [DownloadFolderRule] {
        var seen = Set<UUID>()
        return rules.filter { $0.folder.hasPrefix("/") && seen.insert($0.id).inserted }.prefix(maxRules).map { $0 }
    }

    /// UserDefaults'ta JSON olarak saklanır; okunamayan veri boş liste verir, okunamayan tek bir kural yalnızca kendisi
    /// atılır.
    public static func decode(_ data: Data?) -> [DownloadFolderRule] {
        guard let data, let items = try? JSONDecoder().decode([Lenient].self, from: data) else { return [] }
        return cleaned(items.compactMap(\.rule))
    }

    public static func encode(_ rules: [DownloadFolderRule]) -> Data? { try? JSONEncoder().encode(cleaned(rules)) }

    private struct Lenient: Decodable {
        let rule: DownloadFolderRule?
        init(from decoder: Decoder) throws { rule = try? DownloadFolderRule(from: decoder) }
    }
}
