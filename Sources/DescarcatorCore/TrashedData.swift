// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// Kullanıcının Çöp Sepeti'ne taşıdığı torrent verisi (madde 448). Transmission verisini bulamayınca ("No data found!")
/// torrent hata verir; disk takılıysa ve en üstteki öğe bir Çöp Sepeti'ndeyse bu bir hata değildir: torrent durur, not
/// verinin Çöp Sepeti'nde olduğunu söyler. Hiçbir şey Çöp Sepeti'nden çıkarılmaz (Geri Koy madde 454'tür).
///
/// Çöp Sepeti klasörleri hiç listelenmez: macOS `~/.Trash`'in listelenmesini Tam Disk Erişimi olmadan reddeder ("Operation
/// not permitted"), adıyla `lstat` ise izinlidir (2026-11-05'te ölçüldü). Bu yüzden öğe adıyla (ve numaralı adlarıyla) ya
/// da bitişte kaydedilen inode'uyla (`fsgetpath`, madde 480–481) aranır ve torrentin dosyalarıyla (göreli yol ve boyut)
/// karşılaştırılır; başka kullanıcıların `.Trashes/<uid>` klasörlerine ve `.Trashes`'in kendisine hiç bakılmaz.
public enum TrashedData {
    /// Transmission'ın "veri yok" yerel hataları (4.1.4'te doğrulandı): torrent yalnızca başlatılınca "No data found! Ensure
    /// your drives are connected…", doğrulanınca "Paused torrent as no data was found! …". Yalnızca hata kısmı okunur
    /// (madde 87): adı tırnak içinde veren iletilerde son "': " ayracından sonrası; bu iki sabit ileti ad taşımaz ve
    /// iletinin başıdır.
    public static func isMissingData(transmissionMessage message: String?) -> Bool {
        guard let message else { return false }
        let part = message.range(of: "': ", options: .backwards).map { String(message[$0.upperBound...]) } ?? message
        let text = part.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return text.hasPrefix("no data found") || text.hasPrefix("paused torrent as no data was found")
    }

    /// Bu bağlama noktasındaki bir öğenin gidebileceği Çöp Sepeti klasörleri: başlangıç diskinde (ve ev klasörünün diskinde)
    /// `<ev>/.Trash`, öbür birimlerde `<bağlama noktası>/.Trashes/<uid>`. Yalnızca bu kullanıcınınkiler.
    /// - Parameters:
    ///   - mountPoint: Öğenin birimi (bağlama tablosundan; bilinmiyorsa "/").
    ///   - home: Kullanıcının ev klasörü (testlerde geçici bir klasör).
    public static func trashFolders(mountPoint: String, home: String, uid: uid_t) -> [String] {
        // Karşılaştırma çekirdeğin yazımıyla, dönen yollar çağıranın yazımıyla ("/var/…" de "/private/var/…" de kalır).
        let point = DiskVolumes.kernelPath(mountPoint)
        let homeKey = DiskVolumes.kernelPath(home)
        let startup = point == "/" || point == "/System/Volumes" || point.hasPrefix("/System/Volumes/")
        var folders: [String] = []
        if startup || homeKey == point || homeKey.hasPrefix(point + "/") { folders.append(trimmed(home) + "/.Trash") }
        if !startup { folders.append(trimmed(mountPoint) + "/.Trashes/\(uid)") }
        return folders
    }

    static func trimmed(_ path: String) -> String {
        var result = path
        while result.count > 1, result.hasSuffix("/") { result.removeLast() }
        return result
    }

    /// Torrentin istenen bir dosyası: klasörüne göre yolu (Transmission'ın `files[].name`, en üstteki öğenin adıyla başlar)
    /// ve boyutu.
    public struct File: Equatable, Sendable {
        public var path: String
        public var length: Int64

        public init(path: String, length: Int64) {
            self.path = path
            self.length = length
        }
    }

    /// Çöp Sepeti'nde bulunan öğe: yolu ve verinin yalnızca bir kısmı mı (madde 481: eksik ya da küçük dosyalar,
    /// `.part` dosyaları).
    public struct Match: Equatable, Sendable {
        public var path: String
        public var isPartial: Bool

        public init(path: String, isPartial: Bool) {
            self.path = path
            self.isPartial = isPartial
        }
    }

    /// Aynı adlı öğe varken denenen numaralı adların sınırı ("ad 2" … "ad 20"; madde 481). macOS 27'de
    /// `FileManager.trashItem` ve `NSWorkspace.recycle` çakışan öğeye zaman damgası ekler ("film.mkv 12-06-39-346.mkv",
    /// 2026-11-05'te bir disk görüntüsünde ölçüldü); o adlar listelemeden tahmin edilemez, kaydedilmiş inode'la bulunur.
    public static let renamedLimit = 20

