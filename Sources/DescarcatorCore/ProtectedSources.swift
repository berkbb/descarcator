// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Synchronization

/// Bir dosyanın kimliği: aygıt ve inode. Bir dosyanın bütün sabit bağlantıları (hard link) aynı kimliği taşır.
public struct FileIdentity: Hashable, Sendable {
    public let device: dev_t
    public let inode: ino_t

    public init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
    }
}

/// Kişisel veri dosyalarının başka bir yerdeki ikinci adları (madde 90; Arhivar'ın `SecretLinks`'inden uyarlandı).
///
/// Motorların kum havuzu kişisel veri klasörlerini YOLLA yasaklar (`EngineSandbox.personalDataFolders`/`personalDataFiles`):
/// yüklenen ya da eşitlenen bir klasördeki, `~/.ssh/id_ed25519`'un ikinci adı olan bir dosya kum havuzundan geçer ve
/// gönderilirdi. Çok adlı (`st_nlink > 1`) sıradan dosyalar korunan dosyaların kimlikleriyle karşılaştırılır. Korunan
/// yerler işlem başına bir kez, yalnızca çok adlı bir dosya bulunduğunda ve en çok `scanLimit` öğe taranır. Tarama
/// ana iş parçacığında çalıştırılmamalıdır (madde 442; uygulama onu arka plana alır).
public final class PersonalDataLinks: Sendable {
    /// Kişisel veri kuralları (gerçek yollar; motor profilindekilerle aynı).
    public let rules: [EngineSandbox.Rule]
    /// Yalnızca en üst düzeyi okunan yerler (gerçek yollar): başka uygulamaların kapları (madde 442).
    public let topLevelOnly: Set<String>
    /// Korunan yerlerde taranacak en çok öğe. Liste kimlik bilgisi klasörleriyle başlar; onlar önce taranır.
    public static let scanLimit = 20_000
    /// Başka uygulamaların kapları (madde 442). İçlerine inilmez: bir kabın içini okumak macOS 14'ten (grup kapları
    /// macOS 15'ten) beri "başka uygulamaların verilerine erişmek istiyor" sorusunu açar (Curatare 1.1.0 aynı nedenle bu
    /// okumayı kaldırdı). En üst düzeyin adları ve öğelerin `lstat`'ı soru açmaz (2026-11-05, macOS 27: 1 039 kap ve 207
    /// grup kabı okunurken tccd hiçbir istek kaydetmedi). Güvenli: motor kum havuzu bu yolları yolla yasaklamayı sürdürür;
    /// açıkta kalan yalnızca bir kabın içindeki dosyanın başka bir yerdeki ikinci adıdır, onu da ancak macOS'un o kaba
    /// zaten izin verdiği bir süreç yapabilir.
    public static let appContainerFolders = ["Library/Containers", "Library/Group Containers"]
    /// Hiç listelenmeyen yerler (gerçek yollar; madde 473): Takvim ve Kişiler verileri. macOS bu klasörlerin kendisini
    /// Takvimler ve Kişiler izniyle korur; içlerini okumak "takvimlerinize/kişilerinize erişmek istiyor" sorusunu açabilir.
    /// Yalnızca klasörün kendisine `lstat` yapılır. Motor kum havuzu bu yolları yolla yasaklamayı sürdürür.
    public let unlisted: Set<String>
    /// Takvim ve Kişiler klasörleri (madde 473; ev klasörüne göre).
    public static let promptingFolders = ["Library/Calendars", "Library/Application Support/AddressBook"]
    /// Bu işlemin tarama sınırı (testler küçültür).
    let limit: Int
    private let identities = Mutex<[FileIdentity: String]?>(nil)
    private let list: @Sendable (String) -> [String]?

