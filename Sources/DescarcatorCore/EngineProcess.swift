// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import DescarcatorShared
import Foundation
import Security

/// Uzun süre çalışan bir motor süreci (aria2c, transmission-daemon, rclone rcd).
///
/// - Çıktı borular üzerinden sürekli okunur (dolup motoru durdurmasın); yalnızca son `tailLimit` bayt tanı için saklanır.
///   Her satır saklanmadan önce `LogScrubber`'dan geçer (madde 51): son çıktı, İleti Günlüğü ve ayrıntılı günlük dosyası
///   aynı arındırılmış satırlardır; ham çıktı hiçbir yerde tutulmaz.
/// - Süreç `ChildProcessGuard`'a kaydedilir: uygulama çökse ya da sonlandırılsa da motor yetim kalmaz.
/// - Gizli bilgiler (RPC parolaları) komut satırında değil, 0600 izinli yapılandırma dosyalarında ya da ortam
///   değişkenlerinde verilir: komut satırı `ps` ile her kullanıcıya görünür.
public final class EngineProcess: @unchecked Sendable {
    public let executableURL: URL
    public let arguments: [String]
    public let environment: [String: String]
    /// Doluysa motor bu profille `sandbox-exec -f <profil> <motor> <argümanlar>` olarak başlatılır. sandbox-exec motoru
    /// yerinde çalıştırır (`execvp`): PID motorundur, `ChildProcessGuard` gerçek motoru izler.
    public let sandboxProfile: URL?
    public let sandboxLauncher: URL
    /// Satırları arındırır (RPC parolası gibi bilinen değerler ve genel kurallar).
    public let scrubber: LogScrubber
    /// Arındırılmış satırların defteri (motorlar; yardımcı süreçlerde nil).
    public let logBook: EngineLogBook?
    /// Madde 119: süreç macOS'un arka plan sınıfında başlatılır (`Process.qualityOfService = .background`). Sınıf
    /// `sandbox-exec`'ten motora geçer (sandbox-exec motoru yerinde çalıştırır) ve görevin bütününe uygulanır: ölçüldü,
    /// `proc_pidinfo` ile görevin zamanlama önceliği 31 yerine 4 (`EnginePriorityTests`). Disk G/Ç'si de kısılır.
    public let backgroundPriority: Bool

    private let process = Process()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let lock = NSLock()
    private var tail = Data()
    /// Henüz satır sonu gelmemiş çıktı (1 standart çıktı, 2 standart hata), arındırılmış.
    private var pending: [Int: String] = [:]
    private var exitHandler: (@Sendable (Int32) -> Void)?
    private var exited = false
    private var exitStatus: Int32 = 0

    /// Tanı için saklanan çıktının en çok uzunluğu.
    public static let tailLimit = 16 << 10
    /// SIGTERM'den sonra beklenen en uzun süre; motor kapanmazsa SIGKILL gönderilir.
    public static let terminateGracePeriod: TimeInterval = 8

    public init(executableURL: URL, arguments: [String], environment: [String: String], workingDirectory: URL? = nil,
                sandboxProfile: URL? = nil, sandboxLauncher: URL = EngineSandbox.launcher,
                scrubber: LogScrubber = LogScrubber(), logBook: EngineLogBook? = nil, backgroundPriority: Bool = false) {
        self.executableURL = executableURL
        self.scrubber = scrubber
        self.logBook = logBook
        self.backgroundPriority = backgroundPriority
        self.arguments = arguments
        self.environment = environment
        self.sandboxProfile = sandboxProfile
        self.sandboxLauncher = sandboxLauncher
        if let sandboxProfile {
            process.executableURL = sandboxLauncher
            process.arguments = ["-f", sandboxProfile.path, executableURL.path] + arguments
        } else {
            process.executableURL = executableURL
            process.arguments = arguments
        }
        process.environment = environment
        if let workingDirectory { process.currentDirectoryURL = workingDirectory }
        if backgroundPriority { process.qualityOfService = .background }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
    }

