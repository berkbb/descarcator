// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Grup 7 (madde 16, 18, 17, 15, 20, 22) uygulama üzerinden: paketteki gerçek motorlar, geçici klasörler, ağ yok
/// (torrentler izleyicisiz, DHT/PEX/LPD kapalı, gönderen yalnızca 127.0.0.1'de).
@Suite(.serialized, .enabled(if: allEnginesAvailable))
@MainActor
struct TorrentQueueAppTests {
    static let payload = Data((0..<294_912).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })

    static func names(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    static func daemonHashes(_ model: AppModel) async -> [String] {
        ((try? await model.transmission.client?.torrents(fields: ["hashString"])) ?? []).compactMap { $0["hashString"]?.string }
    }

    /// Madde 16: diskte verisi olan torrent ("var olan veriyi kullan") gönderirken oran sınırına (0) ulaşır ve Transmission onu
    /// durdurur. "Gönderim bitince listeden kaldır" açıkken listeden ve Transmission'dan kalkar, dosyası yerinde kalır;
    /// kapalıyken bitti olarak listede kalır.
    @Test func finishedSeedingLeavesTheListAndKeepsTheData() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        fixture.settings.removeFinishedSeeding = true
        await model.launch()
        let client = try #require(await model.transmission.client)

        func seedUntilTheLimit(_ name: String, _ data: Data) async throws -> TransferID {
            try data.write(to: fixture.downloads.appendingPathComponent(name))
            let torrent = makeTorrent(name: name, data: data)
            let outcome = try await model.addTorrentChecked(.metainfo(torrent), to: fixture.downloads, starts: true, choice: .useExisting)
            guard case .added(let id, .placed) = outcome else {
                Issue.record("eklenemedi: \(outcome)")
                return TransferID(engine: .transmission, native: "")
            }
            // Oran sınırı 0: gönderen torrent bir sonraki denetimde (10 sn'de bir) sınıra ulaşır. Gönderirken verilir:
            // Transmission 4.1.4, sınırına zaten ulaşmış bir torrent başlarken oranını sınırsız yapar ("Restarted manually").
            #expect(await waitUntil(model, timeout: 30) { model.transfer(id)?.status == .seeding })
            try await client.set([id.native], ["seedRatioMode": 1, "seedRatioLimit": 0])
            return id
        }

        let removed = try await seedUntilTheLimit("film.bin", Self.payload)
        #expect(await waitUntil(model, timeout: 60) { model.transfer(removed) == nil && model.records[removed] == nil })
        #expect(model.toast?.message == fixture.settings.t(.toastSeedingFinishedRemoved, "film.bin"))
        #expect(await !Self.daemonHashes(model).contains(removed.native))
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("film.bin")) == Self.payload, "veri yerinde kalır")

        fixture.settings.removeFinishedSeeding = false
        let kept = try await seedUntilTheLimit("klip.bin", Self.payload + Data("klip".utf8))
        #expect(await waitUntil(model, timeout: 60) { model.transfer(kept)?.status == .completed && model.transfer(kept)?.seedLimitReached == true })
        try await Task.sleep(for: .seconds(1))
        await model.refresh()
        #expect(model.transfer(kept)?.status == .completed)
        #expect(await Self.daemonHashes(model).contains(kept.native))
    }
}
