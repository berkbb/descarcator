// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// Finder'da bağlanan birimin (`rclone nfsmount`) seçenekleri (madde 44).
public struct MountOptions: Equatable, Sendable {
    /// Yalnızca okunur: rclone yazmayı reddeder (`--read-only`), Finder birimi kilitli gösterir (`-o rdonly`).
    public var readOnly: Bool
    /// VFS önbelleği. Henüz yüklenmemiş değişiklikler de buradadır: `~/Library/Caches` altına konmaz (sistem orayı
    /// boşaltabilir).
    public var cacheDirectory: URL
    /// Bu kadar gündür açılmayan dosyalar önbellekten çıkarılır (`--vfs-cache-max-age`; Mountain Duck'taki gibi).
    public var cacheMaxAgeDays: Int
    /// Önbelleğin en büyük boyutu (GiB); 0 sınırsız (`--vfs-cache-max-size`).
    public var cacheMaxSizeGB: Int
    /// Finder'da (kenar çubuğu, masaüstü) görünür. Testler kapatır (`-o nobrowse`): Finder test birimlerine dokunmaz.
    public var browsable: Bool
    /// Kapatılan dosyanın yüklenmeden önce beklediği süre (sn). nil: `defaultWriteBackSeconds`. Testler bekleyen bir
    /// yüklemeyi tutmak için uzatır.
    public var writeBackSeconds: Int?
    /// Adı "." ile başlayan her dosya yüklenmez (`.htaccess` de); kapalıyken yalnızca `VolumeUploadFilter`'ın her zaman
    /// engellediği adlar.
    public var blockAllDotNames: Bool
    /// `--vfs-write-back` (sn; rclone'un varsayılanı 5 sn): yüklenmeyecek adların (`VolumeUploadFilter`) yüklemesi
    /// başlamadan alıkonması için pay bırakır.
    public static let defaultWriteBackSeconds = 10
    /// Yükleme kuyruğundaki bekleme süreleri bu gecikmeye göre yorumlanır (`VFSQueueItem.failedAttempts`).
    public var effectiveWriteBackSeconds: Int { max(0, writeBackSeconds ?? Self.defaultWriteBackSeconds) }

    public init(readOnly: Bool = false, cacheDirectory: URL, cacheMaxAgeDays: Int = 30, cacheMaxSizeGB: Int = 10,
                browsable: Bool = true, writeBackSeconds: Int? = nil, blockAllDotNames: Bool = false) {
        self.readOnly = readOnly
        self.cacheDirectory = cacheDirectory
        self.cacheMaxAgeDays = cacheMaxAgeDays
        self.cacheMaxSizeGB = cacheMaxSizeGB
        self.browsable = browsable
        self.writeBackSeconds = writeBackSeconds
        self.blockAllDotNames = blockAllDotNames
    }

    public static let cacheMaxAgeRange = 1...365
    public static let cacheMaxSizeRange = 0...10_000
}

/// `rclone nfsmount` komut satırı. rclone v1.75.2'de denendi (2026-10-25):
/// - NFS sunucusunda kimlik doğrulama yoktur; yalnızca 127.0.0.1'de dinler (`--addr 127.0.0.1:0`, kapıyı rclone seçer).
/// - `-o locallocks`: macOS'in NFS istemcisi kilitleri sunucudan (NLM) ister, rclone'un sunucusunda NLM yoktur. Bu seçenek
///   olmadan genişletilmiş öznitelik yazmak (AppleDouble `._` dosyası kilit ister) "Operation not permitted" ile biter ve
///   karantina ya da başka öznitelikleri olan bir dosyayı Finder'la ya da `cp` ile kopyalamak boş bir dosya bırakır.
/// - `--noappledouble`, `--noapplexattr` ve `--volname` yalnızca FUSE bağlamalarında işler: nfsmount'ta `._` ve
///   `.DS_Store` dosyaları yine yazılır (`--exclude` de yazmayı durdurmaz), birimin Finder'daki adı bağlama klasörünün
///   adıdır. Bu yüzden verilmez; klasör bağlantının adını taşır, yüklenmeyecek adları `RcloneMount` kuyrukta alıkoyar.
/// - Unicode normalleştirme ve büyük/küçük harf için rclone'un macOS varsayılanları kalır (`--vfs-case-insensitive`).
/// - `-o soft` ve `-o deadtimeout` verilmez: yavaş ama çalışan bir sunucuda (25 kB/sn ile denendi) çekirdek canlı
///   bağlamayı 45 sn sonra ayırdı ve okuma "Device not configured" ile bitti. Ölü bağlamaları uygulama kendisi ayırır
///   (`MountRecovery`).
/// - Hata ayıklama günlüğü (`DEBUG`) kullanılmaz: rclone denetim parolasını ortam değişkeninden okurken günlüğe yazar.
public enum RcloneMountCommand {
    public static func arguments(remote: String, mountPoint: URL, configFile: URL, passwordCommand: String?, rcPort: UInt16,
                                 options: MountOptions) -> [String] {
        var arguments = [
            "nfsmount", remote, mountPoint.path,
            "--config", configFile.path,
            "--addr", "127.0.0.1:0",
            // Bağlamanın kendi denetim kanalı (bekleyen yüklemeler: `vfs/queue`); kullanıcı ve parola ortam değişkeninde.
            "--rc", "--rc-addr", "127.0.0.1:\(rcPort)",
            "--cache-dir", options.cacheDirectory.path,
            "--vfs-cache-mode", "full",
            "--vfs-cache-max-age", "\(min(max(options.cacheMaxAgeDays, MountOptions.cacheMaxAgeRange.lowerBound), MountOptions.cacheMaxAgeRange.upperBound) * 24)h",
            "-o", "locallocks",
            "--log-level", "NOTICE",
        ]
        if options.cacheMaxSizeGB > 0 {
            arguments += ["--vfs-cache-max-size", "\(min(options.cacheMaxSizeGB, MountOptions.cacheMaxSizeRange.upperBound))G"]
        }
        arguments += ["--vfs-write-back", "\(options.effectiveWriteBackSeconds)s"]
        if options.readOnly { arguments += ["--read-only", "-o", "rdonly"] }
        if !options.browsable { arguments += ["-o", "nobrowse"] }
        if let passwordCommand { arguments += ["--password-command", passwordCommand] }
        return arguments
    }
}

