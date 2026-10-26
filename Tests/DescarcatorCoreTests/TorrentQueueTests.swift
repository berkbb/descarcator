// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Grup 7 (madde 16, 18, 17, 20, 22): gönderim ve sıra ayarları, sıra düzeni, eş kapısı ve sınırları, engelleme listesi.
/// Daemon'a gitmeyen denetimler; gerçek daemon `TorrentLiveTests`'tedir.
@Suite struct TorrentQueueTests {
    /// transmission-daemon 4.1.4'ün `torrent-get` çıktısından (2026-10-26): gönderim sırasında bekleyen (5), durgun
    /// (`isStalled`) ve oran sınırına ulaşıp duran (`isFinished`) torrentler.
    static func torrent(_ values: [String: JSONValue]) -> JSONValue {
        var torrent: [String: JSONValue] = [
            "hashString": "6a5a8fb2c4f5d0e1a3b4c5d6e7f8091a2b3c4d5e", "name": "film.bin", "status": 6, "error": 0, "errorString": "",
            "totalSize": 294_912, "sizeWhenDone": 294_912, "leftUntilDone": 0, "percentDone": 1.0, "metadataPercentComplete": 1.0,
            "rateDownload": 0, "rateUpload": 0, "eta": -1, "uploadedEver": 0, "uploadRatio": 0.0, "peersConnected": 0,
            "peersSendingToUs": 0, "peersGettingFromUs": 0, "downloadDir": "/tmp/dl", "addedDate": 1_792_990_000, "doneDate": 0,
            "magnetLink": "magnet:?xt=urn:btih:6a5a8fb2c4f5d0e1a3b4c5d6e7f8091a2b3c4d5e&dn=film.bin", "queuePosition": 0,
            "isFinished": false, "downloadedEver": 0, "isStalled": false,
        ]
        torrent.merge(values) { _, new in new }
        return .object(torrent)
    }

    /// 5 gönderim sırası (gönderiliyor sayılır, notla); durgun torrent notu; sınıra ulaşıp duran torrent bitti ve işaretli.
    @Test func mapsSeedQueueStalledAndFinishedTorrents() throws {
        let queued = try #require(TransmissionMapper.transfer(from: Self.torrent(["status": 5])))
        #expect(queued.status == .seeding && queued.noteKey == .queuedToSeed && !queued.seedLimitReached)
        let stalled = try #require(TransmissionMapper.transfer(from: Self.torrent(["status": 4, "leftUntilDone": 100, "percentDone": 0.5,
                                                                                    "isStalled": true])))
        #expect(stalled.status == .downloading && stalled.noteKey == .stalled)
        // Duraklatılmış torrent durgun sayılmaz (Transmission yalnızca etkin torrentte hesaplar; yine de not gösterilmez).
        #expect(TransmissionMapper.transfer(from: Self.torrent(["status": 0, "isStalled": true]))?.noteKey == nil)
        let finished = try #require(TransmissionMapper.transfer(from: Self.torrent(["status": 0, "isFinished": true])))
        #expect(finished.status == .completed && finished.seedLimitReached && finished.noteKey == nil)
        // Elle durdurulan gönderim sınıra ulaşmamıştır.
        #expect(TransmissionMapper.transfer(from: Self.torrent(["status": 0]))?.seedLimitReached == false)
        // Hatalı torrentte not gösterilmez (hata metni gösterilir).
        #expect(TransmissionMapper.transfer(from: Self.torrent(["status": 4, "error": 3, "isStalled": true]))?.noteKey == nil)
        #expect(TransmissionClient.listFields.contains("isStalled") && TransmissionClient.listFields.contains("isFinished"))
    }

    /// Boşta kalma sınırı, gönderim sırası ve durgun torrentler settings.json'a ve `session-set`'e aynı adlarla yazılır;
    /// kapalıyken değer korunur, sınırlar dışındaki değerler oturtulur.
    @Test func seedingAndQueueSettingsAreWrittenAndClamped() {
        let on = TransmissionConfiguration.Settings(idleSeedingLimit: 45, seedQueueSize: 3, stalledMinutes: 12).sessionValues
        #expect(on["idle-seeding-limit-enabled"] == true && on["idle-seeding-limit"]?.int == 45)
        #expect(on["seed-queue-enabled"] == true && on["seed-queue-size"]?.int == 3)
        #expect(on["queue-stalled-enabled"] == true && on["queue-stalled-minutes"]?.int == 12)

        let off = TransmissionConfiguration.Settings(idleSeedingLimit: nil, seedQueueSize: nil, stalledMinutes: nil).sessionValues
        #expect(off["idle-seeding-limit-enabled"] == false && off["idle-seeding-limit"]?.int == 30)
        #expect(off["seed-queue-enabled"] == false && off["seed-queue-size"]?.int == 10)
        #expect(off["queue-stalled-enabled"] == false && off["queue-stalled-minutes"]?.int == 30)

        let wild = TransmissionConfiguration.Settings(idleSeedingLimit: 0, seedQueueSize: 500, stalledMinutes: 99_999).sessionValues
        #expect(wild["idle-seeding-limit"]?.int == 1 && wild["seed-queue-size"]?.int == 50 && wild["queue-stalled-minutes"]?.int == 1_440)

        // Transmission'ın varsayılanı: durgun torrentler 30 dakikada sıradan çıkar.
        #expect(TransmissionConfiguration.Settings().stalledMinutes == 30)
        let file = TransmissionConfiguration.settings(existing: nil, port: 5000, user: "u", password: "p",
                                                      downloadDirectory: URL(fileURLWithPath: "/tmp/dl"),
                                                      settings: TransmissionConfiguration.Settings(idleSeedingLimit: 45, seedQueueSize: 3))
        #expect(file["idle-seeding-limit-enabled"] == true && file["idle-seeding-limit"]?.int == 45)
        #expect(file["seed-queue-enabled"] == true && file["seed-queue-size"]?.int == 3)
        #expect(file["queue-stalled-enabled"] == true)
    }
}
