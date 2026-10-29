// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 135, 4. bölüm: `Scripts/dev/stress-test.sh` kurulu uygulamayı erişilebilirlik kimlikleriyle sürer (gerçek uygulama
/// başlatılamadığı için burada denenmez). Betiğin uygulamadan bağımsız denetlenebilen parçaları — argüman çözümleme, kendi
/// başlattığı loopback sunucusu ve rapor — buradaki `StressArguments`, `LoopbackFileServer` ve `StressReport` türleriyle
/// belirtilir ve sınanır; betik ve `StressProbe.swift` aynı sözleşmeyi izler.

// MARK: Argüman çözümleme

/// `stress-test.sh`'in argümanları. Betik bunu kabuk içinde aynen uygular; buradaki tür sözleşmenin belirtimidir.
struct StressArguments: Equatable {
    var appPath: String?
    var links = 500
    var runApp = true
    var seed: UInt64 = 0x0135_DE5C_A2CA_7012
    var help = false

    enum Failure: Error, Equatable { case missingValue(String), notANumber(String), unknown(String) }

    static func parse(_ arguments: [String]) throws -> StressArguments {
        var result = StressArguments()
        var index = 0
        func value(_ flag: String) throws -> String {
            index += 1
            guard index < arguments.count else { throw Failure.missingValue(flag) }
            return arguments[index]
        }
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--app": result.appPath = try value(argument)
            case "--links":
                let text = try value(argument)
                guard let number = Int(text), number > 0 else { throw Failure.notANumber(text) }
                result.links = number
            case "--seed":
                let text = try value(argument)
                let parsed = text.lowercased().hasPrefix("0x") ? UInt64(text.dropFirst(2).replacingOccurrences(of: "_", with: ""), radix: 16) : UInt64(text)
                guard let seed = parsed else { throw Failure.notANumber(text) }
                result.seed = seed
            case "--skip-app": result.runApp = false
            case "-h", "--help": result.help = true
            default: throw Failure.unknown(argument)
            }
            index += 1
        }
        return result
    }
}

// MARK: Loopback dosya sunucusu

/// Betiğin kendi başlattığı sunucunun karşılığı: yalnızca 127.0.0.1'e bağlanır, geçici bir klasördeki sahte dosyaları sunar,
/// başka hiçbir yere çıkmaz. Stres turu bağlantıları buradan üretir (kullanıcının gerçek sunucuları ya da ağı hiç kullanılmaz).
final class LoopbackFileServer: @unchecked Sendable {
    let port: UInt16
    private let listener: FileHandle
    private let directory: URL
    private let queue = DispatchQueue(label: "descarcator.stress.loopback")
    private var running = true

    init(serving directory: URL) throws {
        self.directory = directory
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1") // yalnızca loopback
        address.sin_port = 0
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.EADDRNOTAVAIL) }
        var reuse: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(descriptor, 16) == 0 else { close(descriptor); throw POSIXError(.EADDRINUSE) }
        var bound4 = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound4) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) } }
        port = bound4.sin_port.bigEndian
        listener = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        queue.async { [weak self] in self?.accept(descriptor) }
    }

    func url(_ name: String) -> String { "http://127.0.0.1:\(port)/\(name)" }

    func stop() {
        running = false
        try? listener.close()
    }

    deinit { stop() }

    private func accept(_ descriptor: Int32) {
        while running {
            let client = Darwin.accept(descriptor, nil, nil)
            guard client >= 0 else { if running { continue } else { return } }
            var request = [UInt8](repeating: 0, count: 4096)
            let count = read(client, &request, request.count)
            let line = count > 0 ? String(decoding: request.prefix(Int(count)), as: UTF8.self) : ""
            respond(client, requestLine: line.split(separator: "\r\n", omittingEmptySubsequences: true).first.map(String.init) ?? "")
            close(client)
        }
    }

    private func respond(_ client: Int32, requestLine: String) {
        let parts = requestLine.split(separator: " ")
        let rawPath = parts.count >= 2 ? String(parts[1]) : "/"
        let name = String((rawPath.removingPercentEncoding ?? rawPath).drop(while: { $0 == "/" }))
        let file = directory.appendingPathComponent(name.isEmpty ? "_" : name).standardizedFileURL
        // Klasörün dışına çıkan yollar reddedilir (yol tırmanması).
        if name.contains(".."), !file.path.hasPrefix(directory.standardizedFileURL.path) {
            write(client, "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n")
            return
        }
        guard let data = try? Data(contentsOf: file) else {
            write(client, "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n")
            return
        }
        write(client, "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n")
        data.withUnsafeBytes { _ = Darwin.write(client, $0.baseAddress, data.count) }
    }

    private func write(_ client: Int32, _ text: String) {
        let bytes = Array(text.utf8)
        _ = bytes.withUnsafeBytes { Darwin.write(client, $0.baseAddress, bytes.count) }
    }
}

