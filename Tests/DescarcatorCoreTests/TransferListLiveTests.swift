// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Grup 11, paketteki transmission-daemon 4.1.4 ile (testlerin kum havuzunda, geçici klasörlerde, ağa çıkmadan):
/// etiketlerin saklanması, parça bit alanı, `torrentFile` ve doğrulama.
@Suite(.serialized, .enabled(if: vendoredEngine(.transmission) != nil))
struct TransferListLiveTests {
    static let payload = pseudoRandomData(count: 300_000, seed: 21)

    /// Etiketler `torrent-add` ile verilir, `torrent-get` ile okunur, `torrent-set` ile değişir ve daemon yeniden başlayınca
    /// kalır. Daemon virgüllü ve boş etiketi bütün isteğiyle reddeder (uygulama göndermeden önce ayıklar).
    @Test func labelsRoundTripThroughTheDaemon() async throws {
        let workspace = try Workspace("labels-live")
        var daemon = try await TorrentLiveTests.startDaemon(workspace, name: "labels")
        do {
            let torrent = TorrentFixture.make(name: "etiket.bin", data: Self.payload)
            try Self.payload.write(to: daemon.downloads.appendingPathComponent("etiket.bin"))
            let added = try await daemon.client.add(metainfo: torrent, directory: daemon.downloads, paused: true,
                                                    labels: ["Filmler", " Muzică ", "a,b"])
            let read = { () async throws -> [String] in
                try #require(try await daemon.client.torrents(hashes: [added.hash]).first.flatMap(TransmissionMapper.transfer)).labels
            }
            #expect(try await read() == ["Filmler", "Muzică"])

            // Daemon'un kendi kuralları (uygulamanın ayıkladığı değerler gönderilse ne olurdu).
            await #expect(throws: RPCError.engine("labels cannot contain comma (,) character")) {
                try await daemon.client.set([added.hash], ["labels": ["A,B"]])
            }
            await #expect(throws: RPCError.engine("labels cannot be empty")) {
                try await daemon.client.set([added.hash], ["labels": [""]])
            }
            #expect(try await read() == ["Filmler", "Muzică"], "reddedilen istek hiçbir şeyi değiştirmez")

            try await daemon.client.setLabels(added.hash, ["Ürün çok", "Ürün çok", "  Seriale  "])
            #expect(try await read() == ["Ürün çok", "Seriale"])

            await daemon.stop()
            daemon = try await TorrentLiveTests.startDaemon(workspace, name: "labels")
            let kept = await eventually { (try? await read()) == ["Ürün çok", "Seriale"] }
            #expect(kept, "etiketler daemon'un durum dosyasında kalır")

            try await daemon.client.setLabels(added.hash, [])
            #expect(try await read() == [])
        } catch {
            await daemon.stop()
            throw error
        }
        await daemon.stop()
    }
}
