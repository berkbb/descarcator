// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation
import Testing
@testable import DescarcatorCore

func sha256Hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

extension LiveEngineTests {
    /// Madde 69, paketteki aria2 ve yerel sunucuyla: `checksum` seçeneği uyan dosyayı bitirir; uymayan dosyada hata 32
    /// verir, dosyayı ve `.aria2` denetim dosyasını yerinde bırakır; aynı bağlantı denetim dosyasıyla yeniden eklenince aynı
    /// dosyanın üzerine baştan yazar (uygulama bu yüzden önce Çöp Sepeti'ne taşır); hatalı indirme oturum dosyasına yazılır
    /// (sonucu silinince yazılmaz); duraklatılmış indirmenin özeti oturum dosyasında kalır ve yeniden açılışta geçerlidir.
    @Test(.enabled(if: vendoredEngine(.aria2) != nil && vendoredEngine(.rclone) != nil))
    func aria2ChecksTheChecksumKeepsAMismatchAndSavesItInTheSession() async throws {
        let workspace = try Workspace("aria2-checksum")
        let payload = pseudoRandomData(count: 3_000_000, seed: 69)
        try workspace.write("www/sample.bin", payload)
        try workspace.write("www/other.bin", payload)
        try workspace.write("www/later.bin", payload)
        let downloads = try workspace.mkdir("downloads")
        let server = try await LocalHTTPServer(serving: workspace.url("www"))
        defer { Task { await server.stop() } }
        let service = Aria2Service(stateDirectory: workspace.url("state"))
        let start = {
            try await service.start(executable: try #require(vendoredEngine(.aria2)), downloadDirectory: downloads,
                                    settings: Aria2Configuration.Settings(), sandbox: testSandbox(workspace), onExit: { _ in })
        }
        _ = try await start()
        do {
            let client = try #require(await service.client)
            let right = try #require(ExpectedChecksum(algorithm: .sha256, digest: sha256Hex(payload).uppercased()))
            let wrong = try #require(ExpectedChecksum(algorithm: .sha256, digest: sha256Hex(Data("başka".utf8))))
            func status(_ gid: String) async -> Transfer? { (try? await client.statuses())?.compactMap(Aria2Mapper.transfer).first { $0.id.native == gid } }
            func raw(_ gid: String) async throws -> JSONValue { try await client.call("aria2.tellStatus", [.string(gid)]) }

            // Uyan özet: indirme biter, seçenek indirmede durur.
            let good = try await client.addURIs([server.url("sample.bin")], directory: downloads, checksum: right)
            #expect(try await client.options(of: good)["checksum"] == "sha-256=" + sha256Hex(payload))
            #expect(await eventually(timeout: 30) { await status(good)?.status == .completed })
            #expect(await status(good)?.noteKey == nil)
            #expect(try Data(contentsOf: downloads.appendingPathComponent("sample.bin")) == payload)

            // Uymayan özet: hata 32, metinsiz; dosya tam boyutuyla ve denetim dosyasıyla yerinde.
            let bad = try await client.addURIs([server.url("other.bin")], directory: downloads, checksum: wrong)
            #expect(await eventually(timeout: 30) { await status(bad)?.status == .failed })
            let shape = try await raw(bad)
            #expect(shape["errorCode"]?.string == "32" && shape["errorMessage"]?.string == "" && shape["completedLength"]?.string == "0",
                    "\(shape)")
            let failed = try #require(await status(bad))
            #expect(failed.noteKey == .checksumMismatch && failed.errorMessage == nil && failed.diskProblem == nil)
            let kept = downloads.appendingPathComponent("other.bin")
            #expect(failed.localPath?.path == kept.path)
            #expect(try Data(contentsOf: kept) == payload)
            #expect(FileManager.default.fileExists(atPath: kept.path + ".aria2"))

            // Hatalı indirme oturum dosyasına yazılır (aria2 açılışta onu yeniden başlatırdı); sonucu silinince yazılmaz.
            let session = workspace.url("state/aria2.session")
            try await client.saveSession()
            #expect(try String(contentsOf: session, encoding: .utf8).contains("gid=\(bad)"))
            try await client.remove(bad)
            try await client.saveSession()
            #expect(try !String(contentsOf: session, encoding: .utf8).contains("gid=\(bad)"))

            // Denetim dosyasıyla yeniden eklenen indirme aynı dosyanın üzerine baştan yazar (".1" adı yok): dosyadaki her bayt
            // değiştirilse de sonunda sunucudaki dosya olur.
            try Data(repeating: 0, count: payload.count).write(to: kept)
            let again = try await client.addURIs([server.url("other.bin")], directory: downloads, checksum: right)
            #expect(await eventually(timeout: 30) { await status(again)?.status == .completed })
            #expect(try Data(contentsOf: kept) == payload)
            #expect(!FileManager.default.fileExists(atPath: kept.path + ".aria2"))
            #expect(!FileManager.default.fileExists(atPath: downloads.appendingPathComponent("other.1.bin").path))

            // Duraklatılmış indirmenin özeti oturum dosyasında kalır ve yeniden açılan aria2'de geçerlidir.
            let paused = try await client.addURIs([server.url("later.bin")], directory: downloads, paused: true, checksum: wrong)
            try await client.saveSession()
            let saved = try String(contentsOf: session, encoding: .utf8)
            #expect(saved.contains("checksum=sha-256=" + wrong.digest), "\(saved)")
            await service.stop()
            _ = try await start()
            let reopened = try #require(await service.client)
            #expect(try await reopened.waitingOrder() == [paused])
            #expect(try await reopened.options(of: paused)["checksum"] == wrong.aria2Value)
            try await reopened.unpause(paused)
            let later = await eventually(timeout: 30) {
                (try? await reopened.statuses())?.compactMap(Aria2Mapper.transfer).first { $0.id.native == paused }?.noteKey == .checksumMismatch
            }
            #expect(later, "yeniden açılışta da denetlendi")
            #expect(try Data(contentsOf: downloads.appendingPathComponent("later.bin")) == payload)
        } catch {
            await service.stop()
            throw error
        }
        await service.stop()
    }
}
