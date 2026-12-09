// SPDX-License-Identifier: GPL-3.0-only
import CoreServices
import Darwin
import Foundation

/// İnen dosyalara karantina işareti (com.apple.quarantine) koyar.
///
/// aria2, transmission-daemon ve rclone komut satırı programlarıdır ve dosyalara bu işareti koymaz. İşaret olmazsa
/// indirilen bir .app, .command ya da betik Gatekeeper denetimi olmadan açılır. Tarayıcılar gibi Descarcator da her
/// biten indirmenin dosya ve klasörlerini işaretler (yalnızca bu Mac'te, dosyanın içeriğine dokunmadan).
public enum DownloadQuarantine {
    public static let attributeName = "com.apple.quarantine"
    /// Büyük torrent klasörlerinde yürüyüşün üst sınırı.
    public static let maxItems = 200_000

    /// Öğeyi ve (klasörse) içindekileri işaretler. Sembolik bağlantılar izlenmez. Klasörler `readdir` ile listelenir
    /// (`DirectoryEntries`): FileManager "._" ile başlayan sıradan dosyaları göstermez, "._calis.command" işaretsiz kalırdı.
    /// - Returns: İşaretlenen öğe sayısı.
    @discardableResult
    public static func apply(to url: URL, agent: String, origin: String?, isCancelled: () -> Bool = { false }) -> Int {
        let value = attributeValue(agent: agent)
        var count = 0
        var visited = 0
        func visit(_ path: String) {
            guard visited < maxItems, !isCancelled() else { return }
            visited += 1
            var info = stat()
            guard lstat(path, &info) == 0 else { return }
            let type = info.st_mode & S_IFMT
            guard type == S_IFREG || type == S_IFDIR else { return }
            if mark(URL(fileURLWithPath: path), value: value, agent: agent, origin: origin) { count += 1 }
            guard type == S_IFDIR, let names = DirectoryEntries.names(atPath: path) else { return }
            for name in names { visit((path as NSString).appendingPathComponent(name)) }
        }
        visit(url.path)
        return count
    }

    /// "0081;<onaltılık zaman>;<uygulama>;" (Safari ve Chrome'un yazdığı biçim; 0x0001 indirme, 0x0080 kaynak bilgisi).
    static func attributeValue(agent: String, date: Date = Date()) -> String {
        String(format: "0081;%08lx;%@;", UInt(max(0, date.timeIntervalSince1970)), agent.replacingOccurrences(of: ";", with: ""))
    }

