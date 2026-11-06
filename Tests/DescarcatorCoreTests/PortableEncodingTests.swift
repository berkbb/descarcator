// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 115, 390 ve 420: klasör önizlemesi ve FAT/exFAT'te rclone'un yerel kodlamasıyla Windows'a uygun benzer adlar.
@Suite struct PortableEncodingTests {
    /// Kodlama yalnızca yolu değişmeyen, boş ya da hiç olmayan bir hedefte açılır; eşitlemede klasör temizken (iki yönlüde
    /// yalnızca yeni taban çizgisiyle) açılır, açıkken düz bir ad çalışmayı durdurur. rclone'a giden yerel yollar (klasör,
    /// kısa bağ, yedek klasörü) aynı bağlantı dizesindedir.
    @Test func lookAlikeNamesAreUsedOnlyWhereNoPlainNameCanMeetThem() throws {
        #expect(PortableEncoding.isInvariant("/Volumes/USB/Indirilenler/rapor 2"))
        #expect(!PortableEncoding.isInvariant("/Volumes/USB/dl:1"), "rclone kökü de kodlar: dl：1 başka bir klasör olurdu")
        #expect(!PortableEncoding.isInvariant("/Volumes/USB/x：y") && !PortableEncoding.isInvariant("/Volumes/USB/son. "))
        #expect(PortableEncoding.usesForDownload(fileSystem: .exfat, target: "/Volumes/USB/a_b", existingNames: nil))
        #expect(PortableEncoding.usesForDownload(fileSystem: .fat, target: "/Volumes/USB/a_b", existingNames: []))
        #expect(!PortableEncoding.usesForDownload(fileSystem: .fat, target: "/Volumes/USB/a_b", existingNames: ["a:b.txt"]))
        #expect(!PortableEncoding.usesForDownload(fileSystem: .other, target: "/Users/me/a_b", existingNames: nil))
        #expect(PortableEncoding.localFs("/Volumes/USB/d", links: .links)
            == ":local,links,encoding='\(PortableEncoding.encoding)':/Volumes/USB/d")

        let space = try Workspace()
        try space.write("temiz/alt/ok.txt", Data("1".utf8))
        try space.write("benzer/x：y.txt", Data("2".utf8))
        try space.write("duz/alt/a:b.txt", Data("3".utf8))
        let clean = PortableEncoding.scan(root: space.url("temiz").path)
        #expect(clean.isClean)
        #expect(PortableEncoding.scan(root: space.url("benzer").path).lookAlike == "x：y.txt")
        #expect(PortableEncoding.scan(root: space.url("duz").path).plain == "alt/a:b.txt")
        #expect(!PortableEncoding.scan(root: space.url("temiz").path, limit: 1).isClean, "sınıra varan tarama kanıt değildir")

        func decide(_ enabled: Bool, _ fs: DestinationFileSystem = .exfat, twoWay: Bool = true, baseline: Bool = true,
                    scan: PortableEncoding.Scan = clean, paths: [String] = ["/Volumes/USB/Esit"]) -> PortableEncoding.SyncDecision {
            PortableEncoding.syncDecision(enabled: enabled, fileSystem: fs, paths: paths, twoWay: twoWay, baselineRun: baseline, scan: scan)
        }
        #expect(decide(false) == .switchOn)
        #expect(decide(false, baseline: false) == .off, "taban çizgisi olan iki yönlü çift açılmaz (bisync'in listeleri değişir)")
        #expect(decide(false, twoWay: false, baseline: false) == .switchOn)
        #expect(decide(false, .other) == .off)
        #expect(decide(false, scan: PortableEncoding.Scan(lookAlike: "x：y.txt")) == .off)
        #expect(decide(true, baseline: false) == .on)
        #expect(decide(true, .other, baseline: false) == .on, "açık çift başka bir diskte de aynı adları kullanır")
        #expect(decide(true, scan: PortableEncoding.Scan(plain: "a:b.txt", lookAlike: "c：d.txt")) == .refuse("a:b.txt"))

        let pair = SyncPair(localPath: "/Volumes/USB/Esit", remote: "sunucu", remotePath: "Belgeler", mode: .twoWay)
        var run = SyncRun.make(pair, backups: URL(fileURLWithPath: "/tmp/b"), links: URL(fileURLWithPath: "/tmp/l"),
                               workdir: URL(fileURLWithPath: "/tmp/w"))
        #expect(run.portableNames == nil)
        #expect(run.call(dryRun: false, exclusions: []).parameters["path1"]?.string?.hasPrefix("/tmp/l/") == true)
        run.portableNames = true
        let twoWay = run.call(dryRun: false, exclusions: []).parameters
        #expect(twoWay["path1"]?.string?.hasPrefix(":local,encoding='\(PortableEncoding.encoding)':/tmp/l/") == true)
        #expect(twoWay["backupDir1"]?.string?.hasPrefix(":local,encoding=") == true)
        run.mode = .download
        let oneWay = run.call(dryRun: false, exclusions: []).parameters
        #expect(oneWay["dstFs"]?.string == PortableEncoding.localFs("/Volumes/USB/Esit"))
        #expect(oneWay["_config"]?["BackupDir"]?.string?.hasPrefix(":local,encoding=") == true)

        // Kayıtlar: eski çift kapalı okunur, açık çift açık kalır.
        var enabled = pair
        enabled.portableNames = true
        let decoded = try JSONDecoder().decode(SyncPair.self, from: JSONEncoder().encode(enabled))
        #expect(decoded.portableNames)
        var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(pair)) as? [String: Any])
        legacy["portableNames"] = nil
        #expect(try JSONDecoder().decode(SyncPair.self, from: JSONSerialization.data(withJSONObject: legacy)).portableNames == false)
    }

    /// Madde 115: yerel klasörün önizlemesi dosyaları ve boyutlarını sayar; Atlanan Dosyalar'ın dışarıda bıraktıkları
    /// (dışlanan klasörün içi okunmadan), atlanan bağlar ve FAT32'ye sığmayanlar ayrı sayılır; sınır söylenir.
    @Test func aFolderPreviewCountsWhatGoesAndWhatSkippedFilesLeavesOut() throws {
        let space = try Workspace()
        try space.write("k/a.txt", Data(count: 100))
        try space.write("k/alt/b.bin", Data(count: 50))
        try space.write("k/._a.txt", Data(count: 7))
        try space.write("k/node_modules/x/y.js", Data(count: 1_000))
        try space.write("k/gecici.tmp", Data(count: 3))
        try FileManager.default.createSymbolicLink(atPath: space.url("k/bag").path, withDestinationPath: "a.txt")
        let patterns = ["._*", "node_modules/", "*.tmp"]
        let preview = FolderPreview.local(root: space.url("k").path, exclusions: patterns, fileSizeLimit: 60)
        #expect(preview.files == 2 && preview.bytes == 150)
        #expect(preview.skippedFiles == 3 && preview.skippedBytes == 10, "\(preview.skippedNames)")
        #expect(Set(preview.skippedNames) == ["._a.txt", "node_modules", "gecici.tmp"])
        #expect(preview.skippedLinks == 1 && preview.tooLarge == 1 && !preview.isCapped)
        #expect(FolderPreview.local(root: space.url("k").path, exclusions: patterns, limit: 2).isCapped)
        #expect(!FolderPreview.isExcluded("node_modules", isDirectory: false, patterns: patterns), "\"/\" ile biten desen yalnızca klasöre uyar")
    }
}
