// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 529 (madde 518): kaynak sayfa, uygulamanın bağlantıya kendi gönderdiği küçük http isteklerinde de `Referer` olur
/// (Metalink belgesi, sunucudaki ad sorusu); yoksa başlık hiç yoktur. Sahte aktarımla, ağa çıkılmaz.
@Suite struct SourcePageRequestTests {
    /// Sahte aktarımın gördüğü istekler.
    final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [URLRequest] = []
        func add(_ request: URLRequest) { lock.lock(); requests.append(request); lock.unlock() }
        var all: [URLRequest] { lock.lock(); defer { lock.unlock() }; return requests }
    }

    @Test func metalinkDocumentRequestCarriesTheSourcePageOnlyWhenSet() async {
        for referer in ["https://example.org/page", nil] {
            let seen = Seen()
            await #expect(throws: MetalinkAddError.self) {
                _ = try await RemoteMetalink.fetch("https://example.org/x.meta4", name: "x.meta4", proxy: nil, maxBytes: 1 << 20,
                                                   referer: referer, load: { request, _ in
                    seen.add(request)
                    throw URLError(.cannotConnectToHost)
                })
            }
            #expect(seen.all.count == 1)
            #expect(seen.all.first?.value(forHTTPHeaderField: "Referer") == referer)
        }
    }

    @Test func serverNameProbeCarriesTheSourcePageOnlyWhenSet() async {
        for referer in ["https://example.org/page", nil] {
            let seen = Seen()
            let names = await ServerFileName.names(for: ["https://example.org/dl?id=7"], proxy: nil, referer: referer, load: { request, _ in
                seen.add(request)
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                               headerFields: ["Content-Disposition": "attachment; filename=\"rapor.pdf\""])!
                return (Data(), response)
            })
            #expect(names == ["https://example.org/dl?id=7": "rapor.pdf"])
            #expect(seen.all.count == 1 && seen.all.first?.httpMethod == "HEAD")
            #expect(seen.all.first?.value(forHTTPHeaderField: "Referer") == referer)
        }
    }

    @Test func aRedirectToAnotherHostDropsTheSourcePageButASameHostRedirectKeepsIt() async {
        let delegate = ServerFileName.ProxyCredentials(nil)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var first = URLRequest(url: URL(string: "https://example.org/a")!)
        first.setValue("https://example.org/page", forHTTPHeaderField: "Referer")
        let task = session.dataTask(with: first)
        defer { task.cancel() }
        let response = HTTPURLResponse(url: first.url!, statusCode: 302, httpVersion: nil, headerFields: nil)!
        var other = first
        other.url = URL(string: "https://cdn.example.net/a")
        var same = first
        same.url = URL(string: "https://EXAMPLE.org/b")
        let toOther = await delegate.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: other)
        let toSame = await delegate.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: same)
        #expect(toOther?.value(forHTTPHeaderField: "Referer") == nil)
        #expect(toSame?.value(forHTTPHeaderField: "Referer") == "https://example.org/page")
    }
}
