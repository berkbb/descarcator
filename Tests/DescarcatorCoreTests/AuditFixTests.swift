// SPDX-License-Identifier: GPL-3.0-only
@testable import DescarcatorCore
import DescarcatorShared
import Foundation
import Testing

/// 2026-12-09 denetiminin düzeltmeleri (çekirdek).
struct AuditFixTests {
    /// Her dosyanın yolu torrentin adını (v2 ağacında klasör adlarını) yineler: toplam yol metni sınırlıdır.
    @Test func torrentPathsCannotMultiplyALongNameWithoutBound() throws {
        let files = String(repeating: "d6:lengthi0e4:pathl1:aee", count: 200)
        let long = String(repeating: "n", count: 1 << 20)
        let bomb = "d4:infod5:filesl\(files)e4:name\(long.utf8.count):\(long)12:piece lengthi16384e6:pieces0:ee"
        #expect(throws: TorrentMetainfo.ParseError.invalid) { try TorrentMetainfo.parse(Data(bomb.utf8)) }
        let fine = "d4:infod5:filesl\(files)e4:name4:kisa12:piece lengthi16384e6:pieces0:ee"
        #expect(try TorrentMetainfo.parse(Data(fine.utf8)).files.count == 200)

        let tree = (0..<200).map { "\(String($0).utf8.count):\($0)d0:d6:lengthi0eee" }.sorted().joined()
        let v2 = "d4:infod9:file treed\(long.utf8.count):\(long)d\(tree)ee12:meta versioni2e4:name1:x12:piece lengthi16384eee"
        #expect(throws: TorrentMetainfo.ParseError.invalid) { try TorrentMetainfo.parse(Data(v2.utf8)) }
    }

    /// Transmission'ın bildirdiği ad indirme klasörünün dışını gösteriyorsa öğenin yolu olmaz; içeride kalan ad yolunu korur.
    @Test func aTorrentNameThatLeavesTheFolderIsNotUsedAsThePath() throws {
        func torrent(_ name: String) -> JSONValue {
            ["hashString": "0123456789abcdef0123456789abcdef01234567", "name": .string(name), "downloadDir": "/Users/x/Downloads",
             "status": 0, "metadataPercentComplete": 1]
        }
        #expect(try #require(TransmissionMapper.transfer(from: torrent("film.mkv"))).localPath?.path == "/Users/x/Downloads/film.mkv")
        #expect(try #require(TransmissionMapper.transfer(from: torrent("a/b"))).localPath?.path == "/Users/x/Downloads/a/b")
        for name in ["..", ".", "../Belgeler/x.zip", "a/../../x", "/etc/x", "a//b"] {
            let transfer = try #require(TransmissionMapper.transfer(from: torrent(name)))
            #expect(transfer.localPath == nil && transfer.directory?.path == "/Users/x/Downloads", "\(name)")
        }
        // Eski bir sürümün kayda yazdığı dışarıyı gösteren yol, torrent yeniden görülünce kayıttan silinir.
        var record = TransferRecord(id: TransferID(engine: .transmission, native: "0123456789abcdef0123456789abcdef01234567"),
                                    name: "..", status: .paused, directory: "/Users/x/Downloads")
        record.localPath = "/Users/x/Downloads/.."
        record.update(from: try #require(TransmissionMapper.transfer(from: torrent(".."))))
        #expect(record.localPath == nil)
    }

    /// Parolasız kullanıcı adı da günlükte gizlenir (erişim anahtarı çoğu kez oraya yazılır).
    @Test func aUserNameAloneInAnAddressIsRedacted() {
        let scrubber = LogScrubber(secrets: [])
        let line = scrubber.scrub("URI=https://ghp_TOKEN12345@example.org/repo.zip selected, sftp://ali@nas.example/x")
        #expect(!line.contains("ghp_TOKEN12345") && !line.contains("ali@"))
        #expect(line.contains("https://<redacted>@example.org/repo.zip") && line.contains("sftp://<redacted>@nas.example/x"))
        #expect(scrubber.scrub("https://example.org/a@b.zip") == "https://example.org/a@b.zip", "yoldaki @ kullanıcı adı değildir")
        #expect(scrubber.scrub("https://u:p4ss@example.org/") == "https://u:<redacted>@example.org/")
        for plain in ["https://example.org?login_hint=me@example.com", "https://example.org#a@b"] {
            #expect(scrubber.scrub(plain) == plain, "sunucu adı silinmez")
        }
        #expect(scrubber.scrub("https://a,b@example.org/x") == "https://<redacted>@example.org/x", "virgüllü anahtar da gizlenir")
    }

    /// Yalnızca olmayan dosya "kayıt yok" demektir; boş ya da okunamayan dosya kenara alınır, üzerine yazılmaz.
    @Test func anEmptyOrUnreadableRecordsFileIsSetAside() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("descarcator-audit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("transfers.json")
        #expect(TransferRecordStore(url: url).load() == .loaded([]))
        try Data().write(to: url)
        guard case .setAside(let aside) = TransferRecordStore(url: url).load() else { Issue.record("not set aside"); return }
        #expect(FileManager.default.fileExists(atPath: aside.path) && !FileManager.default.fileExists(atPath: url.path))
        // Aynı saniyede ikinci kez: ad alınmış olsa da kenara alınır (yerinde kalıp üzerine yazılmaz).
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        guard case .setAside(let second) = TransferRecordStore(url: url).load() else { Issue.record("a folder is not a records file"); return }
        #expect(second != aside || !FileManager.default.fileExists(atPath: url.path))
        #expect(FileManager.default.fileExists(atPath: second.path) && !FileManager.default.fileExists(atPath: url.path))
    }

    /// rclone'un yarım dosyası "<ad>.<8 onaltılık>.partial" adını taşır; başka adlar alınmaz.
    @Test func trashCandidatesIncludeRclonePartialFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("descarcator-audit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["film.mkv.0a1b2c3d.partial", "film.mkv.zzzzzzzz.partial", "film.mkv.0a1b2c3d4.partial", "film.mkv2.0a1b2c3d.partial",
                     "baska.mkv.0a1b2c3d.partial", "._not.txt.0a1b2c3d.partial"] {
            try Data("x".utf8).write(to: folder.appendingPathComponent(name))
        }
        let names = DownloadTrash.candidates(for: folder.appendingPathComponent("film.mkv"), engine: .rclone).map(\.lastPathComponent)
        #expect(names == ["film.mkv", "film.mkv.partial", "film.mkv.0a1b2c3d.partial"])
        // "._" ile başlayan dosyanın yarımı da bulunur (`FileManager` listeleri onu göstermez).
        let hidden = DownloadTrash.candidates(for: folder.appendingPathComponent("._not.txt"), engine: .rclone).map(\.lastPathComponent)
        #expect(hidden == ["._not.txt", "._not.txt.partial", "._not.txt.0a1b2c3d.partial"])
        // Geri Koy o yarım dosyayı ana öğenin yanında sayar (ayrı bir öğe değildir).
        var outcome = TrashPutBack.Outcome()
        outcome.placed = [
            .init(original: "/d/film.mkv", placed: "/d/film.mkv", trashed: "/t/film.mkv"),
            .init(original: "/d/film.mkv.0a1b2c3d.partial", placed: "/d/film.mkv.0a1b2c3d.partial", trashed: "/t/film.mkv.0a1b2c3d.partial"),
        ]
        #expect(outcome.mainItems.map(\.original) == ["/d/film.mkv"])
    }

