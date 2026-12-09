// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 520 (e): motorun bildirdiği yol yalnızca uygulamanın seçtiği klasörün içindeyse kullanılır (`ReportedPath`,
/// `TransferRecord.keepsLocalPath`). Sözcük denetimi dosya sistemine sormaz; eylem anındaki denetim (`staysInsideResolved`)
/// geçici klasördeki gerçek bağlantılarla sınanır.
@Suite struct ReportedPathTests {
    // MARK: Sözcük denetimi

    @Test func aPathInsideTheFolderIsKeptAtAnyDepth() {
        #expect(ReportedPath.isInside("/Users/a/Downloads/file.iso", folder: "/Users/a/Downloads"))
        // aria2 `out` alt yolla ve çok dosyalı Metalink'in en üstteki klasörü.
        #expect(ReportedPath.isInside("/Users/a/Downloads/sub/dir/file.iso", folder: "/Users/a/Downloads"))
        #expect(ReportedPath.isInside("/Users/a/Downloads/Proj", folder: "/Users/a/Downloads"))
        // "..." ve "..a" sıradan adlardır.
        #expect(ReportedPath.isInside("/Users/a/Downloads/...", folder: "/Users/a/Downloads"))
        #expect(ReportedPath.isInside("/Users/a/Downloads/..a", folder: "/Users/a/Downloads"))
    }

    @Test func traversalNeverStaysInside() {
        #expect(!ReportedPath.isInside("/Users/a/Downloads/../Documents/thesis.docx", folder: "/Users/a/Downloads"))
        #expect(!ReportedPath.isInside("/Users/a/Downloads/../../../Library/LaunchAgents/x.plist", folder: "/Users/a/Downloads"))
        // İçeride biten ".." de reddedilir: çekirdek `bağ/..`'yı bağın hedefinin üstüne çözer.
        #expect(!ReportedPath.isInside("/Users/a/Downloads/x/../file.iso", folder: "/Users/a/Downloads"))
        #expect(!ReportedPath.isInside("/Users/a/Downloads/..", folder: "/Users/a/Downloads"))
    }

    @Test func aSiblingWithTheSamePrefixIsOutside() {
        #expect(!ReportedPath.isInside("/a/Downloads2/file", folder: "/a/Downloads"))
        #expect(!ReportedPath.isInside("/a/Downloads.old/file", folder: "/a/Downloads"))
        #expect(!ReportedPath.isInside("/a/Download", folder: "/a/Downloads"))
    }

    @Test func absoluteOutsidePathsTheFolderItselfAndRelativePathsAreRefused() {
        #expect(!ReportedPath.isInside("/Users/a/Documents/thesis.docx", folder: "/Users/a/Downloads"))
        #expect(!ReportedPath.isInside("/etc/hosts", folder: "/Users/a/Downloads"))
        #expect(!ReportedPath.isInside("/Users/a/Downloads", folder: "/Users/a/Downloads"))
        #expect(!ReportedPath.isInside("/Users/a/Downloads/", folder: "/Users/a/Downloads"))
        #expect(!ReportedPath.isInside("/Users/a", folder: "/Users/a/Downloads"))
        #expect(!ReportedPath.isInside("Downloads/file", folder: "/Users/a/Downloads"))
        #expect(!ReportedPath.isInside("~/Downloads/file", folder: "/Users/a/Downloads"))
        #expect(!ReportedPath.isInside("/Users/a/Downloads/file", folder: "Downloads"))
        #expect(!ReportedPath.isInside("/Users/a/Downloads/file", folder: ""))
        #expect(!ReportedPath.isInside("", folder: "/Users/a/Downloads"))
    }

    @Test func trailingSlashesRepeatedSlashesAndDotsDoNotMatter() {
        #expect(ReportedPath.isInside("/Users/a/Downloads/file", folder: "/Users/a/Downloads/"))
        #expect(ReportedPath.isInside("/Users/a/Downloads/sub/", folder: "/Users/a/Downloads"))
        #expect(ReportedPath.isInside("/Users/a//Downloads///file", folder: "/Users/a/Downloads"))
        #expect(ReportedPath.isInside("/Users/a/./Downloads/./file", folder: "/Users/a/Downloads/."))
    }

