// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing
@testable import DescarcatorCore

/// Motorun RPC kapısı numarasıyla değil, dinleyen süreçle doğrulanır: `LoopbackPort.free()` kapıyı bırakır, motor onu sonra
/// açar; arada kapıyı başka bir yerel süreç alabilir. Başlatıcı, başlattığı süreç 127.0.0.1'in o kapısını dinlemeden hiçbir
/// RPC isteği (ve onunla RPC parolasını) göndermez.
@Suite struct EngineLaunchTests {
    /// 127.0.0.1 (ya da verilen adres) üzerinde dinleyen bir soket; kapı 0 ise çekirdek seçer.
    static func listener(family: Int32 = AF_INET, address: String = "127.0.0.1", port: UInt16 = 0) throws -> (fd: Int32, port: UInt16) {
        let fd = socket(family, SOCK_STREAM, 0)
        try #require(fd >= 0)
        var bound: Int32 = -1
        var chosen: UInt16 = 0
        if family == AF_INET {
            var name = sockaddr_in()
            name.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            name.sin_family = sa_family_t(AF_INET)
            name.sin_port = port.bigEndian
            name.sin_addr = in_addr(s_addr: inet_addr(address))
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            bound = withUnsafeMutablePointer(to: &name) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0 ? getsockname(fd, $0, &length) : -1 }
            }
            chosen = UInt16(bigEndian: name.sin_port)
        } else {
            var name = sockaddr_in6()
            name.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            name.sin6_family = sa_family_t(AF_INET6)
            name.sin6_port = port.bigEndian
            #expect(inet_pton(AF_INET6, address, &name.sin6_addr) == 1)
            var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
            bound = withUnsafeMutablePointer(to: &name) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0 ? getsockname(fd, $0, &length) : -1 }
            }
            chosen = UInt16(bigEndian: name.sin6_port)
        }
        guard bound == 0, listen(fd, 4) == 0 else {
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return (fd, chosen)
    }

    /// Yalnızca sürecin kendi, 127.0.0.1'e bağlı ve dinleyen TCP soketi sayılır.
    @Test func listeningIsProvenByTheProcessOwnLoopbackSocket() throws {
        let own = try Self.listener()
        defer { close(own.fd) }
        #expect(LoopbackPort.isListening(own.port, pid: getpid()))
        #expect(!LoopbackPort.isListening(own.port, pid: 0) && !LoopbackPort.isListening(own.port, pid: -1))

        // Aynı kapıyı dinlemeyen başka bir süreç (kapı numarası kanıt değildir).
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/bin/sleep")
        other.arguments = ["30"]
        try other.run()
        defer { other.terminate() }
        #expect(!LoopbackPort.isListening(own.port, pid: other.processIdentifier))

        // Bağlanmış ama dinlemeyen soket, bütün adreslere (0.0.0.0) bağlı dinleyici ve yalnızca ::1 dinleyicisi sayılmaz:
        // 127.0.0.1'e gelen bağlantıyı başka bir süreç alabilir.
        guard let free = LoopbackPort.free() else { return }
        #expect(!LoopbackPort.isListening(free, pid: getpid()))
        if let wildcard = try? Self.listener(address: "0.0.0.0") {
            defer { close(wildcard.fd) }
            #expect(!LoopbackPort.isListening(wildcard.port, pid: getpid()))
        }
        if let six = try? Self.listener(family: AF_INET6, address: "::1") {
            defer { close(six.fd) }
            #expect(!LoopbackPort.isListening(six.port, pid: getpid()))
        }
    }

    /// Kapıyı başka bir süreç (burada testin kendisi) dinliyor ve her isteği yanıtlayacak: başlatıcı ona hiç sormaz, motoru
    /// başlamış saymaz.
    @Test func launchNeverAsksAListenerThatIsNotTheStartedProcess() async throws {
        let impostor = try Self.listener()
        defer { close(impostor.fd) }
        let asked = Counter()
        let processes = Started()
        await #expect(throws: EngineError.self) {
            _ = try await EngineLaunch.start(
                makeProcess: { _ in
                    let process = EngineProcess(executableURL: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"],
                                                environment: EngineProcess.baseEnvironment())
                    processes.add(process)
                    return process
                },
                makeClient: { $0 },
                isReady: { _ in
                    asked.increment()
                    return true
                },
                timeout: 0.5,
                pickPort: { impostor.port }
            )
        }
        #expect(asked.value == 0, "the RPC secret would have gone to another process \(asked.value) time(s)")
        #expect(processes.all.count == EngineLaunch.attempts && processes.all.allSatisfy { !$0.isRunning }, "no engine is left behind")
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }

    final class Started: @unchecked Sendable {
        private let lock = NSLock()
        private var processes: [EngineProcess] = []
        func add(_ process: EngineProcess) { lock.withLock { processes.append(process) } }
        var all: [EngineProcess] { lock.withLock { processes } }
    }
}
