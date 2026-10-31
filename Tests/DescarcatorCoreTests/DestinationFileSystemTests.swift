// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 82: FAT32 ve exFAT hedefleri. Dosya sistemi bağlama tablosundan okunur (sahte tablo), adlar her aygıtın okuyacağı
/// biçime getirilir ve var olan hiçbir öğenin adı verilmez; FAT ve exFAT'teki yerel klasörün eşitlemesi zamanları 2 saniye
/// payla karşılaştırır.
@Suite struct DestinationFileSystemTests {
    @Test func theFileSystemComesFromTheMountTableAndFat32HoldsLessThan4GiB() {
        let mounts = [MountEntry(path: "/", source: "/dev/disk3s1s1", type: "apfs", owner: 0),
                      MountEntry(path: "/Volumes/USB", source: "/dev/disk9s1", type: "msdos", owner: 501),
                      MountEntry(path: "/Volumes/CARD", source: "/dev/disk10s1", type: "exfat", owner: 501)]
        #expect(DestinationFileSystem.of(folder: "/Volumes/USB/Filmler/2026", mounts: mounts) == .fat)
        #expect(DestinationFileSystem.of(folder: "/Volumes/CARD", mounts: mounts) == .exfat)
        #expect(DestinationFileSystem.of(folder: "/Volumes/USB 1/Filmler", mounts: mounts) == .other, "yalnızca metinle eşleşir")
        #expect(DestinationFileSystem.of(folder: "/Users/x/Downloads", mounts: mounts) == .other)
        #expect(DestinationFileSystem.of(folder: "/Volumes/USB", mounts: []) == .other)
        #expect(DestinationFileSystem(typeName: "MSDOS") == .fat && DestinationFileSystem(typeName: "hfs") == .other)

        // Ölçüldü: FAT32'de 2^32 − 1 bayttan büyük dosyaya yazmak EFBIG verir; exFAT ve APFS'te sınır yoktur.
        #expect(DestinationFileSystem.fat.exceedsFileSize(1 << 32))
        #expect(!DestinationFileSystem.fat.exceedsFileSize((1 << 32) - 1))
        #expect(!DestinationFileSystem.fat.exceedsFileSize(nil), "boyutu bilinmeyen dosya engellenmez")
        #expect(!DestinationFileSystem.exfat.exceedsFileSize(10 << 30) && !DestinationFileSystem.other.exceedsFileSize(10 << 30))
        #expect(DestinationFileSystem.fat.restrictsNames && DestinationFileSystem.exfat.restrictsNames)
        #expect(!DestinationFileSystem.other.restrictsNames)
    }

    @Test func invalidNamesGetAFreeSafeNameAndNothingIsOverwritten() throws {
        #expect(PortableName.sanitized("a:b?c*d\"e<f>g|h\\i/j.txt") == "a_b_c_d_e_f_g_h_i_j.txt")
        #expect(PortableName.sanitized("Albüm. . ") == "Albüm")
        #expect(PortableName.sanitized("...") == "_" && PortableName.sanitized("") == "_")
        #expect(PortableName.sanitized("satır\tsonu\u{7F}") == "satır_sonu_")
        #expect(PortableName.isPortable("Film (2026) – İçerik [1080p].mkv") && !PortableName.isPortable("a:b"))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DescFAT-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let existing = folder.appendingPathComponent("a_b.txt")
        try Data("var olan".utf8).write(to: existing)
        #expect(PortableName.freeName(for: "zaten uygun.txt", in: folder) == nil)
        #expect(PortableName.freeName(for: "a:b.txt", in: folder) == "a_b 2.txt")
        #expect(PortableName.freeName(for: "A?B.txt", in: folder) == "A_B 2.txt", "büyük küçük harf ayrımı yapılmaz")
        #expect(PortableName.freeName(for: "a*b.txt", in: folder, excluding: ["a_b 2.txt"]) == "a_b 3.txt")
        #expect(try String(contentsOf: existing, encoding: .utf8) == "var olan")
    }

    @Test func aFolderSyncOnFatOrExfatComparesTimesWithinTwoSeconds() throws {
        let base = SyncPair(id: try #require(UUID(uuidString: "ABCDEF12-0000-0000-0000-000000000000")), localPath: "/Volumes/USB/Site",
                            remote: "srv", remotePath: "/site/", mode: .twoWay, maxDeletePercent: 30)
        for mode in [SyncMode.twoWay, .upload, .download] {
            var pair = base
            pair.mode = mode
            func config(_ fileSystem: DestinationFileSystem) -> JSONValue? {
                SyncRun.make(pair, backups: URL(fileURLWithPath: "/S/B"), links: URL(fileURLWithPath: "/R/l"), workdir: URL(fileURLWithPath: "/R/w"),
                             localFileSystem: fileSystem).call(dryRun: false, exclusions: []).parameters["_config"]
            }
            #expect(config(.fat)?["ModifyWindow"] == "2s" && config(.exfat)?["ModifyWindow"] == "2s", "\(mode)")
            #expect(config(.other)?["ModifyWindow"] == nil && config(.fat)?["SuffixKeepExtension"] == true, "\(mode)")
        }
        // Madde 82'den önce kaydedilen çalışmada alan yoktur.
        let old = try JSONDecoder().decode(SyncRun.self, from: JSONEncoder().encode(
            SyncRun.make(base, backups: URL(fileURLWithPath: "/S/B"), links: URL(fileURLWithPath: "/R/l"), workdir: URL(fileURLWithPath: "/R/w"))))
        #expect(old.modifyWindow == nil)
    }
}