    @Test func unicodeSpellingsAreEqualAndCaseIsNot() {
        // "İndirilenler" NFC ve NFD: APFS ve HFS+ aynı klasör sayar.
        let composed = "/Users/a/\u{0130}ndirilenler"
        let decomposed = "/Users/a/I\u{0307}ndirilenler"
        #expect(composed.unicodeScalars.count != decomposed.unicodeScalars.count)
        #expect(ReportedPath.isInside(decomposed + "/film.mkv", folder: composed))
        #expect(ReportedPath.isInside(composed + "/Desc\u{0103}rc\u{0103}ri/a", folder: "/Users/a/I\u{0307}ndirilenler/Desca\u{0306}rca\u{0306}ri"))
        // Büyük küçük harf ayrılır: motor kendisine verilen klasörü aynen bildirir; başka yazım yalnızca kullanılmaz.
        #expect(!ReportedPath.isInside("/users/a/downloads/file", folder: "/Users/a/Downloads"))
    }

    @Test func confinedKeepsOnlyFileURLsInsideOneOfTheFolders() {
        let inside = URL(fileURLWithPath: "/Users/a/Downloads/file.iso")
        #expect(ReportedPath.confined(inside, to: ["/Users/a/Downloads"]) == inside)
        #expect(ReportedPath.confined(inside, to: ["/Volumes/USB", "/Users/a/Downloads"]) == inside)
        #expect(ReportedPath.confined(URL(fileURLWithPath: "/Users/a/Documents/thesis.docx"), to: ["/Users/a/Downloads"]) == nil)
        #expect(ReportedPath.confined(inside, to: []) == nil)
        #expect(ReportedPath.confined(nil, to: ["/Users/a/Downloads"]) == nil)
        #expect(ReportedPath.confined(URL(string: "https://example.invalid/Users/a/Downloads/x"), to: ["/Users/a/Downloads"]) == nil)
    }

    // MARK: Kayıt

    @Test func aRecordKeepsOnlyPathsInsideItsFolderForAria2AndRcloneDownloads() {
        func record(_ engine: EngineKind, _ direction: TransferDirection = .download, directory: String?) -> TransferRecord {
            TransferRecord(id: TransferID(engine: engine, native: "r520"), name: "x", status: .completed, direction: direction,
                           directory: directory)
        }
        for engine in [EngineKind.aria2, .rclone] {
            #expect(record(engine, directory: "/Users/a/Downloads").keepsLocalPath("/Users/a/Downloads/x"))
            #expect(!record(engine, directory: "/Users/a/Downloads").keepsLocalPath("/Users/a/Documents/x"), "\(engine)")
            #expect(!record(engine, directory: "/Users/a/Downloads").keepsLocalPath("/Users/a/Downloads/../Documents/x"), "\(engine)")
            // Klasörsüz eski kayıt burada denetlenmez (uygulama kum havuzunun klasörleriyle sınırlar).
            #expect(record(engine, directory: nil).keepsLocalPath("/Users/a/Documents/x"))
        }
        // Yüklemenin yolu kullanıcının seçtiği kaynaktır; torrent adlarını `staysInsideFolder` denetler.
        #expect(record(.rclone, .upload, directory: "/Users/a/Desktop").keepsLocalPath("/Users/a/Documents/x"))
        #expect(record(.transmission, directory: "/Users/a/Downloads").keepsLocalPath("/Users/a/Documents/x"))
    }