    public static func value(of url: URL) -> String? {
        let size = getxattr(url.path, attributeName, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        let read = getxattr(url.path, attributeName, &buffer, size, 0, XATTR_NOFOLLOW)
        return read > 0 ? String(decoding: buffer.prefix(read), as: UTF8.self) : nil
    }

    private static func mark(_ url: URL, value: String, agent: String, origin: String?) -> Bool {
        if self.value(of: url) != nil { return false }
        // Önce sistemin API'si (Launch Services karantina özellikleri); olmazsa özniteliğin kendisi yazılır.
        var values = URLResourceValues()
        var properties: [String: Any] = [
            kLSQuarantineAgentNameKey as String: agent,
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
        ]
        if let origin, let originURL = URL(string: origin), let scheme = originURL.scheme, ["http", "https", "ftp"].contains(scheme) {
            properties[kLSQuarantineDataURLKey as String] = originURL
        }
        values.quarantineProperties = properties
        var target = url
        if (try? target.setResourceValues(values)) != nil, self.value(of: url) != nil { return true }
        let bytes = Array(value.utf8)
        if setxattr(url.path, attributeName, bytes, bytes.count, 0, XATTR_NOFOLLOW) == 0 { return true }
        // Sahibin yazma izni olmayan öğelerde (0555 .app ikilileri) izin kısa süre açılır.
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IWUSR == 0 else { return false }
        guard chmod(url.path, info.st_mode | S_IWUSR) == 0 else { return false }
        defer { chmod(url.path, info.st_mode & 0o7777) }
        return setxattr(url.path, attributeName, bytes, bytes.count, 0, XATTR_NOFOLLOW) == 0
    }
}

/// Klasör listeleri `readdir` ile (madde 85). `FileManager.contentsOfDirectory(atPath:)`, `contentsOfDirectory(at:)`,
/// `enumerator(atPath:)` ve `enumerator(at:)` "._" ile başlayan sıradan dosyaları hiç listelemez (macOS 27'de ölçüldü,
/// 2026-10-29; klasörler, bağlantılar ve öbür "." adları listelenir). Bütün öğeleri görmesi gereken yürüyüşler (karantina,
/// eşitlemeyle gelen dosyalar, "klasör boş mu", Çöp Sepeti'ne taşınacak kopyalar) bunu kullanır.
public enum DirectoryEntries {
    /// Klasörün bütün öğelerinin adları ("." ve ".." dışında, sırasız); klasör açılamazsa nil. Bağlantı izlenmez: yol
    /// bir klasörü gösteren bağlantıysa `opendir` onu açar, bu yüzden çağıran önce `lstat` ile klasör olduğuna bakar.
    public static func names(atPath path: String) -> [String]? {
        guard let directory = opendir(path) else { return nil }
        defer { closedir(directory) }
        var names: [String] = []
        while let entry = readdir(directory) {
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(length), as: UTF8.self) }
            if name != "." && name != ".." { names.append(name) }
        }
        return names
    }

    /// Kökün altındaki sıradan dosyalar, köke göre yollarıyla ("alt/._not.txt") ve `lstat` bilgileriyle. Bağlantılar
    /// izlenmez (bağlantı gösterdiği klasöre inilmez), en çok `limit` dosya okunur.
    public static func regularFiles(under root: String, limit: Int, isCancelled: () -> Bool = { false }) -> [(path: String, info: stat)] {
        regularFilesAndFolders(under: root, limit: limit, isCancelled: isCancelled).files
    }

    /// `regularFiles` ve yürünen alt klasörler (köke göre yollar; kök dışında). Madde 455: eşitlemenin oluşturduğu
    /// klasörler, çalışmadan önceki ve sonraki listelerin farkıdır.
    public static func regularFilesAndFolders(under root: String, limit: Int, isCancelled: () -> Bool = { false })
        -> (files: [(path: String, info: stat)], folders: [String]) {
        var files: [(path: String, info: stat)] = []
        var walked: [String] = []
        var folders = [""]
        while let relative = folders.popLast(), files.count < limit, !isCancelled() {
            if !relative.isEmpty { walked.append(relative) }
            let folder = relative.isEmpty ? root : root + "/" + relative
            for name in names(atPath: folder) ?? [] where files.count < limit {
                let path = relative.isEmpty ? name : relative + "/" + name
                var info = stat()
                guard lstat(root + "/" + path, &info) == 0 else { continue }
                switch info.st_mode & S_IFMT {
                case S_IFREG: files.append((path, info))
                case S_IFDIR: folders.append(path)
                default: continue
                }
            }
        }
        return (files, walked)
    }
}

/// İndirilen verinin Çöp Sepeti'ne taşınması. Hiçbir şey kalıcı olarak silinmez; yalnızca aktarımın kendi öğeleri
/// taşınır ve öğe indirme klasörünün içinde olmalıdır (klasörün kendisi, üst klasörler ve dışarıyı gösteren
/// bağlantılar taşınmaz).
public enum DownloadTrash {
    public enum Problem: Error, Equatable {
        case outsideDirectory
        case isDirectoryRoot
    }

    /// Taşınabilecek yollar: öğe ve motorların yarım dosyaları (aria2 ".aria2" denetim dosyası, Transmission ".part").
    public static func candidates(for item: URL, engine: EngineKind) -> [URL] {
        var list = [item]
        switch engine {
        case .aria2: list.append(URL(fileURLWithPath: item.path + ".aria2"))
        case .transmission: list.append(URL(fileURLWithPath: item.path + ".part"))
        case .rclone:
            list.append(URL(fileURLWithPath: item.path + ".partial"))
            // rclone'un yarım dosyası "<ad>.<8 onaltılık>.partial" adını taşır (sonek dosyanın parmak izindendir).
            let folder = item.deletingLastPathComponent()
            let prefix = item.lastPathComponent + "."
            for name in (DirectoryEntries.names(atPath: folder.path) ?? []).sorted()
            where name.hasPrefix(prefix) && isHashedPartialSuffix(name.dropFirst(item.lastPathComponent.count)) {
                list.append(folder.appendingPathComponent(name))
            }
        }
        return list
    }