    /// - Parameter list: Klasörün adları (testler okunan klasörleri kaydeder ya da taramayı yavaşlatır).
    public init(home: URL, limit: Int = scanLimit,
                list: @escaping @Sendable (String) -> [String]? = { DirectoryEntries.names(atPath: $0) }) {
        let mounts = EngineSandbox.localNFSMounts()
        rules = EngineSandbox.personalData(home: home, mounts: mounts)
        topLevelOnly = Set(Self.appContainerFolders.map {
            EngineSandbox.resolved(home.appendingPathComponent($0), avoiding: mounts).path
        })
        unlisted = Set(Self.promptingFolders.map { EngineSandbox.resolved(home.appendingPathComponent($0), avoiding: mounts).path })
        self.limit = limit
        self.list = list
    }

    /// Dosya korunan yerlerin taranmasını gerektirebilir mi: çok adlı sıradan bir dosya (bağlantı izlenmez).
    public static func needsIdentityCheck(atPath path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        return info.st_mode & S_IFMT == S_IFREG && info.st_nlink > 1
    }

    /// Verilen kurallarla (boş: kum havuzu kapalı, yalnızca iCloud ve özel dosya denetimi; madde 449).
    public init(rules: [EngineSandbox.Rule], list: @escaping @Sendable (String) -> [String]? = { DirectoryEntries.names(atPath: $0) }) {
        self.rules = rules
        topLevelOnly = []
        unlisted = []
        limit = Self.scanLimit
        self.list = list
    }

    /// Yol (gerçek yol) kişisel veri kurallarından birinin içinde mi; içindeyse kuralın yolu.
    public func protectedItem(containing path: String) -> String? {
        rules.first { $0.matches(path) }?.path
    }

    /// Dosya, korunan yerlerin dışında duran ve korunan bir dosyanın ikinci adı olan sıradan bir dosyaysa o dosyanın
    /// korunan yeri (klasör ya da dosya). Bağlantı izlenmez (`lstat`).
    public func protectedOriginal(ofPath path: String) -> String? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return protectedOriginal(ofPath: path, info: info)
    }

    func protectedOriginal(ofPath path: String, info: stat) -> String? {
        // Tek adlı dosyalar (neredeyse tümü) taramaya hiç yol açmaz.
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink > 1 else { return nil }
        // Madde 361: önce kimlik (bir sözlük araması, neredeyse her zaman boş). Yol yalnızca kimlik korunan bir dosyanınkiyse
        // çözülür: `realpath`, bağlama tablosu ve kuralların Unicode biçimi çok adlı her dosyada ödenmez.
        guard let original = protectedIdentities()[FileIdentity(info)] else { return nil }
        if protectedItem(containing: EngineSandbox.resolved(URL(fileURLWithPath: path)).path) != nil { return nil }
        return original
    }

    /// Bir korunan yerin yürüyüşü: köke göre bekleyen öğeler (yol, derinlik, klasörse adları okunur mu).
    private struct Walk {
        let root: String
        var pending: [(path: String, depth: Int, lists: Bool)]
    }

    /// Korunan yerlerdeki çok adlı dosyaların kimlikleri ve korunan yerleri; ilk gerektiğinde bir kez taranır.
    ///
    /// Madde 361: her korunan yer kendi yığınıyla yürünür ve her turda kalan sınırın eşit payını alır. Payını bitirmeyen
    /// yerin artanı aynı turda sonrakilere kalır; payı yetmeyen yer sonraki turda kalanla sürer. Büyük ve okunabilir bir
    /// `Library/Mail` sınırı tek başına tüketemez, sonraki yerler yine taranır. Toplam yine en çok `limit` öğe; liste kimlik
    /// bilgisi klasörleriyle başlar, her turda önce onlar yürünür.
    private func protectedIdentities() -> [FileIdentity: String] {
        identities.withLock { cached in
            if let cached { return cached }
            var found: [FileIdentity: String] = [:]
            func advance(_ walk: inout Walk, by share: Int) -> Int {
                var used = 0
                while used < share, let item = walk.pending.popLast() {
                    used += 1
                    var info = stat()
                    guard lstat(item.path, &info) == 0 else { continue }
                    switch info.st_mode & S_IFMT {
                    case S_IFREG where info.st_nlink > 1: found[FileIdentity(info)] = walk.root
                    case S_IFDIR where item.lists && item.depth < 15 && !(item.depth == 0 && unlisted.contains(item.path)):
                        // Kapların klasörü: adlar ve her öğenin `lstat`'ı, kapların kendileri okunmaz (madde 442).
                        let childLists = !(item.depth == 0 && topLevelOnly.contains(item.path))
                        for child in (list(item.path) ?? []).reversed() {
                            walk.pending.append((item.path + "/" + child, item.depth + 1, childLists))
                        }
                    default: break
                    }
                }
                return used
            }
            var walks: [Walk] = []
            var listings: [String: [String]] = [:]
            for rule in rules {
                switch rule {
                case .subpath(let path), .literal(let path): walks.append(Walk(root: path, pending: [(path, 0, true)]))
                case .prefix(let path):
                    // Dosya ve onunla başlayan kardeşleri (".zsh_history.LOCK").
                    let parent = (path as NSString).deletingLastPathComponent
                    let name = (path as NSString).lastPathComponent
                    if listings[parent] == nil { listings[parent] = list(parent) ?? [] }
                    let siblings = (listings[parent] ?? []).filter { $0.hasPrefix(name) }
                    walks.append(Walk(root: path, pending: siblings.reversed().map { (parent + "/" + $0, 0, true) }))
                case .hiddenItems: break
                }
            }
            var budget = limit
            while budget > 0, !walks.isEmpty {
                var unfinished: [Walk] = []
                for index in walks.indices where budget > 0 {
                    var walk = walks[index]
                    budget -= advance(&walk, by: max(1, budget / (walks.count - index)))
                    if !walk.pending.isEmpty { unfinished.append(walk) }
                }
                walks = unfinished
            }
            cached = found
            return found
        }
    }
}

