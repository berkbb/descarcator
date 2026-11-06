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
        // Madde 502: var olan klasöre birleştirme de, klasörde düz bir ad yoksa (önceki kodlanmış indirme ya da yalnızca
        // taşınabilir adlar) benzer adlarla yazar; düz ad ya da sınıra varan tarama adları düz bırakır.
        #expect(PortableEncoding.usesForDownload(fileSystem: .exfat, target: "/Volumes/USB/a_b", scan: .init()))
        #expect(PortableEncoding.usesForDownload(fileSystem: .fat, target: "/Volumes/USB/a_b", scan: .init(lookAlike: "a：b.txt")))
        #expect(!PortableEncoding.usesForDownload(fileSystem: .fat, target: "/Volumes/USB/a_b", scan: .init(plain: "q?dir")))
        #expect(!PortableEncoding.usesForDownload(fileSystem: .fat, target: "/Volumes/USB/a_b", scan: .init(complete: false)))
        #expect(!PortableEncoding.usesForDownload(fileSystem: .other, target: "/Users/me/a_b", scan: .init()))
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

    /// Madde 502: kodlamayla yazılmış diskteki ad rclone'daki adına çevrilir (bundled rclone'un `lsf`'iyle aynı), çiftin
    /// artık dosya kuralı bu adla yazılır (rclone onu gerçekten dışlar; diskteki adla yazılan kural dışlamaz) ve yedeklerde
    /// arama bu adla bulur.
    @Test func onDiskLookAlikeNamesMapToTheNamesRcloneFiltersAndShows() throws {
        let measured: [String: String] = [
            "a：b.txt": "a:b.txt", "x‛：y.txt": "x：y.txt", "a＊b？c＜d＞e｜f＂g＼h": #"a*b?c<d>e|f"g\h"#, "trail␠": "trail ",
            "trail‛␠": "trail␠", "mid␠x": "mid␠x", "dot．": "dot.", "dot‛．": "dot．", "．": "．", "‛．": "‛．", "／s": "／s",
            "‛／s": "‛／s", "ctl␁": "ctl␁", "q‛a.txt": "q‛‛a.txt", "end‛": "end‛‛", "‛‛：.txt": "‛‛:.txt", "del␡": "del‛␡",
            "plain.txt": "plain.txt",
        ]
        for (disk, name) in measured { #expect(PortableEncoding.standardName(disk) == name, "\(disk)") }
        #expect(PortableEncoding.standardPath("q？dir/a：b.txt") == "q?dir/a:b.txt")

        let leftover = "q？dir/a：b＊.txt.1a2b3c4d.partial"
        let rule = #"/q\?dir/a:b\*.txt.1a2b3c4d.partial"#
        func filter(_ rule: String) -> JSONValue {
            .object(["ExcludeRule": .array([.string("/" + FolderSync.backupFolderName + "/**"), .string(rule)])])
        }
        let pair = SyncPair(localPath: "/Volumes/USB/Esit", remote: "sunucu", remotePath: "Belgeler", mode: .download)
        var run = SyncRun.make(pair, backups: URL(fileURLWithPath: "/S"), links: URL(fileURLWithPath: "/L"), workdir: URL(fileURLWithPath: "/W"))
        run.leftoverPartials = [leftover]
        #expect(run.call(dryRun: true, exclusions: []).parameters["_filter"] == filter("/" + leftover))
        run.portableNames = true
        #expect(run.call(dryRun: true, exclusions: []).parameters["_filter"] == filter(rule))

        let space = try Workspace()
        for disk in measured.keys { _ = try space.write("d/" + disk, Data("x".utf8)) }
        _ = try space.write("d/" + leftover, Data("yarım".utf8))
        if let rclone = vendoredEngine(.rclone) {
            let local = PortableEncoding.localFs(space.url("d").path)
            let listed = try runTool(rclone, ["--config", "/dev/null", "lsf", "-R", "--files-only", local])
            #expect(Set(listed.split(separator: "\n").map(String.init))
                == Set(measured.values).union(["q?dir/a:b*.txt.1a2b3c4d.partial"]), "\(listed)")
            let filtered = try runTool(rclone, ["--config", "/dev/null", "lsf", "-R", "--files-only", "--exclude", rule, local])
            #expect(!filtered.contains("partial") && filtered.contains("a:b.txt"), "\(filtered)")
        }

        let stamp = FolderSync.stamp(Date())
        _ = try space.write("yedek/\(stamp)/alt/a：b.txt", Data("1".utf8))
        let backups = SyncBackupBrowser.backups(in: space.url("yedek"))
        #expect(SyncBackupBrowser.search("a:b", in: backups).hits.isEmpty)
        #expect(SyncBackupBrowser.search("a:b", in: backups, portableNames: true).hits.map(\.relativePath) == ["alt/a：b.txt"])
    }

    /// Madde 502: benzer adlı çiftte madde 90'ın korunan yerleri ve madde 449'un iCloud'da bekleyen öğeleri rclone'un
    /// adlarıyla dışlanır. Testin kendi exFAT görüntüsü, bir `alias` bağlantısı ve gerçek rclone: diskteki adla yazılan
    /// kurallar (eski davranış) hiçbirini dışlamaz, rclone'un adıyla yazılanlar ikisini de dışlar. Görüntü sonunda çıkarılır.
    @Test func protectedAndICloudRulesUseRcloneNamesOnALookAlikePair() throws {
        let check = SourceCheck(protectedItems: ["gizli：k"], datalessFiles: ["alt/bulut＊.txt"])
        #expect(check.excludeRules(standardNames: false) == check.excludeRules)
        #expect(check.excludeRules(standardNames: true) == ["/gizli:k", "/gizli:k/**", #"/alt/bulut\*.txt"#])

        let space = try Workspace()
        let disk = try TestDiskImage(in: space.url("images"), megabytes: 32, fileSystem: "ExFAT")
        defer { disk.cleanUp() }
        let root = try #require(disk.mountPoint).appendingPathComponent("Esit", isDirectory: true)
        let pair = SyncPair(localPath: root.path, remote: "z502srv", remotePath: "", mode: .upload)
        var run = SyncRun.make(pair, backups: space.url("S"), links: space.url("L"), workdir: space.url("W"))
        run.portableNames = true
        func z502Rules(standard: Bool) -> [String] {
            let call = run.call(dryRun: false, exclusions: [], protectedRules: check.excludeRules(standardNames: standard))
            return call.parameters["_filter"]?["ExcludeRule"]?.array?.compactMap(\.string) ?? []
        }
        #expect(z502Rules(standard: true).contains("/gizli:k/**"))
        guard let rclone = vendoredEngine(.rclone) else { return }

        for (path, text) in [("a：b.txt", "1"), ("gizli：k/s.txt", "2"), ("alt/bulut＊.txt", "3"), ("alt/ok.txt", "4")] {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let config = space.url("z502.conf")
        try "[z502srv]\ntype = alias\nremote = \(space.url("sunucu").path)\n".write(to: config, atomically: true, encoding: .utf8)
        /// Aynı kurallarla `copy` (rc'nin `_filter` `ExcludeRule`'u ile `--exclude` aynı süzgeçtir); sunucuya varan dosyalar.
        func z502Copy(_ rules: [String], into folder: String) throws -> Set<String> {
            let source = try #require(run.call(dryRun: false, exclusions: []).parameters["srcFs"]?.string)
            _ = try runTool(rclone, ["--config", config.path, "copy", source, "z502srv:" + folder] + rules.flatMap { ["--exclude", $0] })
            let listed = try runTool(rclone, ["--config", config.path, "lsf", "-R", "--files-only", "z502srv:" + folder])
            // macOS'un exFAT'e eklediği `._*` dosyaları sayılmaz.
            return Set(listed.split(separator: "\n").map(String.init).filter { !$0.split(separator: "/").contains { $0.hasPrefix("._") } })
        }
        #expect(try z502Copy(z502Rules(standard: false), into: "eski") == ["a:b.txt", "gizli:k/s.txt", "alt/bulut*.txt", "alt/ok.txt"],
                "diskteki adla yazılan kural dışlamaz")
        #expect(try z502Copy(z502Rules(standard: true), into: "yeni") == ["a:b.txt", "alt/ok.txt"])
        #expect(disk.detach())
        #expect(!TestDiskImage.attachedTestImages().contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }

    /// Bir aracı çalıştırır, standart çıktısını döndürür (sıfırdan başka çıkış hatadır).
    private func runTool(_ executable: URL, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "\(arguments)")
        return String(decoding: data, as: UTF8.self)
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

    /// Madde 502: "/" içeren desenler önizlemede de rclone'daki gibi uygulanır. Ölçüldü (rclone v1.75.2 `lsf -R` aynı
    /// ağaçta, 2026-11-06): `alt/*.tmp` her derinlikteki `alt/` altındaki `.tmp`'ye uyar ama `alt/derin/c.tmp`'ye uymaz;
    /// `/build/` yalnızca kökteki `build` klasörüne uyar. Kalanlar: `a.txt`, `alt/derin/c.tmp`, `src/build/x.o`.
    @Test func aFolderPreviewAppliesSkippedFilesPatternsWithASlashLikeRclone() throws {
        let space = try Workspace()
        for path in ["a.txt", "alt/b.tmp", "alt/derin/c.tmp", "build/out.o", "src/build/x.o", "x/alt/d.tmp"] {
            try space.write("k/" + path, Data(count: 1))
        }
        let preview = FolderPreview.local(root: space.url("k").path, exclusions: ["alt/*.tmp", "/build/"])
        #expect(preview.files == 3 && preview.skippedFiles == 3, "\(preview.skippedNames)")
        #expect(Set(preview.skippedNames) == ["alt/b.tmp", "build", "x/alt/d.tmp"])
        #expect(FolderPreview.isExcluded("x.o", path: "a/b/c/x.o", isDirectory: false, patterns: ["a/**/x.o"]), "\"**\" crosses \"/\"")
    }

    /// Madde 502: önizleme aynı klasörde yalnızca büyük-küçük harfle ya da Unicode biçimiyle ayrılan aktarılacak adları
    /// gösterir (büyük-küçük harf ayırmayan bir diskte tek dosyaya düşerler); dışarıda kalan ad sayılmaz.
    @Test func aFolderPreviewNamesSameFolderNamesThatDifferOnlyInCase() async throws {
        let listing: [String: [RemoteEntry]] = [
            "srv/k": [RemoteEntry(path: "srv/k/Readme.txt", name: "Readme.txt", size: 1, modified: nil, isDirectory: false),
                      RemoteEntry(path: "srv/k/README.txt", name: "README.txt", size: 2, modified: nil, isDirectory: false),
                      RemoteEntry(path: "srv/k/readme.tmp", name: "readme.tmp", size: 3, modified: nil, isDirectory: false),
                      RemoteEntry(path: "srv/k/README.TMP", name: "README.TMP", size: 4, modified: nil, isDirectory: false),
                      RemoteEntry(path: "srv/k/alt", name: "alt", size: nil, modified: nil, isDirectory: true)],
            "srv/k/alt": [RemoteEntry(path: "srv/k/alt/caf\u{E9}.txt", name: "caf\u{E9}.txt", size: 1, modified: nil, isDirectory: false),
                          RemoteEntry(path: "srv/k/alt/cafe\u{301}.txt", name: "cafe\u{301}.txt", size: 1, modified: nil, isDirectory: false)],
        ]
        let preview = try await FolderPreview.remote(root: "srv/k", exclusions: ["readme.tmp"]) { listing[$0] ?? [] }
        // README.TMP kalır (desenler büyük-küçük harfe duyarlıdır, rclone'da da); dışarıda kalan readme.tmp ile çakışmaz.
        #expect(preview.files == 5 && preview.skippedFiles == 1)
        #expect(preview.clashes == 2 && preview.clashNames == ["README.txt", "alt/cafe\u{301}.txt"], "\(preview.clashNames)")
    }
}
