// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import os
import Synchronization

/// Uygulama günlüğü: Descarcator'ın kendi olayları (açılış, motor başlatmaları ve hataları, beklenmedik kapanmalar,
/// yeniden başlatmalar, çıkış ve süreleri, gösterilen uyarılar, eklenen, kaldırılan ve hatalı aktarımlar, kum havuzu
/// sorunları, bildirim izni). Arhivar'ın günlüğünden uyarlandı. Motorların kendi çıktısı ayrıdır (`EngineLogBook`,
/// İleti Günlüğü).
///
/// Her kayıt üç yere gider:
/// - macOS birleşik günlüğü: Konsol uygulamasında `com.babadogantech.descarcator` alt sistemiyle canlı izlenir. Özet açık
///   (`public`), ayrıntı gizlidir (`<private>`). Rutin kayıtlar `.info` (Konsol'da varsayılan olarak gizli, kalıcı değil),
///   sorunlar `.error` düzeyindedir.
/// - Kullanıcıya özel günlük dosyası (`~/Library/Logs/Descarcator/Descarcator.log`, 0600, klasör 0700): dolunca bir kez
///   `Descarcator.1.log` olarak saklanır; açılışta önceki oturumların kayıtları geri okunur.
/// - Uygulama içindeki Uygulama Günlüğü penceresi (son `capacity` kayıt).
///
/// Gizli bilgi (redline 5): özet metne hiçbir zaman adres, yol ya da dosya adı konmaz; özet ve ayrıntı yazılmadan önce
/// `LogScrubber`'dan geçer (bilinen değerler: motorların bu açılıştaki RPC parolaları ve vekil sunucu parolaları; ayrıca
/// `kullanıcı:parola@`, sorgudaki anahtarlar, başlıklar, OAuth JSON'u ve benzeri kurallar). Arındırılmamış metin hiçbir
/// yerde tutulmaz: dosyaya, birleşik günlüğe ve pencereye aynı arındırılmış kayıt gider.
public final class AppLog: Sendable {
    public enum Level: String, Sendable, CaseIterable {
        case info, warning, error

        /// "Hatalar ve Sorunlar" kapsamına giren düzeyler.
        public var isProblem: Bool { self != .info }

        /// Konsol'daki düzey: rutin kayıtlar `.info`, uyarı ve hatalar `.error`. Pencere ve dosya her kaydı tutar.
        public var osLogType: OSLogType { self == .info ? .info : .error }
    }

    public enum Category: String, Sendable, CaseIterable {
        case app, engine, transfer, torrent, remote, volume, network, sandbox, update
    }

    public struct Entry: Identifiable, Sendable, Equatable {
        /// Kayıt sırası; dosyadan okunan önceki kayıtlar da sırayla numaralanır.
        public let id: Int
        public let date: Date
        public let level: Level
        public let category: Category
        /// Kaydı yazan sürecin kimliği: önceki oturumların kayıtları bu oturumunkilerden ayrılır.
        public let process: Int32
        /// Konsol'da açık görünen özet (adres, yol, dosya adı, parola içermez).
        public let message: String
        /// Ayrıntı (ör. hatanın iletisi, motorun son çıktısı, gösterilen uyarının metni): Konsol'da gizli, uygulama içinde
        /// ve dosyada açık; arındırılmıştır.
        public let detail: String?

        public init(id: Int, date: Date, level: Level, category: Category, process: Int32, message: String, detail: String?) {
            self.id = id
            self.date = date
            self.level = level
            self.category = category
            self.process = process
            self.message = message
            self.detail = detail
        }
    }

    /// Birleşik günlüğe giden çağrı (düzey, kategori, arındırılmış özet ve ayrıntı). Testler yakalayıcı verir.
    public typealias SystemLogSink = @Sendable (Level, Category, String, String?) -> Void

    public static let subsystem = "com.babadogantech.descarcator"
    public static let fileName = "Descarcator.log"
    public static let previousFileName = "Descarcator.1.log"
    public static let defaultMaxFileBytes = 1 << 20
    public static let defaultCapacity = 2_000
    /// Bir ayrıntının en çok uzunluğu (motorun uzun bir çıktısı dosyayı tek satırla doldurmasın).
    public static let maxDetailLength = 16 << 10
    /// Günlük klasöründe uygulama günlüğüne ayrılan en çok bayt (güncel ve saklanan dosya). Motor günlüklerinin klasör
    /// sınırı bunu düşer (`RotatingLogFile.enforceCap`).
    public static let reservedBytes = 2 * defaultMaxFileBytes

