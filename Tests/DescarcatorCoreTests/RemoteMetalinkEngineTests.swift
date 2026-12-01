// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Düz http Metalink bağlantıları: uygulamanın Info.plist'i App Transport Security'ye yalnızca yerel ağ istisnası verir,
/// bu yüzden alan adlı bir `http://…/x.meta4` belgesini URLSession indirmez (hata -1022) ve bağlantı eklenemezdi. Testlerin
/// yerel sunucusu (127.0.0.1) bu kuralın dışında kaldığı için hata burada `load` ile verilir; belgeyi paketteki gerçek
/// aria2 yerel `rclone serve http` sunucusundan indirir. Ağa çıkılmaz.
@Suite(.serialized, .enabled(if: vendoredEngine(.aria2) != nil && vendoredEngine(.rclone) != nil))
struct RemoteMetalinkEngineTests {
    static let blocked: @Sendable (URLRequest, URLSession) async throws -> (URLSession.AsyncBytes, URLResponse) = { _, _ in
        throw URLError(.appTransportSecurityRequiresSecureConnection)
    }

    static let document = Data("""
    <?xml version="1.0" encoding="UTF-8"?>
    <metalink xmlns="urn:ietf:params:xml:ns:metalink"><file name="Project/a.bin"><url>http://127.0.0.1:1/a.bin</url></file></metalink>
    """.utf8)

    @Test func onlyTheTransportSecurityErrorIsRecognised() {
        #expect(RemoteMetalink.isBlockedByTransportSecurity(URLError(.appTransportSecurityRequiresSecureConnection)))
        #expect(!RemoteMetalink.isBlockedByTransportSecurity(URLError(.cannotConnectToHost)))
        #expect(!RemoteMetalink.isBlockedByTransportSecurity(URLError(.secureConnectionFailed)))
        #expect(!RemoteMetalink.isBlockedByTransportSecurity(MetalinkAddError.refused(name: "x")))
    }

    @Test func blockedPlainHTTPDocumentIsFetchedByTheBundledEngine() async throws {
        let workspace = try Workspace("MetalinkEngine")
        try workspace.write("www/liste.meta4", Self.document)
        try workspace.write("www/buyuk.meta4", Data(repeating: 0x20, count: 200_000))
        let server = try await LiveEngineTests.LocalHTTPServer(serving: workspace.url("www"))
        defer { Task { await server.stop() } }
        let aria2 = try #require(vendoredEngine(.aria2))
        let staging = workspace.url("state/metalink-fetch")
        let link = server.url("liste.meta4")

        // Önceki davranış (motor verilmezse bugün de): bağlantı eklenemez.
        await #expect(throws: MetalinkAddError.self) {
            _ = try await RemoteMetalink.fetch(link, name: "liste.meta4", proxy: nil, maxBytes: 1 << 20, load: Self.blocked)
        }

        // Kum havuzunda ve kum havuzu kapalıyken: belge bayt bayt gelir, açılmaz (dosyaları inmez), geride bir şey kalmaz.
        for sandbox in [testSandbox(workspace), nil] {
            let engine = RemoteMetalink.EngineFetch(executable: aria2, folder: staging, sandbox: sandbox)
            let data = try await RemoteMetalink.fetch(link, name: "liste.meta4", proxy: nil, maxBytes: 1 << 20, engine: engine, load: Self.blocked)
            #expect(data == Self.document)
            #expect(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
            let profiles = (try? FileManager.default.contentsOfDirectory(atPath: workspace.url("sandbox-profiles").path)) ?? []
            #expect(!profiles.contains { $0.contains("aria2-metalink") }, "\(profiles)")
            let mode = (try FileManager.default.attributesOfItem(atPath: staging.path)[.posixPermissions] as? NSNumber)?.intValue
            #expect(mode == 0o700)
        }
        let engine = RemoteMetalink.EngineFetch(executable: aria2, folder: staging, sandbox: testSandbox(workspace))

        // Sınırdan büyük belge ve sunucuda olmayan belge.
        await #expect(throws: MetalinkAddError.tooLarge(name: "buyuk.meta4", limit: 50_000)) {
            _ = try await RemoteMetalink.fetch(server.url("buyuk.meta4"), name: "buyuk.meta4", proxy: nil, maxBytes: 50_000, engine: engine,
                                               load: Self.blocked)
        }
        do {
            _ = try await RemoteMetalink.fetch(server.url("yok.meta4"), name: "yok.meta4", proxy: nil, maxBytes: 1 << 20, engine: engine,
                                               load: Self.blocked)
            Issue.record("a missing document must not be added")
        } catch MetalinkAddError.unreachable(let name, let message) {
            #expect(name == "yok.meta4" && !message.isEmpty)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)

        // Başka bir hata (sunucuya ulaşılamadı) motora devredilmez; URLSession'ın indirebildiği belge için motor çalışmaz.
        await #expect(throws: MetalinkAddError.self) {
            _ = try await RemoteMetalink.fetch(link, name: "liste.meta4", proxy: nil, maxBytes: 1 << 20, engine: engine,
                                               load: { _, _ in throw URLError(.cannotConnectToHost) })
        }
        let missingEngine = RemoteMetalink.EngineFetch(executable: workspace.url("yok/aria2c"), folder: staging, sandbox: nil)
        #expect(try await RemoteMetalink.fetch(link, name: "liste.meta4", proxy: nil, maxBytes: 1 << 20, engine: missingEngine) == Self.document)
    }
}