    @Test func mergeNeverWritesAnOutsidePathAndDropsAnOldOne() {
        let id = TransferID(engine: .aria2, native: "2089b05ecca3d520")
        var record = TransferRecord(id: id, name: "a.iso", status: .downloading, directory: "/Users/a/Downloads",
                                    localPath: "/Users/a/Downloads/a.iso")
        record.topItemInode = 42
        // Motorun bildirdiği dış yol kayda yazılmaz; kaydın kendi (içerideki) yolu ve inode'u kalır.
        var outside = Transfer(id: id, name: "thesis.docx", status: .completed, directory: URL(fileURLWithPath: "/Users/a/Documents"),
                               localPath: URL(fileURLWithPath: "/Users/a/Documents/thesis.docx"))
        record.update(from: outside)
        #expect(record.localPath == "/Users/a/Downloads/a.iso" && record.topItemInode == 42)

        // Eski bir sürümün yazdığı dış yol, motor yol bildirmese de kalmaz; içerideki yol yazılır.
        record.localPath = "/Users/a/Documents/thesis.docx"
        outside.localPath = nil
        record.update(from: outside)
        #expect(record.localPath == nil && record.topItemInode == nil)
        outside.localPath = URL(fileURLWithPath: "/Users/a/Downloads/sub/a.iso")
        record.update(from: outside)
        #expect(record.localPath == "/Users/a/Downloads/sub/a.iso")
    }