    /// `~/Library/Logs/Descarcator` (motorların ayrıntılı günlükleriyle aynı klasör, ayrı dosya adıyla).
    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("Descarcator", isDirectory: true)
    }

    /// Uygulamanın günlüğü. Yalnızca gerçek uygulama paketinde dosyaya ve birleşik günlüğe yazar; testler (`swift test`)
    /// kullanıcının günlük dosyasına ve Konsol'a hiçbir şey yazmaz, kayıtlar bellekte kalır.
    public static let shared: AppLog = {
        let isApp = Bundle.main.bundleIdentifier == subsystem
        return AppLog(directory: isApp ? defaultDirectory : nil, systemLog: isApp ? unifiedLog : nil)
    }()

    private static let loggers: [Category: Logger] = Dictionary(
        uniqueKeysWithValues: Category.allCases.map { ($0, Logger(subsystem: subsystem, category: $0.rawValue)) }
    )

    /// macOS birleşik günlüğü: özet açık, ayrıntı gizli.
    public static let unifiedLog: SystemLogSink = { level, category, message, detail in
        guard let logger = loggers[category] else { return }
        if let detail {
            logger.log(level: level.osLogType, "\(message, privacy: .public) — \(detail, privacy: .private)")
        } else {
            logger.log(level: level.osLogType, "\(message, privacy: .public)")
        }
    }

    private struct State {
        var entries: [Entry] = []
        var nextID = 0
        var descriptor: Int32 = -1
        var fileBytes = 0
        var observers: [UUID: @Sendable () -> Void] = [:]
        var scrubber: LogScrubber
    }

    /// Günlük dosyasının klasörü; nil ise kayıtlar yalnızca bellekte tutulur.
    public let directory: URL?
    private let systemLog: SystemLogSink?
    /// Bellekte (ve pencerede) tutulan en çok kayıt.
    public let capacity: Int
    /// Dosya bu boyutu aşınca `Descarcator.1.log` adıyla bir kez saklanır, yenisine başlanır.
    public let maxFileBytes: Int
    private let state: Mutex<State>

    public init(directory: URL?, systemLog: SystemLogSink? = nil, capacity: Int = AppLog.defaultCapacity,
                maxFileBytes: Int = AppLog.defaultMaxFileBytes, scrubber: LogScrubber = LogScrubber()) {
        self.directory = directory
        self.systemLog = systemLog
        self.capacity = max(1, capacity)
        self.maxFileBytes = max(1_024, maxFileBytes)
        state = Mutex(State(scrubber: scrubber))
        guard let directory else { return }
        // Önceki oturumların kayıtları: önce saklanan eski dosya, sonra güncel dosya.
        let previous = [Self.previousFileName, Self.fileName].flatMap { name in
            Self.parse(String(decoding: (try? Data(contentsOf: directory.appendingPathComponent(name))) ?? Data(), as: UTF8.self))
        }
        state.withLock { state in
            for entry in previous.suffix(self.capacity) {
                state.entries.append(Entry(id: state.nextID, date: entry.date, level: entry.level, category: entry.category,
                                           process: entry.process, message: entry.message, detail: entry.detail))
                state.nextID += 1
            }
        }
    }

    deinit {
        state.withLock { state in
            if state.descriptor >= 0 { close(state.descriptor) }
        }
    }

    /// Birleşik günlüğe de yazar mı (yalnızca gerçek uygulamada).
    public var mirrorsToSystemLog: Bool { systemLog != nil }

    public var fileURL: URL? { directory?.appendingPathComponent(Self.fileName) }

    /// Kayıtlar, eskiden yeniye.
    public var entries: [Entry] { state.withLock { $0.entries } }

    /// Bundan sonraki kayıtlardan silinecek bilinen gizli değerler (motorların bu açılıştaki RPC parolaları, vekil sunucu
    /// parolaları). Kısa değerler (`LogScrubber.minimumSecretLength`) aranmaz.
    public func addSecrets(_ secrets: [String]) {
        let fresh = secrets.filter { $0.count >= LogScrubber.minimumSecretLength }
        guard !fresh.isEmpty else { return }
        state.withLock { state in
            let known = Set(state.scrubber.secrets)
            guard fresh.contains(where: { !known.contains($0) }) else { return }
            // Her açılışta motorlar yeni parola alır; eski parolalar da silinmeye devam eder (sınırlı sayıda).
            state.scrubber = LogScrubber(secrets: Array((state.scrubber.secrets + fresh).suffix(256)))
        }
    }

    public func info(_ category: Category, _ message: String, detail: String? = nil) {
        log(.info, category, message, detail: detail)
    }

    public func warning(_ category: Category, _ message: String, detail: String? = nil) {
        log(.warning, category, message, detail: detail)
    }

    public func error(_ category: Category, _ message: String, detail: String? = nil) {
        log(.error, category, message, detail: detail)
    }

    public func log(_ level: Level, _ category: Category, _ message: String, detail: String? = nil, date: Date = Date()) {
        let scrubber = state.withLock { $0.scrubber }
        let summary = scrubber.scrub(message)
        let detail = detail.flatMap { text -> String? in
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            // Arındırma kısaltmadan önce: bir gizli değer kesilip yarısı kalmasın.
            let scrubbed = scrubber.scrub(trimmed)
            return scrubbed.count > Self.maxDetailLength ? String(scrubbed.prefix(Self.maxDetailLength)) + "…" : scrubbed
        }
        systemLog?(level, category, summary, detail)
        let observers = state.withLock { state -> [@Sendable () -> Void] in
            let entry = Entry(id: state.nextID, date: date, level: level, category: category, process: getpid(),
                              message: summary, detail: detail)
            state.nextID += 1
            state.entries.append(entry)
            if state.entries.count > capacity { state.entries.removeFirst(state.entries.count - capacity) }
            write(Self.line(for: entry), into: &state)
            return Array(state.observers.values)
        }
        for observer in observers { observer() }
    }

    /// Kayıtları ve günlük dosyalarını siler (motorların günlük dosyalarına dokunulmaz).
    public func clear() {
        let observers = state.withLock { state -> [@Sendable () -> Void] in
            state.entries.removeAll()
            if state.descriptor >= 0 {
                close(state.descriptor)
                state.descriptor = -1
            }
            state.fileBytes = 0
            if let directory {
                for name in [Self.fileName, Self.previousFileName] {
                    unlink(directory.appendingPathComponent(name).path)
                }
            }
            return Array(state.observers.values)
        }
        for observer in observers { observer() }
    }

    /// Her yeni kayıtta (ve silmede) çağrılır; çağrı herhangi bir iş parçacığından gelebilir.
    @discardableResult
    public func observe(_ handler: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        state.withLock { $0.observers[id] = handler }
        return id
    }

    public func removeObserver(_ id: UUID) {
        state.withLock { _ = $0.observers.removeValue(forKey: id) }
    }

    // MARK: - Dosya

    /// Satırı dosyaya ekler; dosya sınırı aşacaksa önce eskisini saklar. Yazılamazsa (ör. disk dolu) kayıt bellekte kalır.
    private func write(_ line: String, into state: inout State) {
        guard let directory else { return }
        let data = Array(line.utf8)
        if state.descriptor >= 0, state.fileBytes > 0, state.fileBytes + data.count > maxFileBytes {
            close(state.descriptor)
            state.descriptor = -1
            rename(directory.appendingPathComponent(Self.fileName).path, directory.appendingPathComponent(Self.previousFileName).path)
        }
        if state.descriptor < 0 {
            guard (try? PrivateFiles.directory(directory)) != nil else { return }
            let descriptor = open(directory.appendingPathComponent(Self.fileName).path,
                                  O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard descriptor >= 0 else { return }
            // Daha geniş izinle kalmış bir dosya (ör. elle oluşturulmuş) yalnızca kullanıcıya açık olsun.
            fchmod(descriptor, 0o600)
            var info = stat()
            state.fileBytes = fstat(descriptor, &info) == 0 ? Int(info.st_size) : 0
            state.descriptor = descriptor
        }
        let written = data.withUnsafeBytes { Darwin.write(state.descriptor, $0.baseAddress, $0.count) }
        if written > 0 { state.fileBytes += written }
    }

    private static let dateStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current)

    /// Dosya satırı: tarih, düzey, kategori, süreç, özet, ayrıntı (sekmeyle ayrılmış; sekme, satır sonu ve ters bölü kaçışlı).
    static func line(for entry: Entry) -> String {
        [
            entry.date.formatted(dateStyle), entry.level.rawValue, entry.category.rawValue, String(entry.process),
            escape(entry.message), escape(entry.detail ?? ""),
        ].joined(separator: "\t") + "\n"
    }

    /// Dosya içeriğini kayıtlara çevirir; tanınmayan satırlar atlanır. Kimlikler sonradan verilir.
    static func parse(_ text: String) -> [Entry] {
        text.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 6,
                  let date = try? dateStyle.parse(String(fields[0])),
                  let level = Level(rawValue: String(fields[1])),
                  let category = Category(rawValue: String(fields[2])),
                  let process = Int32(fields[3]) else { return nil }
            let detail = unescape(fields[5])
            return Entry(id: 0, date: date, level: level, category: category, process: process,
                         message: unescape(fields[4]), detail: detail.isEmpty ? nil : detail)
        }
    }

    static func escape(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for character in text {
            switch character {
            case "\\": result += "\\\\"
            case "\t": result += "\\t"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\r\n": result += "\\r\\n"
            default: result.append(character)
            }
        }
        return result
    }

    static func unescape<S: StringProtocol>(_ text: S) -> String {
        var result = ""
        var escaping = false
        for character in text {
            if escaping {
                switch character {
                case "t": result.append("\t")
                case "n": result.append("\n")
                case "r": result.append("\r")
                default: result.append(character)
                }
                escaping = false
            } else if character == "\\" {
                escaping = true
            } else {
                result.append(character)
            }
        }
        return result
    }
}

