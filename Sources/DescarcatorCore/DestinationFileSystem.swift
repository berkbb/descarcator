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

/// FAT ve exFAT disklerinde her aygıtın okuyabileceği tek bileşenlik ad: `" * / : < > ? \ |` ve denetim karakterleri
/// "_" olur; sondaki noktalar ve boşluklar atılır (Windows onları siler, adı başka bir dosyanınkiyle aynı olabilir).
public enum PortableName {
    /// FAT ve exFAT'in kabul etmediği karakterler (`/` yol ayırıcısıdır, ama tek bileşenlik bir adda da yer almaz).
    public static let invalidCharacters: Set<Character> = ["\"", "*", "/", ":", "<", ">", "?", "\\", "|"]

    public static func isPortable(_ name: String) -> Bool { sanitized(name) == name }

    /// Değiştirilmiş ad (değişmesi gerekmiyorsa aynısı).
    public static func sanitized(_ name: String) -> String {
        var result = String(name.map { character -> Character in
            if invalidCharacters.contains(character) { return "_" }
            if character.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return "_" }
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
