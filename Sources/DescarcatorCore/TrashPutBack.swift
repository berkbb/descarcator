// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

// MARK: - Çöp Sepeti'nden Geri Koy (madde 454)

/// Descarcator'ın Çöp Sepeti'ne taşıdığı bir öğe: geldiği yol, Çöp Sepeti'nde düştüğü yol
/// (`FileManager.trashItem(at:resultingItemURL:)`; aynı adlı öğe varsa macOS adını değiştirir) ve kalıcı kimlikli
/// birimlerde oradaki inode'u (o yolda başka bir diskin ya da sonradan konan aynı adlı bir öğe geri konmaz).
public struct TrashedItem: Codable, Equatable, Hashable, Sendable {
    public var original: String
    public var trashed: String
    public var inode: UInt64?

    public init(original: String, trashed: String, inode: UInt64? = nil) {
        self.original = original
        self.trashed = trashed
        self.inode = inode
    }

    /// Yalnızca mutlak ve boş olmayan yollar (elle bozulmuş bir geçmiş dosyası bir şeyi göreli yola taşıyamaz).
    public var isValid: Bool {
        original.hasPrefix("/") && trashed.hasPrefix("/") && original.count > 1 && trashed.count > 1
    }
}

/// Geri Koy: öğeler Çöp Sepeti'ndeki yerlerinden geldikleri yola taşınır. Hiçbir şeyin üzerine yazılmaz ve hiçbir şey
/// silinmez: ad alınmışsa öğe Finder'daki gibi boş bir adla ("ad 2", `UniqueName.available`; uygulamanın "ikisini de
/// tut" seçimi) konur, taşıma `RENAME_EXCL` ile yapılır. Özgün klasör yoksa (diski takılı değil ya da klasör silinmiş)
/// öğe Çöp Sepeti'nde kalır: klasör hiç oluşturulmaz (takılı olmayan bir diskin yolu başlangıç diskinde açılırdı).
public enum TrashPutBack {
    /// Motorların öğenin yanındaki yarım dosyaları (`DownloadTrash.candidates`): öğe yeni adla konunca onlar da o adı alır.
    static let siblingSuffixes = [".aria2", ".part", ".partial"]

    /// `suffix` bir yarım dosya soneki mi (rclone'un ".<8 onaltılık>.partial" biçimi dahil).
    static func isSiblingSuffix(_ suffix: some StringProtocol) -> Bool {
        siblingSuffixes.contains(String(suffix)) || DownloadTrash.isHashedPartialSuffix(suffix)
    }

    /// Konan bir öğe: istenen yol, konduğu yol (ad alınmışsa ikisi farklıdır) ve Çöp Sepeti'nde olduğu yol.
    public struct Placed: Equatable, Sendable {
        public var original: String
        public var placed: String
        public var trashed: String

        public init(original: String, placed: String, trashed: String) {
            self.original = original
            self.placed = placed
            self.trashed = trashed
        }

        public var isRenamed: Bool { original != placed }
    }

    public struct Outcome: Equatable, Sendable {
        /// Geri konanlar.
        public var placed: [Placed] = []
        /// Artık Çöp Sepeti'nde (o inode'la) olmayanlar: boşaltılmış, Finder'dan geri konmuş ya da diski takılı değil.
        public var missing: [TrashedItem] = []
        /// Çöp Sepeti'nde kalanlar: özgün klasör yok ya da taşıma başarısız.
        public var failed: [TrashedItem] = []

        public init() {}

        /// Konan ana öğeler (yarım dosyalar sayılmaz: bir indirme tek öğedir).
        public var mainItems: [Placed] {
            placed.filter { item in
                !placed.contains { other in
                    other.original != item.original && item.original.hasPrefix(other.original)
                        && isSiblingSuffix(item.original.dropFirst(other.original.count))
                }
            }
        }

        /// Madde 501: verilen öğelerin hepsi bu Geri Koy'da kendi yollarına (yeni ad almadan) kondu mu. Biri yeni adla
        /// konduysa, Çöp Sepeti'nde kaldıysa ya da artık orada değilse false: aktarım yeniden eklenmez, yalnızca veri döner.
        public func putBackInPlace(_ items: [TrashedItem]) -> Bool {
            guard !items.isEmpty else { return false }
            let byTrash = Dictionary(placed.map { ($0.trashed, $0) }, uniquingKeysWith: { first, _ in first })
            return items.allSatisfy { item in
                guard let done = byTrash[item.trashed] else { return false }
                return done.original == item.original && !done.isRenamed
            }
        }
    }

