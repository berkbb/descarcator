// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// MARK: - FAT32 ve exFAT hedefleri (madde 82; Copiator'ın exFAT/FAT kurallarından)

/// İndirme klasörünün dosya sistemi. Bağlama tablosundaki türden okunur (`getfsstat` → `f_fstypename`; `MountTable`):
/// klasörün kendisine dokunulmaz, takılı olmayan bir diskte ya da yanıt vermeyen bir ağ biriminde beklenmez.
///
/// Ölçüldü (macOS 27.0.1, FSKit sürücüleri, 2026-10-31): FAT32'de 4 GiB − 1 bayttan büyük dosyaya yazmak hemen `EFBIG`
/// ("File too large") verir; exFAT'te sınır yoktur. İki sürücü de `" * : < > ? \ |` içeren ve sonu nokta ya da boşluk olan
/// adları kabul eder ve diske Unicode'un özel kullanım karakterleriyle yazar (`:` → U+F022, `?` → U+F025, `*` → U+F021):
/// Mac'te ad aynı görünür, Windows ve televizyon, fotoğraf makinesi gibi aygıtlar adı bozuk gösterir ya da dosyayı açamaz.
/// Yeniden ölçüldü (macOS 27.0.1, 2026-11-07, 40 MB FAT32 ve exFAT görüntüleri): iki sürücü aynı adları kabul eder ve
/// reddeder. Bu dokuz karakter, 0x01–0x1F ve 0x7F, sondaki nokta ve boşluk, `CON` ikisinde de yazılır ve yeniden bağlamadan
/// sonra aynı listelenir; ikisi de yalnızca UTF-16'da 255 birimden uzun adı (`ENAMETOOLONG`; 255 × "é" = 510 bayt yazılır)
/// ve büyük küçük harf ya da eşlemeyle aynı olan adı reddeder: U+F001–U+F029 ham karakterin diskteki hâlidir (`p` U+F022
/// `q.txt`, `p:q.txt` olarak listelenir; "trail" U+F028, "trail " varken `EEXIST`).
public enum DestinationFileSystem: String, Sendable, Equatable {
    /// FAT12/16/32 (`msdos`).
    case fat
    /// exFAT (`exfat`).
    case exfat
    /// Başka her şey (APFS, HFS+, ağ birimleri…).
    case other

    /// FAT32'nin en büyük dosyası: 4 GiB − 1 bayt.
    public static let fatMaxFileSize: Int64 = (1 << 32) - 1

    /// `f_fstypename` değerinden.
    public init(typeName: String) {
        switch typeName.lowercased() {
        case "msdos": self = .fat
        case "exfat": self = .exfat
        default: self = .other
        }
    }

    /// Klasörün bağlamasının dosya sistemi (en uzun bağlama noktası; tablo boşsa `.other`).
    public static func of(folder: String, mounts: [MountEntry]) -> DestinationFileSystem {
        DiskVolumes.mount(containing: folder, in: mounts).map { DestinationFileSystem(typeName: $0.type) } ?? .other
    }

    /// Bir dosyanın en büyük boyutu; sınır yoksa nil.
    public var maxFileSize: Int64? { self == .fat ? Self.fatMaxFileSize : nil }

    /// Boyutu bilinen bir dosya bu dosya sistemine sığmaz.
    public func exceedsFileSize(_ size: Int64?) -> Bool {
        guard let size, let maxFileSize else { return false }
        return size > maxFileSize
    }

    /// Adlarda Windows'un ve öbür aygıtların okuyamayacağı karakterlerden kaçınılır.
    public var restrictsNames: Bool { self != .other }
}

/// FAT ve exFAT disklerinde her aygıtın okuyabileceği tek bileşenlik ad: `" * / : < > ? \ |`, denetim karakterleri ve
/// macOS'in bunları diske yazdığı özel kullanım karakterleri (U+F001–U+F029) "_" olur; sondaki noktalar ve boşluklar
/// atılır (Windows onları siler, adı başka bir dosyanınkiyle aynı olabilir).
public enum PortableName {
    /// Windows'un ve öbür aygıtların ad olarak kabul etmediği karakterler (`/` yol ayırıcısıdır, ama tek bileşenlik bir adda
    /// da yer almaz). macOS'in FSKit FAT ve exFAT sürücüleri bunları reddetmez, özel kullanım karakterleriyle yazar.
    public static let invalidCharacters: Set<Character> = ["\"", "*", "/", ":", "<", ">", "?", "\\", "|"]
    /// Ham karakterlerin diskteki hâli (Services for Macintosh eşlemesi): 0x01–0x1F → U+F001–U+F01F, `" * : < > ? \ |`
    /// → U+F020–U+F027, sondaki boşluk ve nokta → U+F028 ve U+F029. Ölçüldü: böyle bir ad ham adla aynı öğedir (madde 82).
    public static let mappedRange: ClosedRange<UInt32> = 0xF001...0xF029

