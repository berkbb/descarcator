// SPDX-License-Identifier: GPL-3.0-only
@testable import DescarcatorCore
import Foundation
import Testing

/// Madde 515: son kullanılan indirme klasörleri.
struct RecentFoldersTests {
    @Test func newestComesFirstAndEachFolderOnce() {
        var recent = RecentFolders()
        for name in ["a", "b", "c", "a"] { recent.record(URL(fileURLWithPath: "/Volumes/Disk/\(name)", isDirectory: true)) }
        #expect(recent.paths == ["/Volumes/Disk/a", "/Volumes/Disk/c", "/Volumes/Disk/b"])
        recent.record(URL(fileURLWithPath: "/Volumes/Disk/b/../b/", isDirectory: true))
        #expect(recent.paths.first == "/Volumes/Disk/b" && recent.paths.count == 3, "yol standartlaştırılır")
        #expect(recent.others(than: URL(fileURLWithPath: "/Volumes/Disk/b/")) == ["/Volumes/Disk/a", "/Volumes/Disk/c"])
        recent.clear()
        #expect(recent.paths.isEmpty)
    }

    @Test func theListIsLimitedAndRefusesBadPaths() {
        var recent = RecentFolders()
        for index in 0..<(RecentFolders.limit + 4) { recent.record(URL(fileURLWithPath: "/tmp/klasor-\(index)", isDirectory: true)) }
        #expect(recent.paths.count == RecentFolders.limit && recent.paths.first == "/tmp/klasor-\(RecentFolders.limit + 3)")
        recent.record(URL(fileURLWithPath: "/"))
        recent.record(URL(string: "https://example.org/folder")!)
        #expect(recent.paths.count == RecentFolders.limit && !recent.paths.contains("/"))

        let stored = RecentFolders(stored: ["relative/path", "/", "/tmp/x", "/tmp/x/", "/tmp/" + String(repeating: "u", count: 5_000),
                                            "/tmp/y"] + (0..<20).map { "/tmp/z\($0)" })
        #expect(stored.paths.prefix(2) == ["/tmp/x", "/tmp/y"] && stored.paths.count == RecentFolders.limit)
        #expect(RecentFolders(stored: nil).paths.isEmpty)
        #expect(SettingsTransfer.isNeverExported("recentDownloadFolders"))
    }
}