/// Yüklenen ya da eşitlenen bir klasörün ve Create Torrent kaynağının denetimi (madde 90–92, 449).
public struct SourceCheck: Equatable, Sendable {
    /// Klasörün içindeki kişisel veri klasörleri ve dosyaları (klasöre göre yollar; madde 91).
    public var protectedItems: [String] = []
    /// Kişisel veri dosyalarının ikinci adları (klasöre göre yollar; madde 90).
    public var personalLinks: [String] = []
    /// FIFO'lar, soketler ve aygıt dosyaları (klasöre göre yollar; madde 92).
    public var specialFiles: [String] = []
    /// Yalnızca iCloud'da duran (dataless, `SF_DATALESS`) dosyalar (klasöre göre yollar; madde 449). Açılmazlar: okumak
    /// her birini iCloud'dan indirtirdi (motorun kum havuzunda yavaş, çevrimdışı hata, disk dolabilir).
    public var datalessFiles: [String] = []
    /// İçeriği henüz iCloud'dan alınmamış (dataless) klasörler; içlerine inilmez (listelemek onları indirtirdi).
    public var datalessFolders: [String] = []
    /// Dataless dosyaların mantıksal boyutu (`st_size`; diskte yer kaplamazlar).
    public var datalessBytes: Int64 = 0
    /// Tarama sınıra ulaştı (geri kalanı denetlenmedi).
    public var isTruncated = false

    public init(protectedItems: [String] = [], personalLinks: [String] = [], specialFiles: [String] = [], datalessFiles: [String] = [],
                datalessFolders: [String] = [], datalessBytes: Int64 = 0, isTruncated: Bool = false) {
        self.protectedItems = protectedItems
        self.personalLinks = personalLinks
        self.specialFiles = specialFiles
        self.datalessFiles = datalessFiles
        self.datalessFolders = datalessFolders
        self.datalessBytes = datalessBytes
        self.isTruncated = isTruncated
    }

