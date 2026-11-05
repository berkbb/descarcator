// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 104: bir çiftin Mac'teki tarihli yedekleri geçici klasörlerde; listeleme, arama, sürümler ve karşılaştırma.
@Suite struct SyncBackupBrowserTests {
    let root: URL
    let utc = TimeZone(identifier: "UTC")!

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SyncBackupBrowser-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func write(_ text: String, _ path: String, modified: Date? = nil) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
    }

    @Test func backupsAreListedNewestFirstWithOnlyTheAppsDatedFolders() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try write("a", "2026-10-26 17.33.00.123/docs/rapor.txt")
        try write("b", "2026-10-27 09.00.00.000/x.txt")
        try write("c", "2026-10-25 08.00.00.000/sub/deep/._gizli.txt")
        // Sayılmayanlar: biçime uymayan ad, takvimde olmayan tarih, klasör olmayan öğe, klasörü gösteren bağlantı.
        try write("d", "notlar/x.txt")
        try write("e", "2026-02-30 10.00.00.000/x.txt")
        try write("f", "2026-10-28 10.00.00.000")
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("2026-10-29 10.00.00.000").path,
                                                   withDestinationPath: root.appendingPathComponent("notlar").path)
        let backups = SyncBackupBrowser.backups(in: root, timeZone: utc)
        #expect(backups.map(\.name) == ["2026-10-27 09.00.00.000", "2026-10-26 17.33.00.123", "2026-10-25 08.00.00.000"])
        #expect(SyncBackupBrowser.backups(in: root.appendingPathComponent("yok"), timeZone: utc).isEmpty)
        // Dosyalar köke göre yollarıyla; `._` dosyaları da (FileManager gizlerdi), bağlantılar izlenmez.
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("2026-10-25 08.00.00.000/bag").path,
                                                   withDestinationPath: root.appendingPathComponent("notlar").path)
        let listing = SyncBackupBrowser.files(in: backups[2])
        #expect(listing.files.map(\.relativePath) == ["sub/deep/._gizli.txt"] && !listing.isTruncated)
        #expect(listing.files[0].size == 1 && listing.files[0].url.path.hasSuffix("2026-10-25 08.00.00.000/sub/deep/._gizli.txt"))
        let limited = SyncBackupBrowser.files(in: backups[0], limit: 0)
        #expect(limited.files.isEmpty && limited.isTruncated)
    }

    @Test func searchIgnoresCaseAccentsAndTheTurkishDotlessI() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try write("yeni", "2026-10-27 09.00.00.000/Rapor.pdf")
        try write("eski", "2026-10-26 09.00.00.000/Rapor.pdf")
        try write("1", "2026-10-26 09.00.00.000/rapor/ek.txt")
        try write("2", "2026-10-26 09.00.00.000/İSTANBUL.txt")
        try write("3", "2026-10-26 09.00.00.000/ılık su.txt")
        try write("4", "2026-10-26 09.00.00.000/Şirket Özeti.docx")
        // NFD biçimli ad (Finder'dan gelebilir): "Café".
        try write("5", "2026-10-26 09.00.00.000/Cafe\u{301}.txt")
        let backups = SyncBackupBrowser.backups(in: root, timeZone: utc)
        func names(_ query: String) -> [String] { SyncBackupBrowser.search(query, in: backups).hits.map(\.relativePath) }
        let rapor = SyncBackupBrowser.search(" RAPOR ", in: backups)
        #expect(rapor.hits.map(\.relativePath) == ["Rapor.pdf"], "yalnızca ad aranır; klasörün adı içindekileri bulmaz")
        #expect(rapor.hits[0].versions.map(\.backup.name) == ["2026-10-27 09.00.00.000", "2026-10-26 09.00.00.000"], "en yeni önce")
        #expect(names("istanbul") == ["İSTANBUL.txt"] && names("İstanbul") == ["İSTANBUL.txt"])
        #expect(names("ILIK") == ["ılık su.txt"] && names("ılık") == ["ılık su.txt"])
        #expect(names("sirket ozeti") == ["Şirket Özeti.docx"] && names("ŞİRKET") == ["Şirket Özeti.docx"])
        #expect(names("café") == ["Cafe\u{301}.txt"] && names("cafe") == ["Cafe\u{301}.txt"])
        #expect(names("   ").isEmpty && names("yok").isEmpty)
        let capped = SyncBackupBrowser.search(".", in: backups, limit: 2)
        #expect(capped.hits.count == 2 && capped.isTruncated)
    }

    @Test func versionsAndComparisonUseOnlySizeAndDate() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        let old = "2026-10-26 09.00.00.000", new = "2026-10-27 09.00.00.000"
        try write("aynı", "\(old)/ayni.txt", modified: date)
        try write("aynı", "\(new)/ayni.txt", modified: date)
        try write("kısa", "\(old)/docs/rapor.txt", modified: date)
        try write("daha uzun", "\(new)/docs/rapor.txt", modified: date)
        try write("x", "\(old)/tarih.txt", modified: date)
        try write("y", "\(new)/tarih.txt", modified: date.addingTimeInterval(60))
        try write("gitti", "\(old)/kaldirilan.txt")
        try write("geldi", "\(new)/yeni/eklenen.txt")
        let backups = SyncBackupBrowser.backups(in: root, timeZone: utc)
        let versions = SyncBackupBrowser.versions(of: "docs/rapor.txt", in: backups)
        #expect(versions.map(\.backup.name) == [new, old] && versions.map(\.size) == [9, 5])
        #expect(SyncBackupBrowser.versions(of: "docs", in: backups).isEmpty, "klasör sürüm değildir")
        for unsafe in ["../\(old)/ayni.txt", "/etc/hosts", "docs/./rapor.txt", "", "docs//rapor.txt"] {
            #expect(SyncBackupBrowser.versions(of: unsafe, in: backups).isEmpty, "\(unsafe)")
        }
        let difference = SyncBackupBrowser.compare(backups[1], backups[0])
        #expect(difference.added.map(\.relativePath) == ["yeni/eklenen.txt"])
        #expect(difference.changed.map(\.relativePath) == ["docs/rapor.txt", "tarih.txt"])
        #expect(difference.removed.map(\.relativePath) == ["kaldirilan.txt"] && difference.removed[0].size == 5)
        #expect(difference.addedCount == 1 && difference.changedCount == 2 && difference.removedCount == 1 && !difference.isTruncated)
        #expect(SyncBackupBrowser.compare(backups[0], backups[0]).isEmpty)
        let limited = SyncBackupBrowser.compare(backups[1], backups[0], limit: 1)
        #expect(limited.changed.count == 1 && limited.changedCount == 2)
    }
}
