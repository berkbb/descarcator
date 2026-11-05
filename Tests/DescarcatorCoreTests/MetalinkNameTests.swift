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
}