    /// Aktarılmayacak korunan öğeler (sonuçta söylenir).
    public var leftOut: [String] { protectedItems + personalLinks }

    /// iCloud'da bekleyen öğeler (klasörler ve dosyalar).
    public var datalessItems: [String] { (datalessFolders + datalessFiles).sorted() }

    /// Taranacak en çok öğe (karantina taramasının sınırıyla aynı).
    public static let defaultLimit = 200_000

    /// rclone dışlama kuralları: köke bağlı ("/" ile başlayan), glob karakterleri kaçışlı. Klasörler içerikleriyle. Korunan
    /// öğeler ve kişisel dosyaların ikinci adları (madde 90–91) ile iCloud'da bekleyen öğeler (madde 449): motor onları hiç
    /// okumaz.
    public var excludeRules: [String] {
        Self.anchoredRules(folders: protectedItems + datalessFolders, files: personalLinks + datalessFiles)
    }

    /// Madde 502: benzer adlı (`PortableEncoding`) bir çiftte rclone süzgeçleri diskteki adla değil rclone'un adıyla eşleşir
    /// (ölçüldü, rclone v1.75.2, exFAT görüntüsü ve `alias` bağlantısı: `/gizli：k` kuralı klasörü dışlamaz, `/gizli:k`
    /// dışlar). `standardNames` açıkken yollar önce `PortableEncoding.standardPath` ile çevrilir, sonra kaçışlanır.
    public func excludeRules(standardNames: Bool) -> [String] {
        guard standardNames else { return excludeRules }
        let standard = { (paths: [String]) in paths.map(PortableEncoding.standardPath) }
        return Self.anchoredRules(folders: standard(protectedItems + datalessFolders), files: standard(personalLinks + datalessFiles))
    }

    static func anchoredRules(folders: [String], files: [String]) -> [String] {
        var rules: [String] = []
        for (path, isFolder) in folders.map({ ($0, true) }) + files.map({ ($0, false) }) {
            for form in Set([path.precomposedStringWithCanonicalMapping, path.decomposedStringWithCanonicalMapping, path]).sorted() {
                let anchored = "/" + Self.globEscaped(form)
                rules.append(anchored)
                if isFolder { rules.append(anchored + "/**") }
            }
        }
        return rules
    }

