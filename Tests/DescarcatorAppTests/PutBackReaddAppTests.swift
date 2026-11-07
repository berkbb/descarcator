// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 501, motorsuz model: Çöp Sepeti'yle kaldırılan sunucu indirmesi Geri Al'dan sonra listeye duraklatılmış, biten
/// bağlantı indirmesi "bitti" olarak döner (geçmişteki çalışma yeniden açılır); yeni adla geri konan öğede yalnızca veri döner.
/// Geçmişin tuzu fikstürün destek klasöründedir (0600), tanılama raporuna ve ayar dışa aktarımına girmez. Gerçek Çöp
/// Sepeti yok.
@Suite @MainActor struct PutBackReaddModelTests {
    @Test func z501rServerAndFinishedLinkDownloadsComeBackAndARenamedItemOnlyReturnsItsData() async throws {
        let (setup, _) = try PutBackModelTests.prepare()
        defer { setup.cleanUp() }
        let model = setup.model

        // Sunucu indirmesi (rclone): kayıt duraklatılmış geri konur, iş kimliği yok; bitmeden kaldırılmanın kaydı silinir.
        let movie = setup.downloads.appendingPathComponent("film.mkv")
        try Data(repeating: 1, count: 500).write(to: URL(fileURLWithPath: movie.path + ".partial"))
        let server = TransferID(engine: .rclone, native: UUID().uuidString)
        let spec = RcloneSpec(srcFs: "nas:", srcRemote: "film.mkv", dstFs: setup.downloads.path, dstRemote: "film.mkv", isDirectory: false)
        let serverRecord = TransferRecord(id: server, name: "film.mkv", status: .downloading, source: "nas:film.mkv",
                                          directory: setup.downloads.path, localPath: movie.path, totalBytes: 1_000,
                                          completedBytes: 500, rclone: spec)
        model.records[server] = serverRecord
        model.rebuildTransfers()
        try await PutBackModelTests.remove(setup, server)
        let serverToast = try #require(model.toast)
        model.undoTrash(serverToast)
        await model.putBackReaddTask?.value
        let back: TransferRecord = try #require(model.records[server])
        #expect(back.status == .paused)
        #expect(back.rclone?.jobID == nil)
        #expect(FileManager.default.fileExists(atPath: movie.path + ".partial") && setup.entries(server).isEmpty)
        #expect(model.shownToasts.contains("“film.mkv” is back in the list, paused"), "\(model.shownToasts)")

        // Biten bağlantı indirmesi: geçmiş kaydı tuzlu adres özetini taşır; Geri Al'dan sonra satır "bitti" döner.
        let link = "https://files.example/dl/rapor.pdf?v=2"
        let report = try setup.transfer(.aria2, "c1", name: "rapor.pdf", status: .completed, source: link)
        await setup.report(report)
        let digest = try #require(model.historyLinkDigest?.digest(of: link))
        #expect(setup.entries(report.id).first?.urlDigest == digest)
        try await PutBackModelTests.remove(setup, report.id)
        let reportToast = try #require(model.toast)
        model.undoTrash(reportToast)
        await model.putBackReaddTask?.value
        #expect(model.records[report.id]?.status == .completed)
        let reopened = try #require(setup.entries(report.id).first)
        #expect(reopened.removedAt == nil && !reopened.dataTrashed && reopened.urlDigest == digest)
        let saved: [TransferHistoryEntry] = model.historyStore.load().entries.filter { $0.transferID == report.id.description }
        #expect(saved.first?.urlDigest == digest, "saved")

        // Yeni adla geri konan öğe: kullanıcının dosyası kalır, aktarım yeniden eklenmez.
        let list = try setup.transfer(.aria2, "c2", name: "liste.csv", status: .completed, source: "https://files.example/liste.csv")
        await setup.report(list)
        try await PutBackModelTests.remove(setup, list.id)
        let listPath = try #require(list.localPath)
        try Data("new".utf8).write(to: listPath)
        let listToast = try #require(model.toast)
        model.undoTrash(listToast)
        await model.putBackReaddTask?.value
        #expect(model.records[list.id] == nil)
        #expect(model.toast?.message == "“liste.csv” was already there; it was put back as “liste 2.csv”")
        #expect(!model.shownToasts.contains("“liste.csv” is back in the list, paused"))

        // Tuz yalnızca fikstürün klasöründe, sahibine özel; dışarı verilen hiçbir şeyde yok.
        let saltFile = setup.support.appendingPathComponent(LinkDigest.fileName)
        #expect(try FileManager.default.attributesOfItem(atPath: saltFile.path)[.posixPermissions] as? Int == 0o600)
        let salt = try Data(contentsOf: saltFile)
        let hex = salt.map { String(format: "%02x", $0) }.joined()
        let exported = try SettingsTransfer.export(values: setup.settings.portableValues, labels: setup.settings.labelGroups,
                                                   folderRules: setup.settings.folderRules, home: model.sandboxHome)
        let diagnostic: String = model.diagnosticReportText()
        let texts: [String] = [String(decoding: exported, as: UTF8.self), diagnostic]
        let base64: String = salt.base64EncodedString()
        for text in texts {
            #expect(!text.contains(hex))
            #expect(!text.contains(base64))
            #expect(!text.contains(LinkDigest.fileName))
        }
        let summaries: [String] = model.appLog.entries.map(\.message)
        let details: [String] = model.appLog.entries.compactMap(\.detail)
        #expect(!summaries.contains { $0.contains("files.example") || $0.contains("film.mkv") })
        #expect(!(summaries + details).contains { $0.contains(hex) || $0.contains(base64) })
    }
}

