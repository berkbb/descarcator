// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Network
import Testing
@testable import DescarcatorCore

/// Madde 518: kaynak sayfa (`Referer`).
struct LinkRefererTests {
    @Test func onlyPlainWebAddressesAreAccepted() {
        #expect(LinkReferer.evaluate("") == .empty && LinkReferer.evaluate("  \n") == .empty)
        #expect(LinkReferer.evaluate(" https://example.org/files/page.html?id=7 ") == .valid("https://example.org/files/page.html?id=7"))
        #expect(LinkReferer.evaluate("HTTP://example.org") == .valid("HTTP://example.org"))
        #expect(LinkReferer.evaluate("https://example.org/page?id=7#access_token=abc") == .valid("https://example.org/page?id=7"),
                "adresin parçası gönderilmez")
        #expect(LinkReferer.evaluate("#x") == .invalid)
        for bad in ["*", "example.org/page", "ftp://example.org/page", "https://user:secret@example.org/", "https://user@example.org/",
                    "https://", "https://example.org/a b", "https://example.org/\u{7}", "javascript:alert(1)",
                    "https://example.org/" + String(repeating: "a", count: LinkReferer.maxLength)] {
            #expect(LinkReferer.evaluate(bad) == .invalid, "\(bad)")
            #expect(LinkReferer.validated(bad) == nil, "\(bad)")
        }
        #expect(LinkReferer.Outcome.invalid.blocksAdding && !LinkReferer.Outcome.empty.blocksAdding)
        #expect(LinkReferer.Outcome.valid("https://example.org/").referer == "https://example.org/" && LinkReferer.Outcome.invalid.referer == nil)
    }

    /// aria2'ye yalnızca doğrulanmış adres `referer` seçeneği olarak gider; yoksa seçenek hiç yazılmaz.
    @Test func theOptionReachesAria2OnlyWhenValid() {
        let folder = URL(fileURLWithPath: "/tmp/indirilenler", isDirectory: true)
        #expect(Aria2Client.options(folder, paused: false, referer: "https://example.org/page")["referer"] == "https://example.org/page")
        #expect(Aria2Client.options(folder, paused: false)["referer"] == nil)
        #expect(Aria2Client.options(folder, paused: false, referer: "*")["referer"] == nil)
        #expect(Aria2Client.options(folder, paused: false, referer: "https://u:p@example.org/")["referer"] == nil)
    }

    /// Kayıt kaynak sayfayı saklar; eski kayıtlarda alan yoktur, geçersiz ya da başka türden değer kaydı bozmadan yok sayılır.
    @Test func recordsStoreTheRefererBackwardCompatibly() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let record = TransferRecord(id: TransferID(engine: .aria2, native: "a1"), name: "a.iso", status: .queued,
                                    source: "https://example.com/a.iso", addedAt: Date(timeIntervalSince1970: 1_792_800_000),
                                    referer: "https://example.com/downloads")
        #expect(try decoder.decode(TransferRecord.self, from: try encoder.encode(record)).referer == "https://example.com/downloads")
        #expect(TransferRecord(id: record.id, name: "a", status: .queued, referer: "ftp://example.com/").referer == nil)
        let base = #"{"id":{"engine":"aria2","native":"a1"},"name":"a.iso","status":"failed""#
        for tail in ["}", #","referer":"*"}"#, #","referer":7}"#, #","referer":{"x":1}}"#, #","referer":"https://u:p@example.com/"}"#] {
            let decoded = try decoder.decode(TransferRecord.self, from: Data((base + tail).utf8))
            #expect(decoded.referer == nil && decoded.name == "a.iso" && decoded.status == .failed, "\(tail)")
        }
        let kept = try decoder.decode(TransferRecord.self, from: Data((base + #","referer":"https://example.com/p"}"#).utf8))
        #expect(kept.referer == "https://example.com/p")
    }
}

/// Tek isteği kaydedip iki baytla yanıtlayan yerel dinleyici (yalnızca 127.0.0.1).
final class RequestCapture: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var captured: [String] = []
    private let queue = DispatchQueue(label: "descarcator.tests.request-capture")

    var requests: [String] { lock.withLock { captured } }
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    init() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { data, _, _, _ in
                if let data { self.lock.withLock { self.captured.append(String(decoding: data, as: UTF8.self)) } }
                let reply = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let resumed = NSLock()
            nonisolated(unsafe) var done = false
            listener.stateUpdateHandler = { state in
                let first = resumed.withLock { () -> Bool in
                    guard !done else { return false }
                    switch state {
                    case .ready, .failed, .cancelled:
                        done = true
                        return true
                    default:
                        return false
                    }
                }
                guard first else { return }
                if case .ready = state { continuation.resume() } else { continuation.resume(throwing: RPCError.invalidResponse) }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }
}

extension LiveEngineTests {
    /// Madde 518, paketteki aria2 ile: `referer` seçeneği indirmede durur, istek `Referer` başlığını taşır ve seçenek
    /// oturum dosyasına yazılır (yeniden açılışta da geçerlidir); kaynak sayfa verilmeyen indirme başlığı göndermez.
    @Test(.enabled(if: vendoredEngine(.aria2) != nil))
    func aria2SendsTheRefererOnlyWhenGiven() async throws {
        let workspace = try Workspace("aria2-referer")
        let downloads = try workspace.mkdir("downloads")
        let capture = try await RequestCapture()
        defer { capture.stop() }
        let service = Aria2Service(stateDirectory: workspace.url("state"))
        _ = try await service.start(executable: try #require(vendoredEngine(.aria2)), downloadDirectory: downloads,
                                    settings: Aria2Configuration.Settings(), sandbox: testSandbox(workspace), onExit: { _ in })
        do {
            let client = try #require(await service.client)
            let page = "https://example.invalid/downloads/page.html"
            let base = "http://127.0.0.1:\(capture.port)"
            let with = try await client.addURIs([base + "/with.bin"], directory: downloads, referer: page)
            #expect(try await client.options(of: with)["referer"] == page)
            #expect(await eventually(timeout: 30) { capture.requests.contains { $0.contains("/with.bin") } })
            let sent = try #require(capture.requests.first { $0.contains("/with.bin") })
            #expect(sent.contains("Referer: \(page)\r\n"), "\(sent)")

            let without = try await client.addURIs([base + "/without.bin"], directory: downloads)
            #expect(try await client.options(of: without)["referer"] == nil)
            #expect(await eventually(timeout: 30) { capture.requests.contains { $0.contains("/without.bin") } })
            let plain = try #require(capture.requests.first { $0.contains("/without.bin") })
            #expect(!plain.lowercased().contains("referer:"), "\(plain)")

            let later = try await client.addURIs([base + "/later.bin"], directory: downloads, paused: true, referer: page)
            try await client.saveSession()
            let session = try String(contentsOf: workspace.url("state/aria2.session"), encoding: .utf8)
            #expect(session.contains("gid=\(later)") && session.contains("referer=\(page)"), "\(session)")
        } catch {
            await service.stop()
            throw error
        }
        await service.stop()
    }
}
