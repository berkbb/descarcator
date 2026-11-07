// SPDX-License-Identifier: GPL-3.0-only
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

    /// Madde 200: torrent klasörünün içindeki adlar en derinden başlayarak, aynı klasördeki adlarla (büyük küçük harf
    /// ayrımsız) çakışmadan değişir; uygun adlar ve üst öğe olduğu gibi kalır.
    @Test func namesInsideATorrentFolderAreRenamedDeepestFirstWithoutClashing() {
        typealias Rename = PortableName.PathRename
        #expect(PortableName.innerRenames(of: ["a:b/c?.txt"]) == [Rename(path: "a:b/c?.txt", name: "c_.txt")],
                "üst öğe ayrıca adlandırılır")
        #expect(PortableName.innerRenames(of: ["tek:dosya.iso"]).isEmpty && PortableName.innerRenames(of: ["Albüm/şarkı.mp3"]).isEmpty)
        let paths = ["Top/q:dir?/a:b*c.txt", "Top/q:dir?/a_b_c.txt", "Top/q:dir?/A?B*C.TXT", "Top/q_dir_/x.txt",
                     "Top/trail. /in\"side.txt", "Top/ok/<deep>/f|g.txt", "Top/sat\u{7}ır.txt"]
        let renames = PortableName.innerRenames(of: paths)
        #expect(renames == [
            Rename(path: "Top/ok/<deep>/f|g.txt", name: "f_g.txt"),
            Rename(path: "Top/q:dir?/a:b*c.txt", name: "a_b_c 2.txt"),
            Rename(path: "Top/q:dir?/A?B*C.TXT", name: "A_B_C 3.TXT"),
            Rename(path: "Top/trail. /in\"side.txt", name: "in_side.txt"),
            Rename(path: "Top/ok/<deep>", name: "_deep_"),
            Rename(path: "Top/q:dir?", name: "q_dir_ 2"),
            Rename(path: "Top/trail. ", name: "trail"),
            Rename(path: "Top/sat\u{7}ır.txt", name: "sat_ır.txt"),
        ], "\(renames)")
        // Her yeniden adlandırmanın yolu, kendisinden önce yapılanlardan sonra da torrentte vardır (yalnızca son bileşen değişir).
        var current = Set(paths.flatMap { path in
            let parts = path.split(separator: "/").map(String.init)
            return (1...parts.count).map { parts.prefix($0).joined(separator: "/") }
        })
        for rename in renames {
            #expect(current.contains(rename.path), "\(rename.path)")
            let renamed = (rename.path as NSString).deletingLastPathComponent + "/" + rename.name
            current = Set(current.map { $0 == rename.path ? renamed : $0.hasPrefix(rename.path + "/") ? renamed + $0.dropFirst(rename.path.count) : $0 })
        }
        #expect(current.allSatisfy { $0.split(separator: "/").dropFirst().allSatisfy { PortableName.isPortable(String($0)) } })
        #expect(current.count == Set(current.map(UniqueName.caseFolded)).count, "hiçbir iki öğe aynı adı almaz")
    }

    /// Madde 201: sunucunun `Content-Disposition` ile verdiği ad (önce `filename*`), HEAD isteğinin vekil sunucusu aria2'ninki.
    @Test func theServerNameComesFromContentDispositionAndTheProxyMatchesAria2() {
        #expect(ServerFileName.fromContentDisposition("attachment; filename=\"c:d?.txt\"") == "c:d?.txt")
        #expect(ServerFileName.fromContentDisposition("attachment; filename=plain.bin") == "plain.bin")
        #expect(ServerFileName.fromContentDisposition("attachment; filename=\"a;b \\\"q\\\".txt\"; size=3") == "a;b \"q\".txt")
        #expect(ServerFileName.fromContentDisposition("attachment; filename=\"eski.txt\"; filename*=UTF-8''%C5%9Fu%3Ana%3F.txt") == "şu:na?.txt")
        #expect(ServerFileName.fromContentDisposition("attachment; FILENAME*=iso-8859-1'en'caf%E9.txt") == "café.txt")
        // URLSession başlığı ISO-8859-1 olarak okur; ham UTF-8 baytları aria2 gibi UTF-8 sayılır.
        #expect(ServerFileName.fromContentDisposition("attachment; filename=\"\u{C3}\u{A7}ay.txt\"") == "çay.txt")
        #expect(ServerFileName.fromContentDisposition("inline") == nil && ServerFileName.fromContentDisposition("attachment; filename=\"\"") == nil)

        #expect(ServerFileName.proxyDictionary(nil).isEmpty && ServerFileName.proxyDictionary(EngineProxy()).isEmpty, "doğrudan")
        let proxy = EngineProxy(http: ProxyServer(host: "proxy.lan", port: 3128), https: ProxyServer(host: "secure.lan", port: 8443),
                                exceptions: ["*.ic.lan", "10.0/16"])
        let dictionary = ServerFileName.proxyDictionary(proxy)
        #expect(dictionary["HTTPProxy"] as? String == "proxy.lan" && dictionary["HTTPPort"] as? Int == 3128)
        #expect(dictionary["HTTPSProxy"] as? String == "secure.lan" && dictionary["HTTPSPort"] as? Int == 8443)
        #expect(dictionary["ExceptionsList"] as? [String] == ["*.ic.lan", "10.0.0.0/16", "localhost", "127.0.0.1", "::1"])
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

    /// Madde 202: boyutu eklemeden sonra bilinen torrent dosyaları. FAT32'de 4 GiB − 1 bayttan büyük seçili dosyalar seçimden
    /// çıkarılır (tam sınırdaki dosya kalır, seçilmemiş büyük dosya dokunulmadan kalır); sığan seçili dosya kalmazsa torrent
    /// durur; exFAT ve APFS'te (sınır yok) plan yoktur.
    @Test func filesOverTheFat32LimitAreDeselectedAndATorrentWithNothingLeftStops() {
        let limit = DestinationFileSystem.fat.maxFileSize
        let big: Int64 = 5 << 30
        let edge = DestinationFileSystem.fatMaxFileSize
        // Çok dosyalı: 5 GiB'lık film seçimden çıkar; tam 4 GiB − 1 bayt olan ve küçük dosya kalır.
        let multi = TooLargeFilePlan.make(lengths: [big, edge, 12], wanted: [true, true, true], limit: limit)
        #expect(multi == TooLargeFilePlan(unwanted: [0], stops: false))
        #expect(multi?.wanted(after: [true, true, true], count: 3) == [false, true, true])
        // Kullanıcının seçmediği büyük dosya planı değiştirmez; eksik seçim seçili sayılır.
        #expect(TooLargeFilePlan.make(lengths: [big, 12], wanted: [false, true], limit: limit) == nil)
        #expect(TooLargeFilePlan.make(lengths: [12, big], wanted: [true], limit: limit) == TooLargeFilePlan(unwanted: [1], stops: false))
        // Tek dosyalık 5 GiB'lık torrent ve seçili tek dosyası sığmayan torrent durur.
        #expect(TooLargeFilePlan.make(lengths: [big], wanted: [true], limit: limit) == TooLargeFilePlan(unwanted: [0], stops: true))
        #expect(TooLargeFilePlan.make(lengths: [big, 12], wanted: [true, false], limit: limit)?.stops == true)
        // Sınır yok: exFAT ve öbürleri.
        #expect(TooLargeFilePlan.make(lengths: [big], wanted: [true], limit: DestinationFileSystem.exfat.maxFileSize) == nil)
        #expect(TooLargeFilePlan.make(lengths: [big], wanted: [true], limit: DestinationFileSystem.other.maxFileSize) == nil)
    }

    /// 2026-11-07: FSKit'in FAT ve exFAT sürücüleri U+F001–U+F029'u ham karakterin diskteki hâli olarak yazar (`p` U+F022
    /// `q.txt` diskte `p:q.txt`'dir): bu karakterler de "_" olur; yakınındaki özel kullanım karakterleri ve benzerleri kalır.
    @Test func z802MappedPrivateUseCharactersAreNotPortable() {
        #expect(PortableName.sanitized("p\u{F022}q.txt") == "p_q.txt")
        #expect(PortableName.sanitized("c\u{F001}d.txt") == "c_d.txt")
        #expect(PortableName.sanitized("trail\u{F028}") == "trail_")
        #expect(PortableName.sanitized("trail\u{F029}") == "trail_")
        #expect(PortableName.isPortable("p\u{F02A}q.txt") && PortableName.isPortable("p\u{F000}q.txt"))
        #expect(PortableName.isPortable("a\u{FF1A}b.txt") && PortableName.isPortable("x\u{201B}y.txt"))
    }

    /// rclone'un tırnağı (U+201B): öğenin kendi adında ya da klasörün derinindeki bir adda bulunur; bağlar izlenmez.
    @Test func z802RcloneQuoteNamesAreFoundInTheItemOrDeepInsideItsFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("z802-quote-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let clean = root.appendingPathComponent("temiz", isDirectory: true)
        try FileManager.default.createDirectory(at: clean.appendingPathComponent("alt"), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: clean.appendingPathComponent("alt/a：b.txt"))
        let deep = root.appendingPathComponent("derin", isDirectory: true)
        try FileManager.default.createDirectory(at: deep.appendingPathComponent("alt/iç"), withIntermediateDirectories: true)
        try Data("b".utf8).write(to: deep.appendingPathComponent("alt/iç/x\u{201B}y.txt"))
        let single = root.appendingPathComponent("q\u{201B}a.txt")
        try Data("c".utf8).write(to: single)
        // Klasörü gösteren bağın içindeki ad sayılmaz (bağ izlenmez).
        try FileManager.default.createSymbolicLink(at: clean.appendingPathComponent("bag"), withDestinationURL: deep)
        #expect(RcloneQuoteName.firstPath(in: clean) == nil)
        #expect(RcloneQuoteName.firstPath(in: deep) == "derin/alt/iç/x\u{201B}y.txt")
        #expect(RcloneQuoteName.firstPath(in: single) == "q\u{201B}a.txt")
        #expect(RcloneQuoteName.firstPath(in: root.appendingPathComponent("yok.txt")) == nil)
    }
}
