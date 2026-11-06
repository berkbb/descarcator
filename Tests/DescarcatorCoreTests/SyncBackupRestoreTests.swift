// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 488 ve 494: çalışmanın yedeğinden geri yükleme (çalışmanın yazdığı sürüm sahte Çöp Sepeti'ne, sonra değişen
/// dosya kalır, geri yüklenen dosya bugünün tarihini alır, yedek değişmez). Madde 456: özdeş kopya karşılaştırması
/// (boyut, SHA-256; sabit bağlantı tek dosya sayılır).
@Suite struct SyncBackupRestoreTests {
    static func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    @Test func putBackRestoresWhatTheRunReplacedOrRemovedAndKeepsLaterChanges() throws {
        let workspace = try Workspace("r6undo-restore")
        let root = try workspace.mkdir("Site")
        let trash = try workspace.mkdir("trash")
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        let backup = try workspace.mkdir("backup")
        for path in ["a.txt", "alt/b.txt", "c.txt"] {
            let url = try workspace.write("backup/" + path, Data("eski \(path)".utf8))
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        try workspace.write("Site/a.txt", Data("sunucudan".utf8))
        let fakeTrash: (URL) throws -> URL? = { url in
            let target = UniqueName.available(for: url.lastPathComponent, in: trash)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
        #expect(SyncBackupRestore.files(in: backup) == ["a.txt", "alt/b.txt", "c.txt"])

        // c.txt'nin yeri çalışmanın aralığının dışında değişti: kalır. a.txt'nin yeri çalışmanın yazdığı sürüm.
        try workspace.write("Site/c.txt", Data("sonra değişti".utf8))
        let now = Date()
        let outside = SyncBackupRestore.putBack(["c.txt"], from: backup, root: root, window: Date.distantPast...now.addingTimeInterval(-3_600),
                                                trash: fakeTrash)
        #expect(outside.kept == 1 && outside.restored == 0 && Self.text(root.appendingPathComponent("c.txt")) == "sonra değişti")

        let outcome = SyncBackupRestore.putBack(["a.txt", "alt/b.txt", "../kacak.txt"], from: backup, root: root,
                                                window: now.addingTimeInterval(-60)...now.addingTimeInterval(60), now: now, trash: fakeTrash)
        #expect(outcome.restored == 2 && outcome.kept == 0 && outcome.failed == 1)
        #expect(Self.text(root.appendingPathComponent("a.txt")) == "eski a.txt")
        #expect(Self.text(root.appendingPathComponent("alt/b.txt")) == "eski alt/b.txt", "a removed folder is made again inside the root")
        #expect(outcome.trashed.map(\.original) == [root.appendingPathComponent("a.txt").path])
        #expect(outcome.trashed.first.map { Self.text(URL(fileURLWithPath: $0.trashed)) } == "sunucudan", "the run's version is in the Trash")
        // Madde 494: geri yüklenen dosya geri yükleme anının tarihini alır; yedek eski tarihiyle kalır.
        let restoredDate = try #require(Self.modified(root.appendingPathComponent("a.txt")))
        #expect(abs(restoredDate.timeIntervalSince(now)) < 1)
        #expect(Self.modified(backup.appendingPathComponent("a.txt")) == old && Self.text(backup.appendingPathComponent("a.txt")) == "eski a.txt")
        #expect(!FileManager.default.fileExists(atPath: workspace.url("kacak.txt").path))
    }

    @Test func identicalCopiesAreComparedBySizeThenContentAndHardLinksCountAsOne() throws {
        let workspace = try Workspace("r6undo-identical")
        let original = try workspace.write("a.bin", pseudoRandomData(count: 300_000))
        let copy = try workspace.write("a.1.bin", pseudoRandomData(count: 300_000))
        var other = pseudoRandomData(count: 300_000)
        other[150_000] ^= 0xFF
        let sameSize = try workspace.write("a.2.bin", other)
        let shorter = try workspace.write("a.3.bin", pseudoRandomData(count: 299_999))
        let link = workspace.url("a.4.bin")
        try FileManager.default.linkItem(at: original, to: link)

        #expect(IdenticalCopy.compare(copy, original) == .identical)
        #expect(IdenticalCopy.compare(sameSize, original) == .different)
        #expect(IdenticalCopy.compare(shorter, original) == .different)
        #expect(IdenticalCopy.compare(link, original) == .sameFile)
        // FileManager APFS'te klonlar: aynı içerik kimliği, tek dosya sayılır.
        let clone = workspace.url("a.5.bin")
        try FileManager.default.copyItem(at: original, to: clone)
        #expect(IdenticalCopy.compare(clone, original) == .sameFile)
        #expect(IdenticalCopy.compare(workspace.url("yok.bin"), original) == .different)
    }
}