// MARK: Rapor

/// Stres turunun raporu: geçen ve kalan denetimler, en kötü arayüz yanıt süresi, bellek büyümesi, çökme ve ortada kalan motorlar.
struct StressReport {
    private(set) var passed = 0
    private(set) var failed = 0
    private(set) var lines: [String] = []

    mutating func pass(_ message: String) { passed += 1; lines.append("  ✔ \(message)") }
    mutating func fail(_ message: String) { failed += 1; lines.append("  ✘ \(message)") }

    /// Bir ölçümü eşiğe göre değerlendirir (en kötü yanıt süresi, bellek büyümesi).
    mutating func check(_ condition: Bool, pass passMessage: String, fail failMessage: String) {
        condition ? pass(passMessage) : fail(failMessage)
    }

    var succeeded: Bool { failed == 0 }
    var summary: String { succeeded ? "✓ Stress round passed" : "✘ Stress round: \(failed) problem(s)" }
    var exitCode: Int32 { failed == 0 ? 0 : 1 }
    var text: String { (lines + [summary]).joined(separator: "\n") }
}

@Suite struct StressToolingTests {
    // MARK: Argümanlar

    @Test func argumentsParseEveryFlag() throws {
        #expect(try StressArguments.parse([]) == StressArguments())
        var expected = StressArguments(appPath: "/Applications/Descarcator.app", links: 2_000, runApp: false, seed: 0x5EED, help: false)
        #expect(try StressArguments.parse(["--app", "/Applications/Descarcator.app", "--links", "2000", "--seed", "0x5EED", "--skip-app"]) == expected)
        expected = StressArguments(help: true)
        #expect(try StressArguments.parse(["--help"]) == expected)
        #expect(try StressArguments.parse(["-h"]).help)
        #expect(try StressArguments.parse(["--seed", "42"]).seed == 42)
        #expect(throws: StressArguments.Failure.unknown("--nope")) { try StressArguments.parse(["--nope"]) }
        #expect(throws: StressArguments.Failure.missingValue("--links")) { try StressArguments.parse(["--links"]) }
        #expect(throws: StressArguments.Failure.notANumber("x")) { try StressArguments.parse(["--links", "x"]) }
        #expect(throws: StressArguments.Failure.notANumber("0")) { try StressArguments.parse(["--links", "0"]) }
    }

    // MARK: Loopback sunucusu

    @Test func loopbackServerServesOnlyItsFilesOnLoopback() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stress-loopback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let payload = Data((0..<10_000).map { UInt8($0 & 0xFF) })
        try payload.write(to: directory.appendingPathComponent("file-1.bin"))
        let server = try LoopbackFileServer(serving: directory)
        defer { server.stop() }
        #expect(server.url("file-1.bin").hasPrefix("http://127.0.0.1:"))

        func fetch(_ name: String) async throws -> (Int, Data) {
            let (data, response) = try await URLSession(configuration: .ephemeral).data(from: URL(string: server.url(name))!)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        }
        let (status, data) = try await fetch("file-1.bin")
        #expect(status == 200 && data == payload)
        let missing = try await fetch("missing.bin").0
        #expect(missing == 404)
        let climb = try await fetch("../../etc/hosts").0
        #expect(climb == 403 || climb == 404)
    }

    // MARK: Rapor

    @Test func reportCountsAndFormats() {
        var report = StressReport()
        report.pass("500 links added")
        report.check(true, pass: "UI stayed responsive (worst 120 ms)", fail: "UI froze")
        #expect(report.succeeded && report.exitCode == 0)
        report.check(false, pass: "no leftover engines", fail: "2 leftover engines")
        report.fail("new crash report")
        #expect(!report.succeeded && report.exitCode == 1 && report.failed == 2)
        #expect(report.text.contains("✔ 500 links added") && report.text.contains("✘ new crash report"))
        #expect(report.text.hasSuffix("✘ Stress round: 2 problem(s)"))
    }
}
