// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Eklenen bir torrentin adı hedef klasörde zaten kullanılıyorsa ne yapılacağı. Sunucu aktarımlarındaki aynı adlı öğe
/// seçimlerinin (madde 39) torrent karşılığı: varsayılan "ikisini de tut".
public enum TorrentNameChoice: String, Codable, CaseIterable, Sendable {
    /// Torrentin üst öğesi Finder'daki gibi boş bir adla ("ad 2") yeniden adlandırılır (`torrent-rename-path`), var olan
    /// öğeye dokunulmaz.
    case keepBoth
    /// Torrent eklenmez.
    case skip
    /// Var olan veri bu torrentin verisidir (kullanıcı kendi indirmesini sürdürüyor): Transmission onu doğrular, eksik
    /// dosyaları ".part" olarak adlandırır ve eksik parçaları onlara yazar. Yalnızca açık seçimle.
    case useExisting
    /// Var olan öğe (ve tek dosyalı torrentte onun ".part" dosyası) önce Çöp Sepeti'ne taşınır; yalnızca ikinci bir
    /// onaydan sonra.
    case replace
}

/// Ad denetimi bekleyen torrent (kayıtta saklanır, uygulama yeniden açılınca da sürer): torrent Transmission'a özel bir
/// hazırlık klasörüyle eklendi; dosya listesi bilinince (magnette bilgi eşlerden gelince) adları hedefte denetlenir ve
/// ancak ondan sonra hedef klasöre taşınır.
public struct TorrentNameCheck: Codable, Equatable, Sendable {
    /// Ad kullanılıyorsa uygulanacak seçim.
    public var choice: TorrentNameChoice
    /// Denetimden sonra başlatılacak ("Hemen başlat").
    public var starts: Bool
    /// Torrentin beklediği hazırlık klasörü (Transmission ancak veri yazarsa oluşturur).
    public var staging: String
    /// Klasörü indirme klasörü kuralları seçer (madde 71): torrent varsayılan klasöre eklendi; dosya listesi bilinince
    /// (magnette bilgi gelince) kurala uyan klasör hedef olur. Bir kez karar verilir; eski kayıtlarda yoktur (false).
    public var followsFolderRules: Bool

    public init(choice: TorrentNameChoice, starts: Bool, staging: String, followsFolderRules: Bool = false) {
        self.choice = choice
        self.starts = starts
        self.staging = staging
        self.followsFolderRules = followsFolderRules
    }

    private enum CodingKeys: String, CodingKey { case choice, starts, staging, followsFolderRules }

    /// Bilinmeyen seçim "ikisini de tut" olarak okunur (hiçbir zaman var olan veriye dokunmaz).
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        choice = (try? container.decodeIfPresent(TorrentNameChoice.self, forKey: .choice)) ?? .keepBoth
        starts = (try? container.decodeIfPresent(Bool.self, forKey: .starts)) ?? false
        staging = (try? container.decodeIfPresent(String.self, forKey: .staging)) ?? ""
        followsFolderRules = (try? container.decodeIfPresent(Bool.self, forKey: .followsFolderRules)) ?? false
    }
}

/// Hedef klasörde torrentin adını kullanan öğeler.
public struct TorrentNameConflict: Equatable, Sendable {
    /// Torrentin üst öğesi: tek dosyalı torrentte dosya, öbürlerinde klasör.
    public let name: String
    /// Torrentin üst öğesi bir dosya.
    public let isFile: Bool
    /// Hedefte zaten bulunan torrent dosyaları (".part" adıyla olanlar dahil).
    public let existingFiles: Int
    public let totalFiles: Int

    public init(name: String, isFile: Bool, existingFiles: Int, totalFiles: Int) {
        self.name = name
        self.isFile = isFile
        self.existingFiles = existingFiles
        self.totalFiles = totalFiles
    }
}

