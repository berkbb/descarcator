// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// MARK: - FAT ve exFAT'te Windows'a uygun benzer adlar (madde 390 ve 420)

/// rclone'un yerel `encoding` seçeneğiyle sunucu adlarının FAT ve exFAT'e Windows'un okuyabileceği benzerleriyle yazılması.
///
/// Ölçüldü (rclone v1.75.2, test görüntüleri: 64 MB FAT32 ve exFAT, `alias` bağlantısı, 2026-11-06): hedef
/// `:local,encoding='<encoding>':<yol>` olunca `a:b*c.txt` → `a：b＊c.txt`, `q?dir/x<y>z|w"v\u.txt` → `q？dir/x＜y＞z｜w＂v＼u.txt`,
/// `trail. ` → `trail.␠`, `dot.` → `dot．` yazılır; sunucudaki gerçek `x：y.txt` `x‛：y.txt` olur (geri dönüşte yine `x：y.txt`).
/// İkinci kopya hiçbir şey aktarmaz, `check` 7 dosyanın 7'sini eşit bulur. rclone kökün yolunu da kodlar (`dl:1` → `dl：1`,
/// başka bir klasör): yalnızca bütün bileşenleri kodlamayla değişmeyen yollarda kullanılır (`isInvariant`). Yedek klasörü
/// aynı bağlantı dizesiyle verilmelidir: düz yol "parameter to --backup-dir has to be on the same remote as destination" ile
/// işi durdurur. Kodlanmış ve düz ad aynı klasörde yan yana olursa (`a:b.txt` ile `a：b.txt`) ikisi de aynı adla listelenir
/// (madde 203'ün ölçümü): kodlama yalnızca böyle adlar olmadığı kanıtlanmış klasörlerde açılır.
public enum PortableEncoding {
    /// rclone'un Windows'taki yerel kodlaması.
    public static let encoding = "Slash,LtGt,DoubleQuote,Colon,Question,Asterisk,Pipe,BackSlash,Ctl,RightSpace,RightPeriod,InvalidUtf8,Dot"

    /// rclone'un yerine koyduğu benzer karakterler ve tırnağı (`‛`, U+201B): diskte böyle bir ad, kodlamayla yazılmış ya da
    /// kullanıcının kendi adı olabilir; ikisi ayırt edilemez.
    public static let lookAlikes: Set<Character> = {
        var set: Set<Character> = ["：", "？", "＊", "＜", "＞", "｜", "＂", "＼", "／", "␠", "．", "‛"]
        for value in 0x2400...0x241F { if let scalar = Unicode.Scalar(value) { set.insert(Character(scalar)) } }
        return set
    }()

    public static func hasLookAlike(_ name: String) -> Bool { name.contains(where: lookAlikes.contains) }

    /// Yolun her bileşeni kodlamayla aynı kalır (rclone kökü de kodlar; ör. `dl:1` başka bir klasör olurdu).
    public static func isInvariant(_ path: String) -> Bool {
        path.split(separator: "/", omittingEmptySubsequences: true).allSatisfy { part in
            let name = String(part)
            return PortableName.isPortable(name) && !hasLookAlike(name)
        }
    }

    /// rclone'a verilen yerel yol: `:local,encoding='…':<yol>` (madde 103'ün bağ seçeneğiyle birlikte).
    public static func localFs(_ path: String, links: SymlinkMode = .skip) -> String {
        let option = switch links {
        case .skip: ""
        case .links: "links,"
        case .follow: "copy_links,"
        }
        return ":local,\(option)encoding='\(encoding)':" + path
    }

    /// Sunucu klasörünün indirmesi (madde 390): disk FAT ya da exFAT, yol kodlamayla değişmez ve hedef klasör yok ya da boş
    /// (önceki bir indirmenin düz adlarının yanına benzer adlar yazılmaz). Karar ilk başlatmada verilir ve kayıtta kalır.
    /// - Parameter existingNames: Hedef klasördeki adlar (`DirectoryEntries.names`; klasör yoksa nil).
    public static func usesForDownload(fileSystem: DestinationFileSystem, target: String, existingNames: [String]?) -> Bool {
        fileSystem.restrictsNames && isInvariant(target) && (existingNames ?? []).isEmpty
    }

    /// Yerel klasörün adları (en çok `limit` öğe, `readdir`, bağlar izlenmez).
    public struct Scan: Equatable, Sendable {
        /// Windows'un okuyamayacağı düz bir ad (köke göre yol).
        public var plain: String?
        /// Benzer karakter taşıyan bir ad.
        public var lookAlike: String?
        /// Bütün klasör okundu.
        public var complete: Bool

        public init(plain: String? = nil, lookAlike: String? = nil, complete: Bool = true) {
            self.plain = plain
            self.lookAlike = lookAlike
            self.complete = complete
        }

        public var isClean: Bool { complete && plain == nil && lookAlike == nil }
    }

    public static func scan(root: String, limit: Int = LocalFolderSnapshot.maxFiles) -> Scan {
        var result = Scan()
        var seen = 0
        var folders = [""]
        while let relative = folders.popLast() {
            let folder = relative.isEmpty ? root : root + "/" + relative
            for name in DirectoryEntries.names(atPath: folder) ?? [] {
                seen += 1
                if seen > limit {
                    result.complete = false
                    return result
                }
                let path = relative.isEmpty ? name : relative + "/" + name
                if result.plain == nil, !PortableName.isPortable(name) { result.plain = path }
                if result.lookAlike == nil, hasLookAlike(name) { result.lookAlike = path }
                if result.plain != nil { return result }
                var info = stat()
                if lstat(root + "/" + path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR { folders.append(path) }
            }
        }
        return result
    }

    /// Bir eşitleme çalışmasının kararı (madde 420).
    public enum SyncDecision: Equatable, Sendable {
        /// Adlar olduğu gibi (bugünkü davranış).
        case off
        /// Çift zaten benzer adlarla eşitleniyor.
        case on
        /// Klasör temiz: bu çalışmayla açılır (iki yönlüde yalnızca yeni bir taban çizgisiyle).
        case switchOn
        /// Açık çiftin klasöründe düz bir ad var (ya da yol kodlanamıyor): çalışma başlamaz.
        case refuse(String)
    }

    /// - Parameters:
    ///   - enabled: Çiftte açık (`SyncPair.portableNames`).
    ///   - paths: rclone'a kodlamayla verilecek yerel yollar (klasör, kısa bağ, yedek klasörü).
    ///   - baselineRun: İki yönlü çalışma yeni bir taban çizgisi (`resync`); bisync'in liste adları bağlantı dizesiyle değişir.
    public static func syncDecision(enabled: Bool, fileSystem: DestinationFileSystem, paths: [String], twoWay: Bool,
                                    baselineRun: Bool, scan: Scan) -> SyncDecision {
        if enabled {
            if let plain = scan.plain { return .refuse(plain) }
            if let path = paths.first(where: { !isInvariant($0) }) { return .refuse(path) }
            return .on
        }
        guard fileSystem.restrictsNames, paths.allSatisfy(isInvariant), scan.isClean, !twoWay || baselineRun else { return .off }
        return .switchOn
    }
}
