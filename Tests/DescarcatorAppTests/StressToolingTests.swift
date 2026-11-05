// SPDX-License-Identifier: GPL-3.0-only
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

// MARK: Yoklayıcının taraması

/// `StressProbe.swift`'in `find` taramasının belirtimi (madde 444): uzun listeler atlanır, yalnızca aktarım listesinin
/// satırlarına inilir. Yoklayıcı aynı kuralı AX öğeleri üzerinde uygular; burada sahte bir ağaçta sınanır.
struct StressProbeScan {
    static let skipped: Set<String> = ["AXOutline", "AXTable", "AXRow", "AXMenuBar"]
    static let scannedLists: Set<String> = ["descarcator.transfers"]
    static let maxDepth = 25

    struct Node {
        var role: String
        var identifier = ""
        var children: [Node] = []
    }

    static func descends(role: String, identifier: String, insideScannedList: Bool) -> Bool {
        guard skipped.contains(role) else { return true }
        guard role != "AXMenuBar" else { return false }
        return insideScannedList || scannedLists.contains(identifier)
    }

    static func find(_ identifier: String, in window: Node) -> Node? {
        func walk(_ node: Node, _ depth: Int, inside: Bool) -> Node? {
            guard depth < maxDepth else { return nil }
            if node.identifier == identifier { return node }
            guard descends(role: node.role, identifier: node.identifier, insideScannedList: inside) else { return nil }
            let entering = inside || scannedLists.contains(node.identifier)
            for child in node.children { if let found = walk(child, depth + 1, inside: entering) { return found } }
            return nil
        }
        return walk(window, 0, inside: false)
    }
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

    // MARK: Yoklayıcının taraması

    /// Madde 444: satır düğmeleri aktarım listesinin satırlarındadır; kimlik listenin kendisinde ya da onu saran kaydırma
    /// alanında olsa da bulunur. Başka listelerin satırlarına ve menü çubuğuna inilmez, derinlik sınırı korunur.
    @Test func probeScansOnlyTheTransferList() {
        typealias Node = StressProbeScan.Node
        func row(_ button: String) -> Node {
            Node(role: "AXRow", children: [Node(role: "AXCell", children: [Node(role: "AXGroup", children: [
                Node(role: "AXButton", identifier: button), Node(role: "AXButton", identifier: "descarcator.transfer.remove"),
            ])])])
        }
        let history = Node(role: "AXScrollArea", children: [Node(role: "AXTable", identifier: "descarcator.history.list", children: [
            Node(role: "AXRow", children: [Node(role: "AXButton", identifier: "descarcator.history.reveal")]),
        ])])
        let menuBar = Node(role: "AXMenuBar", children: [Node(role: "AXMenuItem", identifier: "descarcator.menu.item")])
        // Kimlik anahattın kendisinde.
        let onOutline = Node(role: "AXWindow", children: [menuBar, history, Node(role: "AXSplitGroup", children: [
            Node(role: "AXScrollArea", children: [Node(role: "AXOutline", identifier: "descarcator.transfers", children: [row("descarcator.transfer.toggle")])]),
        ])])
        // Kimlik anahattı saran kaydırma alanında, anahattın kimliği yok.
        let onScrollArea = Node(role: "AXWindow", children: [Node(role: "AXScrollArea", identifier: "descarcator.transfers", children: [
            Node(role: "AXTable", children: [row("descarcator.transfer.toggle")]),
        ])])
        for window in [onOutline, onScrollArea] {
            #expect(StressProbeScan.find("descarcator.transfer.toggle", in: window)?.role == "AXButton")
            #expect(StressProbeScan.find("descarcator.transfer.remove", in: window)?.role == "AXButton")
        }
        #expect(StressProbeScan.find("descarcator.history.reveal", in: onOutline) == nil, "başka listelerin satırları taranmaz")
        #expect(StressProbeScan.find("descarcator.menu.item", in: onOutline) == nil)
        #expect(StressProbeScan.find("descarcator.history.list", in: onOutline) != nil, "listenin kendi kimliği bulunur")
        // Önceki kural (her anahat, tablo ve satır atlanır) satır düğmelerine hiç ulaşmıyordu.
        #expect(!StressProbeScan.descends(role: "AXRow", identifier: "", insideScannedList: false))
        #expect(!StressProbeScan.descends(role: "AXMenuBar", identifier: "descarcator.transfers", insideScannedList: true))
        // Derinlik sınırı korunur.
        var deep = Node(role: "AXButton", identifier: "descarcator.transfer.toggle")
        for _ in 0..<StressProbeScan.maxDepth { deep = Node(role: "AXGroup", children: [deep]) }
        #expect(StressProbeScan.find("descarcator.transfer.toggle", in: deep) == nil)
    }

    /// Yoklayıcı, betik ve görünüm aynı kimlikleri kullanır: belirtim `StressProbe.swift`'teki kuralla birebir, liste ve satır
    /// düğmelerinin kimlikleri `TransferListView`'da, betik onlara basar.
    @Test func probeScriptAndViewAgreeOnTheTransferListIdentifiers() throws {
        let probe = try String(contentsOf: packageRoot.appendingPathComponent("Scripts/dev/StressProbe.swift"), encoding: .utf8)
        let script = try String(contentsOf: packageRoot.appendingPathComponent("Scripts/dev/stress-test.sh"), encoding: .utf8)
        let view = try String(contentsOf: packageRoot.appendingPathComponent("Sources/Descarcator/Views/TransferListView.swift"), encoding: .utf8)
        for line in [
            #"let skipped: Set<String> = ["AXOutline", "AXTable", "AXRow", "AXMenuBar"]"#,
            #"let scannedLists: Set<String> = ["descarcator.transfers"]"#,
            "    guard skipped.contains(role) else { return true }",
            #"    guard role != "AXMenuBar" else { return false }"#,
            "    return insideScannedList || scannedLists.contains(identifier)",
            "        guard depth < \(StressProbeScan.maxDepth) else { return nil }",
            "        let entering = inside || scannedLists.contains(own)",
        ] {
            #expect(probe.contains(line), "\(line)")
        }
        #expect(view.contains(#".accessibilityIdentifier("descarcator.transfers")"#))
        for identifier in ["descarcator.transfer.toggle", "descarcator.transfer.remove"] {
            #expect(view.contains(#"identifier: "\#(identifier)""#) && script.contains("press \(identifier)"), "\(identifier)")
        }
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