/// Madde 501, gerçek aria2 ve 127.0.0.1'deki bir sunucuyla: verisi gelmiş, duraklatılmış bağlantı indirmesi Çöp
/// Sepeti'yle kaldırılır; Geri Al dosyayı ve `.aria2` denetim dosyasını geri koyar, bağlantı aynı klasöre aynı adla
/// duraklatılmış yeniden eklenir, kendiliğinden başlamaz ve sürdürülünce aynı dosyaya tamamlanır ("ad.1" yok).
@Suite(.serialized, .enabled(if: allEnginesAvailable))
@MainActor
struct PutBackReaddAppTests {
    @Test func z501rAPausedLinkDownloadComesBackPausedAfterPutBackAndFinishesInPlace() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)

        let body = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) })
        let server = try NamingHTTPServer(files: ["big.bin": body], redirects: [:], dispositions: [:])
        server.heldBytes = ["big.bin": 120_000]
        try await server.start()
        defer { server.stop() }
        let link = try #require(LinkClassifier.classify(server.url("files/big.bin")))
        #expect(await model.add([link], directory: fixture.downloads, labels: ["z501r"]).isEmpty, "\(model.alert?.message ?? "-")")
        #expect(await waitUntil(model, timeout: 30) { model.transfers.first { $0.completedBytes > 0 } != nil })
        let id = try #require(model.transfers.first?.id)
        await model.pauseNow([id])
        #expect(await waitUntil(model, timeout: 20) { model.transfer(id)?.status == .paused })

        let file = fixture.downloads.appendingPathComponent("big.bin")
        model.requestRemove([id], trashData: true)
        let action = try #require(model.alert?.action)
        action()
        model.alert = nil
        #expect(await waitUntil(model, timeout: 20) { model.records[id] == nil && model.toast?.putBack.isEmpty == false })
        #expect(!FileManager.default.fileExists(atPath: file.path) && !FileManager.default.fileExists(atPath: file.path + ".aria2"))

        let shown = try #require(model.toast)
        model.undoTrash(shown)
        await model.putBackReaddTask?.value
        let record = try #require(model.records.values.first { $0.labels == ["z501r"] })
        #expect(record.id != id && record.status == .paused)
        #expect(record.localPath == file.path && record.source == link.text)
        #expect(model.shownToasts.contains(fixture.settings.t(.toastPutBackReaddedOne, "big.bin")), "\(model.shownToasts)")
        await model.refresh()
        try await Task.sleep(for: .seconds(1))
        await model.refresh()
        #expect(model.transfer(record.id)?.status == .paused, "never starts by itself")

        server.heldBytes = [:]
        await model.resumeTransfers([record.id])
        #expect(await waitUntil(model, timeout: 30) { model.records[record.id]?.status == .completed },
                "\(String(describing: model.records[record.id]?.status))")
        #expect(try Data(contentsOf: file) == body, "finished in place from the put-back data")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: fixture.downloads.path)) ?? []) == ["big.bin"])
        let runs: [TransferHistoryEntry] = model.transferHistory.filter { $0.name == "big.bin" }
        #expect(runs.count == 1, "\(runs)")
        let run = try #require(runs.first)
        #expect(run.result == .completed && run.removedAt == nil)
        let expected: String? = model.historyLinkDigest?.digest(of: link.text)
        #expect(run.urlDigest != nil && run.urlDigest == expected)
        await fixture.shutdown()
    }

    /// Kaldırma ile Geri Koy arasında uygulama yeniden açılır: kaldırılan kaydın diskteki kopyası (0600, destek klasöründe)
    /// açılışta okunur; Aktarım Geçmişi'nin Geri Koy'u satırı duraklatılmış geri getirir, sürdürülünce aynı dosyaya biter.
    /// Sonra kopya boştur.
    @Test func z702APausedLinkDownloadComesBackPausedAfterARelaunchAndPutBack() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)

        let body = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 11 &+ 5) })
        let server = try NamingHTTPServer(files: ["z702.bin": body], redirects: [:], dispositions: [:])
        server.heldBytes = ["z702.bin": 120_000]
        try await server.start()
        defer { server.stop() }
        let link = try #require(LinkClassifier.classify(server.url("files/z702.bin")))
        #expect(await model.add([link], directory: fixture.downloads, labels: ["z702"]).isEmpty, "\(model.alert?.message ?? "-")")
        #expect(await waitUntil(model, timeout: 30) { model.transfers.first { $0.completedBytes > 0 } != nil })
        let id = try #require(model.transfers.first?.id)
        await model.pauseNow([id])
        #expect(await waitUntil(model, timeout: 20) { model.transfer(id)?.status == .paused })

        let file = fixture.downloads.appendingPathComponent("z702.bin")
        model.requestRemove([id], trashData: true)
        let action = try #require(model.alert?.action)
        action()
        model.alert = nil
        #expect(await waitUntil(model, timeout: 20) { model.records[id] == nil && model.toast?.putBack.isEmpty == false })
        #expect(!FileManager.default.fileExists(atPath: file.path) && !FileManager.default.fileExists(atPath: file.path + ".aria2"))
        let keptFile = model.putBackRecordStore.url
        #expect(try FileManager.default.attributesOfItem(atPath: keptFile.path)[.posixPermissions] as? Int == 0o600)
        #expect(model.putBackRecordStore.load().map(\.record.source) == [link.text])
        await fixture.shutdown()

        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        let again = reopened.model
        await again.launch()
        #expect(again.removedForPutBack.map(\.record.name) == ["z702.bin"], "read back at launch")
        let entry = try #require(again.transferHistory.first { $0.name == "z702.bin" && $0.trashedItems != nil })
        #expect(again.canPutBack(entry))
        let result = again.putBackTransferHistoryEntries([entry.id])
        #expect(result.succeeded, "\(result.message)")
        await again.putBackReaddTask?.value
        let record = try #require(again.records.values.first { $0.labels == ["z702"] })
        #expect(record.status == .paused && record.localPath == file.path && record.source == link.text)
        #expect(again.shownToasts.contains(reopened.settings.t(.toastPutBackReaddedOne, "z702.bin")), "\(again.shownToasts)")
        #expect(again.removedForPutBack.isEmpty && again.putBackRecordStore.load().isEmpty, "taken by the Put Back")
        await again.refresh()
        try await Task.sleep(for: .seconds(1))
        await again.refresh()
        #expect(again.transfer(record.id)?.status == .paused, "never starts by itself")

        server.heldBytes = [:]
        await again.resumeTransfers([record.id])
        #expect(await waitUntil(again, timeout: 30) { again.records[record.id]?.status == .completed },
                "\(String(describing: again.records[record.id]?.status))")
        #expect(try Data(contentsOf: file) == body, "finished in place from the put-back data")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: fixture.downloads.path)) ?? []) == ["z702.bin"])
        await reopened.shutdown()
    }
}

