// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Network
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Yalnızca 127.0.0.1: adı yalnızca GET yanıtında veren üç sunucu yolu (aria2 1.37.0 bu üçünde de adı GET yanıtından alır;
/// kendi GET'inde `Range` yoktur, ölçüldü 2026-11-07):
/// - `/z604/bare`: HEAD'de `Content-Disposition` yok; GET "a:b?.txt" der (madde 391'in durumu).
/// - `/z604/nameless`: HEAD'de adsız `Content-Disposition: attachment`; GET "c:d*.txt" der.
/// - `/z604/empty`: boş dosya; HEAD'de ad yok, `Range` GET'i 416 alır, aralıksız GET "e<f>.txt" der.
final class Z604DispositionServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "descarcator.tests.z604-disposition")
    private(set) var port: UInt16 = 0
    let payload: Data
    private let lock = NSLock()
    private var seen: [String] = []

    init(payload: Data) throws {
        self.payload = payload
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    /// Yanıtlanan istekler ("HEAD /z604/bare", "GET /z604/empty range" gibi).
    var requests: [String] { lock.withLock { seen } }

    func url(_ path: String) -> String { "http://127.0.0.1:\(port)/z604/\(path)" }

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

    func stop() { listener.cancel() }

    private final class Buffer: @unchecked Sendable { var data = Data() }

    private func serve(_ connection: NWConnection, queue: DispatchQueue) {
        connection.start(queue: queue)
        let buffer = Buffer()
        @Sendable func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, complete, error in
                if let data { buffer.data.append(data) }
                if let response = respond(to: buffer.data) {
                    connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
                } else if complete || error != nil {
                    connection.cancel()
                } else {
                    receive()
                }
            }
        }
        receive()
    }

    private func respond(to request: Data) -> Data? {
        guard let end = request.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: request[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let words = (lines.first ?? "").split(separator: " ").map(String.init)
        let method = words.first ?? "GET"
        let path = words.count > 1 ? words[1] : "/"
        let range = lines.dropFirst().first { $0.lowercased().hasPrefix("range:") }
        lock.withLock { seen.append("\(method) \(path)" + (range == nil ? "" : " range")) }
        let head = method == "HEAD"
        switch path {
        case "/z604/bare":
            return content(payload, method: method, range: range, disposition: head ? nil : "attachment; filename=\"a:b?.txt\"")
        case "/z604/nameless":
            return content(payload, method: method, range: range, disposition: head ? "attachment" : "attachment; filename=\"c:d*.txt\"")
        case "/z604/empty":
            if !head, range != nil { return reply("416 Range Not Satisfiable", Data(), method: method, extra: "Content-Range: bytes */0\r\n") }
            return reply("200 OK", Data(), method: method, extra: head ? "" : "Content-Disposition: attachment; filename=\"e<f>.txt\"\r\n")
        default:
            return reply("404 Not Found", Data(), method: method, extra: "")
        }
    }

    private func content(_ body: Data, method: String, range: String?, disposition: String?) -> Data {
        let named = disposition.map { "Content-Disposition: \($0)\r\n" } ?? ""
        if let spec = range?.split(separator: "=").last {
            let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
            if let start = Int(parts.first ?? ""), start < body.count {
                let end = min(body.count - 1, parts.count > 1 ? Int(parts[1]) ?? body.count - 1 : body.count - 1)
                return reply("206 Partial Content", body.subdata(in: start..<(end + 1)), method: method,
                             extra: named + "Content-Range: bytes \(start)-\(end)/\(body.count)\r\nAccept-Ranges: bytes\r\n")
            }
        }
        return reply("200 OK", body, method: method, extra: named + "Accept-Ranges: bytes\r\n")
    }

    private func reply(_ status: String, _ body: Data, method: String, extra: String) -> Data {
        let head = "HTTP/1.1 \(status)\r\nContent-Type: application/octet-stream\r\nContent-Length: \(body.count)\r\n\(extra)Connection: close\r\n\r\n"
        return Data(head.utf8) + (method == "HEAD" ? Data() : body)
    }
}