    /// Öğe hâlâ Çöp Sepeti'ndeki yerinde mi (adıyla `lstat`; inode kaydedildiyse aynı inode). Çöp Sepeti klasörü
    /// listelenmez: macOS bunu Tam Disk Erişimi olmadan reddeder, adıyla `lstat` izinlidir (madde 448).
    public static func isInTrash(_ item: TrashedItem) -> Bool {
        guard item.isValid else { return false }
        var info = stat()
        guard lstat(item.trashed, &info) == 0 else { return false }
        if let inode = item.inode, UInt64(info.st_ino) != inode { return false }
        return true
    }

    /// Geri konabilecek öğeler.
    public static func restorable(_ items: [TrashedItem]) -> [TrashedItem] { items.filter(isInTrash) }

    /// Çöp Sepeti'ne düşen öğenin inode'u, yalnızca kalıcı kimlikli birimlerde (FAT'ta inode dizin girdisinden türer;
    /// madde 480): öbürlerinde nil, eşleşme yalnızca yolladır.
    public static func inode(of path: String) -> UInt64? {
        var info = stat()
        guard lstat(path, &info) == 0,
              (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeSupportsPersistentIDsKey]))?.volumeSupportsPersistentIDs == true
        else { return nil }
        return UInt64(info.st_ino)
    }

    /// Öğeleri geri koyar (sırayla: ana öğe önce, yarım dosyaları onun adını izler).
    /// - Parameter move: Kaynağı hedefe taşır, hedef varsa hata verir (testler değiştirebilir).
    public static func putBack(_ items: [TrashedItem], move: (URL, URL) throws -> Void = moveExclusively) -> Outcome {
        var outcome = Outcome()
        var renamed: [String: String] = [:]
        for item in items {
            guard isInTrash(item) else {
                outcome.missing.append(item)
                continue
            }
            let original = URL(fileURLWithPath: item.original)
            let folder = original.deletingLastPathComponent()
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                outcome.failed.append(item)
                continue
            }
            var wanted = original
            if let main = renamed.first(where: { item.original.hasPrefix($0.key)
                && isSiblingSuffix(item.original.dropFirst($0.key.count)) }) {
                wanted = URL(fileURLWithPath: main.value + String(item.original.dropFirst(main.key.count)))
            }
            var placedAt: URL?
            // Ad denetimiyle taşıma arasında aynı ad alınırsa taşıma reddedilir; yeni bir boş adla yeniden denenir.
            for _ in 0..<3 {
                let target = exists(wanted) ? UniqueName.available(for: wanted.lastPathComponent, in: folder) : wanted
                do {
                    try move(URL(fileURLWithPath: item.trashed), target)
                    placedAt = target
                    break
                } catch let error as POSIXError where error.code == .EEXIST {
                    continue
                } catch {
                    break
                }
            }
            guard let placedAt else {
                outcome.failed.append(item)
                continue
            }
            if placedAt.path != item.original { renamed[item.original] = placedAt.path }
            outcome.placed.append(Placed(original: item.original, placed: placedAt.path, trashed: item.trashed))
        }
        return outcome
    }

    /// Ad kullanılıyor mu (kırık sembolik bağlantılar da; büyük küçük harf ayrımsız birimlerde birim karar verir).
    static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// Üzerine yazmayan taşıma: `ExclusiveRename.move` (`renamex_np(RENAME_EXCL)`; exFAT bayrağı desteklemez, orada ad
    /// önce boş bir dosya ya da klasörle ayrılır, 2026-11-07); hedef varsa `EEXIST`. Başka birime (olmaması gerekir: her
    /// birimin kendi Çöp Sepeti vardır) FileManager taşır, o da var olan hedefi reddeder.
    public static func moveExclusively(_ source: URL, _ target: URL) throws {
        do {
            try ExclusiveRename.move(source, to: target)
        } catch let error as POSIXError where error.code == .EXDEV {
            try FileManager.default.moveItem(at: source, to: target)
        }
    }
}
