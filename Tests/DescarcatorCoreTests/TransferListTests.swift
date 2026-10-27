// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Grup 11 (aktarım listesi ve torrent dosyaları): etiketler (madde 21), sıralama ve parça çubuğu (madde 26), izleme
/// klasörü (madde 19), torrent dosyaları (madde 27) ve bitiş işleri (madde 24). Örnekler paketteki transmission-daemon
/// 4.1.4'ün ve rclone v1.75.2'nin gerçek yanıtlarından alındı.
struct TransferListTests {
    /// transmission-daemon 4.1.4 `torrent-get` yanıtından (19 parçalık, 16 KiB parçalı tek dosyalık torrent, eklendikten
    /// sonra; yollar kısaltıldı).
    static let capturedTorrent: JSONValue = try! JSONValue.decode(Data("""
    {"availability": [-1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1], "corruptEver": 0,
     "hashString": "af90774ca5b66ffd5da38399f03fd6dda0c7fbae", "haveValid": 300000, "labels": ["Films", "Ürün çok"],
     "percentDone": 1.0, "pieceCount": 19, "pieceSize": 16384, "pieces": "///g", "status": 0,
     "torrentFile": "/tmp/probe/cfg/Torrents/af90774ca5b66ffd5da38399f03fd6dda0c7fbae.torrent", "name": "file.bin",
     "sizeWhenDone": 300000, "leftUntilDone": 0, "metadataPercentComplete": 1}
    """.utf8))

    // MARK: Etiketler (madde 21)

    /// Uygulama etiketleri daemon'un kabul ettiği biçime getirir (4.1.4: virgüllü ve boş etiket reddedilir, boşluklar
    /// atılır, aynısı bir kez tutulur).
    @Test func labelsFollowTheDaemonsRules() {
        #expect(TransferLabels.validate("  Filmler ") == .success("Filmler"))
        #expect(TransferLabels.validate("A,B") == .failure(.comma))
        #expect(TransferLabels.validate("   ") == .failure(.empty))
        #expect(TransferLabels.validate("satır\nsonu") == .failure(.control))
        #expect(TransferLabels.validate(String(repeating: "x", count: TransferLabels.maxLength)) == .success(String(repeating: "x", count: 64)))
        #expect(TransferLabels.validate(String(repeating: "x", count: TransferLabels.maxLength + 1)) == .failure(.tooLong))
        #expect(TransferLabels.normalized([" dup", "dup", "", "a,b", "Muzică", "Ürün çok"]) == ["dup", "Muzică", "Ürün çok"])
        #expect(TransferLabels.setting("Yeni", true, in: ["Eski"]) == ["Eski", "Yeni"])
        #expect(TransferLabels.setting("Eski", false, in: ["Eski", "Yeni"]) == ["Yeni"])
        #expect(TransferLabels.setting("a,b", true, in: ["Eski"]) == ["Eski"])
        #expect(TransferLabels.sorted(["film 10", "Film 2", "ağ", "Zeta"]) == ["ağ", "Film 2", "film 10", "Zeta"])
    }

    /// `torrent-get`'in etiketleri gerçek yanıttan okunur; ekleme isteği etiketleri yalnızca varsa gönderir.
    @Test func torrentLabelsAreReadAndSent() throws {
        let transfer = try #require(TransmissionMapper.transfer(from: Self.capturedTorrent))
        #expect(transfer.labels == ["Films", "Ürün çok"])
        #expect(TransmissionClient.listFields.contains("labels"))
        let plain = TransmissionClient.addArguments(["metainfo": "x"], URL(fileURLWithPath: "/tmp"), paused: true)
        #expect(plain["labels"] == nil)
        let labelled = TransmissionClient.addArguments(["metainfo": "x"], URL(fileURLWithPath: "/tmp"), paused: true,
                                                       labels: [" Filmler ", "a,b", "Filmler"])
        #expect(labelled["labels"] == ["Filmler"])
    }

