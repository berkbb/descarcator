// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Network
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Yalnızca 127.0.0.1: adı yalnızca aralıksız GET'te veren sunucu (madde 82'nin son ad boşluğu). HEAD ve `Range` GET'i
/// ad vermez (ad sorusu boş döner); aralıksız GET "a:b?.txt" der. İlk aralıksız GET başlıkları ve ilk 16 KiB'ı gönderip
/// bağlantıyı açık tutar (indirme yenilemeden önce bitemez); sonrakiler bütün dosyayı gönderir.
final class Z703DispositionServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "descarcator.tests.z703-disposition")
    private(set) var port: UInt16 = 0
    let payload: Data
    private let lock = NSLock()
    private var seen: [String] = []
    private var held: [NWConnection] = []

    init(payload: Data) throws {
        self.payload = payload
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    /// Yanıtlanan istekler ("HEAD /z703/file.bin", "GET /z703/file.bin range" gibi).
    var requests: [String] { lock.withLock { seen } }
    /// Aralıksız GET sayısı (her biri aria2'nin bir indirme başlatması).
    var plainGets: Int { requests.filter { $0.hasPrefix("GET ") && !$0.hasSuffix(" range") }.count }

    var url: String { "http://127.0.0.1:\(port)/z703/file.bin" }

    func start() async throws {
        let queue = self.queue
        listener.newConnectionHandler = { [self] connection in self.serve(connection, queue: queue) }
        port = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            let resumed = Counter()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: if resumed.next() == 0 { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error): if resumed.next() == 0 { continuation.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
        for connection in lock.withLock({ held }) { connection.cancel() }
    }

    private final class Buffer: @unchecked Sendable {
        var data = Data()
        var answered = false
    }

    private func serve(_ connection: NWConnection, queue: DispatchQueue) {
        connection.start(queue: queue)
        let buffer = Buffer()
        @Sendable func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, complete, error in
                if let data { buffer.data.append(data) }
                if !buffer.answered, let answer = respond(to: buffer.data) {
                    buffer.answered = true
                    if answer.holds {
                        // Gövdenin ilk parçası gider, bağlantı açık kalır: aria2 indirmeyi kaldırınca kapanır.
                        lock.withLock { held.append(connection) }
                        connection.send(content: answer.response, completion: .contentProcessed { _ in })
                    } else {
                        connection.send(content: answer.response, completion: .contentProcessed { _ in connection.cancel() })
                        return
                    }
                }
                if complete || error != nil {
                    connection.cancel()
                } else {
                    receive()
                }
            }
        }
        receive()
    }

    /// - Returns: Yanıt ve bağlantının açık tutulup tutulmadığı; istek henüz tamam değilse nil.
    private func respond(to request: Data) -> (response: Data, holds: Bool)? {
        guard let end = request.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: request[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let words = (lines.first ?? "").split(separator: " ").map(String.init)
        let method = words.first ?? "GET"
        let path = words.count > 1 ? words[1] : "/"
        let range = lines.dropFirst().first { $0.lowercased().hasPrefix("range:") }
        let first = lock.withLock { () -> Bool in
            seen.append("\(method) \(path)" + (range == nil ? "" : " range"))
            return method == "GET" && range == nil && !seen.dropLast().contains { $0.hasPrefix("GET ") && !$0.hasSuffix(" range") }
        }
        guard path == "/z703/file.bin" else { return (reply("404 Not Found", Data(), method: method, extra: ""), false) }
        if method == "HEAD" { return (reply("200 OK", payload, method: method, extra: "Accept-Ranges: bytes\r\n"), false) }
        if let spec = range?.split(separator: "=").last {
            let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
            if let start = Int(parts.first ?? ""), start < payload.count {
                let end = min(payload.count - 1, parts.count > 1 ? Int(parts[1]) ?? payload.count - 1 : payload.count - 1)
                return (reply("206 Partial Content", payload.subdata(in: start..<(end + 1)), method: method,
                              extra: "Content-Range: bytes \(start)-\(end)/\(payload.count)\r\nAccept-Ranges: bytes\r\n"), false)
            }
        }
        let named = "Content-Disposition: attachment; filename=\"a:b?.txt\"\r\nAccept-Ranges: bytes\r\n"
        guard first else { return (reply("200 OK", payload, method: method, extra: named), false) }
        let full = reply("200 OK", payload, method: method, extra: named)
        return (full.prefix(full.count - payload.count + 16_384), true)
    }

    private func reply(_ status: String, _ body: Data, method: String, extra: String) -> Data {
        let head = "HTTP/1.1 \(status)\r\nContent-Type: application/octet-stream\r\nContent-Length: \(body.count)\r\n\(extra)Connection: close\r\n\r\n"
        return Data(head.utf8) + (method == "HEAD" ? Data() : body)
    }
}

