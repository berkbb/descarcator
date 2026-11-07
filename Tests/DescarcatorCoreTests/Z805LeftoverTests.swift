// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing
@testable import DescarcatorCore

/// 2026-11-07 artıkları: exFAT'te Geri Koy (FSKit exFAT `RENAME_EXCL`'e `ENOTSUP` verir) ve adı `‛` (U+201B) içeren
/// yerel öğelerin eşitlemede rclone'un adıyla dışlanması, izlenen bağların içi dahil.
@Suite(.serialized) struct Z805LeftoverTests {
    /// Görüntünün kendi Çöp Sepeti (`.Trashes/<uid>`) sahte Çöp Sepeti gibi kullanılır (gerçek Çöp Sepeti'ne dokunulmaz):
    /// bir dosya (yarım dosyasıyla) ve bir klasör boş yerlerine aynı adla, dolu yerlerine "ad 2" ile konur; kullanıcının
    /// yeni öğelerine dokunulmaz ve taşıma anında alınan ad yeniden denenir.
    @Test func z805PutBackOntoExfatPlacesAFileAndAFolderWithoutOverwriting() throws {
        let workspace = try Workspace("Z805PutBackExfat")
        let disk = try TestDiskImage(in: workspace.root.appendingPathComponent("images", isDirectory: true), megabytes: 40,
                                     fileSystem: "ExFAT")
        defer { disk.cleanUp() }
        let volume = try #require(disk.mountPoint)
        let manager = FileManager.default
        let downloads = volume.appendingPathComponent("downloads", isDirectory: true)
        let trash = volume.appendingPathComponent(".Trashes/\(getuid())", isDirectory: true)
        try manager.createDirectory(at: downloads, withIntermediateDirectories: true)
        try manager.createDirectory(at: trash, withIntermediateDirectories: true)
        let film = downloads.appendingPathComponent("film.mkv")
        try Data("film".utf8).write(to: film)
        try Data("control".utf8).write(to: URL(fileURLWithPath: film.path + ".aria2"))
        let album = downloads.appendingPathComponent("album", isDirectory: true)
        try manager.createDirectory(at: album.appendingPathComponent("disc 1"), withIntermediateDirectories: true)
        try Data("song".utf8).write(to: album.appendingPathComponent("disc 1/song.flac"))
        func trashed() throws -> [TrashedItem] {
            try DownloadTrash.moveToTrashRecording(film, engine: .aria2, inside: downloads, trash: TrashPutBackTests.fakeTrash(trash))
                + DownloadTrash.moveToTrashRecording(album, engine: .aria2, inside: downloads, trash: TrashPutBackTests.fakeTrash(trash))
        }

        // Boş yere: aynı adla (exFAT'te `RENAME_EXCL` yok: ad ayrılır, sonra yerine konur).
        let first = TrashPutBack.putBack(try trashed())
        #expect(first.failed.isEmpty && first.missing.isEmpty, "\(first)")
        #expect(first.placed.map(\.placed) == [film.path, film.path + ".aria2", album.path])
        #expect(try String(contentsOf: film, encoding: .utf8) == "film")
        #expect(try String(contentsOf: album.appendingPathComponent("disc 1/song.flac"), encoding: .utf8) == "song")

        // Dolu yere: kullanıcının yeni dosyası ve klasörü kalır; geri konanlar "ad 2" ile.
        let again = try trashed()
        try Data("new".utf8).write(to: film)
        try manager.createDirectory(at: album, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: album.appendingPathComponent("mine.txt"))
        let second = TrashPutBack.putBack(again)
        #expect(second.failed.isEmpty, "\(second)")
        let film2 = downloads.appendingPathComponent("film 2.mkv").path
        let album2 = downloads.appendingPathComponent("album 2", isDirectory: true)
        #expect(second.placed.map(\.placed) == [film2, film2 + ".aria2", album2.path])
        #expect(try String(contentsOf: film, encoding: .utf8) == "new", "never overwritten")
        #expect(try manager.contentsOfDirectory(atPath: album.path).filter { !$0.hasPrefix("._") } == ["mine.txt"])
        #expect(try String(contentsOf: album2.appendingPathComponent("disc 1/song.flac"), encoding: .utf8) == "song")

        // Taşıma anında alınan ad (boş bir klasör ya da dosya): ayırma `EEXIST` verir, yeni bir boş adla yeniden denenir.
        let third = try DownloadTrash.moveToTrashRecording(album2, engine: .aria2, inside: downloads, trash: TrashPutBackTests.fakeTrash(trash))
        var raced = false
        let outcome = TrashPutBack.putBack(third) { source, target in
            if !raced {
                raced = true
                try manager.createDirectory(at: target, withIntermediateDirectories: false)
            }
            try TrashPutBack.moveExclusively(source, target)
        }
        #expect(outcome.placed.map { ($0.placed as NSString).lastPathComponent } == ["album 2 2"], "\(outcome)")
        #expect(try manager.contentsOfDirectory(atPath: album2.path).filter { !$0.hasPrefix("._") }.isEmpty, "the racing folder stays empty")

        // Taşınamayan öğe ayrılan adı geride bırakmaz (dosya da klasör de).
        let missing = downloads.appendingPathComponent("yok.txt")
        #expect(throws: POSIXError.self) { try ExclusiveRename.move(missing, to: downloads.appendingPathComponent("hedef.txt")) }
        #expect(!manager.fileExists(atPath: downloads.appendingPathComponent("hedef.txt").path))
        #expect(throws: POSIXError.self) { try ExclusiveRename.move(album, to: downloads.appendingPathComponent("film.mkv")) }
        #expect(try String(contentsOf: film, encoding: .utf8) == "new")
        disk.cleanUp()
        #expect(!TestDiskImage.attachedTestImages().contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }

    /// Adı `‛` içeren öğeler bulunur (böyle bir klasörün içine inilmez); bağlar yalnızca istenince izlenir ve döngü olmaz.
    /// Kurallar rclone'un okuduğu adla (`‛‛`) yazılır: Mac'ten sunucuya ve iki yönlü çalışmalarda, indirmede değil.
    @Test func z805QuoteNamesAreFoundThroughFollowedLinksAndExcludedByRclonesName() throws {
        let workspace = try Workspace("Z805QuoteNames")
        let root = try workspace.mkdir("yerel")
        try workspace.write("yerel/a.txt", Data("a".utf8))
        try workspace.write("yerel/x\u{201B}y.txt", Data("x".utf8))
        try workspace.write("yerel/sub/q\u{201B}r.txt", Data("q".utf8))
        try workspace.write("yerel/d\u{201B}ir/inner.txt", Data("i".utf8))
        try workspace.write("gercek/ld/l\u{201B}m.txt", Data("l".utf8))
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("linked").path,
                                                   withDestinationPath: workspace.root.appendingPathComponent("gercek/ld").path)
        // Kendini gösteren bağ: izlenince döngü olmaz.
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("sub/loop").path, withDestinationPath: root.path)

