// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 455: son eşitleme çalışmasının Mac'te oluşturduğu öğelerin geri alınması. Geçici klasörler ve sahte bir Çöp
/// Sepeti (kullanıcının Çöp Sepeti'ne dokunulmaz); pay 0 ve kısa beklemeler (APFS zamanları nanosaniyedir).
@Suite struct SyncRunUndoTests {
    static func pause() { Thread.sleep(forTimeInterval: 0.05) }

    static func names(_ root: URL) -> [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? []).sorted()
    }

    /// Aralıkta oluşan öğeler gider; çalışmadan önce var olanlar, adı değişenler, çalışmadan sonra değişenler ya da
    /// eklenenler ve kökün dışını gösteren yollar kalır. Onaydan sonra değişen öğe de kalır.
    @Test func itemsCreatedInsideTheWindowGoAndOlderOrLaterChangedOnesStay() throws {
        let workspace = try Workspace()
        let root = workspace.url("Site")
        let old = Date(timeIntervalSinceNow: -86_400)
        try workspace.write("Site/eski.txt", Data("eski".utf8))
        try workspace.write("Site/catisma.txt", Data("yerel".utf8))
        try workspace.write("disarida.txt", Data("dışarıda".utf8))
        let before = LocalFolderSnapshot.take(root)
        Self.pause()
        let start = Date()
        Self.pause()
        // rclone değişme zamanını kaynaktan kopyalar: yeni dosyanın değişme zamanı eskidir, durum değişim zamanı yenidir.
        let copied = try workspace.write("Site/yeni.txt", Data("sunucudan".utf8))
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: copied.path)
        try workspace.write("Site/alt/derin.txt", Data("sunucudan".utf8))
        try workspace.write("Site/sonra-degisen.txt", Data("sunucudan".utf8))
        // İki yönlü çakışma: yerel dosyanın adı değişir (aynı inode), oluşturulmuş sayılmaz.
        try FileManager.default.moveItem(at: workspace.url("Site/catisma.txt"), to: workspace.url("Site/catisma.local-conflict1.txt"))
        Self.pause()
        let end = Date()
        let after = LocalFolderSnapshot.take(root)

        let captured = try #require(SyncRunUndo.capture(before: before, after: after, start: start, end: end))
        #expect(captured.files == ["alt/derin.txt", "sonra-degisen.txt", "yeni.txt"])
        #expect(captured.folders == ["alt"])

        Self.pause()
        // Çalışmadan sonra: içeriği değişen dosya ve Finder'la kopyalanan eski tarihli dosya (durum değişim zamanı yeni).
        try Data("kullanıcı".utf8).write(to: workspace.url("Site/sonra-degisen.txt"))
        let later = try workspace.write("Site/sonra-kopyalanan.txt", Data("eski tarihli".utf8))
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: later.path)

        var undo = captured
        undo.files += ["eski.txt", "sonra-kopyalanan.txt", "yok.txt", "../disarida.txt", "/etc/hosts", ""]
        let plan = undo.plan(root: root, tolerance: 0)
        #expect(plan.files == ["alt/derin.txt", "yeni.txt"])
        #expect(plan.folders == ["alt"])
        #expect(plan.count == 3)

        // Onaydan sonra değişen dosya kalır; içi boşalmayan klasör de kalır.
        Self.pause()
        try Data("yeniden".utf8).write(to: workspace.url("Site/alt/derin.txt"))
        let trash = workspace.url("Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        var trashed: [String] = []
        let outcome = undo.undo(plan, root: root, tolerance: 0) { url in
            try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(UUID().uuidString))
            trashed.append(url.lastPathComponent)
        }
        #expect(outcome == SyncRunUndo.Outcome(trashed: 1, kept: 2, failed: 0))
        #expect(trashed == ["yeni.txt"])
        #expect(Self.names(root) == ["alt", "alt/derin.txt", "catisma.local-conflict1.txt", "eski.txt", "sonra-degisen.txt", "sonra-kopyalanan.txt"])
        #expect(FileManager.default.fileExists(atPath: workspace.url("disarida.txt").path))

        // Değişmeden kalanlarla yeniden: dosya ve boşalan klasörü gider.
        let fresh = SyncRunUndo(start: start, end: Date(), files: ["alt/derin.txt"], folders: ["alt"])
        let second = fresh.undo(fresh.plan(root: root, tolerance: 0), root: root, tolerance: 0) { url in
            try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(UUID().uuidString))
        }
        #expect(second == SyncRunUndo.Outcome(trashed: 2, kept: 0, failed: 0))
        #expect(!FileManager.default.fileExists(atPath: workspace.url("Site/alt").path))
    }

    /// Hiçbir şey eklemeyen ya da sınırı aşan çalışma geri alma sunmaz; madde 455'ten önceki çift dosyası okunur, bozuk
    /// bir geri alma kaydı yalnızca kendisini düşürür.
    @Test func runsWithoutOrWithTooManyItemsOfferNothingAndOldPairFilesLoad() throws {
        let root = URL(fileURLWithPath: "/tmp/yok", isDirectory: true)
        let now = Date()
        let empty = LocalFolderSnapshot(root: root, files: [:])
        #expect(SyncRunUndo.capture(before: empty, after: empty, start: now, end: now) == nil)
        let many = Dictionary(uniqueKeysWithValues: (0...SyncRunUndo.maxItems).map {
            ("f\($0)", LocalFolderSnapshot.Stamp(size: 1, modified: Int64($0), inode: UInt64($0)))
        })
        #expect(SyncRunUndo.capture(before: empty, after: LocalFolderSnapshot(root: root, files: many), start: now, end: now) == nil)
        let marker = LocalFolderSnapshot(root: root, files: [FolderSync.markerName: .init(size: 1, modified: 1, inode: 1)])
        #expect(SyncRunUndo.capture(before: empty, after: marker, start: now, end: now) == nil, "the marker file is the app's own")

        let workspace = try Workspace()
        let store = SyncPairStore(url: workspace.url("sync-pairs.json"))
        let id = UUID()
        try workspace.write("sync-pairs.json", Data(#"{"version": 1, "pairs": [{"id": "\#(id.uuidString)", "localPath": "/Users/me/Site", "remote": "srv", "remotePath": "www", "mode": "download", "confirmed": true, "createdAt": "2026-10-01T10:00:00Z", "lastRun": "2026-10-02T10:00:00Z"}]}"#.utf8))
        var pair = try #require(store.load().first)
        #expect(pair.id == id && pair.isReady && pair.lastRunUndo == nil)
        pair.lastRunUndo = SyncRunUndo(start: Date(timeIntervalSince1970: 1_790_000_000), end: Date(timeIntervalSince1970: 1_790_000_060),
                                       files: ["a.txt", "alt/b.txt"], folders: ["alt"])
        try store.save([pair])
        #expect(store.load() == [pair])

        try workspace.write("sync-pairs.json", Data(#"{"version": 1, "pairs": [{"id": "\#(id.uuidString)", "localPath": "/Users/me/Site", "remote": "srv", "mode": "twoWay", "hasBaseline": true, "confirmed": true, "lastRunUndo": {"start": 5}}]}"#.utf8))
        let damaged = try #require(store.load().first)
        #expect(damaged.lastRunUndo == nil && damaged.isReady && damaged.mode == .twoWay)
    }
}