/// Transmission, hedef klasörde torrentle aynı adlı ama verisi tutmayan dosyaları doğrularken ".part" olarak yeniden
/// adlandırır (`rename-partial-files`; duraklatılmış torrentte de, eklenir eklenmez) ve torrent başlayınca parçaları onlara
/// yazar; `rename-partial-files` kapalıyken de ad kalır ama içerik yine değişir (reflexion episode 46). Bu yüzden her
/// torrent önce boş bir hazırlık klasörüyle eklenir ve adları hedefte burada denetlenir.
public enum TorrentNames {
    /// Torrentin üst öğesi (Transmission'ın dosya yollarından: "ad" ya da "ad/…").
    public static func topLevel(of paths: [String]) -> (name: String, isFile: Bool)? {
        guard let first = paths.first, let name = first.split(separator: "/", omittingEmptySubsequences: true).first.map(String.init)
        else { return nil }
        return (name, paths.count == 1 && first == name)
    }

    /// Ad kullanılıyor mu (kırık sembolik bağlantılar da adı kullanır).
    public static func exists(_ url: URL, fileManager: FileManager = .default) -> Bool {
        fileManager.fileExists(atPath: url.path) || (try? fileManager.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    /// Hedefte torrentin üst öğesi ya da dosyalarından biri (".part" adıyla da) varsa çakışma. Çok dosyalı torrentin bütün
    /// dosyaları üst klasörün içindedir; dosyalar ancak o klasör varsa tek tek sayılır.
    /// - Parameter reserved: O klasörde başka torrentlerin tuttuğu üst adlar (`reservedKey` ile; madde 521). Transmission
    ///   dosyaları ilk veri gelince oluşturur: adı tutan torrentin diskte henüz hiçbir şeyi olmayabilir, ad yine kullanılıyordur.
    ///
    /// Madde 529: her yol en çok bir kez, tek `lstat` ile yoklanır (`exists` aynı yanıtı iki çağrıyla verirdi) ve
    /// bulunamayan bir klasörün içindeki hiçbir şey yoklanmaz (yolu çözülemeyen klasörün altında hiçbir ad var olamaz).
    /// Yanıt eski hesapla aynıdır.
    public static func conflict(paths: [String], in directory: URL, reserved: Set<String> = []) -> TorrentNameConflict? {
        conflict(paths: paths, in: directory, reserved: reserved, probe: present)
    }

    /// `conflict`'in kendisi; testler yoklamaları sayar.
    static func conflict(paths: [String], in directory: URL, reserved: Set<String>,
                         probe: (String) -> Bool) -> TorrentNameConflict? {
        guard let top = topLevel(of: paths) else { return nil }
        let base = directory.path.utf8.count
        var known: [String: Bool] = [:]
        let item = directory.appendingPathComponent(top.name).path
        let topExists = reachable(item, below: base, known: &known, probe: probe)
        guard topExists || (top.isFile && reachable(item + ".part", below: base, known: &known, probe: probe)) else {
            guard reserved.contains(reservedKey(top.name)) else { return nil }
            return TorrentNameConflict(name: top.name, isFile: top.isFile, existingFiles: 0, totalFiles: paths.count)
        }
        var existing = 0
        for path in paths {
            let file = directory.appendingPathComponent(path).path
            if reachable(file, below: base, known: &known, probe: probe)
                || reachable(file + ".part", below: base, known: &known, probe: probe) {
                existing += 1
            }
        }
        return TorrentNameConflict(name: top.name, isFile: top.isFile, existingFiles: existing, totalFiles: paths.count)
    }

    /// Ad kullanılıyor mu, tek `lstat` ile: `exists` ile aynı yanıt (var olan öğe, hedefi olan ya da kırık sembolik bağlantı).
    /// Yol FileManager'ın kullandığı dosya sistemi biçimine çevrilir (ağ disklerinde Unicode biçimi aynı kalsın).
    static func present(_ path: String) -> Bool {
        // NUL içeren yol C dizgesinde kısalır, başka bir öğeyi yoklardı; böyle bir ad diskte olamaz.
        guard !path.utf8.contains(0) else { return false }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        // Sığmayan yol `lstat`'ta da çözülemezdi (ENAMETOOLONG).
        guard (path as NSString).getFileSystemRepresentation(&buffer, maxLength: buffer.count) else { return false }
        var info = stat()
        return lstat(buffer, &info) == 0
    }

    /// Yol var mı, her yol en çok bir kez yoklanarak. Üst klasörü bulunamayan yol yoklanmaz: yolun çözülmesi önce o klasörü
    /// klasör olarak çözer (`lstat`'tan daha sıkı), o çözülemiyorsa altındaki hiçbir ad bulunamaz. Hedef klasör ve üstleri
    /// yoklanmaz (eski hesap da yoklamazdı); "var" sayılır, yani altlarındakiler yoklanır.
    private static func reachable(_ path: String, below base: Int, known: inout [String: Bool], probe: (String) -> Bool) -> Bool {
        if let value = known[path] { return value }
        let value: Bool
        if path.utf8.count <= base {
            value = true
        } else if let slash = path.utf8.lastIndex(of: UInt8(ascii: "/")), let parent = String(path.utf8[..<slash]),
                  !reachable(parent, below: base, known: &known, probe: probe) {
            value = false
        } else {
            value = probe(path)
        }
        known[path] = value
        return value
    }

    /// Finder'daki gibi boş bir ad ("ad 2", dosyada "ad 2.uzantı"); dosyada ".part" adı da boş olmalıdır.
    public static func freeName(for name: String, isFile: Bool, in directory: URL, fileManager: FileManager = .default) -> String {
        freeName(for: name, isFile: isFile, in: [directory], fileManager: fileManager)
    }

    /// Adların karşılaştırma anahtarı: harf büyüklüğü ve Unicode biçimi ayrımsız (APFS ve HFS+ adları öyle karşılaştırır).
    public static func reservedKey(_ name: String) -> String { UniqueName.caseFolded(name).precomposedStringWithCanonicalMapping }

    /// Bütün klasörlerde boş olan ilk ad (madde 15, 22): taşınacak ya da yarım klasörden hedefe geçecek torrentin yeni adı
    /// hem bulunduğu hem gideceği klasörde kullanılmamalıdır.
    public static func freeName(for name: String, isFile: Bool, in directories: [URL], reserved: Set<String> = [],
                                fileManager: FileManager = .default) -> String {
        func free(_ candidate: String) -> Bool {
            !reserved.contains(reservedKey(candidate)) && directories.allSatisfy { directory in
                let url = directory.appendingPathComponent(candidate)
                return !exists(url, fileManager: fileManager)
                    && (!isFile || !exists(URL(fileURLWithPath: url.path + ".part"), fileManager: fileManager))
            }
        }
        if free(name) { return name }
        let ext = (name as NSString).pathExtension
        let splits = isFile && !ext.isEmpty && !(name.hasPrefix(".") && !name.dropFirst().contains("."))
        let stem = splits ? (name as NSString).deletingPathExtension : name
        let suffix = splits ? "." + ext : ""
        for number in 2...10_000 {
            let candidate = "\(stem) \(number)\(suffix)"
            if free(candidate) { return candidate }
        }
        return "\(stem) \(UUID().uuidString)\(suffix)"
    }

    /// "Yerine koy" seçildiğinde Çöp Sepeti'ne gidecek öğeler: üst öğe ve (tek dosyada) ".part" dosyası, var olanlar.
    public static func itemsToReplace(name: String, isFile: Bool, in directory: URL, fileManager: FileManager = .default) -> [URL] {
        let item = directory.appendingPathComponent(name)
        let candidates = isFile ? [item, URL(fileURLWithPath: item.path + ".part")] : [item]
        return candidates.filter { exists($0, fileManager: fileManager) }
    }
}