    public static func isPortable(_ name: String) -> Bool { sanitized(name) == name }

    /// Değiştirilmiş ad (değişmesi gerekmiyorsa aynısı).
    public static func sanitized(_ name: String) -> String {
        var result = String(name.map { character -> Character in
            if invalidCharacters.contains(character) { return "_" }
            if character.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || mappedRange.contains($0.value) }) {
                return "_"
            }
            return character
        })
        while let last = result.last, last == "." || last == " " { result.removeLast() }
        if result.isEmpty || result == "." || result == ".." { result = "_" }
        return result
    }

    /// Klasörde boş olan değiştirilmiş ad (Finder'daki gibi "ad 2.uzantı"); ad zaten uygunsa nil. Var olan hiçbir öğenin
    /// adı verilmez (anayasa 5); `excluding` aynı eklemede başka öğelere ayrılmış adlardır.
    public static func freeName(for name: String, in directory: URL, excluding: Set<String> = []) -> String? {
        let safe = sanitized(name)
        guard safe != name else { return nil }
        return UniqueName.available(for: safe, in: directory, excluding: excluding).lastPathComponent
    }
}

// MARK: - Var olan öğenin yerine geçmeyen yeniden adlandırma (2026-11-07)

extension PortableName {
    /// Aynı klasörde, hiçbir öğenin yerine geçmeden yeniden adlandırır: `renamex_np(RENAME_EXCL)`. Ölçüldü (macOS 27.0.1,
    /// 40 MB görüntüler, 2026-11-07): FSKit'in FAT32 sürücüsü bayrağı destekler, exFAT sürücüsü boş hedefte `ENOTSUP` verir
    /// (dolu hedefte `EEXIST`). O zaman ad önce `O_CREAT | O_EXCL` ile boş bir dosya olarak ayrılır ve `rename` yalnızca bu
    /// kendi boş dosyasının yerine geçer; taşıma olmazsa o boş dosya silinir. - Returns: Taşındı.
    public static func renameExclusively(_ source: URL, to target: URL) -> Bool {
        (try? ExclusiveRename.move(source, to: target)) != nil
    }
}

/// Var olan hiçbir öğenin yerine geçmeyen taşıma (aynı birimde). Önce `renamex_np(RENAME_EXCL)`; sürücü bayrağı
/// desteklemezse (`ENOTSUP`) ad önce ayrılır, sonra `rename` yalnızca bu ayrılmış boş öğenin yerine geçer. Ölçüldü (macOS
/// 27.0.1, FSKit exFAT, 40 MB görüntü, 2026-11-07): `RENAME_EXCL` dosyada da klasörde de boş hedefte `ENOTSUP`, dolu
/// hedefte `EEXIST` verir; `O_CREAT | O_EXCL` ve `mkdir` dolu adda `EEXIST` verir; `rename` dosyayı boş dosyanın, klasörü
/// boş klasörün yerine koyar, dolu klasöre `ENOTEMPTY`, dosyaya klasör `ENOTDIR`, klasöre dosya `EISDIR` ile reddedilir.
/// Dosya için ayrılan ad boş bir dosya, klasör için boş bir klasördür; taşıma olmazsa yalnızca hâlâ o boş öğeyse kaldırılır.
public enum ExclusiveRename {
    /// - Throws: `POSIXError` (`EEXIST`: ad dolu; `EXDEV`: başka birim).
    public static func move(_ source: URL, to target: URL) throws {
        if renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        guard code == ENOTSUP else { throw failure(code) }
        var info = stat()
        guard lstat(source.path, &info) == 0 else { throw failure(errno) }
        let isFolder = info.st_mode & S_IFMT == S_IFDIR
        var reserved = stat()
        if isFolder {
            guard mkdir(target.path, 0o700) == 0 else { throw failure(errno) }
        } else {
            let placeholder = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard placeholder >= 0 else { throw failure(errno) }
            fstat(placeholder, &reserved)
            close(placeholder)
        }
        if rename(source.path, target.path) == 0 { return }
        let renameError = errno
        if isFolder {
            rmdir(target.path)
        } else {
            // Ayrılan ad bu arada başka bir öğe olduysa ona dokunulmaz.
            var now = stat()
            if lstat(target.path, &now) == 0, now.st_mode & S_IFMT == S_IFREG, now.st_size == 0, now.st_ino == reserved.st_ino {
                unlink(target.path)
            }
        }
        throw failure(renameError)
    }

