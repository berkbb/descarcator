// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 441: Metalink'in hedefte adı kullanılan üst öğeleri eklemeden önce belgede Finder'daki gibi boş bir adla
/// değiştirilir; var olan öğeye dokunulmaz.
struct MetalinkNameTests {
    static func meta4(_ names: [String]) -> Data {
        let files = names.map { "  <file name=\"\($0)\"><size>3</size><url>http://127.0.0.1:1/x</url></file>" }
        return Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <metalink xmlns="urn:ietf:params:xml:ns:metalink">
        \(files.joined(separator: "\n"))
        </metalink>
        """.utf8)
    }

    @Test func planRenamesOnlyTopLevelsInUseCaseInsensitivelyAndNeverAnExistingName() throws {
        let workspace = try Workspace("metalink-names")
        let folder = workspace.root
        let names = ["Project/a.txt", "Project/sub/b.txt", "readme.txt", "notes/c.txt", "Project 2/d.txt"]
        // Boş klasör: hiçbir şey değişmez.
        #expect(MetalinkNames.plan(names: names, in: folder).isEmpty)
        // "project/" (küçük harf) ve "Project 3" var, "readme.txt" var: "Project" belgenin kendi "Project 2"sini ve diskteki
        // "Project 3"ü atlar; dosya uzantısını korur. "notes" boştur.
        try workspace.write("project/other.txt", Data("old".utf8))
        try workspace.mkdir("Project 3")
        try workspace.write("README.TXT", Data("mine".utf8))
        #expect(MetalinkNames.plan(names: names, in: folder) == [
            .init(old: "Project", new: "Project 4"), .init(old: "readme.txt", new: "readme 2.txt"),
        ])
        // Aynı eklemede başka bir öğeye verilmiş ad da kullanılır; "._" dosyası (`contentsOfDirectory` göstermez) ve kırık
        // sembolik bağlantı da adı kullanır.
        try workspace.write("._gizli", Data())
        try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("kırık").path, withDestinationPath: "/yok/böyle")
        #expect(MetalinkNames.plan(names: ["notes/c.txt", "._gizli/x", "kırık/y"], in: folder, excluding: ["NOTES"]) == [
            .init(old: "notes", new: "notes 2"), .init(old: "._gizli", new: "._gizli 2"), .init(old: "kırık", new: "kırık 2"),
        ])
        // Klasör adındaki nokta uzantı sayılmaz; yalnızca büyük küçük harfi farklı üst öğeler aynı yeni adı alır.
        try workspace.mkdir("Proj.v1")
        #expect(MetalinkNames.plan(names: ["Proj.v1/a", "PROJ.V1/b"], in: folder) == [
            .init(old: "Proj.v1", new: "Proj.v1 2"), .init(old: "PROJ.V1", new: "Proj.v1 2"),
        ])
        // FAT ve exFAT: yeni ad bu disklere de uygundur.
        try workspace.mkdir("a?b")
        #expect(MetalinkNames.plan(names: ["a?b/x"], in: folder, portable: true) == [.init(old: "a?b", new: "a_b")])
        // aria2'nin indirmediği adlar planlanmaz.
        #expect(MetalinkNames.topLevels(of: ["/abs/x", "../y", "./z", "ok/w"]) == ["ok"])
        // Var olan öğelere dokunulmadı.
        #expect(try Data(contentsOf: folder.appendingPathComponent("project/other.txt")) == Data("old".utf8))
        #expect(try Data(contentsOf: folder.appendingPathComponent("README.TXT")) == Data("mine".utf8))
    }

    @Test func rewriteChangesOnlyTheFileNamesOfVersion4And3Documents() throws {
        let renames: [MetalinkNames.Rename] = [.init(old: "Project", new: "Project 2"), .init(old: "R&D", new: "R&D 2")]
        let v4 = Self.meta4(["Project/a.txt", "Project/sub/b.txt", "R&amp;D/c.txt", "other/Project/d.txt"])
        let rewritten = try #require(MetalinkNames.rewrite(v4, renames: renames))
        #expect(MetalinkFiles.parse(rewritten).map(\.name) == ["Project 2/a.txt", "Project 2/sub/b.txt", "R&D 2/c.txt", "other/Project/d.txt"])
        let document = try MetalinkDocument.parse(rewritten)
        #expect(document.version == 4 && document.files.allSatisfy { $0.mirrorCount == 1 && $0.length == 3 })

        // Metalink 3 (`<files>`) ve önekli ad alanı.
        let v3 = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <ml:metalink xmlns:ml="http://www.metalinker.org/" version="3.0"><ml:files>
          <ml:file name="Project/x.iso"><ml:size>9</ml:size><ml:resources><ml:url type="http">http://127.0.0.1:1/x</ml:url></ml:resources></ml:file>
        </ml:files></ml:metalink>
        """.utf8)
        let v3Rewritten = try #require(MetalinkNames.rewrite(v3, renames: renames))
        #expect(MetalinkFiles.parse(v3Rewritten) == [.init(name: "Project 2/x.iso", length: 9)])
        #expect(String(decoding: v3Rewritten, as: UTF8.self).contains("<ml:file name=\"Project 2/x.iso\">"))