/// Madde 501, gerçek transmission-create ve transmission-daemon ile (ağ yok: izleyici yok, DHT, PEX ve LPD kapalı): iki
/// dosyalı torrentin yalnızca ilk dosyası diskte; "var olan veriyi kullan"la eklenip doğrulanan duraklatılmış torrent Çöp
/// Sepeti'yle (testin klasörü) kaldırılır. Geri Al klasörü geri koyar; torrent aynı klasöre aynı bilgi özetiyle yeniden
/// eklenir, Transmission veriyi yeniden doğrular, satır kendiliğinden başlamaz. Eksik dosyanın istenmemesi, öncelik, hız ve
/// oran sınırları da geri gelir (istenen veri tam: satır "bitti").
@Suite(.serialized, .enabled(if: allEnginesAvailable && EngineSandbox.isAvailable
    && FileManager.default.isExecutableFile(atPath: packageRoot.appendingPathComponent("Vendor/transmission/transmission-create").path)))
@MainActor
struct PutBackReaddTorrentAppTests {
    @Test func z501tATorrentComesBackPausedWithItsDataVerifiedAfterPutBack() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        #expect(model.engineStates[.transmission]?.isRunning == true)

        // 1.bin tam 8 parça (16 KiB): doğrulanan bayt yalnızca onundur; 2.bin torrent oluşturulduktan sonra silinir.
        let folder = fixture.downloads.appendingPathComponent("z501tAlbum", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = Data((0..<131_072).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 7) })
        try first.write(to: folder.appendingPathComponent("1.bin"))
        try Data(repeating: 9, count: 40_000).write(to: folder.appendingPathComponent("2.bin"))
        model.beginCreateTorrent(source: folder)
        model.updateCreateTorrent {
            $0.pieceSizeKiB = 16
            $0.seed = false
        }
        let target = fixture.root.appendingPathComponent("z501tAlbum.torrent")
        #expect(await model.createTorrent(saveTo: target), "\(model.alert?.message ?? "-")")
        let data = try Data(contentsOf: target)
        let id = TransferID(engine: .transmission, native: try #require(try TorrentMetainfo.parse(data).infoHash))
        try FileManager.default.removeItem(at: folder.appendingPathComponent("2.bin"))

        let outcome = try await model.addTorrentChecked(.metainfo(data), to: fixture.downloads, starts: false, choice: .useExisting,
                                                        labels: ["z501t"])
        #expect(outcome == .added(id, .placed(renamed: nil)), "\(outcome)")
        #expect(await waitUntil(model, timeout: 60) {
            model.transfer(id)?.status == .paused && model.transfer(id)?.completedBytes == 131_072
        }, "\(String(describing: model.transfer(id)))")
        // Eksik 2.bin istenmiyor, 1.bin yüksek öncelikli, indirme hızı ve oran sınırı (z501l): Geri Koy'dan sonra da öyle.
        let client = try #require(await model.transmission.client)
        let options = TorrentOptions(downloadLimited: true, downloadLimitKB: 321, ratioMode: .custom, ratioLimit: 1.5,
                                     idleMode: .custom, idleMinutes: 45)
        try await client.setFiles(id.native, indices: [1], wanted: false)
        try await client.setPriority(id.native, indices: [0], priority: .high)
        try await client.setOptions(id.native, options)
        #expect(await waitUntil(model, timeout: 30) { model.transfer(id)?.status == .completed }, "only wanted data counts")

        model.requestRemove([id], trashData: true)
        let action = try #require(model.alert?.action)
        action()
        model.alert = nil
        #expect(await waitUntil(model, timeout: 30) { model.records[id] == nil && model.toast?.putBack.isEmpty == false })
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(try await client.torrents(fields: ["hashString"], hashes: [id.native]).isEmpty, "removed from the daemon")

        let shown = try #require(model.toast)
        model.undoTrash(shown)
        await model.putBackReaddTask?.value
        #expect(try Data(contentsOf: folder.appendingPathComponent("1.bin")) == first, "data back in place, unchanged")
        let record = try #require(model.records[id])
        #expect(record.directory == fixture.downloads.path && record.nameCheck == nil && record.labels == ["z501t"])
        #expect(model.shownToasts.contains(fixture.settings.t(.toastPutBackReaddedOne, "z501tAlbum")), "\(model.shownToasts)")
        #expect(await waitUntil(model, timeout: 60) {
            model.transfer(id)?.status == .completed && model.transfer(id)?.completedBytes == 131_072
        }, "verified again, 2.bin still unwanted: \(String(describing: model.transfer(id)))")
        let verified = try #require(try await client.torrents(fields: ["hashString", "haveValid", "status", "downloadDir", "files", "fileStats"]
                                                                  + TorrentOptions.fields, hashes: [id.native]).first)
        #expect(verified["haveValid"]?.int64 == 131_072 && verified["status"]?.int == 0, "\(verified)")
        let detail = TransmissionMapper.detail(from: verified)
        #expect(detail.files.map(\.isWanted) == [true, false] && detail.files.map(\.priority) == [.high, .normal], "\(detail.files)")
        #expect(detail.options?.downloadLimited == true && detail.options?.downloadLimitKB == 321, "\(String(describing: detail.options))")
        #expect(detail.options?.ratioMode == .custom && detail.options?.ratioLimit == 1.5 && detail.options?.idleMode == .custom
            && detail.options?.idleMinutes == 45, "\(String(describing: detail.options))")
        await model.refresh()
        try await Task.sleep(for: .seconds(1))
        await model.refresh()
        let later = try await client.torrents(fields: ["hashString", "status"], hashes: [id.native]).first
        #expect(model.transfer(id)?.status == .completed && later?["status"]?.int == 0, "never starts by itself")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []) == ["1.bin"])
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: model.torrentStagingDirectory.path)) ?? []).isEmpty)
        #expect(!model.transferHistory.contains { $0.transferID == id.description && $0.removedAt != nil })
        await fixture.shutdown()
    }
}
