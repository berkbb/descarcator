// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Network
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Yerel FTP sunucusunun önünde duran ve denetim bağlantılarını sayan vekil: paylaşımlı sunucuların IP başına saydığı
/// şey (Pure-FTPd "421 Too many connections (8) from this IP"). Veri bağlantıları (EPSV) doğrudan sunucuya gider.
/// `limit` verilirse fazladan bağlantıları böyle bir sunucu gibi `refusal` ile reddeder (madde 532); HTTP'de önce istek
/// okunur (`refusesAfterRequest`), yoksa istemci yanıt yerine kopan bağlantıyı görebilir.
final class CountingProxy: @unchecked Sendable {
    private final class Link: @unchecked Sendable {
        var closed = false
    }

    private let listener: NWListener
    private let target: NWEndpoint.Port
    private let queue = DispatchQueue(label: "descarcator.test.counting-proxy")
    private let limit: Int?
    private let refusal: Data
    private let refusesAfterRequest: Bool
    private var open = 0
    private var highest = 0
    private var turnedAway = 0
    private(set) var port: UInt16 = 0

    init(target: UInt16, limit: Int? = nil, refusal: String = "", refusesAfterRequest: Bool = false) async throws {
        self.target = try #require(NWEndpoint.Port(rawValue: target))
        self.limit = limit
        self.refusal = Data(refusal.utf8)
        self.refusesAfterRequest = refusesAfterRequest
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        let listener = self.listener
        port = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    /// Aynı anda açık görülen en çok denetim bağlantısı.
    var peak: Int { queue.sync { highest } }
    /// Sınır dolu olduğu için reddedilen bağlantılar.
    var refused: Int { queue.sync { turnedAway } }

    func stop() { listener.cancel() }

    private func accept(_ inbound: NWConnection) {
        if let limit, open >= limit {
            turnedAway += 1
            let refusal = self.refusal
            let reply: @Sendable () -> Void = { inbound.send(content: refusal, completion: .contentProcessed { _ in inbound.cancel() }) }
            inbound.start(queue: queue)
            if refusesAfterRequest {
                inbound.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in reply() }
            } else {
                reply()
            }
            return
        }
        open += 1
        highest = max(highest, open)
        let outbound = NWConnection(host: "127.0.0.1", port: target, using: .tcp)
        let link = Link()
        let close: @Sendable () -> Void = { [weak self] in
            guard !link.closed else { return }
            link.closed = true
            inbound.cancel()
            outbound.cancel()
            self?.open -= 1
        }
        inbound.start(queue: queue)
        outbound.start(queue: queue)
        pump(inbound, outbound, close)
        pump(outbound, inbound, close)
    }

    private func pump(_ from: NWConnection, _ to: NWConnection, _ close: @escaping @Sendable () -> Void) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            let proxy = self
            if let data, !data.isEmpty {
                to.send(content: data, completion: .contentProcessed { failure in
                    if failure != nil || complete { close() } else { proxy?.pump(from, to, close) }
                })
            } else if complete || error != nil {
                close()
            } else {
                proxy?.pump(from, to, close)
            }
        }
    }
}

/// Madde 531: FTP sunucusunun IP başına bağlantı sınırı. Uygulama modeli, gerçek rclone ve yerel `rclone serve ftp`;
/// `AppModelTests` ile aynı sırada (tek tek) çalışır.
extension AppModelTests {
    /// Aynı anda eklenen 5 klasör ve 9 dosya yüklenirken sunucuda klasörler silinir ve klasör listelenir: hepsi biter ve
    /// sunucu hiçbir an `ServerConnectionQueue.interactiveLimit`'ten çok denetim bağlantısı görmez. Kuyruk kapalıyken aynı senaryo
    /// sunucuya aynı anda 53 bağlantı açıyordu (rclone v1.76.1; ölçüldü).
    @Test func uploadsAndFileWorkShareTheServersConnectionLimit() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        func fill(_ folder: URL) throws {
            for sub in ["", "bir", "iki"] {
                let directory = folder.appendingPathComponent(sub, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                for index in 1...6 { try Data(repeating: 7, count: 2000).write(to: directory.appendingPathComponent("d\(index).bin")) }
            }
        }
        let served = fixture.root.appendingPathComponent("hosting", isDirectory: true)
        let html = served.appendingPathComponent("public_html", isDirectory: true)
        let old = ["eski1", "eski2", "eski3"]
        for name in old { try fill(html.appendingPathComponent(name, isDirectory: true)) }
        // Klasör önbelleği tutan sunucu: önbelleksiz `rclone serve ftp` art arda klasör yüklemelerinde giderek yavaşlar
        // (yerelde ölçüldü: çift başına 2 sn → 54 sn; önbellekle 0,2 sn), sınanan şey ise sunucunun hızı değildir.
        let (_, port) = try await fixture.serveFTP(served, user: "deneme", password: "deneme-parola", keepsFolderCache: true)
        let proxy = try await CountingProxy(target: port)
        defer { proxy.stop() }
        try await model.saveConnection(ConnectionDraft(name: "barindirma", profile: .ftp, values: [
            .host: "127.0.0.1", .port: String(proxy.port), .user: "deneme", .password: "deneme-parola",
        ]), mode: .new)
        #expect(await Self.browse(model, "barindirma", path: "public_html") { model.mainBrowser.browser?.entries.count == 3 })

        let local = fixture.root.appendingPathComponent("yerel", isDirectory: true)
        let folders = ["assets", "data", "fonts", "icons", "media"]
        let files = (1...9).map { "dosya\($0).txt" }
        for name in folders { try fill(local.appendingPathComponent(name, isDirectory: true)) }
        for name in files { try Data(name.utf8).write(to: local.appendingPathComponent(name)) }
        _ = await model.requestUpload((folders + files).map { local.appendingPathComponent($0) })?.value
        #expect(model.mainBrowser.sameNameRequest == nil)

        // Yüklemeler sıradayken ve sürerken sunucudaki dosya işleri de aynı kuyruktan geçer.
        let client = try #require(await model.rclone.client)
        let remote = RemoteConnection(name: "barindirma", type: "ftp")
        let work = Task {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for name in old { group.addTask { try await client.purge(remote, path: "public_html/\(name)") } }
                for _ in 1...5 { group.addTask { _ = try await client.list(remote, path: "public_html") } }
                try await group.waitForAll()
            }
        }
        func uploads() -> [TransferRecord] { model.records.values.filter { $0.direction == .upload } }
        #expect(await waitUntil(model, timeout: 180) {
            uploads().count == folders.count + files.count && uploads().allSatisfy { $0.status == .completed || $0.status == .failed }
        })
        try await work.value

        #expect(uploads().filter { $0.status != .completed }.map { "\($0.name): \($0.errorMessage ?? "")" } == [])
        #expect(proxy.peak >= 2, "vekil bağlantıları saymalı")
        #expect(proxy.peak <= ServerConnectionQueue.interactiveLimit, "sunucu aynı anda \(proxy.peak) denetim bağlantısı gördü")
        #expect(Self.contents(html) == (folders + files).sorted())
        #expect(Self.contents(html.appendingPathComponent("icons/iki")).count == 6)
    }
}