        // Plan boşsa belge aynen kalır; okuyucunun okumadığı belge yazılmaz.
        #expect(MetalinkNames.rewrite(v4, renames: []) == v4)
        #expect(MetalinkNames.rewrite(Data("not xml".utf8), renames: renames) == nil)
        let dtd = Data("<?xml version=\"1.0\"?><!DOCTYPE metalink><metalink><file name=\"Project/a\"/></metalink>".utf8)
        #expect(MetalinkNames.rewrite(dtd, renames: renames) == nil)
    }

    /// Madde 471: okuyucunun okumadığı belge (DTD, UTF-8 değil, `maxFiles`'tan çok dosya, Metalink değil) aria2'ye verilmez.
    @Test func documentsTheReaderRefusesAreRefusedBeforeAria2() throws {
        let workspace = try Workspace("metalink-refused")
        try workspace.mkdir("Project")
        let refused = MetalinkAddError.refused(name: "x.meta4")
        func prepare(_ data: Data) throws { _ = try MetalinkNames.prepare(data, name: "x.meta4", in: workspace.root) }
        let dtd = Data("<?xml version=\"1.0\"?><!DOCTYPE metalink><metalink><file name=\"Project/a\"/></metalink>".utf8)
        #expect(throws: refused) { try prepare(dtd) }
        let xml = String(decoding: Self.meta4(["Project/a.txt"]), as: UTF8.self).replacingOccurrences(of: "UTF-8", with: "UTF-16")
        var utf16 = Data([0xFF, 0xFE])
        utf16.append(xml.data(using: .utf16LittleEndian)!)
        #expect(throws: refused) { try prepare(utf16) }
        #expect(throws: refused) { try prepare(Data("not xml".utf8)) }
        let tooMany = Data(("<metalink xmlns=\"urn:ietf:params:xml:ns:metalink\">"
            + (0...MetalinkDocument.maxFiles).map { "<file name=\"Project/\($0)\"/>" }.joined() + "</metalink>").utf8)
        #expect(throws: refused) { try prepare(tooMany) }
        // Okunan belge eskisi gibi hazırlanır.
        let prepared = try MetalinkNames.prepare(Self.meta4(["Project/a.txt"]), name: "x.meta4", in: workspace.root)
        #expect(prepared.renames == [.init(old: "Project", new: "Project 2")] && prepared.topLevels == ["Project 2"])
    }

    /// Madde 472: aynı klasörde bitmemiş bir aria2 indirmesinin üst öğesi (diskte henüz yok) de kullanılmış sayılır.
    @Test func unfinishedDownloadsInTheSameFolderCountAsUsedNames() throws {
        let workspace = try Workspace("metalink-unfinished")
        let folder = workspace.root
        let other = folder.appendingPathComponent("other", isDirectory: true)
        let unfinished = MetalinkNames.topLevels(ofPaths: [
            folder.appendingPathComponent("Queued/a.txt").path, folder.appendingPathComponent("film.iso").path,
            other.appendingPathComponent("Elsewhere/b.txt").path, "/somewhere/else/Project/c.txt",
        ], in: folder)
        #expect(unfinished == ["Queued", "film.iso", "other"])
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("Queued").path))
        let prepared = try MetalinkNames.prepare(Self.meta4(["queued/r.txt", "Project/p.txt", "film.iso"]), name: "x.meta4", in: folder,
                                                 excluding: unfinished)
        #expect(prepared.renames == [.init(old: "queued", new: "queued 2"), .init(old: "film.iso", new: "film 2.iso")])
        #expect(MetalinkFiles.parse(prepared.data).map(\.name) == ["queued 2/r.txt", "Project/p.txt", "film 2.iso"])
        #expect(prepared.topLevels == ["queued 2", "Project", "film 2.iso"])
    }

    /// Madde 470: adresi `.meta4` ya da `.metalink` ile biten http ve https bağlantıları.
    @Test func metalinkURLsAreRecognisedByTheirPath() {
        #expect(RemoteMetalink.isMetalinkURL("https://example.com/files/Ubuntu.META4?token=1"))
        #expect(RemoteMetalink.isMetalinkURL("http://127.0.0.1:8080/a/liste.metalink"))
        #expect(!RemoteMetalink.isMetalinkURL("https://example.com/get?file=a.meta4"))
        #expect(!RemoteMetalink.isMetalinkURL("ftp://example.com/a.meta4"))
        #expect(!RemoteMetalink.isMetalinkURL("https://example.com/a.iso"))
    }
}
