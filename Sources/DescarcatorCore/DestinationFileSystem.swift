// SPDX-License-Identifier: GPL-3.0-or-later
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