extension AppLog {
    /// Milisaniye cinsinden geçen süre (günlük iletileri için).
    public static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let elapsed = ContinuousClock.now - start
        return Int(elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
    }

    /// Hatanın Konsol'da açık gösterilebilecek türü (adres, yol, dosya adı içermez) ve gizli tutulacak ayrıntısı. Ayrıntı
    /// günlüğe yazılırken arındırılır.
    public static func describe(_ error: any Error) -> (kind: String, detail: String?) {
        switch error {
        case let error as EngineError:
            switch error {
            case .notFound(let kind): ("\(kind.rawValue) was not found", nil)
            case .launchFailed(let message): ("the engine could not be launched", message)
            case .notResponding(let message): ("the engine did not answer in time", message)
            case .invalidPath(let path): ("invalid path", path)
            case .sandboxUnavailable: ("sandbox-exec cannot be run", nil)
            case .sandboxFailed(let message): ("the engine could not start in its sandbox", message)
            }
        case let error as RPCError:
            switch error {
            case .unreachable(let message): ("the engine is unreachable", message)
            case .unauthorized: ("the engine refused the RPC credentials", nil)
            case .http(let status): ("the engine answered HTTP \(status)", nil)
            case .invalidResponse: ("the engine sent an invalid response", nil)
            case .engine(let message): ("the engine reported an error", message)
            }
        case let error as RemoteFileError:
            switch error {
            case .exists(let name): ("an item with the same name exists", name)
            case .tooLarge(let limit): ("the item is larger than \(limit) bytes", nil)
            case .invalidName: ("invalid name", nil)
            case .controlCharacters: ("the name contains control characters", nil)
            }
        case is CancellationError:
            ("cancelled", nil)
        case let error as URLError:
            ("URL error \(error.code.rawValue)", error.localizedDescription)
        default:
            ("\((error as NSError).domain) error \((error as NSError).code)", String(describing: error))
        }
    }

    /// İptal mi? (İptal bir hata değildir ama günlükte görünür: 2026-10-27'de açılışın iptali motorları boş bir hatayla
    /// durdurmuştu.)
    public static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}