    /// rclone'un yarım dosya soneki mi: ".<8 onaltılık>.partial".
    static func isHashedPartialSuffix(_ suffix: some StringProtocol) -> Bool {
        guard suffix.hasPrefix("."), suffix.hasSuffix(".partial") else { return false }
        let middle = suffix.dropFirst().dropLast(".partial".count)
        return middle.count == 8 && middle.allSatisfy(\.isHexDigit)
    }

    /// Öğe klasörün içinde mi (gerçek yollarla; ".." ve bağlantılar çözülür)?
    public static func check(_ item: URL, inside directory: URL) throws {
        let parent = resolved(item.deletingLastPathComponent())
        let root = resolved(directory)
        let candidate = parent.appendingPathComponent(item.lastPathComponent).standardizedFileURL
        guard candidate.path != root.path else { throw Problem.isDirectoryRoot }
        guard candidate.path.hasPrefix(root.path + "/") else { throw Problem.outsideDirectory }
        let name = item.lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { throw Problem.outsideDirectory }
    }

    /// - Parameter trash: Öğeyi Çöp Sepeti'ne taşır (testler kullanıcının Çöp Sepeti'ne dokunmadan değiştirir).
    /// - Returns: Çöp Sepeti'ne taşınan öğeler.
    @discardableResult
    public static func moveToTrash(_ item: URL, engine: EngineKind, inside directory: URL,
                                   trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws -> [URL] {
        try check(item, inside: directory)
        var moved: [URL] = []
        for candidate in candidates(for: item, engine: engine) {
            var info = stat()
            guard lstat(candidate.path, &info) == 0 else { continue }
            try trash(candidate)
            moved.append(candidate)
        }
        return moved
    }

    /// `moveToTrash` gibi; her öğenin Çöp Sepeti'nde düştüğü yolu da verir (madde 454, Geri Koy).
    /// - Parameter trash: Öğeyi Çöp Sepeti'ne taşır ve düştüğü yolu verir (nil: bilinmiyor; o öğe geri konamaz).
    /// - Returns: Düştüğü yol bilinen taşınmış öğeler.
    @discardableResult
    public static func moveToTrashRecording(_ item: URL, engine: EngineKind, inside directory: URL,
                                            trash: (URL) throws -> URL?) throws -> [TrashedItem] {
        try moveToTrashCounting(item, engine: engine, inside: directory, trash: trash).items
    }

    /// `moveToTrashRecording` gibi; Çöp Sepeti'ne taşınan öğelerin sayısını da verir (madde 529): düştüğü yer bilinmeyen
    /// öğe listede yoktur ama taşınmıştır, bu yüzden boş liste "hiçbir şey taşınmadı" demek değildir.
    public static func moveToTrashCounting(_ item: URL, engine: EngineKind, inside directory: URL,
                                           trash: (URL) throws -> URL?) throws -> (items: [TrashedItem], moved: Int) {
        try check(item, inside: directory)
        var moved: [TrashedItem] = []
        var count = 0
        for candidate in candidates(for: item, engine: engine) {
            var info = stat()
            guard lstat(candidate.path, &info) == 0 else { continue }
            let landed = try trash(candidate)
            count += 1
            if let landed {
                moved.append(TrashedItem(original: candidate.path, trashed: landed.path, inode: TrashPutBack.inode(of: landed.path)))
            }
        }
        return (moved, count)
    }

    static func resolved(_ url: URL) -> URL {
        guard let real = realpath(url.path, nil) else { return url.standardizedFileURL }
        defer { free(real) }
        return URL(fileURLWithPath: String(cString: real)).standardizedFileURL
    }
}