/// Bağlı bir dosya sistemi (`getfsstat`).
public struct MountEntry: Equatable, Sendable {
    /// Bağlama noktası (çekirdeğin yazdığı gerçek yol, ör. "/private/var/…").
    public let path: String
    /// Kaynak ("localhost:/" rclone'un NFS sunucusu).
    public let source: String
    public let type: String
    public let owner: uid_t
    /// Yerel dosya sistemi (`MNT_LOCAL`; ağ birimlerinde false). Yalnızca yerel birimlerin UUID'si ve boş alanı okunur.
    public let isLocal: Bool

    public init(path: String, source: String, type: String, owner: uid_t, isLocal: Bool? = nil) {
        self.path = path
        self.source = source
        self.type = type
        self.owner = owner
        self.isLocal = isLocal ?? !["nfs", "smbfs", "afpfs", "webdav", "cifs", "ftp"].contains(type)
    }

    /// rclone'un yerel NFS sunucusundan bağlanmış.
    public var isLocalNFS: Bool {
        type == "nfs" && ["localhost:", "127.0.0.1:"].contains { source.hasPrefix($0) }
    }
}

/// Bağlama tablosu. `getfsstat(MNT_NOWAIT)` sunucuya sormaz: yanıt vermeyen (ölü) bir NFS bağlamasında da beklemez.
/// Bağlama noktalarının kendisine (`stat`, `FileManager`) ölü bir bağlamada dokunmak süreci askıda bırakır; bu yüzden
/// bağlamalar yalnızca buradan denetlenir.
public enum MountTable {
    public static func entries() -> [MountEntry] {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }
        // Arada yeni bir bağlama eklenebilir: biraz fazla yer ayrılır.
        let capacity = Int(count) + 8
        let buffer = UnsafeMutableBufferPointer<statfs>.allocate(capacity: capacity)
        defer { buffer.deallocate() }
        let filled = getfsstat(buffer.baseAddress, Int32(MemoryLayout<statfs>.stride * capacity), MNT_NOWAIT)
        guard filled > 0 else { return [] }
        return buffer.prefix(Int(filled)).map(entry(from:))
    }

    /// Bir `statfs` kaydı. Ad alanları sabit uzunluktadır ve sonlarında NUL olmayabilir; bulanıklık testi (madde 135) rastgele
    /// baytlarla dolu kayıtlarla dener.
    static func entry(from record: statfs) -> MountEntry {
        var item = record
        return MountEntry(path: string(&item.f_mntonname), source: string(&item.f_mntfromname), type: string(&item.f_fstypename),
                          owner: item.f_owner, isLocal: item.f_flags & UInt32(MNT_LOCAL) != 0)
    }

    static func string<T>(_ field: inout T) -> String {
        withUnsafeBytes(of: &field) { raw in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    /// Bu yoldaki bağlama (yoksa nil).
    public static func entry(at path: String, in entries: [MountEntry] = MountTable.entries()) -> MountEntry? {
        let key = MountPaths.key(path)
        return entries.first { MountPaths.key($0.path) == key }
    }

    /// Descarcator'ın bağlamaları: rclone'un yerel NFS sunucusundan, bu kullanıcının, verilen köklerin içinde ya da
    /// verilen yollarda. Başka hiçbir bağlamaya dokunulmaz.
    public static func ours(in entries: [MountEntry], roots: [String], points: [String], uid: uid_t = getuid()) -> [MountEntry] {
        let rootKeys = roots.map { MountPaths.key($0) }.filter { $0.count > 1 }
        let pointKeys = Set(points.map { MountPaths.key($0) })
        return entries.filter { entry in
            guard entry.isLocalNFS, entry.owner == uid else { return false }
            let key = MountPaths.key(entry.path)
            return pointKeys.contains(key) || rootKeys.contains { key.hasPrefix($0 + "/") }
        }
    }
}

/// Bağlama yolları: karşılaştırmada Unicode biçimi ve sondaki "/" fark etmez. Bağlama noktasının kendisi hiçbir zaman
/// çözülmez (`realpath` ölü bir bağlamada askıda kalırdı); yalnızca üst klasörü çözülür.
public enum MountPaths {
    public static func key(_ path: String) -> String {
        var trimmed = path
        while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
        return trimmed.decomposedStringWithCanonicalMapping
    }

    /// Çekirdeğin bağlama tablosunda göreceği yol: üst klasör gerçek yoluna çözülür (ör. /var → /private/var), son bileşen
    /// olduğu gibi kalır.
    public static func canonical(_ url: URL) -> String {
        let parent = url.deletingLastPathComponent().path
        let name = url.lastPathComponent
        guard let resolved = realpath(parent, nil) else { return url.standardizedFileURL.path }
        defer { free(resolved) }
        let base = String(cString: resolved)
        return (base == "/" ? "" : base) + "/" + name
    }

    /// Kök klasörün gerçek yolu (kök bir bağlama değildir; içindeki bağlamalar çözülmez).
    public static func canonicalRoot(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

/// Bağlamayı kaldırma sonucu.
public enum UnmountResult: Equatable, Sendable {
    case unmounted
    /// Birimde açık dosyalar var (`umount`: "Resource busy").
    case busy
    case failed(String)
}

/// Bağlamaları kaldırır. Her adım süre sınırlıdır ve ayrı bir süreçte (`umount`, `diskutil`) çalışır: ölü bir NFS
/// bağlamasında askıda kalan o süreçtir, uygulama değil.
public enum MountRecovery {
    static let umountTool = URL(fileURLWithPath: "/sbin/umount")
    static let diskutilTool = URL(fileURLWithPath: "/usr/sbin/diskutil")

    /// Düzgün kaldırma (`umount`); kullanımdaki birimde `.busy`.
    public static func unmount(_ path: String, timeout: TimeInterval = 20) async -> UnmountResult {
        guard MountTable.entry(at: path) != nil else { return .unmounted }
        do {
            let output = try await OneShot.run(umountTool, arguments: [path], timeout: timeout)
            if await waitUntilGone(path, timeout: 3) { return .unmounted }
            let text = output.text.lowercased()
            if text.contains("busy") { return .busy }
            return .failed(OneShot.lastLines(output.text))
        } catch {
            return await waitUntilGone(path, timeout: 1) ? .unmounted : .failed("umount")
        }
    }

    /// Zorla kaldırır: önce `umount -f`, olmazsa `diskutil unmount force`. Açık dosyası olan uygulamalar kaydedilmemiş
    /// değişikliklerini yazamaz; yalnızca kullanıcı isteyince, çıkarken ve ölü bağlamalarda kullanılır.
    /// - Returns: Bağlama kalktı mı.
    @discardableResult
    public static func forceUnmount(_ path: String, timeout: TimeInterval = 15) async -> Bool {
        if MountTable.entry(at: path) == nil { return true }
        _ = try? await OneShot.run(umountTool, arguments: ["-f", path], timeout: timeout)
        if await waitUntilGone(path, timeout: 3) { return true }
        _ = try? await OneShot.run(diskutilTool, arguments: ["unmount", "force", path], timeout: timeout)
        return await waitUntilGone(path, timeout: 3)
    }

    /// Descarcator'ın ölü bağlamalarını zorla kaldırır (açılışta ya da bir bağlama süreci beklenmedik biçimde bitince).
    /// - Parameters:
    ///   - roots: Bağlama klasörleri (ör. `Volumes.noindex`); içlerindeki rclone NFS bağlamaları.
    ///   - points: Kaydedilmiş bağlama noktaları (klasör sonradan değiştiyse).
    ///   - keeping: Çalışan, canlı bağlamalar (dokunulmaz).
    /// - Returns: Kaldırılan ve kaldırılamayan bağlamaların yolları.
    public static func recoverStale(roots: [URL], points: [String], keeping: Set<String> = []) async
        -> (recovered: [String], failed: [String]) {
        let live = Set(keeping.map { MountPaths.key($0) })
        let stale = MountTable.ours(in: MountTable.entries(), roots: roots.map { MountPaths.canonicalRoot($0) }, points: points)
            .filter { !live.contains(MountPaths.key($0.path)) }
        var recovered: [String] = []
        var failed: [String] = []
        for entry in stale {
            if await forceUnmount(entry.path) { recovered.append(entry.path) } else { failed.append(entry.path) }
        }
        return (recovered, failed)
    }

    /// Bağlama tablodan kalkana kadar bekler (en çok `timeout` saniye).
    public static func waitUntilGone(_ path: String, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while MountTable.entry(at: path) != nil {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    /// Boş bağlama klasörünü siler (`rmdir`: içinde bir şey varsa silinmez; kullanıcı verisine dokunulmaz). Klasör hâlâ
    /// bağlıysa hiç denenmez.
    public static func removeEmptyMountPoint(_ url: URL) {
        guard MountTable.entry(at: MountPaths.canonical(url)) == nil else { return }
        _ = rmdir(url.path)
    }
}

/// Önbellekten yüklenmeyi bekleyen bir dosya (`vfs/queue`).
///
/// rclone v1.75.2'nin yazma kuyruğu (`vfs/vfscache/writeback`) kaynağından ve denemelerden (2026-10-25):
/// - `tries` her denemenin **başında** artar: ilk yüklemesi süren dosyada 1'dir; iptal edilen denemeler de sayılır
///   (yükleme sürerken dosya yeniden kaydedilir ya da adı değişirse rclone yüklemeyi "upload canceled" ile keser ve
///   yeniden sıraya koyar; TextEdit gibi uygulamaların güvenli kaydı bunu yapar). `tries > 0` bu yüzden hata değildir.
/// - `delay` yazma gecikmesiyle başlar, her başarısız denemede ikiye katlanır (en çok 5 dk), iptalde yazma gecikmesine
///   döner. Art arda başarısız deneme sayısı yalnızca buradan çıkarılabilir.
/// - rclone yeniden denemeyi hiç bırakmaz; ağdaki kısa bir aksaklık bir sonraki denemede geçer.
public struct VFSQueueItem: Equatable, Sendable {
    /// Bağlamanın kökünden göreli yol.
    public let name: String
    public let id: Int
    public let size: Int64
    /// Yüklenmeye uygun olana kadar kalan süre (sn; eksi olabilir).
    public let expiry: Double
    /// Başlatılan yükleme denemeleri (süren ve iptal edilenler dahil).
    public let tries: Int
    public let uploading: Bool
    /// Bir sonraki denemeden önceki bekleme (sn).
    public let delay: Double

    public init(name: String, id: Int, size: Int64, expiry: Double, tries: Int, uploading: Bool, delay: Double = 0) {
        self.name = name
        self.id = id
        self.size = size
        self.expiry = expiry
        self.tries = tries
        self.uploading = uploading
        self.delay = delay
    }

    /// rclone'un iki deneme arasındaki en uzun beklemesi (`maxUploadDelay`).
    public static let maxRetryDelay: Double = 300
    /// Bu kadar art arda başarısız denemeden sonra hata kalıcı sayılır ve kullanıcıya söylenir (yazma gecikmesi
    /// 5 sn iken yaklaşık 35 sn sonra). Tek bir başarısız deneme çoğu zaman geçicidir (ağ, 429, kısa kesinti).
    public static let reportedFailureAttempts = 3

    /// Son denemelerden kaçı art arda başarısız oldu. Süren deneme ve iptal edilen denemeler sayılmaz; `delay` deneme
    /// bitene kadar değişmediği için süren bir yeniden deneme önceki başarısızlıkları korur (bildirim yinelenmez).
    /// - Parameter writeBack: Bağlamanın yazma gecikmesi (sn); `delay` buna göre yorumlanır.
    public func failedAttempts(writeBack: Double) -> Int {
        guard tries > 0, writeBack > 0 else { return 0 }
        let tolerance = 0.5
        // Yeni ya da iptal edilmiş: bekleme yazma gecikmesinde.
        if abs(delay - writeBack) < tolerance { return 0 }
        var failures = 0
        var expected = writeBack
        while failures < tries {
            failures += 1
            expected = min(expected * 2, Self.maxRetryDelay)
            // Sınıra ulaşan bekleme en az bu kadar başarısız deneme demektir.
            if delay <= expected + tolerance || expected >= Self.maxRetryDelay { break }
        }
        return delay > writeBack || delay >= Self.maxRetryDelay - tolerance ? failures : 0
    }

    /// Yükleme art arda başarısız oluyor: kullanıcıya söylenir (bildirim, kenar çubuğu, çıkış penceresi).
    public func isFailing(writeBack: Double) -> Bool {
        failedAttempts(writeBack: writeBack) >= Self.reportedFailureAttempts
    }
}

/// Bağlama sürecinin çıktısından dosyaya özgü yükleme hatası. rclone her başarısız denemeyi ERROR düzeyinde yazar
/// (`NOTICE` günlüğünde de görünür); hata metni birkaç satıra yayılabilir (FTP: "1 error occurred:" ve "* 450 …").
/// `core/stats`'ın `lastError`'ı kullanılmaz: bütün aktarımlar için tektir ve kalıcıdır (iptal edilen bir yüklemenin
/// "context canceled"ı, yükleme sonra başarılı olsa da orada kalır).
public enum MountUploadLog {
    /// `name` için son "failed to upload" satırındaki hata (yoksa nil).
    public static func lastError(for name: String, in output: String) -> String? {
        let marker = " : \(name): vfs cache: failed to upload try #"
        let lines = output.components(separatedBy: "\n")
        var result: String?
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            guard let markerRange = line.range(of: marker) else { continue }
            var text = String(line[markerRange.upperBound...])
            // "#3, will retry in 20s: <hata>"
            if let retry = text.range(of: ", will retry in "), let colon = text.range(of: ": ", range: retry.upperBound..<text.endIndex) {
                text = String(text[colon.upperBound...])
            }
            // Sonraki satırlar yeni bir günlük kaydı başlayana kadar aynı hatanın parçasıdır.
            while index < lines.count, !isLogRecord(lines[index]) {
                let continuation = lines[index].trimmingCharacters(in: .whitespaces)
                if !continuation.isEmpty { text += " " + continuation }
                index += 1
            }
            let prefix = "vfs cache: failed to transfer file from cache to remote: "
            if text.hasPrefix(prefix) { text.removeFirst(prefix.count) }
            text = text.trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { result = text }
        }
        return result
    }

    /// "2026/10/25 14:16:16 ERROR : …" ile başlayan satır yeni bir kayıttır.
    static func isLogRecord(_ line: String) -> Bool {
        let bytes = Array(line.utf8.prefix(11))
        guard bytes.count == 11, bytes[4] == UInt8(ascii: "/"), bytes[7] == UInt8(ascii: "/"), bytes[10] == UInt8(ascii: " ") else { return false }
        return bytes[0..<4].allSatisfy { (48...57).contains($0) }
    }
}

/// Finder birimlerinden sunucuya hiç yüklenmeyen adlar: tek kaynak (kullanıcının kararı, 2026-10-25).
///
/// nfsmount'ta macOS bunları yazmaktan vazgeçirilemez (`--noappledouble`, `--noapplexattr`, `--exclude` yalnızca FUSE'ta
/// ya da hiç işlemez; `-o noappledouble` bağlamaya geçmez). Bu yüzden `RcloneMount` onları yükleme kuyruğunda alıkoyar:
/// yalnızca bu Mac'in yazdığı ve henüz kuyrukta bekleyen öğeler. Hiçbir şey silinmez: dosya bu Mac'teki önbellekte (ve
/// birimde) kalır, sunucuda zaten bulunan kopya değişmez.
public enum VolumeUploadFilter {
    /// macOS'in birimlere kendisi için yazdığı üst veri (büyük/küçük harf fark etmez).
    public static let macOSMetadataNames: Set<String> = [
        ".DS_Store", ".Spotlight-V100", ".Trashes", ".fseventsd", ".TemporaryItems", ".apdisk", ".VolumeIcon.icns",
        ".DocumentRevisions-V100", ".com.apple.timemachine.donotpresent",
    ]
    private static let lowercasedMetadataNames = Set(macOSMetadataNames.map { $0.lowercased() })
    /// AppleDouble dosyalarının ön eki ("._ad"): macOS'in genişletilmiş öznitelikleri ayrı tutmak için yazdığı dosyalar.
    /// Aktarım süzgecinin varsayılanları da bunu kullanır (`TransferExclusions`, madde 40).
    public static let appleDoublePrefix = "._"

    /// Tek bir ad (klasör ya da dosya) engellenir mi: her "._" adı (AppleDouble), macOS üst verisi, "$" ya da "~$" ile
    /// başlayan kilit ve gölge kopyalar (Office'in "~$Belge.docx" sahip dosyası, Windows'un "$RECYCLE.BIN"'i);
    /// `allDotNames` açıksa "." ile başlayan her ad.
    public static func blocksName(_ name: String, allDotNames: Bool) -> Bool {
        if name.hasPrefix(appleDoublePrefix) || name.hasPrefix("$") || name.hasPrefix("~$") { return true }
        if allDotNames, name.hasPrefix(".") { return true }
        return lowercasedMetadataNames.contains(name.lowercased())
    }

    /// Bağlamanın kökünden göreli yol engellenir mi: herhangi bir derinlikteki engelli ad (ör. ".Trashes" klasörünün
    /// içindeki her şey).
    public static func blocks(_ path: String, allDotNames: Bool) -> Bool {
        path.split(separator: "/").contains { blocksName(String($0), allDotNames: allDotNames) }
    }

    /// Alıkonan öğenin kuyruktaki süresi (sn, yaklaşık 10 yıl; rclone uzun ertelemeyi böyle önerir).
    public static let holdSeconds: Double = 315_360_000
    /// Bundan uzun kalan süre Descarcator'ın alıkoymasıdır (yazma gecikmesi hiçbir zaman bu kadar olmaz).
    public static let heldThreshold: Double = 30 * 86_400
}

/// Bağlamanın denetim kanalındaki VFS çağrıları.
extension RcloneClient {
    /// Yüklenmeyecek adları (`VolumeUploadFilter`) alıkoyar ve yüklenecekleri döndürür. Engelli bir öğenin süresi
    /// `holdSeconds`'a uzatılır (rclone onu her yeniden yazılışta yazma gecikmesine geri alır; her yoklamada yeniden
    /// uzatılır). Alıkonmuşken adı izinli bir ada dönen öğe (TextEdit'in geçici kaydı yerine taşınınca) ya da ayar
    /// kapanınca serbest kalan öğe yazma gecikmesiyle yüklenir. Yüklenmekte olan öğeye dokunulmaz (rclone yüklemeyi
    /// sürdürür).
    public func holdBlockedUploads(_ queue: [VFSQueueItem], allDotNames: Bool, writeBack: Double) async -> [VFSQueueItem] {
        var uploads: [VFSQueueItem] = []
        for item in queue {
            let blocked = VolumeUploadFilter.blocks(item.name, allDotNames: allDotNames)
            if !blocked { uploads.append(item) }
            guard !item.uploading else { continue }
            let held = item.expiry > VolumeUploadFilter.heldThreshold
            if blocked, !held {
                _ = try? await setExpiry(item, VolumeUploadFilter.holdSeconds)
            } else if !blocked, held {
                _ = try? await setExpiry(item, max(0, writeBack))
            }
        }
        return uploads
    }

    private func setExpiry(_ item: VFSQueueItem, _ seconds: Double) async throws {
        _ = try await call("vfs/queue-set-expiry", ["id": .number(Double(item.id)), "expiry": .number(seconds)], timeout: 5)
    }

    /// Yüklenmeyi bekleyen dosyalar (`vfs/queue`; tek VFS olduğundan `fs` verilmez).
    public func vfsQueue() async throws -> [VFSQueueItem] {
        let result = try await call("vfs/queue", timeout: 5)
        return Self.queueItems(result)
    }

    static func queueItems(_ result: JSONValue) -> [VFSQueueItem] {
        (result["queue"]?.array ?? []).compactMap { item in
            guard let name = item["name"]?.string, let id = item["id"]?.int else { return nil }
            return VFSQueueItem(name: name, id: id, size: item["size"]?.int64 ?? 0, expiry: item["expiry"]?.double ?? 0,
                                tries: item["tries"]?.int ?? 0, uploading: item["uploading"]?.bool ?? false,
                                delay: item["delay"]?.double ?? 0)
        }
    }

    /// Bekleyen dosyaları hemen yüklemeye alır (`vfs/queue-set-expiry`, çok küçük bir süre: rclone'un önerdiği yol).
    /// Yüklenmekte olan ya da kuyruktan çıkmış öğeler sessizce atlanır; alıkonan öğeler (`VolumeUploadFilter`) alıkonmuş
    /// kalır.
    public func uploadNow(_ items: [VFSQueueItem]) async {
        for item in items where !item.uploading && item.expiry > 0 && item.expiry < VolumeUploadFilter.heldThreshold {
            _ = try? await call("vfs/queue-set-expiry", ["id": .number(Double(item.id)), "expiry": .number(-1_000_000_000)], timeout: 5)
        }
    }

}

/// Bağlama süreci beklenmedik biçimde mi bitti (kullanıcı ya da uygulama kaldırırken bitmesi beklenir).
final class MountExitIntent: @unchecked Sendable {
    private let lock = NSLock()
    private var expected = false
    var isExpected: Bool {
        get { lock.withLock { expected } }
        set { lock.withLock { expected = newValue } }
    }
}

/// Bağlamanın ad süzgeci ayarı (ayar değişince yoklayan görev hemen görür).
final class MountUploadFilterState: @unchecked Sendable {
    private let lock = NSLock()
    private var allDotNames = false
    var blocksAllDotNames: Bool {
        get { lock.withLock { allDotNames } }
        set { lock.withLock { allDotNames = newValue } }
    }
}

/// Bir bağlantının Finder'daki birimi: ayrı bir `rclone nfsmount` süreci (`ChildProcessGuard`'a kayıtlı) ve onun yerel,
/// parolalı denetim kanalı. rcd ile aynı yapılandırma ve `--password-command` kullanılır; komut satırında gizli bilgi yoktur.
public actor RcloneMount {
    /// rclone adı ("bağlantı:").
    public nonisolated let remote: String
    public nonisolated let mountPoint: URL
    /// Bağlama tablosundaki yol (üst klasör çözülmüş).
    public nonisolated let mountPath: String
    private let transport: any RPCTransport
    private var process: EngineProcess?
    public private(set) var client: RcloneClient?
    private let intent = MountExitIntent()
    /// Bağlamanın yazma gecikmesi (sn): yükleme kuyruğundaki bekleme süreleri buna göre yorumlanır.
    public private(set) var writeBack = Double(MountOptions.defaultWriteBackSeconds)
    private let filter = MountUploadFilterState()
    /// Yüklenmeyecek adları kuyrukta alıkoyan yoklama (süreç başlar başlamaz; önceki oturumdan önbellekte kalan öğeleri
    /// rclone açılışta yeniden sıraya koyar).
    private var filterTask: Task<Void, Never>?

    /// Bağlanmanın en uzun süresi (yavaş sunucularda rclone önce oturum açar, kökü okur).
    public static let defaultReadinessTimeout: TimeInterval = 90
    /// Kuyruk yoklama aralığı: yazma gecikmesinden (10 sn) çok kısa.
    public static let filterInterval: Duration = .milliseconds(500)

    public init(remote: String, mountPoint: URL, transport: any RPCTransport = LoopbackTransport()) {
        self.remote = remote
        self.mountPoint = mountPoint
        mountPath = MountPaths.canonical(mountPoint)
        self.transport = transport
    }

    public var pid: Int32? { process?.pid }
    public var isRunning: Bool { process?.isRunning == true }
    public var isMounted: Bool { MountTable.entry(at: mountPath) != nil }
    /// Çalışan bağlamanın kum havuzu (nil: kum havuzu yok).
    public private(set) var sandbox: EngineSandbox?

    /// rclone'un bağlarken ve ayırırken çalıştırdığı araçlar (bu Mac'te denendi: `mount -t nfs` → `mount_nfs`).
    public static let mountTools = ["/sbin/mount", "/sbin/mount_nfs", "/sbin/umount"].map { URL(fileURLWithPath: $0) }

    /// Bağlar ve birim bağlama tablosunda görünene kadar bekler.
    /// - Parameters:
    ///   - sandbox: Kum havuzu (madde 1): süreç yalnızca önbelleğe, bağlama noktasına ve yapılandırma dosyasına yazabilir,
    ///     yalnızca bağlama noktasında bağlayıp ayırabilir ve yalnızca `mountTools` ile (parola komutu varsa)
    ///     `/usr/bin/security`'yi çalıştırabilir. nil: kum havuzu yok.
    ///   - onExit: Süreç bitince (son çıktı satırları; bitiş beklenmiyor muydu).
    ///   - environment: Ek ortam değişkenleri: parolasız vekil sunucu (`http_proxy`, `https_proxy`, `no_proxy`; madde 48).
    public func start(executable: URL, configFile: URL, passwordCommand: String?, options: MountOptions, sandbox setup: SandboxSetup?,
                      environment extra: [String: String] = [:],
                      timeout: TimeInterval = RcloneMount.defaultReadinessTimeout,
                      onExit: @escaping @Sendable (_ diagnostic: String, _ unexpected: Bool) -> Void) async throws {
        guard process == nil else { return }
        intent.isExpected = false
        writeBack = Double(options.effectiveWriteBackSeconds)
        filter.blocksAllDotNames = options.blockAllDotNames
        // Önbellekte dosya içerikleri ve yüklenmemiş değişiklikler durur: yalnızca sahibi erişebilir.
        try PrivateFiles.directory(options.cacheDirectory)
        let launch = try setup.map {
            try SandboxLaunch.prepare(
                name: "mount-" + remote.trimmingCharacters(in: CharacterSet(charactersIn: ":")), executable: executable,
                helpers: Self.mountTools + (passwordCommand == nil ? [] : [RcloneKeychain.tool]),
                writableFolders: [options.cacheDirectory, mountPoint], writableFiles: [configFile], mountPoints: [mountPoint],
                temporaryDirectory: options.cacheDirectory.appendingPathComponent("tmp", isDirectory: true), setup: $0
            )
        }
        let user = "descarcator"
        let password = Secret.token()
        var lastDiagnostic = ""
        for _ in 0..<3 {
            guard let port = LoopbackPort.free() else { continue }
            let process = EngineProcess(
                executableURL: executable,
                arguments: RcloneMountCommand.arguments(remote: remote, mountPoint: mountPoint, configFile: configFile,
                                                        passwordCommand: passwordCommand, rcPort: port, options: options),
                // Denetim parolası ortam değişkeninde: komut satırı her kullanıcıya görünür.
                environment: EngineProcess.baseEnvironment(extra: extra.merging(["RCLONE_RC_USER": user, "RCLONE_RC_PASS": password]) { _, own in own }),
                workingDirectory: options.cacheDirectory, sandbox: launch
            )
            try process.start()
            let client = RcloneClient(port: port, user: user, password: password, transport: transport)
            let watcher = Self.holdBlockedUploads(client: client, process: process, port: port, filter: filter, writeBack: writeBack)
            let deadline = Date().addingTimeInterval(timeout)
            var ready = false
            while Date() < deadline {
                // Denetim parolası yalnızca kapıyı bu sürecin kendisi dinliyorsa gönderilir (`LoopbackPort.isListening`).
                if MountTable.entry(at: mountPath) != nil, process.isRunning, LoopbackPort.isListening(port, pid: process.pid),
                   (try? await client.version()) != nil {
                    ready = true
                    break
                }
                guard process.isRunning else { break }
                try? await Task.sleep(for: .milliseconds(150))
            }
            if ready {
                self.process = process
                self.client = client
                filterTask = watcher
                sandbox = launch?.sandbox
                let intent = self.intent
                process.onExit { [weak process] _ in onExit(process?.diagnostic() ?? "", !intent.isExpected) }
                return
            }
            watcher.cancel()
            lastDiagnostic = process.diagnostic()
            // rclone bağladıysa SIGTERM'de kendisi ayırır; ayıramadıysa zorla kaldırılır.
            await process.terminate(gracePeriod: 5)
            if MountTable.entry(at: mountPath) != nil { await MountRecovery.forceUnmount(mountPath) }
            if let failure = process.sandboxFailure { throw EngineError.sandboxFailed(failure) }
            // Denetim kapısını başka bir süreç almış olabilir: yeni bir kapıyla yeniden denenir.
            guard lastDiagnostic.contains("address already in use") else { break }
        }
        throw EngineError.notResponding(lastDiagnostic)
    }

    /// Birimi kaldırır ve süreci durdurur. Kullanımdaki birim (açık dosyalar) `force` olmadan kaldırılmaz (`.busy`);
    /// `force` ise rclone'a SIGTERM gönderilir (kendisi zorla ayırır), olmazsa `umount -f` / `diskutil unmount force`.
    public func unmount(force: Bool) async -> UnmountResult {
        guard let process else {
            if MountTable.entry(at: mountPath) != nil { return await MountRecovery.forceUnmount(mountPath) ? .unmounted : .failed("") }
            return .unmounted
        }
        intent.isExpected = true
        if MountTable.entry(at: mountPath) != nil {
            let result = await MountRecovery.unmount(mountPath)
            if result != .unmounted {
                guard force else {
                    intent.isExpected = false
                    return result
                }
                // Birim uygulamada (kum havuzunun dışında) zorla kaldırılır; rclone "unmount detected" görüp çıkar. Kum
                // havuzundaki rclone SIGTERM'de kullanımdaki birimi kendisi ayıramaz: `umount` "busy" der, ardından denediği
                // `/usr/sbin/diskutil` yasaktır (bu Mac'te denendi) ve birim ölü kalırdı. diskutil'e izin verilmez: disk
                // silebilir.
                await MountRecovery.forceUnmount(mountPath)
                if MountTable.entry(at: mountPath) != nil { await process.terminate(gracePeriod: 10) }
                if MountTable.entry(at: mountPath) != nil { await MountRecovery.forceUnmount(mountPath) }
            }
        }
        // rclone bağlamanın kalktığını görünce kendisi çıkar ("unmount detected").
        if !(await process.waitUntilExit(timeout: 10)) { await process.terminate(gracePeriod: 5) }
        if MountTable.entry(at: mountPath) != nil { await MountRecovery.forceUnmount(mountPath) }
        self.process = nil
        client = nil
        filterTask?.cancel()
        filterTask = nil
        sandbox = nil
        return MountTable.entry(at: mountPath) == nil ? .unmounted : .failed(process.diagnostic())
    }

    /// Dosyanın son başarısız yükleme denemesinin hatası (süreç çıktısından; yoksa nil).
    public func uploadError(for name: String) -> String? {
        guard let process else { return nil }
        return MountUploadLog.lastError(for: name, in: process.outputTail)
    }

    /// "." ile başlayan her adı engelleme ayarı (Ayarlar › Birimler); hemen geçerli olur.
    public func setBlocksAllDotNames(_ value: Bool) {
        filter.blocksAllDotNames = value
    }

    /// Sunucuya yüklenecek bekleyen dosyalar: kuyruk okunur, yüklenmeyecek adlar alıkonur ve listeden çıkarılır
    /// (bekleyen sayısına, hatalara ve çıkıştaki beklemeye girmezler).
    public func uploads() async throws -> [VFSQueueItem] {
        guard let client else { return [] }
        let queue = try await client.vfsQueue()
        return await client.holdBlockedUploads(queue, allDotNames: filter.blocksAllDotNames, writeBack: writeBack)
    }

    private static func holdBlockedUploads(client: RcloneClient, process: EngineProcess, port: UInt16, filter: MountUploadFilterState,
                                           writeBack: Double) -> Task<Void, Never> {
        Task.detached {
            // Kapıyı bu sürecin dinlediği bir kez doğrulanır (süreç yaşadıkça dinleyen soket onundur); doğrulanmadan
            // denetim parolasını taşıyan hiçbir istek gönderilmez.
            var listening = false
            while !Task.isCancelled, process.isRunning {
                if !listening { listening = LoopbackPort.isListening(port, pid: process.pid) }
                // Denetim kanalı ya da VFS henüz hazır değilse hata döner: bir sonraki yoklamada yeniden denenir.
                if listening, let queue = try? await client.vfsQueue() {
                    _ = await client.holdBlockedUploads(queue, allDotNames: filter.blocksAllDotNames, writeBack: writeBack)
                }
                try? await Task.sleep(for: filterInterval)
            }
        }
    }

    /// Bağlama dışarıdan kalktı (Finder'dan çıkarıldı, çekirdek ayırdı) ama süreç sürüyor: süreç durdurulur.
    public func stopProcess() async {
        intent.isExpected = true
        if let process { await process.terminate(gracePeriod: 5) }
        process = nil
        client = nil
        filterTask?.cancel()
        filterTask = nil
        sandbox = nil
    }
}
