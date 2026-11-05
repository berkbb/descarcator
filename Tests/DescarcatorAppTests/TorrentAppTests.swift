// SPDX-License-Identifier: GPL-3.0-only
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
    /// Parça sınırında biter (18 × 16 KiB): ikinci dosyayla parça paylaşmaz, yalnızca ilk dosya diskteyken tamdır.
    static let first = Data((0..<294_912).map { UInt8(truncatingIfNeeded: $0 &* 13) })
    static let second = Data((0..<40_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) })

    /// Diskte verisi olan iki dosyalı torrent: Ayrıntılar açıkken dosyalar okunur, bir dosyanın seçimi kaldırılır ve
    /// önceliği değişir (daemon'dan geri okunur); son seçili dosyanın seçimi kaldırılamaz.
    @Test func inspectorReadsFilesAndChangesTheSelection() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let (torrent, hash) = makeMultiFileTorrent(name: "paket", files: [("a.bin", Self.first), ("alt/b.bin", Self.second)])
        try FileManager.default.createDirectory(at: fixture.downloads.appendingPathComponent("paket/alt"), withIntermediateDirectories: true)
        try Self.first.write(to: fixture.downloads.appendingPathComponent("paket/a.bin"))
        try Self.second.write(to: fixture.downloads.appendingPathComponent("paket/alt/b.bin"))
        let file = fixture.root.appendingPathComponent("paket.torrent")
        try torrent.write(to: file)
        try await addSeeding(model, file, directory: fixture.downloads)
        let id = TransferID(engine: .transmission, native: hash)
        #expect(await waitUntil(model) { model.transfer(id)?.status == .seeding })

        model.selection = [id]
        model.isInspectorVisible = true
        // Ayrıntılar yalnızca görünen ana pencerede okunur (madde 459).
        model.isMainWindowVisible = true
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
        let daemon = try await Self.daemonDetail(client, hash) {
            $0.files.map(\.isWanted) == [true, false] && $0.files.map(\.priority) == [.low, .normal]
        }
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
        let stored = try await Self.daemonDetail(client, hash) { $0.options == options }
        #expect(stored.options == options)
    }

    /// Daemon'un bildirdiği ayrıntı, koşul tutana dek (en çok 30 sn) yeniden okunur; sonra son okuma döner ve test onu
    /// denetler. Model dosya, öncelik ve ayar değişikliklerini hemen gösterir, `torrent-set` ardından bir görevde gider:
    /// modeli beklemek hemen doğrudur ve daemon okuması o çağrıyı yük altında geçebiliyordu (madde 74, 2026-10-30).
    static func daemonDetail(_ client: TransmissionClient, _ hash: String,
                             until condition: (TorrentDetail) -> Bool) async throws -> TorrentDetail {
        func read() async throws -> TorrentDetail? {
            try await client.torrents(fields: TransmissionClient.detailFields, hashes: [hash]).first.map(TransmissionMapper.detail(from:))
        }
        _ = await TorrentQueueAppTests.eventually(timeout: 30) { (try? await read()).map(condition) ?? false }
        return try #require(try await read())
    }

    /// Ekleme penceresi (madde 23): Finder'dan açılan .torrent pencerede gösterilir; kum havuzunun dışındaki yeni bir
    /// klasör seçilir (Transmission boşta: izinle hemen yeniden başlatılır), bir dosyanın seçimi kaldırılır, öbürünün
    /// önceliği yükseltilir. Torrent duraklatılmış eklenir, seçim yazılır, sonra başlar ve diskteki seçili dosyayı gönderir.
    @Test func addWindowAddsPausedChoosesFilesThenStarts() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let elsewhere = fixture.root.appendingPathComponent("Başka klasör", isDirectory: true)
        let (torrent, hash) = makeMultiFileTorrent(name: "seçmeli", files: [("a.bin", Self.first), ("b.bin", Self.second)])
        try FileManager.default.createDirectory(at: elsewhere.appendingPathComponent("seçmeli"), withIntermediateDirectories: true)
        try Self.first.write(to: elsewhere.appendingPathComponent("seçmeli/a.bin"))
        let file = fixture.root.appendingPathComponent("seçmeli.torrent")
        try torrent.write(to: file)
        let daemonBefore = await model.transmission.pid

        model.open([file])
        let item = try #require(model.currentPendingTorrent)
        #expect(item.files.map(\.path) == ["seçmeli/a.bin", "seçmeli/b.bin"] && item.startNow && item.destination == fixture.downloads)
        #expect(model.transfers.isEmpty, "pencere onaylanmadan hiçbir şey eklenmez")
        model.updateCurrentPendingTorrent {
            $0.destination = elsewhere
            $0.wanted[1] = false
            $0.priorities[0] = .high
        }
        // Klasör değişince adlar yeniden denetlenir: "seçmeli" orada var (iki dosyadan biri); veri bu torrentindir.
        #expect(model.currentPendingTorrent?.conflict == TorrentNameConflict(name: "seçmeli", isFile: false, existingFiles: 1, totalFiles: 2))
        #expect(model.currentPendingTorrent?.keptBothName == "seçmeli 2")
        model.updateCurrentPendingTorrent { $0.nameChoice = .useExisting }
        await model.addCurrentPendingTorrent()
        #expect(model.addTorrentRequest == nil)
        let id = TransferID(engine: .transmission, native: hash)
        #expect(await model.transmission.pid != daemonBefore, "klasör izni için yeniden başlatıldı")
        #expect(await waitUntil(model) { model.transfer(id)?.status == .seeding })
        #expect(model.transfer(id)?.directory?.path == elsewhere.path)
        let client = try #require(await model.transmission.client)
        let detail = TransmissionMapper.detail(from: try #require(try await client.torrents(fields: TransmissionClient.detailFields,
                                                                                             hashes: [hash]).first))
        #expect(detail.files.map(\.isWanted) == [true, false] && detail.files.map(\.priority) == [.high, .normal])
        #expect(!FileManager.default.fileExists(atPath: elsewhere.appendingPathComponent("seçmeli/b.bin").path))
        // Diskte zaten olan veri indirilmedi: karantinaya alınmaz.
        #expect(DownloadQuarantine.value(of: elsewhere.appendingPathComponent("seçmeli/a.bin")) == nil)
    }

    /// Transmission meşgulken (eşsiz bir magnet bilgi bekliyor) yeni klasöre eklenen torrentler duraklatılmış bekler ve
    /// "klasör izni bekleniyor" der. Motor boşalınca izinle yeniden başlatılır: "Hemen başlat" seçili olan başlar, seçili
    /// olmayan duraklatılmış kalır. Ayarlar'da "hemen başlat" kapalıysa Bağlantı Ekle'den gelen torrent de duraklatılmış eklenir.
    @Test func addWindowCooperatesWithTheSandboxGrantFlow() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        // Eşi olmayan magnet: başlatılınca bilgi bekler (motor meşgul sayılır). Ağa çıkılmaz: izleyici yok, DHT/PEX/LPD kapalı.
        let busyHash = "0123456789abcdef0123456789abcdef01234567"
        let magnet = "magnet:?xt=urn:btih:\(busyHash)&dn=Bekleyen"
        model.open([try #require(URL(string: magnet))])
        let pending = try #require(model.currentPendingTorrent)
        #expect(pending.isMagnet && pending.displayName == "Bekleyen" && pending.files.isEmpty)
        await model.addCurrentPendingTorrent()
        let busy = TransferID(engine: .transmission, native: busyHash)
        #expect(await waitUntil(model) { model.transfer(busy)?.status == .fetchingMetadata })
        #expect(model.transfer(busy)?.source == magnet)

        let folder = fixture.root.appendingPathComponent("Yeni klasör", isDirectory: true)
        let (held, heldHash) = makeMultiFileTorrent(name: "bekletilen", files: [("x.bin", Self.second)])
        let (started, startedHash) = makeMultiFileTorrent(name: "başlayan", files: [("y.bin", Self.second)])
        let heldFile = fixture.root.appendingPathComponent("bekletilen.torrent")
        let startedFile = fixture.root.appendingPathComponent("başlayan.torrent")
        try held.write(to: heldFile)
        try started.write(to: startedFile)
        model.open([heldFile, startedFile])
        #expect(model.addTorrentRequest?.items.count == 2)
        model.updateCurrentPendingTorrent {
            $0.destination = folder
            $0.startNow = false
        }
        await model.addCurrentPendingTorrent()
        model.updateCurrentPendingTorrent { $0.destination = folder }
        await model.addCurrentPendingTorrent()
        #expect(model.addTorrentRequest == nil)
        let heldID = TransferID(engine: .transmission, native: heldHash)
        let startedID = TransferID(engine: .transmission, native: startedHash)
        #expect(model.records[heldID]?.note == .waitingForFolderAccess && model.records[heldID]?.staysPausedAfterFolderAccess == true)
        #expect(model.records[startedID]?.note == .waitingForFolderAccess && model.records[startedID]?.staysPausedAfterFolderAccess == false)
        #expect(await waitUntil(model) { model.transfer(heldID)?.status == .paused && model.transfer(startedID)?.status == .paused })

        // Motor boşalır: izinle yeniden başlatılır; yalnızca "Hemen başlat" seçili olan başlar.
        model.requestRemove([busy], trashData: false)
        let released = await waitUntil(model) {
            model.records[heldID]?.note == nil && model.records[startedID]?.note == nil
                && model.transfer(startedID).map { $0.status != .paused } == true
        }
        #expect(released)
        #expect(model.transfer(heldID)?.status == .paused, "hemen başlatılmayan torrent duraklatılmış kalır")
        #expect(model.records[heldID]?.staysPausedAfterFolderAccess == false)

        // "Eklenen torrentleri hemen başlat" kapalı: Bağlantı Ekle'den gelen torrent duraklatılmış eklenir.
        fixture.settings.startAddedTorrents = false
        let (plain, plainHash) = makeMultiFileTorrent(name: "düz", files: [("z.bin", Self.second)])
        let plainFile = fixture.root.appendingPathComponent("düz.torrent")
        try plain.write(to: plainFile)
        _ = await model.add([try #require(LinkClassifier.classify(plainFile.path))], directory: fixture.downloads)
        let plainID = TransferID(engine: .transmission, native: plainHash)
        #expect(await waitUntil(model) { model.transfer(plainID)?.status == .paused })
    }

    /// Madde 85: yerel bir gönderenden indirilen çok dosyalı torrentin klasöründeki "._run.command" (kökte) ve
    /// "alt/._ic.command" karantinaya alınır. FileManager bu adları klasör listelerinde göstermez (ölçülen neden; karantina
    /// yürüyüşü artık `readdir` kullanır). İşaret özniteliğin kendisiyle okunur; veriler bayt bayt karşılaştırılır.
    @Test func dotUnderscoreFilesOfADownloadedTorrentFolderAreQuarantined() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        try bindAppTransmissionToLoopback(fixture)
        await model.launch()
        let seeder = try await LocalSeeder(root: fixture.root)
        defer { await seeder.stop() }
        let script = Data("#!/bin/sh\necho merhaba\n".utf8)
        let files: [(path: String, data: Data)] = [("._run.command", script), ("normal.txt", Self.first),
                                                   ("alt/._ic.command", script), ("alt/beni-oku.txt", Self.second)]
        let (torrent, hash) = makeMultiFileTorrent(name: "Paket", files: files)
        try await seeder.seed(torrent, files: files.map { ("Paket/" + $0.path, $0.data) })
        try seeder.introduce(hash, to: model)
        let file = fixture.root.appendingPathComponent("paket.torrent")
        try torrent.write(to: file)
        #expect(await model.add([try #require(LinkClassifier.classify(file.path))], directory: fixture.downloads).isEmpty)
        let id = TransferID(engine: .transmission, native: hash)
        #expect(await waitUntil(model, timeout: 60) { model.transfer(id)?.status == .seeding })
        let folder = fixture.downloads.appendingPathComponent("Paket", isDirectory: true)
        for (path, data) in files { #expect(try Data(contentsOf: folder.appendingPathComponent(path)) == data, "\(path)") }
        #expect(!(try FileManager.default.contentsOfDirectory(atPath: folder.path)).contains("._run.command"), "FileManager göstermez")
        let marked = await waitUntil(model, timeout: 10) {
            files.allSatisfy { DownloadQuarantine.value(of: folder.appendingPathComponent($0.path)) != nil }
        }
        #expect(marked, "\(files.map { "\($0.path): \(DownloadQuarantine.value(of: folder.appendingPathComponent($0.path)) ?? "-")" })")
        #expect(DownloadQuarantine.value(of: folder)?.hasPrefix("00") == true)
        #expect(DownloadQuarantine.value(of: folder.appendingPathComponent("._run.command"))?.hasPrefix("00") == true)
    }
}
