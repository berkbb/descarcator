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

    /// Daemon'un doğruladığı parçalar: verinin yalnızca ilk 160 000 baytı diskte (16 KiB'lık 19 parçadan ilk 9'u tam). Bit
    /// alanı ve bulunabilirlik (`availability`: elde olan -1, eşi olmayan 0) paketteki daemon'dan okunur.
    @Test func piecesAndAvailabilityComeFromTheDaemon() async throws {
        let workspace = try Workspace("pieces-live")
        let daemon = try await TorrentLiveTests.startDaemon(workspace, name: "pieces")
        do {
            let torrent = TorrentFixture.make(name: "parca.bin", data: Self.payload)
            try Self.payload.prefix(160_000).write(to: daemon.downloads.appendingPathComponent("parca.bin"))
            let added = try await daemon.client.add(metainfo: torrent, directory: daemon.downloads, paused: true)
            try await daemon.client.verify([added.hash])
            var reply: JSONValue?
            let verified = await eventually {
                reply = try? await daemon.client.torrents(fields: TransmissionClient.detailFields, hashes: [added.hash]).first
                // Doğrulama bitti: durdu ve elde olan ilk 9 parça bit alanında.
                return reply?["status"]?.int == 0 && reply.flatMap(PieceSummary.init(torrent:))?.have.prefix(9).allSatisfy { $0 == 255 } == true
            }
            #expect(verified)
            let detail = TransmissionMapper.detail(from: try #require(reply))
            let pieces = try #require(detail.pieces)
            #expect(pieces.pieceCount == 19)
            #expect(Array(pieces.have.prefix(9)) == Array(repeating: 255, count: 9), "\(pieces.have)")
            #expect(Array(pieces.have.dropFirst(9)) == Array(repeating: 0, count: 10), "\(pieces.have)")
            #expect(pieces.unavailable.map { Array($0.dropFirst(9)) } == Array(repeating: 255, count: 10), "eşi olmayan eksik parçalar")
            #expect(pieces.hasUnavailablePieces)
            // Listedeki küçük istek yalnızca bit alanını alır.
            let listed = try #require(try await daemon.client.torrents(fields: TransmissionMapper.pieceFields, hashes: [added.hash]).first)
            #expect(listed["availability"] == nil)
            #expect(PieceSummary(torrent: listed)?.have == pieces.have)
        } catch {
            await daemon.stop()
            throw error
        }
        await daemon.stop()
    }
}
