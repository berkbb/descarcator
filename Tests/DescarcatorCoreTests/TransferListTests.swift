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
}
