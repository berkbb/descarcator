// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Tarayıcıda arama ve gizli öğeler (madde 29).
@Suite struct RemoteSearchTests {
    static func file(_ path: String) -> RemoteEntry {
        RemoteEntry(path: path, name: RemotePath.lastComponent(path), size: 1, modified: nil, isDirectory: false)
    }

    static func folder(_ path: String) -> RemoteEntry {
        RemoteEntry(path: path, name: RemotePath.lastComponent(path), size: nil, modified: nil, isDirectory: true)
    }

    @Test func hiddenItemsAreDotNamesBelowTheCurrentFolder() {
        // Geçerli klasörün kendisi gizli olsa da (".config") içindekiler yalnızca kendi adlarına göre gizlidir.
        #expect(!RemoteEntryFilter.isHidden(Self.file(".config/rclone.conf"), below: ".config"))
        #expect(RemoteEntryFilter.isHidden(Self.file("site/.htaccess"), below: "site"))
        #expect(RemoteEntryFilter.isHidden(Self.file("site/.git/config"), below: "site"), "gizli klasörün içi de gizli")
        #expect(!RemoteEntryFilter.isHidden(Self.file("site/a.b/c"), below: "site"))
        #expect(RemoteEntryFilter.relativePath(Self.file("site/alt/dosya.txt"), below: "site") == "alt/dosya.txt")
        #expect(RemoteEntryFilter.relativePath(Self.file("dosya.txt"), below: "") == "dosya.txt")
    }

    @Test func queriesMatchNamesIgnoringCaseAndDiacritics() {
        let entries = ["Rapor.pdf", "rapor-2026.xlsx", "Şirket.docx", "notlar.txt", ".htaccess"].map { Self.file("site/" + $0) }
        let names = { (query: String, hidden: Bool) in
            RemoteEntryFilter.visible(entries, query: query, showsHidden: hidden, below: "site").map(\.name)
        }
        #expect(names("rapor", true) == ["Rapor.pdf", "rapor-2026.xlsx"])
        #expect(names("sirket", true) == ["Şirket.docx"], "aksan duyarsız")
        #expect(names("  ", true).count == 5, "boş sorgu her şeyi gösterir")
        #expect(names("", false) == ["Rapor.pdf", "rapor-2026.xlsx", "Şirket.docx", "notlar.txt"])
        #expect(names("access", false).isEmpty && names("access", true) == [".htaccess"])
        // Yalnızca ad aranır, yol değil.
        #expect(RemoteEntryFilter.visible([Self.file("site/rapor/ek.txt")], query: "rapor", showsHidden: true, below: "site").isEmpty)
    }

    @Test func subfolderResultsAreSortedLimitedAndExcludeTheFolderItself() {
        var all = [Self.folder("site"), Self.folder("site/b"), Self.file("site/b/logo.png"), Self.file("site/a/logo.svg"),
                   Self.file("site/.git/logo.png")]
        var found = RemoteEntryFilter.searchResults(all, query: "logo", showsHidden: false, below: "site")
        #expect(found.entries.map(\.path) == ["site/a/logo.svg", "site/b/logo.png"] && !found.truncated)
        found = RemoteEntryFilter.searchResults(all, query: "site", showsHidden: true, below: "site")
        #expect(found.entries.isEmpty, "geçerli klasörün kendisi sonuç değildir")
        all = (0..<(RemoteEntryFilter.searchResultLimit + 5)).map { Self.file("site/d/\($0).txt") }
        found = RemoteEntryFilter.searchResults(all, query: "txt", showsHidden: false, below: "site")
        #expect(found.entries.count == RemoteEntryFilter.searchResultLimit && found.truncated)
    }

    /// `operations/list` `recurse` bir iş olarak çalışır; sonuç `job/status` `output.list`'tedir (rclone v1.75.2 biçimi).
    @Test func recursiveListingRunsAsAJob() async throws {
        let transport = FakeTransport([
            FakeTransport.json(["jobid": 7]),
            FakeTransport.json(["finished": false, "success": false, "error": "", "id": 7, "output": .null]),
            FakeTransport.json([
                "finished": true, "success": true, "error": "", "id": 7,
                "output": ["list": [
                    ["Path": "site/a", "Name": "a", "Size": -1, "MimeType": "inode/directory", "ModTime": "2026-10-26T17:33:25.817790720+03:00", "IsDir": true],
                    ["Path": "site/a/logo.svg", "Name": "logo.svg", "Size": 2, "MimeType": "image/svg+xml",
                     "ModTime": "2026-10-26T17:33:25.374343364+03:00", "IsDir": false],
                ]],
            ]),
        ])
        let client = RcloneClient(port: 1, user: "u", password: "p", transport: transport)
        let entries = try await client.listRecursively(RemoteConnection(name: "srv", type: "sftp"), path: "/site/")
        #expect(entries.map(\.path) == ["site/a", "site/a/logo.svg"] && entries[1].mimeType == "image/svg+xml")
        let start = transport.recorded[0].body
        #expect(transport.recorded[0].url.path == "/operations/list")
        #expect(start["fs"] == "srv:" && start["remote"] == "site" && start["_async"] == true && start["opt"]?["recurse"] == true)
    }
}