    /// Motorlara verilen sade ortam: kullanıcı ortamındaki değişkenler (vekil sunucular, dil, kitaplık yolları) sızmaz;
    /// iletiler İngilizce ve kararlıdır (`LC_ALL=C`).
    public static func baseEnvironment(extra: [String: String] = [:]) -> [String: String] {
        let current = ProcessInfo.processInfo.environment
        var environment: [String: String] = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "LC_ALL": "C",
            "LANG": "C",
        ]
        for key in ["HOME", "USER", "LOGNAME", "TMPDIR"] {
            if let value = current[key] { environment[key] = value }
        }
        environment.merge(extra) { _, new in new }
        return environment
    }

    public var pid: Int32 { process.processIdentifier }

    public var isRunning: Bool { process.isRunning }

    /// Motor bittiğinde (beklenmedik çöküş dahil) bir kez çağrılır.
    public func onExit(_ handler: @escaping @Sendable (Int32) -> Void) {
        let run: Bool = lock.withLock {
            if exited { return true }
            exitHandler = handler
            return false
        }
        if run { handler(lock.withLock { exitStatus }) }
    }

    public func start() throws {
        if sandboxProfile != nil, !FileManager.default.isExecutableFile(atPath: sandboxLauncher.path) {
            throw EngineError.sandboxUnavailable
        }
        process.terminationHandler = { [weak self] finished in
            ChildProcessGuard.unregister(finished.processIdentifier)
            guard let self else { return }
            let handler: (@Sendable (Int32) -> Void)? = self.lock.withLock {
                self.exited = true
                self.exitStatus = finished.terminationStatus
                defer { self.exitHandler = nil }
                return self.exitHandler
            }
            handler?(finished.terminationStatus)
        }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            throw EngineError.launchFailed(error.localizedDescription)
        }
        let pid = process.processIdentifier
        ChildProcessGuard.register(pid, name: executableURL.lastPathComponent)
        if !process.isRunning { ChildProcessGuard.unregister(pid) }
        startReader(stdoutPipe, stream: 1)
        startReader(stderrPipe, stream: 2)
    }

    /// Servisin elindeki önceki süreç (aynı anda iki başlatma: aktör beklerken yeniden girildi) durdurulur; beklenmedik
    /// çıkış bildirilmez. Böylece hiçbir motor yetim kalmaz.
    static func replace(_ previous: EngineProcess?, with new: EngineProcess) async {
        guard let previous, previous !== new else { return }
        previous.onExit { _ in }
        await previous.terminate(gracePeriod: 2)
    }

    /// Kum havuzu uygulanamadı (profil hatası, iç içe kum havuzu, motor çalıştırılamadı): sandbox-exec'in kendi
    /// iletisi. Yalnızca süreç bittikten sonra anlamlıdır.
    public var sandboxFailure: String? {
        guard sandboxProfile != nil, !process.isRunning else { return nil }
        let lines = outputTail.split(whereSeparator: \.isNewline).map(String.init).filter { $0.hasPrefix("sandbox-exec:") }
        return lines.isEmpty ? nil : lines.suffix(3).joined(separator: "\n")
    }

    /// Son çıktı (tanı için); görünmez karakterler gösterilirken `OpenSafety.visibleName` ile görünür yapılır.
    public var outputTail: String {
        lock.withLock {
            let partial = pending.keys.sorted().compactMap { pending[$0] }.map { $0 + "\n" }.joined()
            return String(decoding: tail, as: UTF8.self) + partial
        }
    }

    /// Çıktının son birkaç anlamlı satırı.
    public func diagnostic(lines limit: Int = 4) -> String {
        outputTail.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .suffix(limit)
            .joined(separator: "\n")
    }

    /// SIGTERM gönderir (motorlar durumlarını kaydedip çıkar); süre dolarsa SIGKILL. Süreç bitince döner.
    /// - Parameter repeatAfter: Verilirse süreç bu kadar sonra hâlâ çalışıyorsa bir SIGTERM daha gönderilir ve
    ///   `gracePeriod` ondan sonra başlar (transmission-daemon ikinci sinyalde izleyici duyurularını beklemeden çıkar).
    public func terminate(gracePeriod: TimeInterval = EngineProcess.terminateGracePeriod, repeatAfter: TimeInterval? = nil) async {
        guard process.isRunning else { return }
        process.terminate()
        if let repeatAfter {
            let first = Date().addingTimeInterval(repeatAfter)
            while process.isRunning, Date() < first {
                try? await Task.sleep(for: .milliseconds(20))
            }
            if process.isRunning { process.terminate() }
        }
        let deadline = Date().addingTimeInterval(gracePeriod)
        while process.isRunning, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            while process.isRunning { try? await Task.sleep(for: .milliseconds(20)) }
        }
    }

    /// Süreç kendiliğinden bitene kadar bekler (en çok `timeout` saniye). - Returns: Bitti mi?
    @discardableResult
    public func waitUntilExit(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return !process.isRunning
    }

    private func startReader(_ pipe: Pipe, stream: Int) {
        let handle = pipe.fileHandleForReading
        let thread = Thread { [weak self] in
            var splitter = LineSplitter()
            while true {
                let data = handle.availableData
                if data.isEmpty { break }
                let lines = splitter.feed(data)
                self?.append(lines, pending: splitter.pending, stream: stream)
            }
            self?.append(splitter.flush(), pending: nil, stream: stream)
        }
        thread.name = "EngineProcess.reader"
        thread.start()
    }

    /// Satırlar arındırılır, son çıktıya ve deftere eklenir; yarım satır yalnızca son çıktıda (arındırılmış) görünür.
    private func append(_ lines: [String], pending partial: String?, stream: Int) {
        let scrubbed = lines.map(scrubber.scrub)
        let shownPartial = partial.map(scrubber.scrub)
        lock.withLock {
            for line in scrubbed {
                tail.append(Data(line.utf8))
                tail.append(0x0A)
            }
            if tail.count > Self.tailLimit { tail = Data(tail.suffix(Self.tailLimit)) }
            pending[stream] = shownPartial
        }
        logBook?.append(scrubbed)
    }
}

