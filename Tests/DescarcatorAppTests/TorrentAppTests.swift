// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Çok dosyalı, izleyicisiz bir .torrent ve bilgi özeti (dosyalar verilen sırayla).
func makeMultiFileTorrent(name: String, files: [(path: String, data: Data)], pieceLength: Int = 16 << 10) -> (torrent: Data, hash: String) {
    func string(_ text: String) -> Data { bytes(Data(text.utf8)) }
    func bytes(_ data: Data) -> Data { Data("\(data.count):".utf8) + data }
    func integer(_ value: Int) -> Data { Data("i\(value)e".utf8) }
    let blob = files.reduce(into: Data()) { $0 += $1.data }
    var pieces = Data()
    var offset = 0
    while offset < blob.count {
        let end = min(offset + pieceLength, blob.count)
        pieces.append(contentsOf: Insecure.SHA1.hash(data: blob[offset..<end]))
        offset = end
    }
    var list = Data("l".utf8)
    for file in files {
        list += Data("d".utf8) + string("length") + integer(file.data.count) + string("path") + Data("l".utf8)
        for component in file.path.split(separator: "/") { list += string(String(component)) }
        list += Data("ee".utf8)
    }
    list += Data("e".utf8)
    let info = Data("d".utf8) + string("files") + list + string("name") + string(name) + string("piece length") + integer(pieceLength)
        + string("pieces") + bytes(pieces) + Data("e".utf8)
    let torrent = Data("d".utf8) + string("info") + info + Data("e".utf8)
    return (torrent, Insecure.SHA1.hash(data: info).map { String(format: "%02x", $0) }.joined())
}

/// Torrent ayrıntıları, dosya seçimi, torrent ayarları ve torrent ekleme penceresi uygulama modeliyle, paketteki gerçek
/// transmission-daemon'a karşı.
@Suite(.serialized, .enabled(if: allEnginesAvailable))
@MainActor
struct TorrentAppTests {
    static let first = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 13) })
    static let second = Data((0..<40_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) })

    /// Diskte verisi olan iki dosyalı torrent: Ayrıntılar açıkken dosyalar okunur, bir dosyanın seçimi kaldırılır ve
    /// önceliği değişir (daemon'dan geri okunur); son seçili dosyanın seçimi kaldırılamaz.
    @Test func inspectorReadsFilesAndChangesTheSelection() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let (torrent, hash) = makeMultiFileTorrent(name: "paket", files: [("a.bin", Self.first), ("alt/b.bin", Self.second)])
        try FileManager.default.createDirectory(at: fixture.downloads.appendingPathComponent("paket/alt"), withIntermediateDirectories: true)
        try Self.first.write(to: fixture.downloads.appendingPathComponent("paket/a.bin"))
        try Self.second.write(to: fixture.downloads.appendingPathComponent("paket/alt/b.bin"))
        let file = fixture.root.appendingPathComponent("paket.torrent")
        try torrent.write(to: file)
        _ = await model.add([try #require(LinkClassifier.classify(file.path))], directory: fixture.downloads)
        let id = TransferID(engine: .transmission, native: hash)
        #expect(await waitUntil(model) { model.transfer(id)?.status == .seeding })

        model.selection = [id]
        model.isInspectorVisible = true
        #expect(await waitUntil(model) { model.torrentDetails[id]?.files.count == 2 })
        #expect(model.torrentDetails[id]?.files.map(\.path) == ["paket/a.bin", "paket/alt/b.bin"])
        #expect(TransferDetailView.tabs(for: try #require(model.transfer(id)), files: model.detailFiles[id] ?? []) == InspectorTab.allCases)

        model.setFiles([1], wanted: false, of: id)
        #expect(model.torrentDetails[id]?.files.map(\.isWanted) == [true, false], "hemen gösterilir")
        model.setPriority(.low, of: [0], in: id)
        let client = try #require(await model.transmission.client)
        let applied = await waitUntil(model) {
            model.torrentDetails[id]?.files.map(\.isWanted) == [true, false] && model.torrentDetails[id]?.files.first?.priority == .low
        }
        #expect(applied)
        let daemon = TransmissionMapper.detail(from: try #require(try await client.torrents(fields: TransmissionClient.detailFields,
                                                                                             hashes: [hash]).first))
        #expect(daemon.files.map(\.isWanted) == [true, false] && daemon.files.map(\.priority) == [.low, .normal])

        // Son seçili dosya: değişmez, daemon'a hiçbir şey gönderilmez.
        model.setFiles([0], wanted: false, of: id)
        #expect(model.torrentDetails[id]?.files.map(\.isWanted) == [true, false])
        model.setFiles([1], wanted: true, of: id)
        #expect(await waitUntil(model) { model.torrentDetails[id]?.files.map(\.isWanted) == [true, true] })

        // Torrentin kendi ayarları (madde 13): Ayarlar sekmesinin değerleri daemon'a yazılır; 0 KB/sn düzeltilir.
        #expect(model.torrentDetails[id]?.options == TorrentOptions(downloadLimitKB: 1, uploadLimitKB: 1))
        var options = try #require(model.torrentDetails[id]?.options)
        options.uploadLimited = true
        options.uploadLimitKB = 0
        options.ratioMode = .unlimited
        options.bandwidthPriority = .high
        model.setTorrentOptions(options, for: id)
        #expect(model.torrentDetails[id]?.options?.uploadLimitKB == 1, "hemen gösterilir")
        options.uploadLimitKB = 1
        #expect(await waitUntil(model) { model.torrentDetails[id]?.options == options })
        let stored = TransmissionMapper.detail(from: try #require(try await client.torrents(fields: TransmissionClient.detailFields,
                                                                                             hashes: [hash]).first))
        #expect(stored.options == options)
    }
}
