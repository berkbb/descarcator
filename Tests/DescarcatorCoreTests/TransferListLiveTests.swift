// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Grup 11, paketteki transmission-daemon 4.1.4 ile (testlerin kum havuzunda, geçici klasörlerde, ağa çıkmadan):
/// etiketlerin saklanması, parça bit alanı, `torrentFile` ve doğrulama. Sıralı `TorrentLiveTests` içinde çalışır: öbür
/// torrent testlerinin yanında açılan ek daemon'lar zamanlamaya bakan testleri (alternatif hız sınırı) bozuyordu.
extension TorrentLiveTests {
    static let transferListPayload = pseudoRandomData(count: 300_000, seed: 21)

    /// Etiketler `torrent-add` ile verilir, `torrent-get` ile okunur, `torrent-set` ile değişir ve daemon yeniden başlayınca
    /// kalır. Daemon virgüllü ve boş etiketi bütün isteğiyle reddeder (uygulama göndermeden önce ayıklar).
    @Test(.enabled(if: vendoredEngine(.transmission) != nil))
    func labelsRoundTripThroughTheDaemon() async throws {
        let workspace = try Workspace("labels-live")
        var daemon = try await TorrentLiveTests.startDaemon(workspace, name: "labels")
        do {
            let torrent = TorrentFixture.make(name: "etiket.bin", data: Self.transferListPayload)
            try Self.transferListPayload.write(to: daemon.downloads.appendingPathComponent("etiket.bin"))
            let added = try await daemon.client.add(metainfo: torrent, directory: daemon.downloads, paused: true,
                                                    labels: ["Filmler", " Muzică ", "a,b"])
            // `#require` olmadan: yeniden başlayan daemon torrenti biraz sonra listeler, `eventually` beklerken sorun kaydedilmez.
            let read = { () async throws -> [String]? in
                try await daemon.client.torrents(hashes: [added.hash]).first.flatMap(TransmissionMapper.transfer)?.labels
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

    /// `torrentFile` daemon'un durum klasöründeki `Torrents/<özet>.torrent`'dir ve eklenen dosyayla bayt bayt aynıdır;
    /// daemon yeniden başlayınca da orada kalır. Daemon'un kendi `trash-original-torrent-files`'ı kapalıdır (uygulama
    /// içeriği RPC ile gönderir; daemon kaynak dosyayı hiç görmez).
    @Test(.enabled(if: vendoredEngine(.transmission) != nil))
    func torrentFileIsKeptByTheDaemon() async throws {
        let workspace = try Workspace("torrent-file-live")
        var daemon = try await TorrentLiveTests.startDaemon(workspace, name: "files")
        do {
            let torrent = TorrentFixture.make(name: "kaynak.bin", data: Self.transferListPayload)
            let added = try await daemon.client.add(metainfo: torrent, directory: daemon.downloads, paused: true)
            let path = { () async throws -> String? in
                try await daemon.client.torrents(fields: ["hashString", "torrentFile"], hashes: [added.hash]).first?["torrentFile"]?.string
            }
            let expected = daemon.configDirectory.appendingPathComponent("Torrents/\(added.hash).torrent")
            let reported = try #require(try await path())
            #expect(URL(fileURLWithPath: reported).resolvingSymlinksInPath() == expected.resolvingSymlinksInPath())
            #expect(try Data(contentsOf: URL(fileURLWithPath: reported)) == torrent)
            let session = try await daemon.client.call("session-get", ["fields": ["trash-original-torrent-files"]])
            #expect(session["trash-original-torrent-files"]?.bool == false)
            // İzleme klasörü daemon'da kapalıdır (RPC bildirmez; settings.json'da yazılıdır).
            let settings = try JSONValue.decode(try Data(contentsOf: daemon.configDirectory.appendingPathComponent("settings.json")))
            #expect(settings["watch-dir-enabled"]?.bool == false && settings["trash-original-torrent-files"]?.bool == false)

            await daemon.stop()
            daemon = try await TorrentLiveTests.startDaemon(workspace, name: "files")
            #expect(await eventually { (try? await path()).flatMap { $0 }.map { (try? Data(contentsOf: URL(fileURLWithPath: $0))) == torrent } == true })
        } catch {
            await daemon.stop()
            throw error
        }
        await daemon.stop()
    }

    /// `torrent-verify` gerçekten okur: tam veri 0 eksik bayt verir; tek baytı değişen dosyada o parça (16 KiB) eksik çıkar.
    @Test(.enabled(if: vendoredEngine(.transmission) != nil))
    func verifyFindsADamagedPiece() async throws {
        let workspace = try Workspace("verify-live")
        let daemon = try await TorrentLiveTests.startDaemon(workspace, name: "verify")
        do {
            let torrent = TorrentFixture.make(name: "dogrula.bin", data: Self.transferListPayload)
            let file = daemon.downloads.appendingPathComponent("dogrula.bin")
            try Self.transferListPayload.write(to: file)
            let added = try await daemon.client.add(metainfo: torrent, directory: daemon.downloads, paused: true)
            #expect(try await daemon.client.verifyAndWait(added.hash, settle: 2) == 0)
            let handle = try FileHandle(forWritingTo: file)
            try handle.seek(toOffset: 20_000)
            try handle.write(contentsOf: Data([Self.transferListPayload[20_000] ^ 0xFF]))
            try handle.close()
            #expect(try await daemon.client.verifyAndWait(added.hash, settle: 2) == 16_384, "ikinci parça bozuk")
            #expect(try await daemon.client.verifyAndWait("0000000000000000000000000000000000000000", settle: 0.5) == nil)
        } catch {
            await daemon.stop()
            throw error
        }
        await daemon.stop()
    }

    /// Daemon'un doğruladığı parçalar: verinin yalnızca ilk 160 000 baytı diskte (16 KiB'lık 19 parçadan ilk 9'u tam). Bit
    /// alanı ve bulunabilirlik (`availability`: elde olan -1, eşi olmayan 0) paketteki daemon'dan okunur.
    @Test(.enabled(if: vendoredEngine(.transmission) != nil))
    func piecesAndAvailabilityComeFromTheDaemon() async throws {
        let workspace = try Workspace("pieces-live")
        let daemon = try await TorrentLiveTests.startDaemon(workspace, name: "pieces")
        do {
            let torrent = TorrentFixture.make(name: "parca.bin", data: Self.transferListPayload)
            try Self.transferListPayload.prefix(160_000).write(to: daemon.downloads.appendingPathComponent("parca.bin"))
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
