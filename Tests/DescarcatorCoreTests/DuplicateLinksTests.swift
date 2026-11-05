// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 456: adresler şema ve sunucu küçük harfle, parçasız karşılaştırılır; listede olan bağlantı "listede", dosyası yerinde
/// duran biten indirme "indirildi" işaretlenir (geçmiş yalnızca sunucu ve dosya adıyla), en çok `limit` yol denetlenir;
/// aria2'nin `auto-file-renaming` adı ("ad.1.uzantı") tanınır.
@Suite struct DuplicateLinksTests {
    @Test func linksAreComparedWithLowercaseSchemeAndHostAndWithoutTheFragment() {
        let normalized = DuplicateLinks.normalize("  HTTPS://Example.COM/Releases/App.DMG?v=1#notes ")
        #expect(normalized == "https://example.com/Releases/App.DMG?v=1")
        #expect(DuplicateLinks.normalize("https://example.com/Releases/App.DMG?v=1") == normalized)
        #expect(DuplicateLinks.normalize("https://example.com/releases/app.dmg?v=1") != normalized, "the path keeps its case")
        #expect(DuplicateLinks.normalize("FTP://FTP.Example.org/pub/a.iso") == "ftp://ftp.example.org/pub/a.iso")

        #expect(DuplicateLinks.fileName(of: "https://example.com/dir/my%20file.zip?token=abc#x") == "my file.zip")
        #expect(DuplicateLinks.fileName(of: "https://example.com/") == "index.html")
        #expect(DuplicateLinks.fileName(of: "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567") == nil)
    }

    @Test func aria2AutoRenamedNamesAreRecognized() {
        #expect(DuplicateLinks.autoRenamedOriginal(name: "a.1.txt", expected: "a.txt") == "a.txt")
        #expect(DuplicateLinks.autoRenamedOriginal(name: "archive.tar.12.gz", expected: "archive.tar.gz") == "archive.tar.gz")
        #expect(DuplicateLinks.autoRenamedOriginal(name: "README.9999", expected: "README") == "README")
        for name in ["a.txt", "a.01.txt", "a.10000.txt", "a..txt", "b.1.txt", "a.1x.txt", "a.txt.1"] {
            #expect(DuplicateLinks.autoRenamedOriginal(name: name, expected: "a.txt") == nil, "\(name)")
        }

        let link = "https://example.com/files/setup.dmg?mirror=2"
        var transfer = Transfer(id: TransferID(engine: .aria2, native: "1"), name: "setup.1.dmg", status: .completed, source: link)
        #expect(DuplicateLinks.autoRenamedOriginal(of: transfer) == "setup.dmg")
        transfer.status = .downloading
        #expect(DuplicateLinks.autoRenamedOriginal(of: transfer) == nil, "only finished downloads")
        transfer.status = .completed
        transfer.name = "setup.dmg"
        #expect(DuplicateLinks.autoRenamedOriginal(of: transfer) == nil)
    }

    @Test func linksInTheListAndDownloadsWhoseFileIsStillThereAreMarked() {
        let index = DuplicateLinks.Index(
            listed: ["https://Example.com/running.iso#part", "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567"],
            downloads: [
                DuplicateLinks.Download(link: "https://example.com/listed/done.zip", path: "/dl/done.zip"),
                DuplicateLinks.Download(host: "Mirror.example.org", name: "old.pkg", path: "/dl/old.pkg"),
                DuplicateLinks.Download(host: "mirror.example.org", name: "gone.pkg", path: "/dl/gone.pkg"),
            ])
        let text = """
        HTTPS://EXAMPLE.COM/running.iso
        https://example.com/listed/done.zip#readme
        https://mirror.example.org/other/path/old.pkg?x=1
        https://mirror.example.org/gone.pkg
        https://elsewhere.example.net/old.pkg
        magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567
        sftp://example.com/running.iso
        """
        let links = LinkClassifier.classify(text: text)
        var checked: [String] = []
        let marks = DuplicateLinks.marks(for: links, index: index) { path in
            checked.append(path)
            return path != "/dl/gone.pkg"
        }
        #expect(marks == [1: .inList, 2: .downloaded, 3: .downloaded, 6: .inList])
        #expect(checked == ["/dl/done.zip", "/dl/old.pkg", "/dl/gone.pkg"], "a path is checked once, other hosts are not")

        // Sınır: yalnızca ilk yol denetlenir, kalan adaylar işaretlenmez.
        checked = []
        let limited = DuplicateLinks.marks(for: links, index: index, limit: 1) { checked.append($0); return true }
        #expect(limited == [1: .inList, 2: .downloaded, 6: .inList] && checked == ["/dl/done.zip"])

        #expect(DuplicateLinks.removingLines([1, 3], from: "a\nb\r\nc\n\nd") == "b\n\nd")
    }
}