    static func failure(_ code: Int32) -> POSIXError { POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
}

// MARK: - Torrent klasörünün içindeki adlar (madde 200)

extension PortableName {
    /// Torrentteki bir yolun yeni son bileşeni (`torrent-rename-path`'in `path` ve `name` değerleri).
    public struct PathRename: Equatable, Sendable {
        /// Torrentteki şimdiki yol (üst öğeyle başlar).
        public let path: String
        /// Yeni ad (tek bileşen).
        public let name: String

        public init(path: String, name: String) {
            self.path = path
            self.name = name
        }
    }

    /// Üst öğenin altındaki her dosya ve klasör adının FAT ve exFAT'e uygun hâli (üst öğenin kendisi ayrıca adlandırılır).
    /// Uygun adlar olduğu gibi kalır ve önce ayrılır; değişen adlar aynı klasördeki hiçbir adla (büyük küçük harf ayrımsız)
    /// çakışmayan, Finder'daki gibi boş bir ad alır ("c_ 2.txt"). Sıra en derinden başlar: bir yeniden adlandırma sonrakilerin
    /// yolunu hiç değiştirmez (klasör, içindekilerden sonra adlandırılır).
    public static func innerRenames(of paths: [String]) -> [PathRename] {
        var children: [String: [String]] = [:]
        var order: [String] = []
        var seen: Set<String> = []
        for path in paths {
            let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard parts.count > 1 else { continue }
            for depth in 1..<parts.count {
                let parent = parts[..<depth].joined(separator: "/")
                guard seen.insert(parent + "/" + parts[depth]).inserted else { continue }
                if children[parent] == nil { order.append(parent) }
                children[parent, default: []].append(parts[depth])
            }
        }
        var renames: [PathRename] = []
        for parent in order {
            let names = children[parent] ?? []
            var taken = Set(names.filter(isPortable).map(UniqueName.caseFolded))
            for name in names where !isPortable(name) {
                let free = UniqueName.free(sanitized(name), taken: taken, ignoringCase: true)
                taken.insert(UniqueName.caseFolded(free))
                renames.append(PathRename(path: parent + "/" + name, name: free))
            }
        }
        func depth(_ rename: PathRename) -> Int { rename.path.split(separator: "/").count }
        return renames.enumerated()
            .sorted { depth($0.element) != depth($1.element) ? depth($0.element) > depth($1.element) : $0.offset < $1.offset }
            .map(\.element)
    }
}

// MARK: - Boyutu eklemeden sonra bilinen dosyalar (madde 202)

/// FAT32 diskine sığmayan seçili dosyalar: torrentin dosya listesi (magnet, izleme klasörü, doğrudan ekleme) ancak eklendikten
/// sonra bilinir. Denetim veri hazırlık klasöründen çıkmadan yapılır: sığmayan dosyalar seçimden çıkarılır; seçili hiçbir
/// dosya kalmazsa torrent başlamaz.
public struct TooLargeFilePlan: Equatable, Sendable {
    /// Seçimden çıkarılacak dosyaların sırası.
    public let unwanted: [Int]
    /// Sığan seçili dosya kalmadı: torrent durdurulur.
    public let stops: Bool

    /// - Parameters:
    ///   - lengths: Dosyaların boyutu (torrentteki sırayla).
    ///   - wanted: Seçili mi (eksikse seçili).
    ///   - limit: Bir dosyanın en büyük boyutu (`DestinationFileSystem.maxFileSize`).
    /// - Returns: nil: sınır yok ya da seçili dosyaların hepsi sığıyor.
    public static func make(lengths: [Int64], wanted: [Bool], limit: Int64?) -> TooLargeFilePlan? {
        guard let limit else { return nil }
        let chosen = lengths.indices.filter { $0 >= wanted.count || wanted[$0] }
        let unwanted = chosen.filter { lengths[$0] > limit }
        guard !unwanted.isEmpty else { return nil }
        return TooLargeFilePlan(unwanted: unwanted, stops: unwanted.count == chosen.count)
    }

    /// Seçimden çıkarıldıktan sonraki seçim.
    public func wanted(after wanted: [Bool], count: Int) -> [Bool] {
        let removed = Set(unwanted)
        return (0..<count).map { !removed.contains($0) && ($0 >= wanted.count || wanted[$0]) }
    }
}
