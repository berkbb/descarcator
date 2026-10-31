// SPDX-License-Identifier: GPL-3.0-or-later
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
/// yerler işlem başına bir kez, yalnızca çok adlı bir dosya bulunduğunda ve en çok `scanLimit` öğe taranır.
public final class PersonalDataLinks: Sendable {
    /// Kişisel veri kuralları (gerçek yollar; motor profilindekilerle aynı).
    public let rules: [EngineSandbox.Rule]
    /// Korunan yerlerde taranacak en çok öğe (büyük bir `~/Library/Containers` işlemi bekletmesin). Liste kimlik bilgisi
    /// klasörleriyle başlar; onlar önce taranır.
    public static let scanLimit = 20_000
    private let identities = Mutex<[FileIdentity: String]?>(nil)

    public init(home: URL) {
        rules = EngineSandbox.personalData(home: home, mounts: EngineSandbox.localNFSMounts())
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
        if protectedItem(containing: EngineSandbox.resolved(URL(fileURLWithPath: path)).path) != nil { return nil }
        return protectedIdentities()[FileIdentity(info)]
    }

    /// Korunan yerlerdeki çok adlı dosyaların kimlikleri ve korunan yerleri; ilk gerektiğinde bir kez taranır.
    private func protectedIdentities() -> [FileIdentity: String] {
        identities.withLock { cached in
            if let cached { return cached }
            var found: [FileIdentity: String] = [:]
            var visited = 0
            func visit(_ path: String, root: String, depth: Int) {
                guard visited < Self.scanLimit, depth < 16 else { return }
                visited += 1
                var info = stat()
                guard lstat(path, &info) == 0 else { return }
                switch info.st_mode & S_IFMT {
                case S_IFREG where info.st_nlink > 1: found[FileIdentity(info)] = root
                case S_IFDIR:
                    for child in DirectoryEntries.names(atPath: path) ?? [] { visit(path + "/" + child, root: root, depth: depth + 1) }
                default: break
                }
            }
            var listings: [String: [String]] = [:]
            for rule in rules {
                switch rule {
                case .subpath(let path): visit(path, root: path, depth: 0)
                case .prefix(let path):
                    // Dosya ve onunla başlayan kardeşleri (".zsh_history.LOCK").
                    let parent = (path as NSString).deletingLastPathComponent
                    let name = (path as NSString).lastPathComponent
                    if listings[parent] == nil { listings[parent] = DirectoryEntries.names(atPath: parent) ?? [] }
                    for child in listings[parent] ?? [] where child.hasPrefix(name) { visit(parent + "/" + child, root: path, depth: 0) }
                case .literal(let path): visit(path, root: path, depth: 0)
                case .hiddenItems: break
                }
            }
            cached = found
            return found
        }
    }
}

/// Yüklenen ya da eşitlenen bir klasörün ve Create Torrent kaynağının denetimi (madde 90–92).
public struct SourceCheck: Equatable, Sendable {
    /// Klasörün içindeki kişisel veri klasörleri ve dosyaları (klasöre göre yollar; madde 91).
    public var protectedItems: [String] = []
    /// Kişisel veri dosyalarının ikinci adları (klasöre göre yollar; madde 90).
    public var personalLinks: [String] = []
    /// FIFO'lar, soketler ve aygıt dosyaları (klasöre göre yollar; madde 92).
    public var specialFiles: [String] = []
    /// Tarama sınıra ulaştı (geri kalanı denetlenmedi).
    public var isTruncated = false

    public init(protectedItems: [String] = [], personalLinks: [String] = [], specialFiles: [String] = [], isTruncated: Bool = false) {
        self.protectedItems = protectedItems
        self.personalLinks = personalLinks
        self.specialFiles = specialFiles
        self.isTruncated = isTruncated
    }

    /// Aktarılmayacak öğeler (sonuçta söylenir).
    public var leftOut: [String] { protectedItems + personalLinks }

    /// Taranacak en çok öğe (karantina taramasının sınırıyla aynı).
    public static let defaultLimit = 200_000

    /// rclone dışlama kuralları: köke bağlı ("/" ile başlayan), glob karakterleri kaçışlı. Klasörler içerikleriyle.
    public var excludeRules: [String] {
        var rules: [String] = []
        for (path, isFolder) in protectedItems.map({ ($0, true) }) + personalLinks.map({ ($0, false) }) {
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

    /// Klasörü tarar. Bağlantılar izlenmez; korunan klasörlerin içine inilmez.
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
                case S_IFDIR where !skipped.contains(full): folders.append(child)
                case S_IFREG where info.st_nlink > 1:
                    // Korunan bir yerin kendisi (ör. çok adlı `.zsh_history`) yukarıda dışlandı.
                    if !skipped.contains(full), links.protectedOriginal(ofPath: full, info: info) != nil {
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
