// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// Kullanıcının Çöp Sepeti'ne taşıdığı torrent verisi (madde 448). Transmission verisini bulamayınca ("No data found!")
/// torrent hata verir; disk takılıysa ve en üstteki öğe bir Çöp Sepeti'ndeyse bu bir hata değildir: torrent durur, not
/// verinin Çöp Sepeti'nde olduğunu söyler. Hiçbir şey Çöp Sepeti'nden çıkarılmaz (Geri Koy madde 454'tür).
///
/// Çöp Sepeti klasörleri hiç listelenmez: macOS `~/.Trash`'in listelenmesini Tam Disk Erişimi olmadan reddeder ("Operation
/// not permitted"), adıyla `lstat` ise izinlidir (2026-11-05'te ölçüldü). Bu yüzden öğe yalnızca adıyla aranır ve
/// torrentin dosyalarıyla (göreli yol ve boyut) karşılaştırılır; başka kullanıcıların `.Trashes/<uid>` klasörlerine ve
/// `.Trashes`'in kendisine hiç bakılmaz.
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

    /// En üstteki öğe bir Çöp Sepeti'nde mi: `<Çöp Sepeti>/<ad>` var, istenen her dosya aynı göreli yolda aynı boyutta
    /// sıradan bir dosya (tek dosyalık torrentte öğenin kendisi), inode biliniyorsa en üstteki öğeninki de aynı. Bağlantılar
    /// izlenmez; yolunda "..", boş ya da "." bileşeni olan ya da başka bir öğenin altındaki dosya eşleşmeyi bozar.
    /// - Parameter inode: Öğenin kaydedilmiş inode'u (nil: bilinmiyor, yalnızca ad ve boyut).
    /// - Returns: Öğenin Çöp Sepeti'ndeki yolu; yoksa nil.
    public static func locate(name: String, files: [File], inode: UInt64? = nil, in folders: [String]) -> String? {
        guard isPlainName(name), !files.isEmpty,
              files.allSatisfy({ isRelative($0.path, under: name) && $0.length >= 0 }) else { return nil }
        let single = files.count == 1 && files[0].path == name
        for folder in folders {
            let top = folder + "/" + name
            var info = stat()
            guard lstat(top, &info) == 0 else { continue }
            if let inode, UInt64(info.st_ino) != inode { continue }
            let kind = info.st_mode & S_IFMT
            if single {
                guard kind == S_IFREG, Int64(info.st_size) == files[0].length else { continue }
                return top
            }
            guard kind == S_IFDIR, files.allSatisfy({ matches(folder + "/" + $0.path, length: $0.length) }) else { continue }
            return top
        }
        return nil
    }

    /// Çöp Sepeti'nde bu adla duran öğe (Çöp Sepeti'nde Göster için; eşleşme durdurulurken yapıldı).
    public static func item(named name: String, in folders: [String]) -> String? {
        guard isPlainName(name) else { return nil }
        return folders.lazy.map { $0 + "/" + name }.first { path in
            var info = stat()
            return lstat(path, &info) == 0
        }
    }

    static func matches(_ path: String, length: Int64) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && Int64(info.st_size) == length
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
