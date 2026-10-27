// SPDX-License-Identifier: GPL-3.0-or-later
import CoreServices
import Foundation

// MARK: - İzleme klasörü (madde 19)

/// İzleme klasöründeki bir .torrent dosyasının kimliği: yolu, boyutu, değişiklik zamanı ve inode'u. Biri değişince dosya
/// yeni sayılır (yerine başka bir dosya konmuş ya da yeniden yazılmıştır).
public struct WatchedTorrentFile: Hashable, Codable, Sendable {
    public let path: String
    public let size: Int64
    public let modified: TimeInterval
    public let inode: UInt64

    public init(path: String, size: Int64, modified: TimeInterval, inode: UInt64) {
        self.path = path
        self.size = size
        self.modified = modified
        self.inode = inode
    }

    public var url: URL { URL(fileURLWithPath: path) }
    public var name: String { url.lastPathComponent }
}

/// Klasörün taranması: yalnızca klasörün kendisindeki (alt klasörsüz), adı ".torrent" ile biten, gizli olmayan, boş
/// olmayan düzenli dosyalar. Sembolik bağlar izlenmez (`lstat`): klasöre konan bir bağ başka bir yerdeki dosyayı
/// okutamaz. Tarayıcıların yarım indirmeleri (".torrent.crdownload", ".torrent.download", ".part") ".torrent" ile
/// bitmediği için alınmaz.
public enum TorrentWatchScan {
    public static func candidates(in folder: URL) -> [WatchedTorrentFile] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        return names.sorted().compactMap { name -> WatchedTorrentFile? in
            guard !name.hasPrefix("."), name.lowercased().hasSuffix(".torrent"), name.count > ".torrent".count else { return nil }
            let path = folder.appendingPathComponent(name).path
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { return nil }
            let modified = TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000
            return WatchedTorrentFile(path: path, size: Int64(info.st_size), modified: modified, inode: UInt64(info.st_ino))
        }
    }
}

/// Hâlâ yazılan dosyaları bekler: bir dosya ancak aynı kimlikle (boyut, zaman, inode) `stableInterval` boyunca görülünce
/// hazırdır. İşlenen dosyalar (eklenen, yinelenen, okunamayan) bir daha hazır sayılmaz; değişirse yeni dosyadır.
public struct WatchFolderTracker: Equatable, Sendable {
    /// Dosyanın değişmeden kalması gereken süre.
    public static let stableInterval: TimeInterval = 2
    /// Saklanan işlenmiş dosya kimliklerinin en çoğu (en eskiler atılır).
    public static let handledLimit = 1_000

    /// İlk görüldüğü kimlik ve zaman (hazır olmayan dosyalar).
    public private(set) var pending: [String: (file: WatchedTorrentFile, since: Date)] = [:]
    public private(set) var handled: [WatchedTorrentFile]

    public init(handled: [WatchedTorrentFile] = []) {
        self.handled = Array(handled.suffix(Self.handledLimit))
    }

    public static func == (lhs: WatchFolderTracker, rhs: WatchFolderTracker) -> Bool {
        lhs.handled == rhs.handled && lhs.pending.mapValues(\.file) == rhs.pending.mapValues(\.file)
    }

    /// Bir taramanın sonucu: hazır dosyalar ve hâlâ beklenen dosya var mı (varsa kısa süre sonra yeniden taranır).
    public mutating func update(_ files: [WatchedTorrentFile], now: Date = Date()) -> (ready: [WatchedTorrentFile], waiting: Bool) {
        let handledSet = Set(handled)
        var ready: [WatchedTorrentFile] = []
        var next: [String: (file: WatchedTorrentFile, since: Date)] = [:]
        for file in files where !handledSet.contains(file) {
            if let seen = pending[file.path], seen.file == file {
                if now.timeIntervalSince(seen.since) >= Self.stableInterval {
                    ready.append(file)
                } else {
                    next[file.path] = seen
                }
            } else {
                next[file.path] = (file, now)
            }
        }
        pending = next
        return (ready, !next.isEmpty)
    }

    public mutating func markHandled(_ file: WatchedTorrentFile) {
        pending[file.path] = nil
        handled.removeAll { $0.path == file.path }
        handled.append(file)
        if handled.count > Self.handledLimit { handled.removeFirst(handled.count - Self.handledLimit) }
    }

    /// İşlenmiş sayılan dosya işlenmemiş sayılır (okunurken değişti; değişmeden kalınca yeniden denenir).
    public mutating func forget(_ file: WatchedTorrentFile) {
        handled.removeAll { $0 == file }
    }

    /// Klasörde artık olmayan dosyaların kimlikleri atılır (aynı adla yeni bir dosya gelirse yine eklenir).
    public mutating func forgetMissing(_ files: [WatchedTorrentFile]) {
        let present = Set(files.map(\.path))
        handled.removeAll { !present.contains($0.path) }
    }

    /// İşlenen dosyalar `<destek>/watch-folder.json`'da (0600) saklanır: açılışta klasörde duran, önceden eklenmiş dosyalar
    /// yeniden eklenmez. Okunamayan dosya boş liste verir.
    public static func load(_ url: URL) -> [WatchedTorrentFile] {
        guard let data = try? Data(contentsOf: url), let files = try? JSONDecoder().decode([WatchedTorrentFile].self, from: data) else { return [] }
        return files
    }

    public func save(_ url: URL) throws {
        try PrivateFiles.directory(url.deletingLastPathComponent())
        try PrivateFiles.write(try JSONEncoder().encode(handled), to: url)
    }
}

/// Klasörün FSEvents akışı (yalnızca o klasör; olaylar `latency` saniyelik gruplarla gelir). Olayın ayrıntısına bakılmaz:
/// her olayda klasör yeniden taranır (dosyaların büyümesini tarayıcı tekrar tarayarak izler).
public final class TorrentWatchFolder: @unchecked Sendable {
    public let folder: URL
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "com.babadogantech.descarcator.watch-folder")
    private var stream: FSEventStreamRef?

    public init(folder: URL, onChange: @escaping @Sendable () -> Void) {
        self.folder = folder
        self.onChange = onChange
    }

    deinit { stop() }

    /// - Returns: Akış başladı (klasör yoksa ya da FSEvents açılmazsa false).
    @discardableResult
    public func start(latency: TimeInterval = 0.5) -> Bool {
        stop()
        guard FileManager.default.fileExists(atPath: folder.path) else { return false }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil,
                                           copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<TorrentWatchFolder>.fromOpaque(info).takeUnretainedValue().onChange()
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let created = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, [folder.path] as CFArray,
                                                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else { return false }
        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return false
        }
        stream = created
        return true
    }

    public func stop() {
        guard let stream else { return }
        self.stream = nil
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        // Kuyrukta bekleyen olay kalmasın (geri çağrı bu nesneye işaret eder).
        queue.sync {}
    }
}