    /// En üstteki öğe bir Çöp Sepeti'nde mi: `<Çöp Sepeti>/<ad>` (ya da numaralı adı, madde 481) var, istenen her dosya
    /// aynı göreli yolda aynı boyutta sıradan bir dosya (tek dosyalık torrentte öğenin kendisi), inode biliniyorsa en
    /// üstteki öğeninki de aynı (madde 480). Bütün veri yoksa bir kısmı aranır: küçük ya da eksik dosyalar, `.part`
    /// dosyaları (hiçbiri istenenden büyük değil, en az biri boş değil). Bağlantılar izlenmez; yolunda "..", boş ya da "."
    /// bileşeni olan ya da başka bir öğenin altındaki dosya eşleşmeyi bozar. Çöp Sepeti hiç listelenmez.
    /// - Parameters:
    ///   - inode: Öğenin bitişte kaydedilmiş inode'u (nil: bilinmiyor, yalnızca ad ve boyut).
    ///   - volumePath: Öğenin birimindeki bir yol (indirme klasörü): inode biliniyorsa öğe o birimde inode'uyla aranır
    ///     (`fsgetpath`; zaman damgalı adlar da) ve yalnızca bir Çöp Sepeti klasörünün hemen içindeyse kabul edilir.
    /// - Returns: Öğenin Çöp Sepeti'ndeki yolu (bütün veri bir kısmından önce gelir); yoksa nil.
    public static func locate(name: String, files: [File], inode: UInt64? = nil, volumePath: String? = nil,
                              in folders: [String]) -> Match? {
        guard isPlainName(name), !files.isEmpty,
              files.allSatisfy({ isRelative($0.path, under: name) && $0.length >= 0 }) else { return nil }
        let single = files.count == 1 && files[0].path == name
        var tops: [(path: String, partOnly: Bool)] = []
        if let inode, let volumePath, let found = trashedPath(ofInode: inode, onVolumeOf: volumePath, in: folders) {
            tops.append((found, false))
        }
        for folder in folders {
            tops += renamedNames(name).map { (folder + "/" + $0, false) }
            // Yarım tek dosya: Transmission'ın ".part" dosyası (madde 481).
            if single { tops += renamedNames(name + ".part").map { (folder + "/" + $0, true) } }
        }
        var partial: Match?
        for top in tops {
            switch evaluate(top.path, files: files, single: single, partOnly: top.partOnly, inode: inode) {
            case .whole: return Match(path: top.path, isPartial: false)
            case .partial: partial = partial ?? Match(path: top.path, isPartial: true)
            case .none: continue
            }
        }
        return partial
    }

    enum Evaluation { case whole, partial, none }

    /// `top` torrentin bütün verisi mi, bir kısmı mı (adı torrentinkinden farklı olabilir: "Album 2").
    static func evaluate(_ top: String, files: [File], single: Bool, partOnly: Bool, inode: UInt64?) -> Evaluation {
        var info = stat()
        guard lstat(top, &info) == 0 else { return .none }
        if let inode, UInt64(info.st_ino) != inode { return .none }
        let kind = info.st_mode & S_IFMT
        if single {
            guard kind == S_IFREG else { return .none }
            let size = Int64(info.st_size)
            if size == files[0].length, !partOnly { return .whole }
            return size > 0 && size <= files[0].length ? .partial : .none
        }
        guard kind == S_IFDIR else { return .none }
        var whole = true
        var evidence = false
        for file in files {
            // Torrentteki yol en üstteki öğenin adıyla başlar: o bileşen Çöp Sepeti'ndeki öğeyle değiştirilir.
            let path = top + file.path.drop { $0 != "/" }
            if let size = regularSize(path) {
                if size > file.length { return .none }
                if size < file.length { whole = false }
                evidence = evidence || size > 0
            } else if let size = regularSize(path + ".part") {
                if size > file.length { return .none }
                whole = false
                evidence = evidence || size > 0
            } else {
                whole = false
            }
        }
        return whole ? .whole : evidence ? .partial : .none
    }

    /// Adın kendisi ve Finder'ın numaralı adları: "ad 2" ve uzantılı adda "film 2.mkv" (ikisi de denenir; klasör adındaki
    /// nokta uzantı sayılmayabilir), `renamedLimit`'e kadar.
    static func renamedNames(_ name: String) -> [String] {
        let ext = (name as NSString).pathExtension
        let splits = !ext.isEmpty && !(name.hasPrefix(".") && !name.dropFirst().contains("."))
        let stem = (name as NSString).deletingPathExtension
        var names = [name]
        for number in 2...renamedLimit {
            names.append("\(name) \(number)")
            if splits { names.append("\(stem) \(number).\(ext)") }
        }
        return names.filter(isPlainName)
    }

    /// Kaydedilmiş inode'lu öğenin şimdiki yolu (`fsgetpath`, listelemeden), yalnızca bir Çöp Sepeti klasörünün hemen
    /// içindeyse, çağıranın yazımıyla. Kalıcı kimliği olmayan birimde (FAT: "Operation not supported", ölçüldü) nil.
    static func trashedPath(ofInode inode: UInt64, onVolumeOf volumePath: String, in folders: [String]) -> String? {
        var volume = statfs()
        var anchor = trimmed(volumePath)
        while statfs(anchor, &volume) != 0 {
            guard anchor != "/", !anchor.isEmpty else { return nil }
            anchor = (anchor as NSString).deletingLastPathComponent
        }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) + 1)
        guard fsgetpath(&buffer, buffer.count, &volume.f_fsid, inode) > 0 else { return nil }
        let found = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let name = (found as NSString).lastPathComponent
        var parent = stat()
        guard isPlainName(name), lstat((found as NSString).deletingLastPathComponent, &parent) == 0 else { return nil }
        // Yazımlar farklı olabilir ("/System/Volumes/Data/…", "/private/var/…"): klasörler kimlikleriyle karşılaştırılır.
        return folders.first { folder in
            var info = stat()
            return lstat(folder, &info) == 0 && info.st_dev == parent.st_dev && info.st_ino == parent.st_ino
        }.map { $0 + "/" + name }
    }

    static func regularSize(_ path: String) -> Int64? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return Int64(info.st_size)
    }

    /// Çöp Sepeti'nde bu adla duran öğe (Çöp Sepeti'nde Göster için; eşleşme durdurulurken yapıldı).
    public static func item(named name: String, in folders: [String]) -> String? {
        guard isPlainName(name) else { return nil }
        return folders.lazy.map { $0 + "/" + name }.first { path in
            var info = stat()
            return lstat(path, &info) == 0
        }
    }

    static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    static func isRelative(_ path: String, under name: String) -> Bool {
        guard !path.contains("\0") else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.first.map(String.init) == name else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
}