        let plain = RcloneQuoteName.paths(in: root)
        #expect(plain == [.init(path: "d\u{201B}ir", isDirectory: true), .init(path: "sub/q\u{201B}r.txt", isDirectory: false),
                          .init(path: "x\u{201B}y.txt", isDirectory: false)], "\(plain)")
        let followed = RcloneQuoteName.paths(in: root, followLinks: true)
        #expect(followed.map(\.path) == ["d\u{201B}ir", "linked/l\u{201B}m.txt", "sub/q\u{201B}r.txt", "x\u{201B}y.txt"], "\(followed)")
        let linkedOnly = workspace.root.appendingPathComponent("yalniz-bag", isDirectory: true)
        try FileManager.default.createDirectory(at: linkedOnly, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: linkedOnly.appendingPathComponent("ld").path,
                                                   withDestinationPath: workspace.root.appendingPathComponent("gercek/ld").path)
        #expect(RcloneQuoteName.firstPath(in: linkedOnly) == nil)
        #expect(RcloneQuoteName.firstPath(in: linkedOnly, followLinks: true) == "yalniz-bag/ld/l\u{201B}m.txt")

        #expect(RcloneQuoteName.excludeRule(plain[0]) == "/d\u{201B}\u{201B}ir/**")
        #expect(RcloneQuoteName.excludeRule(.init(path: "s*b/q\u{201B}r.txt", isDirectory: false)) == "/s\\*b/q\u{201B}\u{201B}r.txt")

        for mode in [SyncMode.upload, .twoWay, .download] {
            let pair = SyncPair(localPath: root.path, remote: "sunucu", remotePath: "site", mode: mode)
            var run = SyncRun.make(pair, backups: workspace.root, links: workspace.root, workdir: workspace.root)
            run.quoteNames = plain
            let rules = Self.filterRules(run.call(dryRun: true, exclusions: []).parameters)
            let expected = ["/d\u{201B}\u{201B}ir/**", "/sub/q\u{201B}\u{201B}r.txt", "/x\u{201B}\u{201B}y.txt"]
            #expect(expected.allSatisfy(rules.contains) == (mode != .download), "\(mode): \(rules)")
        }
    }

    /// `_filter`'daki dışlama kuralları (`ExcludeRule` ya da `FilterRule`'un "- " ile başlayanları).
    static func filterRules(_ parameters: [String: JSONValue]) -> [String] {
        guard case .object(let filter)? = parameters["_filter"] else { return [] }
        if case .array(let rules)? = filter["ExcludeRule"] { return rules.compactMap(\.string) }
        if case .array(let rules)? = filter["FilterRule"] { return rules.compactMap(\.string).map { String($0.dropFirst(2)) } }
        return []
    }
}
