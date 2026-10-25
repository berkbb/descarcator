// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation
import Testing
@testable import DescarcatorCore

/// Paket kökü (Tests/DescarcatorCoreTests/… → kök).
let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// Gerçek motorlar: projedeki Vendor/<motor>/<ikili> (yoksa DESCARCATOR_<MOTOR> ortam değişkeni).
func vendoredEngine(_ kind: EngineKind) -> URL? {
    let variable = "DESCARCATOR_\(kind.rawValue.uppercased())"
    let candidates = [
        ProcessInfo.processInfo.environment[variable],
        packageRoot.appendingPathComponent("Vendor/\(kind.rawValue)/\(kind.executableName)").path,
    ].compactMap { $0 }
    return candidates.map { URL(fileURLWithPath: $0) }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
}

/// Her test için ayrı, sonunda silinen geçici klasör (realpath'li).
final class Workspace: @unchecked Sendable {
    let root: URL

    init(_ name: String = "DescarcatorTest") throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = DownloadTrash.resolved(base)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func url(_ path: String) -> URL { root.appendingPathComponent(path) }

    @discardableResult
    func write(_ path: String, _ data: Data) throws -> URL {
        let url = url(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    @discardableResult
    func mkdir(_ path: String) throws -> URL {
        let url = url(path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// Tekrarlanabilir rastgele veri (testler deterministik kalsın).
func pseudoRandomData(count: Int, seed: UInt64 = 42) -> Data {
    var state = seed
    var data = Data(capacity: count)
    for _ in 0..<count {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        data.append(UInt8(truncatingIfNeeded: state >> 33))
    }
    return data
}

/// Koşul gerçekleşene kadar bekler (en çok `timeout` saniye).
func eventually(timeout: TimeInterval = 30, _ condition: () async throws -> Bool) async rethrows -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if try await condition() { return true }
        try? await Task.sleep(for: .milliseconds(200))
    }
    return try await condition()
}

/// Tek dosyalık, izleyicisiz bir .torrent üretir (BitTorrent v1 bencode).
enum TorrentFixture {
    static func make(name: String, data: Data, pieceLength: Int = 16 << 10) -> Data {
        var pieces = Data()
        var offset = 0
        while offset < data.count {
            let end = min(offset + pieceLength, data.count)
            pieces.append(contentsOf: Insecure.SHA1.hash(data: data[offset..<end]))
            offset = end
        }
        // Bencode sözlük anahtarları sıralıdır.
        var info = Data("d".utf8)
        info += string("length") + integer(data.count)
        info += string("name") + string(name)
        info += string("piece length") + integer(pieceLength)
        info += string("pieces") + bytes(pieces)
        info += Data("e".utf8)
        var torrent = Data("d".utf8)
        torrent += string("created by") + string("DescarcatorTests")
        torrent += string("info") + info
        torrent += Data("e".utf8)
        return torrent
    }

    static func infoHash(of torrent: Data, name: String, data: Data, pieceLength: Int = 16 << 10) -> String {
        // Bilgi sözlüğü yeniden üretilip özetlenir (make ile aynı bayt dizisi).
        var pieces = Data()
        var offset = 0
        while offset < data.count {
            let end = min(offset + pieceLength, data.count)
            pieces.append(contentsOf: Insecure.SHA1.hash(data: data[offset..<end]))
            offset = end
        }
        var info = Data("d".utf8)
        info += string("length") + integer(data.count)
        info += string("name") + string(name)
        info += string("piece length") + integer(pieceLength)
        info += string("pieces") + bytes(pieces)
        info += Data("e".utf8)
        return Insecure.SHA1.hash(data: info).map { String(format: "%02x", $0) }.joined()
    }

    private static func string(_ text: String) -> Data { bytes(Data(text.utf8)) }
    private static func bytes(_ data: Data) -> Data { Data("\(data.count):".utf8) + data }
    private static func integer(_ value: Int) -> Data { Data("i\(value)e".utf8) }
}

/// Sahte RPC taşıyıcısı: istekleri kaydeder ve sırayla hazır yanıtlar döndürür.
final class FakeTransport: RPCTransport, @unchecked Sendable {
    struct Request {
        let url: URL
        let headers: [String: String]
        let body: JSONValue
    }

    private let lock = NSLock()
    private var responses: [HTTPResponse]
    private(set) var requests: [Request] = []

    init(_ responses: [HTTPResponse]) { self.responses = responses }

    static func json(_ value: JSONValue, status: Int = 200, headers: [String: String] = [:]) -> HTTPResponse {
        HTTPResponse(status: status, headers: headers, body: (try? value.data()) ?? Data())
    }

    func post(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) async throws -> HTTPResponse {
        try lock.withLock {
            requests.append(Request(url: url, headers: headers, body: (try? JSONValue.decode(body)) ?? .null))
            guard !responses.isEmpty else { throw RPCError.unreachable("no response") }
            return responses.removeFirst()
        }
    }

    var recorded: [Request] { lock.withLock { requests } }
}

/// Testlere özel anahtar zinciri: giriş anahtar zincirine dokunulmaz, arama listesine eklenmez, kendiliğinden kilitlenmez.
/// Parolası komut satırına değil `security -i`'nin girdisine yazılır.
final class TemporaryKeychain: @unchecked Sendable {
    let url: URL

    init(in directory: URL) throws {
        url = directory.appendingPathComponent("test-\(UUID().uuidString).keychain")
        try Self.security("create-keychain -p \(Secret.token()) \"\(url.path)\"\nset-keychain-settings \"\(url.path)\"\n")
        // "…/Library/Keychains/" içinde security dosyaya "-db" ekler (giriş anahtar zincirinin deseni).
        guard FileManager.default.fileExists(atPath: url.path) || FileManager.default.fileExists(atPath: url.path + "-db") else {
            throw CocoaError(.fileNoSuchFile)
        }
    }

    func delete() { try? Self.security("delete-keychain \"\(url.path)\"\n") }

    private static func security(_ input: String) throws {
        let process = Process()
        process.executableURL = RcloneKeychain.tool
        process.arguments = ["-i"]
        let pipe = Pipe()
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        try pipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try pipe.fileHandleForWriting.close()
        process.waitUntilExit()
    }
}

/// Testlerin kum havuzu (madde 1): kişisel verileri korunan ev klasörü çalışma alanındaki sahte bir klasördür (gerçek
/// `~/.ssh` ya da anahtar zincirlerine hiç dokunulmaz); profiller çalışma alanına yazılır.
func testSandbox(_ workspace: Workspace, writable: [URL] = [], readable: [URL] = [], privateFolders: [URL] = [],
                 launcher: URL = EngineSandbox.launcher) -> SandboxSetup {
    SandboxSetup(profileDirectory: workspace.url("sandbox-profiles"), home: workspace.url("home"), privateFolders: privateFolders,
                 writableFolders: writable, readableItems: readable, launcher: launcher)
}

/// Süreç bir kum havuzunda mı (`sandbox_check(pid, NULL, 0)`; yalnızca testlerde kullanılan özel bir libSystem işlevi).
func isSandboxed(_ pid: pid_t) -> Bool {
    typealias Check = @convention(c) (pid_t, UnsafePointer<CChar>?, Int32) -> Int32
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_check") else { return false }
    return unsafeBitCast(symbol, to: Check.self)(pid, nil, 0) == 1
}

/// Sürecin çalıştırdığı programın adı (`proc_name`): sandbox-exec motoru yerinde çalıştırdıysa motorun adıdır.
func processName(_ pid: pid_t) -> String {
    var buffer = [CChar](repeating: 0, count: 256)
    let length = proc_name(pid, &buffer, UInt32(buffer.count))
    return length > 0 ? String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : ""
}

/// İş parçacıkları arasında paylaşılan sayaç.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

func posixPermissions(_ url: URL) -> Int? {
    ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber)?.intValue
}
