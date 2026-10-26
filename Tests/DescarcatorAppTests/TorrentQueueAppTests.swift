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

    /// Koşul gerçekleşene kadar bekler (motor sorguları için).
    static func eventually(timeout: TimeInterval = 20, _ condition: () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return await condition()
    }

    /// Madde 18: iki duraklatılmış torrent ve iki duraklatılmış bağlantı (aria2, 127.0.0.1:9; hiç bağlanılmaz). Menüden ve
    /// sürükleyerek taşımak listeyi değiştirir, kaydedilir; her motor yalnızca kendi aktarımlarının sırasını görünen sıraya
    /// göre alır. Hemen Sürdür torrenti `torrent-start-now` ile başlatır, bağlantıyı listenin ve aria2'nin en üstüne alır.
    @Test func listOrderDrivesEachEngineQueue() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let torrents = try #require(await model.transmission.client)
        let links = try #require(await model.aria2.client)
        var ids: [TransferID] = []
        for index in 0..<2 {
            let torrent = makeTorrent(name: "sira-\(index).bin", data: Self.payload + Data([UInt8(index)]))
            guard case .added(let id, .placed) = try await model.addTorrentChecked(.metainfo(torrent), to: fixture.downloads, starts: false)
            else { Issue.record("torrent eklenemedi"); return }
            ids.append(id)
        }
        for index in 0..<2 {
            let source = "http://127.0.0.1:9/bag-\(index).bin"
            let gid = try await links.addURIs([source], directory: fixture.downloads, paused: true)
            let id = TransferID(engine: .aria2, native: gid)
            model.insertRecord(TransferRecord(id: id, name: "bag-\(index).bin", status: .paused, source: source,
                                              directory: fixture.downloads.path, sawIncomplete: true))
            ids.append(id)
        }
        let (t0, t1, g0, g1) = (ids[0], ids[1], ids[2], ids[3])
        await model.refresh()
        #expect(model.transfers.map(\.id) == [t0, t1, g0, g1])

        // Bağlantı en üste: aria2'nin sırası değişir, Transmission'ınki değişmez.
        model.moveInQueue([g1], .top)
        #expect(model.transfers.map(\.id) == [g1, t0, t1, g0])
        #expect(await Self.eventually { (try? await links.waitingOrder()) == [g1.native, g0.native] })
        #expect(try await torrents.queueOrder() == [t0.native, t1.native])
        #expect(!model.canMove([g1], .top) && !model.canMove([g1], .up) && model.canMove([g1], .down))

        // Torrent bir yukarı: yalnızca torrentlerin sırası değişir.
        model.moveInQueue([t1], .up)
        #expect(model.transfers.map(\.id) == [g1, t1, t0, g0])
        #expect(await Self.eventually { (try? await torrents.queueOrder()) == [t1.native, t0.native] })

        // Sürükleme: son satır en üste.
        model.moveVisibleTransfers(fromOffsets: IndexSet([3]), toOffset: 0)
        #expect(model.transfers.map(\.id) == [g0, g1, t1, t0])
        #expect(await Self.eventually { (try? await links.waitingOrder()) == [g0.native, g1.native] })

        // Sıra kaydedilir: yeniden açılan liste aynı sırada.
        guard case .loaded(let saved) = TransferRecordStore(url: model.supportDirectory.appendingPathComponent("transfers.json")).load()
        else { Issue.record("kayıtlar okunamadı"); return }
        #expect(saved.sorted { $0.queueKey < $1.queueKey }.map(\.id) == [g0, g1, t1, t0])

        // Süzgeçte taşıma: yalnızca torrentler görünürken t0 en üste; bağlantılar yerinde kalır.
        model.searchText = "sira"
        model.moveInQueue([t0], .top)
        model.searchText = ""
        #expect(model.transfers.map(\.id) == [g0, g1, t0, t1])
        #expect(await Self.eventually { (try? await torrents.queueOrder()) == [t0.native, t1.native] })

        // Hemen Sürdür: torrent sırayı beklemeden başlar; bağlantı listenin ve aria2'nin en üstüne geçer.
        model.resumeNow([t1, g1])
        #expect(model.transfers.first?.id == g1)
        #expect(await waitUntil(model) { model.transfer(t1)?.status == .downloading })
        #expect(model.records[g1]?.queueKey == 0)
    }
}