/// HEAD'in göstermediği `Content-Disposition` adları FAT ve exFAT'e (madde 82) uygun adla iner: HEAD'de başlık yok, başlıkta
/// ad yok (`attachment`) ya da boş dosyanın aralığı 416 ile reddediliyor.
@Suite(.serialized) @MainActor struct Z604ServerNameAppTests {
    /// Ad sorusu yalnızca HEAD gönderir (2026-11-07): başlıksız, adsız ve boş dosyanın HEAD'inden sonra GET yok, ad yok.
    @Test func z604NamesTheHeadHidesCostNoGetRequest() async throws {
        let server = try Z604DispositionServer(payload: Data((0..<50_000).map { UInt8(truncatingIfNeeded: $0 &* 3 &+ 2) }))
        try await server.start()
        defer { server.stop() }
        let links = ["bare", "nameless", "empty"].map(server.url)
        let names = await ServerFileName.names(for: links, proxy: nil)
        #expect(names.isEmpty, "\(names)")
        let requests = server.requests
        #expect(requests.sorted() == ["HEAD /z604/bare", "HEAD /z604/empty", "HEAD /z604/nameless"], "\(requests)")
    }

    /// Gerçek FAT32 disk görüntüsü ve gerçek aria2: üç bağlantı da `out`'suz eklenir; aria2'nin GET'ten aldığı ad yeniden
    /// başlatmayla ya da bitince yeniden adlandırmayla "a_b_.txt", "c_d_.txt" ve "e_f_.txt" olur ve diskte uygun olmayan adlı
    /// hiçbir öğe kalmaz; görüntü sonunda çıkarılır.
    @Test func z604GetOnlyDispositionNamesLandPortableOnFat32() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let disk = try await AppTestDiskImage(in: fixture.root.appendingPathComponent("images", isDirectory: true), megabytes: 40,
                                              fileSystem: "MS-DOS FAT32", prefix: "DescFAT")
        defer { await disk.cleanUp() }
        let model = fixture.model
        await model.launch()
        let payload = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) })
        let server = try Z604DispositionServer(payload: payload)
        try await server.start()
        defer { server.stop() }
        let mount = try #require(disk.mountPoint)
        #expect(model.destinationFileSystem(of: mount) == .fat)
        let target = mount.appendingPathComponent("Indirilenler", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)

        let links = try ["bare", "nameless", "empty"].map { try #require(LinkClassifier.classify(server.url($0))) }
        #expect(await model.add(links, directory: target).isEmpty)
        #expect(await waitUntil(model, timeout: 60) {
            model.transfers.count == 3 && model.transfers.allSatisfy { $0.status == .completed }
        }, "\(model.transfers.map { ($0.name, $0.status) })")
        let names = try FileManager.default.contentsOfDirectory(atPath: target.path).filter { !$0.hasPrefix("._") }.sorted()
        // Başarısız olursa günlüğün ad değiştirme satırları da yazılır (hangi yolun çalıştığını, hangisinin atlandığını söyler).
        let nameLog = model.appLog.entries.filter { $0.message.contains("portable") || $0.message.contains("FAT") }.suffix(12)
            .map { "\($0.date.formatted(.dateTime.hour().minute().second())) \($0.message)" }
        #expect(names == ["a_b_.txt", "c_d_.txt", "e_f_.txt"],
                "\(names) \(model.transfers.map { ($0.name, $0.totalBytes ?? -1) })\n\(nameLog.joined(separator: "\n"))")
        #expect(try Data(contentsOf: target.appendingPathComponent("a_b_.txt")) == payload)
        #expect(try Data(contentsOf: target.appendingPathComponent("c_d_.txt")) == payload)
        #expect(try Data(contentsOf: target.appendingPathComponent("e_f_.txt")).isEmpty)
        await fixture.shutdown()
        await disk.cleanUp()
        #expect(!(await AppTestDiskImage.attachedTestImages()).contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }
}
