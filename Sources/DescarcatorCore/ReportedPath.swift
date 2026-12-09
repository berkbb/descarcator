// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// Madde 520 (e): motorun bir aktarım için bildirdiği yol, uygulamanın o aktarım için seçtiği klasörün içinde mi.
/// Motorlar kum havuzunda çalışır, uygulama çalışmaz: ele geçirilmiş bir motor `~/Documents/tez.docx` ya da
/// `<klasör>/../../Library/…` bildirebilir ve uygulama o yolu Çöp Sepeti'ne taşır, açar ya da çıkarırdı.
///
/// - `isInside` dosya sistemine sormaz (her yenilemede binlerce satır için çalışır): yollar bileşenlerine ayrılır, boş
///   bileşenler ("a//b", sondaki "/") ve "." atılır. Klasörün önekinden sonra ".." olan yol hiçbir zaman içeride sayılmaz
///   (sözcük düzeyinde ".." çözülmez: `<klasör>/bağ/..` çekirdekte bağın hedefinin üstüdür). Önek dize değil bileşen
///   önekidir: `/a/Downloads2`, `/a/Downloads`'ın içinde değildir. Bileşenler Swift dizeleri olarak karşılaştırılır:
///   Unicode'un birleşik ve ayrık yazımları (NFC, NFD) eşittir (APFS ve HFS+ da öyle görür); büyük küçük harf ayrılır
///   (motor kendisine verilen klasörü aynen geri bildirir; başka yazım reddedilir, bu yalnızca yolu kullanılmaz kılar).
/// - Klasörün içine konmuş bir sembolik bağlantı (`<klasör>/x -> ~/Documents`) sözcük denetiminden geçer; bunu eylem anında
///   `staysInsideResolved` kapatır (üst klasör gerçek yoluna çözülür).
public enum ReportedPath {
    /// Mutlak yolun bileşenleri (boş bileşenler ve "." atılmış); mutlak değilse nil.
    static func components(_ path: String) -> [Substring]? {
        guard path.hasPrefix("/") else { return nil }
        return path.split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }
    }

    /// `path`, `folder`'ın içinde mi (klasörün kendisi değil; dosya sistemine sorulmaz).
    public static func isInside(_ path: String, folder: String) -> Bool {
        isInsideByBytes(path, folder: folder) || isInsideByComponents(path, folder: folder)
    }

    /// Hızlı yol (madde 530): olağan durumda yol, klasörün baytı baytına aynısıyla başlar ve temizdir (boş, "." ya da ".."
    /// bileşeni yok). Bu denetim her yenilemede her aria2 satırı ve açılışta her kayıt için çalışır; bileşenlere ayırmak
    /// 2.000 satırda eşlemeyi iki katına çıkarıyordu. Yalnızca "içeride" yanıtını verir: bayt eşitliği dize eşitliğini
    /// gerektirir, yani burada içeride olan `isInsideByComponents`'te de içeridedir; emin olunamayan her yol ona bırakılır.
    static func isInsideByBytes(_ path: String, folder: String) -> Bool {
        var path = path, folder = folder
        return path.withUTF8 { item in
            folder.withUTF8 { root in
                let slash = UInt8(ascii: "/"), dot = UInt8(ascii: ".")
                guard root.count > 1, item.count > root.count + 1, root[0] == slash, root[root.count - 1] != slash,
                      item[root.count] == slash, memcmp(item.baseAddress, root.baseAddress, root.count) == 0 else { return false }
                var start = 1
                for index in 1...item.count where index == item.count || item[index] == slash {
                    let length = index - start
                    if length == 0 || (length == 1 && item[start] == dot) || (length == 2 && item[start] == dot && item[start + 1] == dot) {
                        return false
                    }
                    start = index + 1
                }
                return true
            }
        }
    }

    /// Bileşenlerle karşılaştırma (yavaş yol; kuralın kendisi).
    static func isInsideByComponents(_ path: String, folder: String) -> Bool {
        guard let item = components(path), let root = components(folder), item.count > root.count,
              zip(item, root).allSatisfy({ $0 == $1 }) else { return false }
        return !item.dropFirst(root.count).contains("..")
    }

    /// Yol klasörlerden birinin içindeyse kendisi, değilse nil (motor yol bildirmemiş sayılır).
    public static func confined(_ url: URL?, to folders: [String]) -> URL? {
        guard let url, url.isFileURL else { return nil }
        let path = url.path
        return folders.contains { isInside(path, folder: $0) } ? url : nil
    }

    /// Eylem anında (Çöp Sepeti, açma, çıkarma): öğenin üst klasörü, sembolik bağlantıları çözülmüş gerçek yoluyla, klasörün
    /// gerçek yolunun kendisi ya da içinde mi. Klasörün kendisi bir bağlantıysa (bağlantı olan bir indirme klasörü) iki yan
    /// da çözüldüğünden çalışır. Öğenin kendisi çözülmez: bağlantı olan öğeyi `TransferItems.state` ve `DownloadTrash` zaten
    /// izlemez. Dosya sistemine sorar: yalnızca kullanıcının eyleminde ya da ana aktörün dışında çağrılır.
    public static func staysInsideResolved(_ item: URL, folder: URL) -> Bool {
        // Üst klasör dizeyle ayrılır: ".." çekirdeğe olduğu gibi gider (`realpath` onu bağların hedefine göre çözer).
        let path = item.path
        guard let slash = path.lastIndex(of: "/") else { return false }
        let name = path[path.index(after: slash)...]
        let parentPath = slash == path.startIndex ? "/" : String(path[..<slash])
        guard !name.isEmpty, name != ".", name != "..",
              let parent = realPath(parentPath), let root = realPath(folder.path),
              let parentParts = components(parent), let rootParts = components(root),
              parentParts.count >= rootParts.count else { return false }
        return zip(parentParts, rootParts).allSatisfy { $0 == $1 }
    }

    /// `realpath(3)`: yok ya da okunamıyorsa nil.
    static func realPath(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }
}