    @Test func anOutsidePathSavedByAnOlderVersionIsNotLoaded() throws {
        let workspace = try Workspace()
        let store = TransferRecordStore(url: workspace.url("transfers.json"))
        let folder = workspace.url("Descarcari").path
        let outside = workspace.url("Documente/teza.docx").path
        var aria2 = TransferRecord(id: TransferID(engine: .aria2, native: "2089b05ecca3d521"), name: "teza.docx", status: .completed,
                                   directory: folder, localPath: outside)
        aria2.topItemInode = 7
        let rclone = TransferRecord(id: TransferID(engine: .rclone, native: "0F0A6C1E-6E1B-4C55-9A0E-2D2C7B1B7520"), name: "teza.docx",
                                    status: .completed, directory: folder, localPath: folder + "/../Documente/teza.docx")
        let inside = TransferRecord(id: TransferID(engine: .aria2, native: "2089b05ecca3d522"), name: "a.iso", status: .completed,
                                    directory: folder, localPath: folder + "/a.iso")
        let upload = TransferRecord(id: TransferID(engine: .rclone, native: "0F0A6C1E-6E1B-4C55-9A0E-2D2C7B1B7521"), name: "teza.docx",
                                    status: .completed, direction: .upload, directory: workspace.url("Documente").path, localPath: outside)
        try store.save([aria2, rclone, inside, upload])
        guard case .loaded(let loaded) = store.load() else {
            Issue.record("kayıtlar okunamadı")
            return
        }
        let byID = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) })
        #expect(byID[aria2.id]?.localPath == nil && byID[aria2.id]?.topItemInode == nil)
        #expect(byID[rclone.id]?.localPath == nil)
        #expect(byID[inside.id]?.localPath == folder + "/a.iso")
        #expect(byID[upload.id]?.localPath == outside, "yüklemenin kaynağı sınırlanmaz")
    }

    // MARK: Eylem anı (gerçek bağlantılar)

    @Test func aSymlinkPlantedInTheFolderIsCaughtAtTheMomentOfTheAction() throws {
        let workspace = try Workspace()
        let downloads = try workspace.mkdir("Descarcari")
        let documents = try workspace.mkdir("Documente")
        try workspace.write("Documente/teza.docx", Data("teza".utf8))
        let own = try workspace.write("Descarcari/sub/a.iso", Data("iso".utf8))
        try FileManager.default.createSymbolicLink(at: downloads.appendingPathComponent("x"), withDestinationURL: documents)
        let planted = downloads.appendingPathComponent("x/teza.docx")
        // Sözcük denetiminden geçer, eylem anında geçmez.
        #expect(ReportedPath.isInside(planted.path, folder: downloads.path))
        #expect(!ReportedPath.staysInsideResolved(planted, folder: downloads))
        #expect(ReportedPath.staysInsideResolved(own, folder: downloads))
        #expect(ReportedPath.staysInsideResolved(downloads.appendingPathComponent("a.iso"), folder: downloads))
        // Klasörün olmayan bir üst klasörü: hiçbir şey yapılmaz.
        #expect(!ReportedPath.staysInsideResolved(downloads.appendingPathComponent("yok/a.iso"), folder: downloads))
    }

    @Test func aDownloadFolderThatIsItselfASymlinkKeepsWorking() throws {
        let workspace = try Workspace()
        let real = try workspace.mkdir("Disc/Descarcari")
        let link = workspace.url("Descarcari")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let file = try workspace.write("Disc/Descarcari/a.iso", Data("iso".utf8))
        // Kayıt bağı, motor bağın içindeki yolu bildirir; ya da tersi.
        #expect(ReportedPath.staysInsideResolved(link.appendingPathComponent("a.iso"), folder: link))
        #expect(ReportedPath.staysInsideResolved(file, folder: link))
        #expect(ReportedPath.staysInsideResolved(link.appendingPathComponent("a.iso"), folder: real))
        // Kardeş klasör, aynı önekle: dışarıda.
        let sibling = try workspace.write("Disc/Descarcari2/b.iso", Data("b".utf8))
        #expect(!ReportedPath.staysInsideResolved(sibling, folder: link))
    }

    /// Madde 530: hızlı yol (`isInsideByBytes`) yalnızca kuralın (`isInsideByComponents`) da "içeride" dediği yollara
    /// "içeride" der ve temiz, olağan yolların hepsini kendisi yanıtlar; `isInside` her girdide kuralla aynıdır.
    @Test func theByteFastPathAgreesWithTheComponentRule() {
        let parts = ["a", "b", "Downloads", "Downloads2", ".", "..", "", "x.iso", ".hidden", "..x", "e\u{301}", "\u{e9}", "A"]
        var seed: UInt64 = 0x5209_E520
        func next(_ count: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(count))
        }
        func path(_ length: Int) -> String {
            let text = (0..<length).map { _ in parts[next(parts.count)] }.joined(separator: "/")
            return [text, "/" + text, "/" + text + "/"][next(3) == 0 ? next(3) : 1]
        }
        var fast = 0
        for _ in 0..<40_000 {
            let folder = path(1 + next(3))
            // Çoğu yol klasörün devamıdır (olağan durum); kalanı bağımsızdır.
            let item = next(4) == 0 ? path(1 + next(5)) : folder + "/" + path(1 + next(3)).drop { $0 == "/" }
            let rule = ReportedPath.isInsideByComponents(item, folder: folder)
            let bytes = ReportedPath.isInsideByBytes(item, folder: folder)
            #expect(!bytes || rule, "\(item) in \(folder)")
            #expect(ReportedPath.isInside(item, folder: folder) == rule, "\(item) in \(folder)")
            if bytes { fast += 1 }
        }
        #expect(fast > 1_000, "hızlı yol olağan yolları yanıtlamalı: \(fast)")
        // Temiz bir yol hızlı yoldan geçer; bozuk yazımlar kurala kalır ve yanıt aynıdır.
        #expect(ReportedPath.isInsideByBytes("/a/Downloads/x.iso", folder: "/a/Downloads"))
        #expect(!ReportedPath.isInsideByBytes("/a/Downloads//x.iso", folder: "/a/Downloads"))
        #expect(ReportedPath.isInside("/a/Downloads//x.iso", folder: "/a/Downloads/"))
        #expect(!ReportedPath.isInsideByBytes("/a/Downloads2/x.iso", folder: "/a/Downloads"))
        #expect(!ReportedPath.isInsideByBytes("/a/Downloads/../x.iso", folder: "/a/Downloads"))
        #expect(!ReportedPath.isInsideByBytes("/a/Downloads", folder: "/a/Downloads"))
    }
}