/// Motor başlatma ve yönetim hataları.
public enum EngineError: Error, Equatable, Sendable {
    /// Paketteki (ya da Ayarlar'da seçilen) motor bulunamadı.
    case notFound(EngineKind)
    case launchFailed(String)
    /// Motor başladı ama RPC zamanında yanıt vermedi ya da hemen kapandı; çıktısının son satırları.
    case notResponding(String)
    case invalidPath(String)
    /// `/usr/bin/sandbox-exec` bulunamadı.
    case sandboxUnavailable
    /// Motor kum havuzunda başlatılamadı (sandbox-exec'in iletisi).
    case sandboxFailed(String)
}

/// Yalnızca 127.0.0.1'de boş bir TCP kapısı bulur. Kapı hemen bırakılır; motor kapıyı açamazsa başlatıcı yenisini dener.
public enum LoopbackPort {
    public static func free() -> UInt16? {
        let socketFD = socket(AF_INET, SOCK_STREAM, 0)
        guard socketFD >= 0 else { return nil }
        defer { close(socketFD) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else { return nil }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socketFD, $0, &length) }
        }
        guard named == 0 else { return nil }
        let port = UInt16(bigEndian: address.sin_port)
        return port > 0 ? port : nil
    }

    /// Süreç 127.0.0.1'in bu kapısını kendisi dinliyor mu (`proc_pidinfo`: aynı kullanıcının süreçleri, yönetici izni
    /// gerekmez). Kapı numarası tek başına kanıt değildir: `free()` kapıyı bırakır ve motor onu sonra açar; arada kapıyı
    /// başka bir yerel süreç alıp motor gibi yanıt verebilir. RPC parolası ancak bu doğrulandıktan sonra gönderilir.
    /// Yalnızca tam olarak 127.0.0.1'e bağlı, dinleyen bir IPv4 TCP soketi sayılır: bütün adreslere (0.0.0.0) ya da
    /// yalnızca ::1'e bağlı bir dinleyicide 127.0.0.1'e gelen bağlantıyı başka bir süreç alabilir.
    public static func isListening(_ port: UInt16, pid: Int32) -> Bool {
        guard pid > 0, port > 0 else { return false }
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return false }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 16)
        let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard got > 0 else { return false }
        let loopback = inet_addr("127.0.0.1")
        for fd in fds.prefix(Int(got) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == Int32(SOCKINFO_TCP), info.psi.soi_family == AF_INET else { continue }
            let tcp = info.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == TSI_S_LISTEN, tcp.tcpsi_ini.insi_vflag & UInt8(INI_IPV4) != 0,
                  UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)) == port,
                  tcp.tcpsi_ini.insi_laddr.ina_46.i46a_addr4.s_addr == loopback else { continue }
            return true
        }
        return false
    }
}

/// Torrent eş kapısı (madde 17). "Her açılışta rastgele kapı" uygulamada seçilir ve Transmission'a `peer-port` olarak
/// verilir: Transmission'ın kendi `peer-port-random-on-start`'ı seçtiği kapıyı ayarlarına yazmaz ve sonraki her µTP, DHT,
/// LPD ya da kapı değişikliğinde (`tr_session::setSettings`) ayarlardaki kapıyı yeniden bağlar (4.1.4'te görüldü).
public enum PeerPort {
    /// Transmission'ın rastgele kapı aralığı (`peer-port-random-low/high` varsayılanları).
    public static let randomRange = 49_152...65_535

    /// Aralıktan, bu Mac'te TCP ve UDP için boş bir kapı (bulunamazsa aralıktan herhangi biri).
    public static func random(isAvailable: (Int) -> Bool = PeerPort.isAvailable) -> Int {
        for _ in 0..<64 {
            let port = Int.random(in: randomRange)
            if isAvailable(port) { return port }
        }
        return Int.random(in: randomRange)
    }

    /// Kapı bütün adreslerde TCP ve UDP için boş mu: yalnızca bağlanır ve kapatılır, dinlenmez.
    public static func isAvailable(_ port: Int) -> Bool {
        guard (1...65_535).contains(port) else { return false }
        return [SOCK_STREAM, SOCK_DGRAM].allSatisfy { type in
            let socketFD = socket(AF_INET, type, 0)
            guard socketFD >= 0 else { return false }
            defer { close(socketFD) }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = in_port_t(UInt16(port)).bigEndian
            address.sin_addr = in_addr(s_addr: INADDR_ANY)
            return withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            } == 0
        }
    }
}

/// RPC parolaları için rastgele, URL ve yapılandırma dosyalarında güvenli simgeler.
public enum Secret {
    public static func token(bytes count: Int = 24) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        if status != errSecSuccess {
            for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max) }
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Uygulamanın kendi dosyaları için yalnızca sahibin erişebildiği klasör ve dosyalar.
public enum PrivateFiles {
    @discardableResult
    public static func directory(_ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(url.path, 0o700)
        return url
    }

    /// Dosyayı 0600 izinle atomik olarak yazar (önce geçici dosya, sonra yeniden adlandırma).
    public static func write(_ data: Data, to url: URL) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            let handle = try FileHandle(forWritingTo: temporary)
            try handle.write(contentsOf: data)
            try handle.close()
            if rename(temporary.path, url.path) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }
}