    /// Bekleyen indirmeler tek sayfaya sığmazsa hepsi tek istekte (anlık görüntü olarak) yeniden okunur.
    @Test func aria2WaitingDownloadsBeyondOnePageAreReadInOneSnapshot() async throws {
        func page(_ range: Range<Int>) -> JSONValue { .array(range.map { ["gid": .string("g\($0)"), "status": "waiting"] }) }
        let size = Aria2Client.pageSize
        let transport = FakeTransport([
            FakeTransport.json(["result": [[[["gid": "active", "status": "active"]]], [page(0..<size)], [[]]]]),
            FakeTransport.json(["result": [[[["gid": "active", "status": "active"]]], [page(0..<2 * size + 7)], [[]]]]),
        ])
        let client = Aria2Client(port: 6800, secret: "gizli", transport: transport)
        let all = try await client.statuses()
        #expect(all.count == 1 + 2 * size + 7 && Set(all.compactMap { $0["gid"]?.string }).count == all.count)
        let asked = transport.recorded.map { $0.body["params"]?.array?.first?.array?[safe: 1]?["params"]?.array?[safe: 2]?.int }
        #expect(transport.recorded.count == 2 && asked == [size, size * Aria2Client.maxWaitingPages])

        let short = FakeTransport([FakeTransport.json(["result": [[[]], [page(0..<3)], [[]]]])])
        #expect(try await Aria2Client(port: 6800, secret: "gizli", transport: short).statuses().count == 3)
        #expect(short.recorded.count == 1, "kısa sayfadan sonra başka istek yok")
    }

    /// Metalink adlarında klasör olan üst öğe dosya sayılmaz (uzantı bölünmez); küme ile aynı sonuç.
    @Test func metalinkTopLevelsThatAreFoldersKeepTheirWholeName() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("descarcator-audit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("set.v1"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent("tek.zip"))
        defer { try? FileManager.default.removeItem(at: folder) }
        let renames = MetalinkNames.plan(names: ["set.v1/a.bin", "set.v1/b.bin", "tek.zip"], in: folder)
        #expect(Set(renames.map(\.old)) == ["set.v1", "tek.zip"])
        #expect(renames.first { $0.old == "tek.zip" }?.new.hasSuffix(".zip") == true)
        #expect(renames.first { $0.old == "set.v1" }?.new.hasPrefix("set.v1") == true)
    }
}