    /// Eski kayıtlar etiketsiz okunur; etiketler kayıtta saklanır ve geri okunur. Torrentin kaydı Transmission'ınkini izler,
    /// aria2 kaydı kendi etiketlerini korur (motor etiket bildirmez).
    @Test func recordsKeepLabelsBackwardCompatibly() throws {
        let old = Data(#"{"version":1,"records":[{"id":{"engine":"aria2","native":"abc"},"name":"eski.iso","status":"completed","bilinmeyen":1}]}"#.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let envelope = try decoder.decode(TransferRecordStore.Envelope.self, from: old)
        #expect(envelope.records.first?.labels == [])

        let workspace = try Workspace("labels-record")
        let store = TransferRecordStore(url: workspace.url("transfers.json"))
        var aria2 = TransferRecord(id: TransferID(engine: .aria2, native: "a1"), name: "a.iso", status: .downloading,
                                   labels: ["İndirme", "a,b"])
        #expect(aria2.labels == ["İndirme"])
        try store.save([aria2])
        guard case .loaded(let loaded) = store.load() else { Issue.record("okunamadı"); return }
        #expect(loaded.first?.labels == ["İndirme"])

        aria2.update(from: Transfer(id: aria2.id, name: "a.iso", status: .downloading))
        #expect(aria2.labels == ["İndirme"], "aria2 etiket bildirmez, kayıttakiler kalır")
        var torrent = TransferRecord(id: TransferID(engine: .transmission, native: "h"), name: "t", status: .paused, labels: ["Eski"])
        torrent.update(from: Transfer(id: torrent.id, name: "t", status: .paused, labels: ["Films"]))
        #expect(torrent.labels == ["Films"], "torrentlerde Transmission'ınki geçerli")
        #expect(torrent.transfer.labels == ["Films"])
    }

    /// Gruplar ayarlarda JSON olarak saklanır; bozuk veri, geçersiz adlar ve göreli klasörler atılır.
    @Test func labelGroupsDecodeTolerantly() {
        let groups = [LabelGroup(name: "Filmler", downloadFolder: "/Users/test/Filmler"), LabelGroup(name: "Filmler"),
                      LabelGroup(name: "a,b"), LabelGroup(name: "Diziler", downloadFolder: "göreli/klasör")]
        let decoded = LabelGroup.decode(LabelGroup.encode(groups))
        #expect(decoded == [LabelGroup(name: "Filmler", downloadFolder: "/Users/test/Filmler"), LabelGroup(name: "Diziler")])
        #expect(LabelGroup.decode(Data("bozuk".utf8)).isEmpty)
        #expect(LabelGroup.decode(nil).isEmpty)
        #expect(LabelGroup.decode(Data(#"[{"name":"Ses","bilinmeyen":true},{"downloadFolder":"/x"}]"#.utf8)) == [LabelGroup(name: "Ses")])
    }

    // MARK: Sıralama ve parça çubuğu (madde 26)

    static func transfer(_ name: String, _ index: Int, fraction: Double, speed: Int64, ratio: Double?, added: TimeInterval) -> Transfer {
        Transfer(id: TransferID(engine: .aria2, native: "g\(index)"), name: name, status: .downloading, totalBytes: 1000,
                 completedBytes: Int64(fraction * 1000), downloadSpeed: speed, ratio: ratio, addedAt: Date(timeIntervalSince1970: added))
    }

    /// Her anahtar kendi değerine göre sıralar; eşitlerde liste sırası korunur (satırlar yenilemede yer değiştirmez).
    @Test func sortingIsStableForEveryKey() {
        let list = [
            Self.transfer("film 10.mkv", 0, fraction: 0.5, speed: 300, ratio: nil, added: 30),
            Self.transfer("Film 2.mkv", 1, fraction: 0.9, speed: 0, ratio: 1.5, added: 10),
            Self.transfer("ağ.iso", 2, fraction: 0.5, speed: 300, ratio: 0.2, added: 20),
            Self.transfer("zeta.zip", 3, fraction: 0.1, speed: 900, ratio: nil, added: 20),
        ]
        let names = { (sort: TransferSort) in sort.sorted(list).map(\.name) }
        #expect(names(TransferSort()) == list.map(\.name))
        #expect(names(TransferSort(key: .queue, ascending: false)) == list.reversed().map(\.name))
        #expect(names(TransferSort(key: .name)) == ["ağ.iso", "Film 2.mkv", "film 10.mkv", "zeta.zip"])
        #expect(names(TransferSort(key: .name, ascending: false)) == ["zeta.zip", "film 10.mkv", "Film 2.mkv", "ağ.iso"])
        #expect(names(TransferSort(key: .progress, ascending: false)) == ["Film 2.mkv", "film 10.mkv", "ağ.iso", "zeta.zip"])
        #expect(names(TransferSort(key: .speed, ascending: false)) == ["zeta.zip", "film 10.mkv", "ağ.iso", "Film 2.mkv"])
        #expect(names(TransferSort(key: .ratio, ascending: false)) == ["Film 2.mkv", "ağ.iso", "film 10.mkv", "zeta.zip"])
        #expect(names(TransferSort(key: .dateAdded, ascending: false)) == ["film 10.mkv", "ağ.iso", "zeta.zip", "Film 2.mkv"])
        #expect(TransferSort().allowsManualOrder && !TransferSort(key: .queue, ascending: false).allowsManualOrder)
        #expect(!TransferSort(key: .name).allowsManualOrder)
        #expect(TransferSortKey.dateAdded.defaultAscending == false && TransferSortKey.name.defaultAscending)
    }

    /// Bit alanı paketteki daemon'un biçimindedir (parça 0 ilk baytın en yüksek biti): yakalanan "///g" 19 parçanın hepsi.
    @Test func pieceSummaryReadsTheDaemonsBitfield() throws {
        let captured = try #require(PieceSummary(torrent: Self.capturedTorrent))
        #expect(captured.pieceCount == 19 && captured.have.count == 19 && captured.have.allSatisfy { $0 == 255 })
        #expect(captured.unavailable == Array(repeating: 0, count: 19), "elde olan parça (-1) bulunamayan sayılmaz")
        #expect(captured.haveFraction == 1)
        // Doğrulamada ilk parçası bozuk çıkan aynı torrentin yanıtı ("f//g"): yalnızca parça 0 eksik.
        let damaged = try #require(PieceSummary(pieces: "f//g", pieceCount: 19))
        #expect(damaged.have.first == 0 && damaged.have.dropFirst().allSatisfy { $0 == 255 } && damaged.unavailable == nil)

        // 400 parça, 100 dilim: ilk yarısı elde; eksiklerin yarısı bağlı hiçbir eşte yok.
        var bits = Data(repeating: 0, count: 50)
        for index in 0..<25 { bits[index] = 0xFF }
        let availability = (0..<400).map { $0 < 200 ? -1 : ($0 < 300 ? 0 : 2) }
        let summary = try #require(PieceSummary(pieces: bits.base64EncodedString(), pieceCount: 400, availability: availability))
        #expect(summary.have.count == 100 && summary.have[0] == 255 && summary.have[49] == 255 && summary.have[50] == 0)
        #expect(summary.unavailable?[60] == 255 && summary.unavailable?[80] == 0 && summary.unavailable?[10] == 0)
        #expect(summary.hasUnavailablePieces && abs(summary.haveFraction - 0.5) < 0.01)

        // Uymayan yanıtlar okunmaz: bit alanı ya da bulunabilirlik parça sayısıyla uyuşmuyor.
        #expect(PieceSummary(pieces: "///g", pieceCount: 30) == nil)
        #expect(PieceSummary(pieces: "bozuk!", pieceCount: 19) == nil)
        #expect(PieceSummary(pieces: "///g", pieceCount: 19, availability: [1, 2])?.unavailable == nil)
        #expect(PieceSummary(pieces: "", pieceCount: 0) == nil)
    }

    // MARK: Bitiş işleri (madde 24)

    /// rclone v1.75.2 `operations/check` çıktıları (yerel iki klasörle yakalandı): aynı, bozuk, eksik, özetsiz.
    @Test func rcloneCheckOutputMapsToAnHonestResult() throws {
        let decode = { (text: String) throws -> RcloneCheckResult in RcloneCheckResult(try JSONValue.decode(Data(text.utf8))) }
        let same = try decode(#"{"combined": ["= one.bin", "= two.bin", "= sub/three.bin"], "differ": [], "error": [], "hashType": "md5", "missingOnDst": [], "missingOnSrc": [], "status": "OK", "success": true}"#)
        #expect(same.verification == .checksumMatched("md5"))
        let corrupt = try decode(#"{"combined": ["= one.bin", "= sub/three.bin", "* two.bin"], "differ": ["two.bin"], "error": [], "hashType": "md5", "missingOnDst": [], "missingOnSrc": [], "status": "1 differences found", "success": false}"#)
        #expect(corrupt.verification == .damagedFiles(1) && corrupt.verification.isDamaged)
        let missing = try decode(#"{"combined": ["* two.bin", "= one.bin", "+ sub/three.bin"], "differ": ["two.bin"], "error": [], "hashType": "md5", "missingOnDst": ["sub/three.bin"], "missingOnSrc": [], "status": "2 differences found", "success": false}"#)
        #expect(missing.verification == .damagedFiles(2))
        let sizesOnly = try decode(#"{"combined": ["= a.bin"], "differ": [], "error": [], "missingOnDst": [], "missingOnSrc": [], "status": "OK", "success": true}"#)
        #expect(sizesOnly.verification == .sizesMatched, "özet yoksa yalnızca boyut denendi denir")
        let unreadable = try decode(#"{"combined": [], "differ": [], "error": ["a.bin"], "missingOnDst": [], "status": "1 errors", "success": false}"#)
        #expect(unreadable.verification == .failed("a.bin"))
    }

    /// Sonuç kayıtta saklanır; kapanırken süren doğrulama ("running") ve bilinmeyen değerler yapılmamış sayılır.
    @Test func verificationIsStoredBackwardCompatibly() throws {
        var record = TransferRecord(id: TransferID(engine: .rclone, native: "r"), name: "a", status: .completed)
        #expect(record.verification == nil && record.verificationAttempts == 0)
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for value: TransferVerification in [.piecesMatched, .checksumMatched("sha1"), .sizesMatched, .damagedBytes(16_384),
                                            .damagedFiles(2), .unavailable, .failed("x")] {
            record.verification = value
            record.verificationAttempts = 1
            let decoded = try decoder.decode(TransferRecord.self, from: try encoder.encode(record))
            #expect(decoded.verification == value && decoded.verificationAttempts == 1)
        }
        record.verification = .running
        #expect(try decoder.decode(TransferRecord.self, from: try encoder.encode(record)).verification == nil)
        let unknown = Data(#"{"id":{"engine":"rclone","native":"r"},"verification":{"gelecekte":{}},"verificationAttempts":-3}"#.utf8)
        let old = try decoder.decode(TransferRecord.self, from: unknown)
        #expect(old.verification == nil && old.verificationAttempts == 0)
        #expect(record.transfer.verification == .running)
    }

    // MARK: İzleme klasörü (madde 19)

    /// Yalnızca klasörün kendisindeki, gizli olmayan, boş olmayan düzenli .torrent dosyaları; tarayıcıların yarım
    /// indirmeleri, alt klasörler ve sembolik bağlar alınmaz.
    @Test func watchScanTakesOnlyPlainTorrentFiles() throws {
        let workspace = try Workspace("watch-scan")
        let folder = try workspace.mkdir("izlenen")
        try workspace.write("izlenen/bir.torrent", Data("d4:infoe".utf8))
        try workspace.write("izlenen/İKİ.TORRENT", Data("d4:infoe".utf8))
        try workspace.write("izlenen/.gizli.torrent", Data("x".utf8))
        try workspace.write("izlenen/yarım.torrent.crdownload", Data("x".utf8))
        try workspace.write("izlenen/yarım.torrent.part", Data("x".utf8))
        try workspace.write("izlenen/boş.torrent", Data())
        try workspace.write("izlenen/alt/derin.torrent", Data("x".utf8))
        try workspace.mkdir("izlenen/klasör.torrent")
        let outside = try workspace.write("dışarıda.torrent", Data("gizli".utf8))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("bağ.torrent"), withDestinationURL: outside)
        #expect(TorrentWatchScan.candidates(in: folder).map(\.name) == ["bir.torrent", "İKİ.TORRENT"])
        #expect(TorrentWatchScan.candidates(in: workspace.url("yok")).isEmpty)
    }

    /// Dosya ancak aynı kimlikle iki saniye görülünce hazırdır; değişen dosya yeniden beklenir, işlenen bir daha hazır
    /// olmaz (değişince yeni dosyadır), klasörden giden unutulur; saklanan liste bozuksa boştur.
    @Test func watchTrackerWaitsForStableFiles() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let first = WatchedTorrentFile(path: "/w/a.torrent", size: 100, modified: 1, inode: 7)
        var tracker = WatchFolderTracker()
        #expect(tracker.update([first], now: start) == ([], true))
        #expect(tracker.update([first], now: start.addingTimeInterval(1)) == ([], true))
        // Yazma sürüyor: boyut değişti, bekleme baştan.
        let grown = WatchedTorrentFile(path: "/w/a.torrent", size: 200, modified: 2, inode: 7)
        #expect(tracker.update([grown], now: start.addingTimeInterval(1.5)) == ([], true))
        #expect(tracker.update([grown], now: start.addingTimeInterval(3)) == ([], true))
        #expect(tracker.update([grown], now: start.addingTimeInterval(3.6)) == ([grown], false))
        tracker.markHandled(grown)
        #expect(tracker.update([grown], now: start.addingTimeInterval(10)) == ([], false), "işlenen dosya bir daha eklenmez")
        // Aynı adla başka bir dosya (yerine konmuş): yeni dosya.
        let replaced = WatchedTorrentFile(path: "/w/a.torrent", size: 200, modified: 9, inode: 8)
        #expect(tracker.update([replaced], now: start.addingTimeInterval(11)) == ([], true))
        #expect(tracker.update([replaced], now: start.addingTimeInterval(13)) == ([replaced], false))
        tracker.markHandled(replaced)
        #expect(tracker.handled == [replaced])
        tracker.forgetMissing([])
        #expect(tracker.handled.isEmpty)

        let workspace = try Workspace("watch-state")
        let state = workspace.url("support/watch-folder.json")
        tracker.markHandled(first)
        try tracker.save(state)
        #expect(WatchFolderTracker.load(state) == [first])
        #expect(posixPermissions(state) == 0o600)
        try Data("bozuk".utf8).write(to: state)
        #expect(WatchFolderTracker.load(state).isEmpty)
        var many = WatchFolderTracker()
        for index in 0..<(WatchFolderTracker.handledLimit + 5) {
            many.markHandled(WatchedTorrentFile(path: "/w/\(index).torrent", size: 1, modified: 0, inode: UInt64(index)))
        }
        #expect(many.handled.count == WatchFolderTracker.handledLimit && many.handled.first?.path == "/w/5.torrent")
    }

    /// FSEvents klasöre konan dosyayı bildirir.
    @Test func watchFolderStreamReportsNewFiles() async throws {
        let workspace = try Workspace("watch-stream")
        let folder = try workspace.mkdir("izlenen")
        let counter = Counter()
        let stream = TorrentWatchFolder(folder: folder) { counter.increment() }
        #expect(stream.start(latency: 0.1))
        defer { stream.stop() }
        try await Task.sleep(for: .milliseconds(300))
        try workspace.write("izlenen/yeni.torrent", Data("d4:infoe".utf8))
        #expect(await eventually(timeout: 10) { counter.value > 0 })
        #expect(!TorrentWatchFolder(folder: workspace.url("yok")) {}.start())
    }
}