    /// rclone glob'unda özel anlamı olan karakterler (`*?[]{}\`) kaçışlanır.
    public static func globEscaped(_ text: String) -> String {
        var result = ""
        for character in text {
            if "\\*?[]{}".contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }

    /// Test kapısı (madde 449): gerçek bir dataless dosya iCloud olmadan oluşturulamaz. Bu gerçek yollar (`realpath`)
    /// dataless sayılır; boşken yalnızca `st_flags` bakılır.
    static let injectedDataless = Mutex<Set<String>>([])

    /// Öğe yalnızca iCloud'da mı (`SF_DATALESS`, `lstat` bilgisi; öğe açılmaz, açmak onu indirtirdi).
    static func isDataless(_ path: String, _ info: stat) -> Bool {
        info.st_flags & UInt32(SF_DATALESS) != 0 || injectedDataless.withLock { !$0.isEmpty && $0.contains(path) }
    }

    /// Tek bir dataless dosyanın mantıksal boyutu (dataless bir dosya değilse nil). Bağlantı izlenmez, dosya açılmaz.
    public static func datalessSize(_ url: URL) -> Int64? {
        var info = stat()
        let path = EngineSandbox.resolved(url).path
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, isDataless(path, info) else { return nil }
        return Int64(info.st_size)
    }

    /// Klasörü tarar. Bağlantılar izlenmez; korunan klasörlerin ve dataless klasörlerin içine inilmez.
    /// - Parameters:
    ///   - folder: Seçilen klasör.
    ///   - links: İşlemin kişisel veri denetimi.
    ///   - isReadable: Motorun kum havuzu bu korunan yeri yine de okuyabiliyor mu (verilmiş bir klasör, yapılandırmanın
    ///     adını verdiği bir dosya); okuyabiliyorsa dışlanmaz.
    public static func scan(_ folder: URL, links: PersonalDataLinks, isReadable: (String) -> Bool = { _ in false },
                            limit: Int = defaultLimit) -> SourceCheck {
        var check = SourceCheck()
        let root = EngineSandbox.resolved(folder).path
        let base = root == "/" ? "" : root
        func relative(_ path: String) -> String { String(path.dropFirst(base.count + 1)) }
        // Klasörün içindeki korunan yerler (madde 91): kural yolları klasörün altındaysa ve varsa.
        var skipped = Set<String>()
        for rule in links.rules {
            let path = rule.path
            guard EngineSandbox.key(path).hasPrefix(EngineSandbox.key(base) + "/") else { continue }
            var candidates: [String] = []
            switch rule {
            case .prefix:
                let parent = (path as NSString).deletingLastPathComponent
                let name = (path as NSString).lastPathComponent
                candidates = (DirectoryEntries.names(atPath: parent) ?? []).filter { $0.hasPrefix(name) }.map { parent + "/" + $0 }
            default:
                candidates = [path]
            }
            for candidate in candidates {
                var info = stat()
                guard lstat(candidate, &info) == 0, !isReadable(candidate), skipped.insert(candidate).inserted else { continue }
                check.protectedItems.append(relative(candidate))
            }
        }
        // Çok adlı dosyalar ve özel dosyalar (madde 90, 92).
        var folders = [""]
        var visited = 0
        while let current = folders.popLast() {
            let path = current.isEmpty ? root : base + "/" + current
            for name in DirectoryEntries.names(atPath: path) ?? [] {
                visited += 1
                guard visited <= limit else {
                    check.isTruncated = true
                    return check.sorted()
                }
                let child = current.isEmpty ? name : current + "/" + name
                let full = base + "/" + child
                var info = stat()
                guard lstat(full, &info) == 0 else { continue }
                switch info.st_mode & S_IFMT {
                case S_IFDIR where !skipped.contains(full):
                    if isDataless(full, info) { check.datalessFolders.append(child) } else { folders.append(child) }
                case S_IFREG:
                    if isDataless(full, info) {
                        check.datalessFiles.append(child)
                        check.datalessBytes += Int64(info.st_size)
                    }
                    // Korunan bir yerin kendisi (ör. çok adlı `.zsh_history`) yukarıda dışlandı.
                    if info.st_nlink > 1, !skipped.contains(full), links.protectedOriginal(ofPath: full, info: info) != nil {
                        check.personalLinks.append(child)
                    }
                case S_IFIFO, S_IFSOCK, S_IFCHR, S_IFBLK: check.specialFiles.append(child)
                default: continue
                }
            }
        }
        return check.sorted()
    }

    func sorted() -> SourceCheck {
        SourceCheck(protectedItems: protectedItems.sorted(), personalLinks: personalLinks.sorted(), specialFiles: specialFiles.sorted(),
                    datalessFiles: datalessFiles.sorted(), datalessFolders: datalessFolders.sorted(), datalessBytes: datalessBytes,
                    isTruncated: isTruncated)
    }

    /// Öğe bir FIFO, soket ya da aygıt dosyası mı (bağlantı izlenmez).
    public static func isSpecialFile(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        return [S_IFIFO, S_IFSOCK, S_IFCHR, S_IFBLK].contains(info.st_mode & S_IFMT)
    }

    /// transmission-create'in atladığı yollar: bir bileşeni "." ile başlayanlar (Transmission 4.1.4 `makemeta`; ölçüldü).
    public static func isHiddenFromCreator(_ relative: String) -> Bool {
        relative.split(separator: "/").contains { $0.hasPrefix(".") }
    }
}