/// Madde 82'nin son ad boşluğu: adı yalnızca aralıksız GET'te gelen indirme FAT32'ye uygun adla bir kez yeniden eklenir.
@Suite(.serialized) @MainActor struct Z703PortableRestartAppTests {
    /// Gerçek FAT32 disk görüntüsü ve gerçek aria2: ad sorusu boş döner, aria2 "a:b?.txt" adıyla başlar; uygulama onu veri
    /// yazmadan kaldırır, yalnızca o yarım dosyayı (ve `.aria2`'sini) testin Çöp Sepeti'ne taşır ve "a_b_.txt" ile bir kez
    /// yeniden ekler. Dosya doğru baytlarla iner; görüntü sonunda çıkarılır.
    @Test func z703AGetOnlyNameRestartsOnceUnderAPortableNameOnFat32() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let disk = try await AppTestDiskImage(in: fixture.root.appendingPathComponent("images", isDirectory: true), megabytes: 40,
                                              fileSystem: "MS-DOS FAT32", prefix: "DescFAT")
        defer { await disk.cleanUp() }
        let model = fixture.model
        await model.launch()
        let payload = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 11 &+ 5) })
        let server = try Z703DispositionServer(payload: payload)
        try await server.start()
        defer { server.stop() }
        let mount = try #require(disk.mountPoint)
        #expect(model.destinationFileSystem(of: mount) == .fat)
        let target = mount.appendingPathComponent("Indirilenler", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        // HEAD ve tek baytlık GET adı vermez: eklemede `out` yoktur.
        #expect(await ServerFileName.names(for: [server.url], proxy: nil).isEmpty)

        let link = try #require(LinkClassifier.classify(server.url))
        #expect(await model.add([link], directory: target).isEmpty)
        #expect(await waitUntil(model, timeout: 90) {
            model.transfers.count == 1 && model.transfers.allSatisfy { $0.status == .completed }
        }, "\(model.transfers.map { ($0.name, $0.status) }) \(server.requests)")
        let names = try FileManager.default.contentsOfDirectory(atPath: target.path).filter { !$0.hasPrefix("._") }.sorted()
        #expect(names == ["a_b_.txt"], "\(names)")
        #expect(try Data(contentsOf: target.appendingPathComponent("a_b_.txt")) == payload)
        // Tam bir yeniden başlatma: sunucu iki aralıksız GET gördü, kaydın zaman çizelgesinde tek "yeniden eklendi" var.
        #expect(server.plainGets == 2, "\(server.requests)")
        let id = try #require(model.transfers.first?.id)
        let record = try #require(model.records[id])
        #expect(record.portableRestart == true)
        #expect(record.timeline?.filter { $0.kind == .restarted }.count == 1, "\(record.timeline ?? [])")
        #expect(model.shownToasts.contains(fixture.settings.t(.toastDiskRenamed, OpenSafety.visibleName("a:b?.txt"),
                                                              OpenSafety.visibleName("a_b_.txt"))), "\(model.shownToasts)")
        // Yalnızca yarım dosya ve denetim dosyası taşındı (testin Çöp Sepeti; adın önünde UUID ve "-").
        let trash = fixture.root.appendingPathComponent("Trash.test", isDirectory: true)
        let trashed = ((try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? []).map { String($0.dropFirst(37)) }
            .filter { !$0.hasPrefix("._") }
        #expect(trashed.contains("a:b?.txt") && Set(trashed).isSubset(of: ["a:b?.txt", "a:b?.txt.aria2"]), "\(trashed)")
        await fixture.shutdown()
        await disk.cleanUp()
        #expect(!(await AppTestDiskImage.attachedTestImages()).contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }
}
