// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Klasör eşitleme (madde 31): rc parametreleri, rclone v1.75.2'nin deneme günlüklerinin okunması, hata nedenleri,
/// geriye dönük uyumlu kayıtlar.
@Suite struct FolderSyncTests {
    static let esc = "\u{1B}"

    /// rclone v1.75.2 `sync/bisync` `resync` + `dryRun` çıktısı (rcd NOTICE düzeyinde, renk kodlarıyla).
    static var resyncDryOutput: String {
        let e = esc
        return """
        2026/10/26 18:12:31 NOTICE: - \(e)[34mPath2\(e)[0m    \(e)[35mResync is copying files to\(e)[0m         - \(e)[36mPath1\(e)[0m
        2026/10/26 18:12:31 NOTICE: b.txt: Skipped copy as --dry-run is set (size 2)
        2026/10/26 18:12:31 NOTICE: - \(e)[36mPath1\(e)[0m    \(e)[35mResync is copying files to\(e)[0m         - \(e)[36mPath2\(e)[0m
        2026/10/26 18:12:31 NOTICE: a.txt: Skipped copy as --dry-run is set (size 2)
        2026/10/26 18:12:31 NOTICE: sub: Skipped set directory modification time as --dry-run is set (size 96)
        2026/10/26 18:12:31 NOTICE: sub/differs.txt: Skipped move as --dry-run is set (size 15)
        2026/10/26 18:12:31 NOTICE: sub/differs.txt: Skipped copy as --dry-run is set (size 13)
        2026/10/26 18:12:31 NOTICE: .descarcator-sync: Skipped update modification time as --dry-run is set (size 1)
        2026/10/26 18:12:31 NOTICE: Local file system at /private/var/folders/T/dscx/server: Skipped set directory modification time as --dry-run is set

        """
    }

    /// Taban çizgisinden sonraki bir denemenin çıktısı: silme, değişiklik, yeni dosya ve çakışma.
    static var normalDryOutput: String {
        let e = esc
        return """
        2026/10/26 18:12:32 NOTICE: - \(e)[36mPath1\(e)[0m    \(e)[35m\(e)[33mFile changed: \(e)[35msize (larger)\(e)[0m, \(e)[35mtime (newer)\(e)[0m\(e)[0m\(e)[0m - \(e)[36mb.txt\(e)[0m
        2026/10/26 18:12:32 NOTICE: - \(e)[34mPath2\(e)[0m    \(e)[35m\(e)[31mFile was deleted\(e)[0m\(e)[0m          - \(e)[36ma.txt\(e)[0m
        2026/10/26 18:12:32 NOTICE: - \(e)[34mPath2\(e)[0m    \(e)[35m\(e)[32mFile is new\(e)[0m\(e)[0m               - \(e)[36mnew.txt\(e)[0m
        2026/10/26 18:12:32 NOTICE: - \(e)[36mPath1\(e)[0m    \(e)[35m\(e)[32mQueue copy to\(e)[0m Path2\(e)[0m       - \(e)[36mlocal{Qmlrs}:/private/var/folders/T/dscx/server/b.txt\(e)[0m
        2026/10/26 18:12:32 NOTICE: - \(e)[34mWARNING\(e)[0m  \(e)[35mNew or changed in both paths\(e)[0m       - \(e)[36msub/differs.txt\(e)[0m
        2026/10/26 18:12:32 NOTICE: sub/differs.txt: Skipped rename as --dry-run is set
        2026/10/26 18:12:32 NOTICE: - \(e)[36mPath1\(e)[0m    \(e)[35m\(e)[32mQueue copy to\(e)[0m Path2\(e)[0m       - \(e)[36mlocal{Qmlrs}:/private/var/folders/T/dscx/server/sub/differs.local-conflict1.txt\(e)[0m
        2026/10/26 18:12:32 NOTICE: - \(e)[36mPath1\(e)[0m    \(e)[35m\(e)[31mQueue delete\(e)[0m\(e)[0m              - \(e)[36mlocal{Qmlrs}:/private/var/folders/T/dscx/local/a.txt\(e)[0m
        2026/10/26 18:12:32 NOTICE: - \(e)[34mPath2\(e)[0m    \(e)[35mDo queued copies to\(e)[0m                - \(e)[36mPath1\(e)[0m
        2026/10/26 18:12:32 NOTICE: new.txt: Skipped copy as --dry-run is set (size 3)
        2026/10/26 18:12:32 NOTICE: a.txt: Skipped move into backup dir as --dry-run is set (size 2)
        2026/10/26 18:12:32 NOTICE: - \(e)[36mPath1\(e)[0m    \(e)[35mDo queued copies to\(e)[0m                - \(e)[36mPath2\(e)[0m
        2026/10/26 18:12:32 NOTICE: b.txt: Skipped move as --dry-run is set (size 2)
        2026/10/26 18:12:32 NOTICE: b.txt: Skipped copy as --dry-run is set (size 8)

        """
    }

    @Test func bisyncDryRunsBecomePlans() {
        let baseline = SyncPlan.bisync(output: Self.resyncDryOutput)
        #expect(Set(baseline.items) == [.init(action: .copyToLocal, path: "b.txt"), .init(action: .copyToRemote, path: "a.txt"),
                                         .init(action: .replaceRemote, path: "sub/differs.txt")])
        #expect(baseline.total == 3 && !baseline.isTruncated)
        let normal = SyncPlan.bisync(output: Self.normalDryOutput)
        #expect(Set(normal.items) == [.init(action: .conflict, path: "sub/differs.txt"), .init(action: .copyToLocal, path: "new.txt"),
                                       .init(action: .removeLocal, path: "a.txt"), .init(action: .replaceRemote, path: "b.txt")])
        #expect(FolderSync.conflicts(in: Self.normalDryOutput) == 1)
        #expect(SyncPlan.bisync(output: "").isEmpty)
    }

    /// `sync/copy` denemesinin `core/transferred` listesi (değişen dosya önce "moving", sonra "transferring").
    @Test func oneWayDryRunsBecomePlans() {
        let transferred: [JSONValue] = [
            ["name": "new.txt", "what": "transferring", "checked": false, "error": ""],
            ["name": "newer.txt", "what": "checking", "checked": true, "error": ""],
            ["name": "older.txt", "what": "checking", "checked": true, "error": ""],
            ["name": "older.txt", "what": "moving", "checked": false, "error": ""],
            ["name": "older.txt", "what": "transferring", "checked": false, "error": ""],
        ]
        let stats = RcloneClient.Stats(bytes: 0, totalBytes: nil, speed: 0, eta: nil, transfers: 2, deletes: 0, renames: 1)
        let upload = SyncPlan.oneWay(mode: .upload, transferred: transferred, stats: stats)
        #expect(Set(upload.items) == [.init(action: .copyToRemote, path: "new.txt"), .init(action: .replaceRemote, path: "older.txt")])
        #expect(upload.count(.copyToRemote) == 1 && upload.count(.replaceRemote) == 1)
        let download = SyncPlan.oneWay(mode: .download, transferred: transferred, stats: stats)
        #expect(download.count(.copyToLocal) == 1 && download.count(.replaceLocal) == 1)
        // rclone en çok 100 öğe tutar: sayılar istatistikten, liste kısaltılmış.
        let many = RcloneClient.Stats(bytes: 0, totalBytes: nil, speed: 0, eta: nil, transfers: 250, deletes: 0, renames: 0)
        let big = SyncPlan.oneWay(mode: .upload, transferred: Array(transferred.prefix(1)), stats: many)
        #expect(big.count(.copyToRemote) == 250 && big.isTruncated)
    }

    @Test func failuresAreRecognised() {
        let e = Self.esc
        #expect(FolderSync.failure(error: "too many deletes", output: "") == .tooManyDeletes)
        #expect(FolderSync.failure(error: "bisync aborted", output: """
            2026/10/26 17:32:04 ERROR : Access test failed: Path1 count 1, Path2 count 0 - .descarcator-sync
            2026/10/26 17:32:04 ERROR : \(e)[31mBisync critical error: check file check failed\(e)[0m
            """) == .markerMissing)
        #expect(FolderSync.failure(error: "bisync aborted", output: """
            2026/10/26 17:32:03 ERROR : \(e)[31mBisync critical error: path1 and path2 are out of sync, run --resync to recover\(e)[0m
            2026/10/26 17:32:03 ERROR : \(e)[31mBisync aborted. Must run --resync to recover.\(e)[0m
            """) == .outOfSyncAfterResync)
        #expect(FolderSync.failure(error: "bisync aborted", output: "ERROR : Bisync critical error: cannot find prior Path1 or Path2 listings, likely due to critical error on prior run") == .needsBaseline)
        #expect(FolderSync.failure(error: "prior lock file found: /x.lck", output: "") == .locked)
        #expect(FolderSync.failure(error: "directory not found", output: "") == nil)
        #expect(FolderSync.errorLines(in: "2026/10/26 17:32:04 ERROR : \(e)[31mBisync critical error: check file check failed\(e)[0m")
            == ["Bisync critical error: check file check failed"])
    }

    /// İki yönlü çalışma: yedek klasörleri, işaret dosyası, silme sınırı, çakışma, kilit, süzgeç; tek yönlü: `sync/copy`
    /// yalnızca daha yeni dosyalar ve yedek. `sync/sync` hiç kullanılmaz.
    @Test func runsCarryEverySafeguard() throws {
        let pair = SyncPair(id: try #require(UUID(uuidString: "ABCDEF12-0000-0000-0000-000000000000")), localPath: "/Users/x/Site",
                            remote: "srv", remotePath: "/public_html/", mode: .twoWay, maxDeletePercent: 30)
        let date = Date(timeIntervalSince1970: 1_792_950_000)
        let run = SyncRun.make(pair, backups: URL(fileURLWithPath: "/S/SyncBackups"), links: URL(fileURLWithPath: "/R/sync-links"),
                               workdir: URL(fileURLWithPath: "/R/bisync"), date: date)
        let stamp = FolderSync.stamp(date)
        #expect(run.resync && run.linkPath == "/R/sync-links/abcdef12" && run.remoteFs == "srv:public_html")
        let (path, parameters) = run.call(dryRun: true, exclusions: [".DS_Store"])
        #expect(path == "sync/bisync")
        #expect(parameters["path1"] == "/R/sync-links/abcdef12" && parameters["path2"] == "srv:public_html")
        #expect(parameters["backupDir1"] == .string("/S/SyncBackups/ABCDEF12-0000-0000-0000-000000000000/\(stamp)"))
        #expect(parameters["backupDir2"] == .string("srv:public_html/.descarcator-sync-backups/\(stamp)"))
        #expect(parameters["checkAccess"] == true && parameters["checkFilename"] == ".descarcator-sync" && parameters["maxDelete"] == 30)
        #expect(parameters["conflictResolve"] == "none" && parameters["conflictLoser"] == "num"
                && parameters["conflictSuffix"] == "local-conflict,remote-conflict")
        #expect(parameters["resilient"] == true && parameters["recover"] == true && parameters["maxLock"] == "2m")
        #expect(parameters["resync"] == true && parameters["dryRun"] == true && parameters["workdir"] == "/R/bisync")
        #expect(parameters["_filter"] == ["ExcludeRule": ["/.descarcator-sync-backups/**", ".DS_Store", ".DS_Store/**"]])
        #expect(parameters["force"] == nil, "silme sınırı hiçbir zaman atlanmaz")

        var upload = pair
        upload.mode = .upload
        let (copyPath, copy) = SyncRun.make(upload, backups: URL(fileURLWithPath: "/S/SyncBackups"), links: URL(fileURLWithPath: "/R/l"),
                                            workdir: URL(fileURLWithPath: "/R/b"), date: date).call(dryRun: false, exclusions: [])
        #expect(copyPath == "sync/copy" && copy["srcFs"] == "/Users/x/Site" && copy["dstFs"] == "srv:public_html")
        #expect(copy["_config"]?["UpdateOlder"] == true && copy["_config"]?["BackupDir"] == .string("srv:public_html/.descarcator-sync-backups/\(stamp)"))
        #expect(copy["_config"]?["DryRun"] == nil && copy["_filter"] == ["ExcludeRule": ["/.descarcator-sync-backups/**"]])
        var download = pair
        download.mode = .download
        let (_, back) = SyncRun.make(download, backups: URL(fileURLWithPath: "/S/SyncBackups"), links: URL(fileURLWithPath: "/R/l"),
                                     workdir: URL(fileURLWithPath: "/R/b"), date: date).call(dryRun: true, exclusions: [])
        #expect(back["srcFs"] == "srv:public_html" && back["dstFs"] == "/Users/x/Site" && back["_config"]?["DryRun"] == true)
        #expect(back["_config"]?["BackupDir"] == .string("/S/SyncBackups/ABCDEF12-0000-0000-0000-000000000000/\(stamp)"))
        #expect(!stamp.contains(":") && !stamp.contains("/"))
        // Çalışma dosyasının adı için tahmin: uzun yollar sınırı aşar.
        #expect(FolderSync.sessionNameLength(path1: "/a", path2: "srv:b") < FolderSync.maxSessionNameLength)
        #expect(FolderSync.sessionNameLength(path1: "/a", path2: "srv:" + String(repeating: "x", count: 240)) > FolderSync.maxSessionNameLength)
    }

    /// Madde 113 ve 103: boyut sınırları `_filter`'a, sembolik bağ seçeneği `_config`'e ya da yerel yola gider; eski
    /// kayıtlar sınırsız ve "Atla" okunur, bilinmeyen seçenek kaydı bozmaz.
    @Test func sizeRulesAndSymlinkChoicesReachRclone() throws {
        var pair = SyncPair(localPath: "/Users/x/Site", remote: "srv", remotePath: "site", mode: .upload)
        pair.minSizeBytes = 2_048
        pair.maxSizeBytes = 10 * 1_048_576
        pair.symlinks = .links
        func make(_ pair: SyncPair) -> SyncRun {
            SyncRun.make(pair, backups: URL(fileURLWithPath: "/S"), links: URL(fileURLWithPath: "/R/l"), workdir: URL(fileURLWithPath: "/R/b"))
        }
        let (_, copy) = make(pair).call(dryRun: false, exclusions: [])
        #expect(copy["_filter"]?["MinSize"] == 2_048 && copy["_filter"]?["MaxSize"] == 10_485_760)
        #expect(copy["srcFs"] == ":local,links:/Users/x/Site" && copy["dstFs"] == "srv:site")
        pair.symlinks = .follow
        pair.mode = .twoWay
        let (_, bisync) = make(pair).call(dryRun: true, exclusions: [])
        #expect(bisync["path1"] == .string("/R/l/" + pair.id.uuidString.prefix(8).lowercased()) && make(pair).symlinks == nil,
                "iki yönlüde bağlar atlanır")
        pair.mode = .upload
        #expect(make(pair).call(dryRun: false, exclusions: []).parameters["srcFs"] == ":local,copy_links:/Users/x/Site")
        pair.mode = .twoWay
        pair.minSizeBytes = 20_000_000
        #expect(!pair.sizeRangeIsValid && !pair.sameSelection(as: SyncPair(localPath: "/a", remote: "srv", remotePath: "", mode: .upload)))

        let old = try JSONDecoder().decode(SyncPair.self, from: Data(#"{"id":"\#(UUID().uuidString)","localPath":"/a","remote":"srv","symlinks":"later","minSizeBytes":-5}"#.utf8))
        #expect(old.symlinks == .skip && old.minSizeBytes == nil && old.maxSizeBytes == nil)
        #expect(make(old).call(dryRun: false, exclusions: []).parameters["_filter"] == ["ExcludeRule": ["/.descarcator-sync-backups/**"]])
        let summary = try JSONDecoder().decode(SyncSummary.self, from: Data(#"{"copied":0,"backedUp":0,"conflicts":0}"#.utf8))
        #expect(summary.skippedLinks == nil && !summary.didWork && SyncSummary(remoteBackupsListed: false).didWork)
        #expect(SymlinkMode.skip.localFs("/a") == "/a" && SymlinkMode.follow.localFs("srv:a") == "srv:a")
    }

    /// Madde 113: dahil kuralı (tür ve uzantı) sıralı bir `FilterRule` listesine gider: dışlamalar önce, bisync'in denetim
    /// dosyası ve büyük küçük harf ayrımsız desenler sonra, en sonda "- *"; boyut sınırları korunur. Kural seçimi değiştirir
    /// (iki yönlüde yeni taban çizgisi); eski kayıtlar ve bilinmeyen türler her dosyayı sessizce eşitlemez.
    @Test func includeRulesBecomeAnOrderedRcloneFilter() throws {
        var pair = SyncPair(localPath: "/Users/x/Foto", remote: "srv", remotePath: "foto", mode: .twoWay)
        pair.includeKinds = [FileKind.image.rawValue]
        pair.includeExtensions = ["PDF", ".tar.gz", "pdf", "bad/ext"]
        pair.maxSizeBytes = 1_000
        #expect(pair.includeExtensions.count == 4, "taslak olduğu gibi; temizleme desenlerde")
        let run = SyncRun.make(pair, backups: URL(fileURLWithPath: "/S"), links: URL(fileURLWithPath: "/R/l"), workdir: URL(fileURLWithPath: "/R/b"))
        let filter = run.call(dryRun: true, exclusions: ["node_modules/"]).parameters["_filter"]
        guard case .array(let values)? = filter?["FilterRule"] else { Issue.record("FilterRule yok: \(String(describing: filter))"); return }
        let rules = values.compactMap { value -> String? in if case .string(let rule) = value { rule } else { nil } }
        #expect(rules.prefix(3) == ["- /.descarcator-sync-backups/**", "- node_modules/", "- node_modules/**"])
        #expect(rules.contains("+ " + FolderSync.markerName) && rules.last == "- *")
        #expect(rules.contains("+ *.[jJ][pP][gG]") && rules.contains("+ *.[pP][dD][fF]") && rules.contains("+ *.[tT][aA][rR].[gG][zZ]"))
        #expect(rules.filter { $0 == "+ *.[pP][dD][fF]" }.count == 1 && !rules.contains { $0.contains("bad") })
        #expect(filter?["MaxSize"] == 1_000 && filter?["ExcludeRule"] == nil)

        var plain = pair
        plain.includeKinds = []
        plain.includeExtensions = []
        #expect(!pair.sameSelection(as: plain) && SyncRun.make(plain, backups: URL(fileURLWithPath: "/S"), links: URL(fileURLWithPath: "/R/l"),
                                                              workdir: URL(fileURLWithPath: "/R/b")).includePatterns == nil)
        #expect(SyncIncludeRules.patterns(kinds: [FileKind.archive.rawValue], extensions: []).contains("*.[rR][0-9][0-9]"))
        let newer = try JSONDecoder().decode(SyncPair.self, from: Data(#"{"id":"\#(UUID().uuidString)","localPath":"/a","remote":"srv","includeKinds":["hologram"]}"#.utf8))
        #expect(newer.includeKinds == ["hologram"] && !newer.includePatterns.isEmpty, "bilinmeyen tür her dosya demek değildir")
    }

    /// Madde 113: çakışma kuralı bisync'e `conflictResolve` ve kaybedeni yedeğe taşıyan `conflictLoser delete` olarak gider;
    /// varsayılan, eski kayıtlar ve bilinmeyen değer ikisini de saklar. Tek yönlü çiftte kural yoktur.
    @Test func conflictPoliciesReachBisync() throws {
        var pair = SyncPair(localPath: "/Users/x/Site", remote: "srv", remotePath: "site", mode: .twoWay)
        func parameters(_ pair: SyncPair) -> [String: JSONValue] {
            SyncRun.make(pair, backups: URL(fileURLWithPath: "/S"), links: URL(fileURLWithPath: "/R/l"), workdir: URL(fileURLWithPath: "/R/b"))
                .call(dryRun: false, exclusions: []).parameters
        }
        #expect(parameters(pair)["conflictResolve"] == "none" && parameters(pair)["conflictLoser"] == "num")
        for (policy, resolve) in [(ConflictPolicy.newer, "newer"), (.mac, "path1"), (.server, "path2")] {
            pair.conflictPolicy = policy
            #expect(parameters(pair)["conflictResolve"] == .string(resolve) && parameters(pair)["conflictLoser"] == "delete")
            #expect(parameters(pair)["backupDir1"] != nil && parameters(pair)["backupDir2"] != nil, "kaybeden yedeğe taşınır")
        }
        pair.mode = .upload
        #expect(SyncRun.make(pair, backups: URL(fileURLWithPath: "/S"), links: URL(fileURLWithPath: "/R/l"),
                             workdir: URL(fileURLWithPath: "/R/b")).conflictPolicy == nil)
        let later = try JSONDecoder().decode(SyncPair.self, from: Data(#"{"id":"\#(UUID().uuidString)","localPath":"/a","remote":"srv","conflictPolicy":"later"}"#.utf8))
        let old = try JSONDecoder().decode(SyncPair.self, from: Data(#"{"id":"\#(UUID().uuidString)","localPath":"/a","remote":"srv"}"#.utf8))
        #expect(later.conflictPolicy == .keepBoth && old.conflictPolicy == .keepBoth)
        pair.conflictPolicy = .server
        #expect(try JSONDecoder().decode(SyncPair.self, from: JSONEncoder().encode(pair)).conflictPolicy == .server)
    }

    /// Madde 103: izlemede bağ döngüsü başlamadan bulunur (rclone onu fark etmez, ölçüldü); kardeş klasöre ve dosyaya giden
    /// bağlar, dışlanan adlar ve kırık bağlar döngü değildir.
    @Test func symlinkLoopsAreFoundBeforeFollowing() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("loop-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("a/b"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("c"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("a/b/x.txt"))
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("a/to-c").path, withDestinationPath: "../c")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("c/x").path, withDestinationPath: "../a/b/x.txt")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("broken").path, withDestinationPath: "nowhere")
        #expect(SymlinkMode.loop(under: root.path) == nil)
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("a/b/up").path, withDestinationPath: "../..")
        #expect(SymlinkMode.loop(under: root.path) == "a/b/up")
        #expect(SymlinkMode.loop(under: root.path, excluding: ["up"]) == nil)
        try fm.removeItem(at: root.appendingPathComponent("a/b/up"))
        // Kökün dışındaki bir klasör üzerinden geri dönen döngü de (a → c → kök → a).
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("c/back").path, withDestinationPath: "..")
        #expect(["c/back", "a/to-c/back"].contains(SymlinkMode.loop(under: root.path) ?? ""))
        #expect(SymlinkMode.loop(under: root.appendingPathComponent("a").path)?.hasPrefix("to-c/back/") == true)
        #expect(SymlinkMode.loop(under: root.appendingPathComponent("missing").path) == nil)
    }

    /// Eski ya da eksik kayıtlar varsayılanlarla okunur; bilinmeyen yön iki yönlü sayılır ve yeniden karşılaştırılmadan
    /// çalışmaz; bozuk dosya kenara alınır.
    @Test func pairsDecodeBackwardCompatibly() throws {
        let workspace = try Workspace()
        let store = SyncPairStore(url: workspace.url("sync-pairs.json"))
        try workspace.write("sync-pairs.json", Data("""
        {"version": 1, "pairs": [
          {"id": "11111111-1111-1111-1111-111111111111", "localPath": "/Users/x/A", "remote": "srv", "mode": "upload", "confirmed": true,
           "futureKey": 3},
          {"id": "22222222-2222-2222-2222-222222222222", "localPath": "/Users/x/B", "remote": "srv", "remotePath": "b/", "mode": "mirror",
           "hasBaseline": true, "confirmed": true, "maxDeletePercent": 500, "intervalMinutes": -5}
        ]}
        """.utf8))
        let pairs = store.load()
        #expect(pairs.count == 2)
        #expect(pairs[0].mode == .upload && pairs[0].remotePath == "" && pairs[0].isReady && pairs[0].maxDeletePercent == 50)
        #expect(pairs[1].mode == .twoWay && !pairs[1].hasBaseline && !pairs[1].confirmed && !pairs[1].isReady)
        #expect(pairs[1].maxDeletePercent == 100 && pairs[1].intervalMinutes == nil && pairs[1].remotePath == "b")
        try store.save(pairs)
        #expect(store.load() == pairs)
        // Aralık: yalnızca hazır çiftler, son çalışmadan bu kadar sonra.
        var due = pairs[0]
        due.intervalMinutes = 15
        due.lastRun = Date(timeIntervalSinceNow: -16 * 60)
        #expect(due.isDue())
        due.lastRun = Date(timeIntervalSinceNow: -60)
        #expect(!due.isDue())
        try workspace.write("sync-pairs.json", Data("{bozuk".utf8))
        #expect(store.load().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: workspace.root.path).contains { $0.hasPrefix("sync-pairs.json.corrupt-") })
        // Kayıttaki özet ve çalışma geriye dönük uyumlu (eski kayıtlarda yok).
        let record = try JSONDecoder().decode(TransferRecord.self, from: Data(#"{"id": {"engine": "rclone", "native": "x"}, "rclone": {"srcFs": "a:", "dstFs": "/tmp", "isDirectory": true}}"#.utf8))
        #expect(record.syncSummary == nil && record.rclone?.sync == nil)
        let summary = try JSONDecoder().decode(SyncSummary.self, from: Data(#"{"copied": -3, "conflicts": 2}"#.utf8))
        #expect(summary == SyncSummary(copied: 0, backedUp: 0, conflicts: 2))
    }

    /// Madde 478: iCloud yanıtından önceki çiftler (ve bilinmeyen değer) "sor" ile okunur; hatırlanan yanıt kaydedilip okunur.
    @Test func pairsFromBeforeItem478AskAboutICloudOnlyFiles() throws {
        let workspace = try Workspace()
        let store = SyncPairStore(url: workspace.url("sync-pairs.json"))
        let old = UUID(), unknown = UUID()
        try workspace.write("sync-pairs.json", Data(#"{"version": 1, "pairs": [{"id": "\#(old.uuidString)", "localPath": "/Users/me/Foto", "remote": "srv", "remotePath": "foto", "mode": "upload", "confirmed": true, "hasBaseline": true, "intervalMinutes": 60, "createdAt": "2026-10-01T10:00:00Z"}, {"id": "\#(unknown.uuidString)", "localPath": "/Users/me/Alt", "remote": "srv", "remotePath": "", "mode": "upload", "iCloudOnly": "always"}]}"#.utf8))
        var pairs = store.load()
        #expect(pairs.map(\.id) == [old, unknown] && pairs.allSatisfy { $0.iCloudOnly == .ask })
        #expect(pairs[0].confirmed && pairs[0].intervalMinutes == 60 && pairs[0].isReady)
        pairs[0].iCloudOnly = .leaveOut
        try store.save(pairs)
        #expect(store.load() == pairs && store.load().first?.iCloudOnly == .leaveOut)
    }

    /// Madde 99: madde 99'dan önce yazılmış çift diski bilinmeden ve seçenek kapalı okunur; diskin birimi ve seçenek
    /// saklanır; disk aynı UUID'yle başka bir bağlama noktasında ("USB 1") takılıysa yerel yol oraya taşınır, aynı adlı
    /// başka bir disk o değildir.
    @Test func pairsFromBeforeItem99DecodeWithoutADiskAndFollowTheirDiskByUUID() throws {
        let workspace = try Workspace()
        let store = SyncPairStore(url: workspace.url("sync-pairs.json"))
        let id = UUID()
        try workspace.write("sync-pairs.json", Data(#"{"version": 1, "pairs": [{"id": "\#(id.uuidString)", "localPath": "/Volumes/USB/Site", "remote": "srv", "remotePath": "www", "mode": "download", "confirmed": true, "createdAt": "2026-10-01T10:00:00Z"}]}"#.utf8))
        var pair = try #require(store.load().first)
        #expect(pair.id == id && pair.confirmed && pair.isReady && pair.volume == nil && pair.recordedVolume == nil && !pair.runWhenDiskConnected)
        pair.volume = DiskVolume(mountPath: "/Volumes/USB", name: "USB", uuid: "UUID-1")
        pair.runWhenDiskConnected = true
        try store.save([pair])
        #expect(store.load() == [pair])
        #expect(pair.recordedVolume?.uuid == "UUID-1")

        let root = MountEntry(path: "/", source: "/dev/disk3s1s1", type: "apfs", owner: 0)
        let other = MountEntry(path: "/Volumes/USB", source: "/dev/disk6s1", type: "apfs", owner: 501)
        let moved = MountEntry(path: "/Volumes/USB 1", source: "/dev/disk7s1", type: "apfs", owner: 501)
        let probe = StaticDiskProbe(entries: [root, other, moved],
                                    identities: ["/": ("STARTUP", "Macintosh HD"), "/Volumes/USB": ("UUID-2", "USB"), "/Volumes/USB 1": ("uuid-1", "USB")])
        #expect(DiskVolumes.mount(ofVolume: "UUID-1", preferring: "/Volumes/USB", mounts: probe.entries, probe: probe) == moved)
        #expect(DiskVolumes.mount(ofVolume: "UUID-2", preferring: "/Volumes/USB", mounts: probe.entries, probe: probe) == other)
        #expect(DiskVolumes.mount(ofVolume: "UUID-3", preferring: nil, mounts: probe.entries, probe: probe) == nil)
        #expect(DiskVolumes.mount(ofVolume: "STARTUP", preferring: "/", mounts: probe.entries, probe: probe) == nil, "the startup disk never waits")

        let found = DiskVolume(mountPath: "/Volumes/USB 1", name: "USB", uuid: "UUID-1")
        let movedOnce = pair.adopt(found)
        #expect(movedOnce && pair.localPath == "/Volumes/USB 1/Site" && pair.volume?.mountPath == "/Volumes/USB 1")
        let movedAgain = pair.adopt(found)
        #expect(!movedAgain && pair.localPath == "/Volumes/USB 1/Site")
        // Yolu değiştirilen çiftin eski diski bu klasörün diski değildir.
        pair.localPath = "/Users/me/Site"
        #expect(pair.recordedVolume == nil)
    }

    /// Yeni ve değişen dosyalar bulunur (sunucudan gelenler karantinaya alınır); değişmeyenler ve bağlar alınmaz.
    @Test func snapshotsFindNewAndChangedFiles() throws {
        let workspace = try Workspace()
        try workspace.write("kendi.txt", Data("benim".utf8))
        try workspace.write("alt/eski.txt", Data("1".utf8))
        let before = LocalFolderSnapshot.take(workspace.root)
        try workspace.write("gelen.txt", Data("sunucu".utf8))
        try workspace.write("alt/eski.txt", Data("22".utf8))
        try FileManager.default.createSymbolicLink(at: workspace.url("bag"), withDestinationURL: workspace.url("kendi.txt"))
        let changed = before.changedFiles(in: LocalFolderSnapshot.take(workspace.root)).map(\.lastPathComponent)
        #expect(changed == ["alt/eski.txt", "gelen.txt"].map { URL(fileURLWithPath: $0).lastPathComponent })
    }

    /// Madde 410: öldürülen düz yüklemenin hedef klasöründe yalnızca kendi adının tam yarım dosyaları sayılır; işaret ve
    /// bulunan adlar kayıtta saklanır, eski kayıtlar (alanlar yok) okunur.
    @Test func z410uOnlyTheUploadsOwnPartialNamesAreReported() throws {
        func entry(_ name: String, directory: Bool = false) -> RemoteEntry {
            RemoteEntry(path: "up/" + name, name: name, size: directory ? nil : 1, modified: nil, isDirectory: directory)
        }
        let entries = ["big.bin", "big.bin.0badf00d.partial", "big.bin.deadbeef.partial", "big.bin.0BADF00D.partial", "big.bin.0badf00.partial",
                       "other.bin.0badf00d.partial", "big.bin.0badf00d.partial.txt", "big.bin.partial", "xbig.bin.0badf00d.partial"].map { entry($0) }
            + [entry("big.bin.1a2b3c4d.partial", directory: true)]
        #expect(RclonePartials.uploadLeftovers(of: "big.bin", in: entries) == ["big.bin.0badf00d.partial", "big.bin.deadbeef.partial"])
        #expect(RclonePartials.uploadLeftovers(of: "", in: entries).isEmpty)
        var spec = RcloneSpec(srcFs: "/tmp", srcRemote: "big.bin", dstFs: "sunucu:up", dstRemote: "big.bin", isDirectory: false)
        let old = try JSONDecoder().decode(RcloneSpec.self, from: JSONEncoder().encode(spec))
        #expect(old.killed == nil && old.serverPartials == nil)
        spec.killed = true
        spec.serverPartials = ["big.bin.0badf00d.partial"]
        #expect(try JSONDecoder().decode(RcloneSpec.self, from: JSONEncoder().encode(spec)) == spec)
    }

    /// Madde 410: öldürülen klasör yüklemesinin özyinelemeli listesinde yalnızca gönderilen bir dosyanın kendi klasöründeki
    /// tam yarım dosyaları sayılır (yollar yüklenen klasöre göre).
    @Test func z606FolderUploadLeftoversMatchOnlyFilesTheUploadSent() {
        func entry(_ path: String, directory: Bool = false) -> RemoteEntry {
            RemoteEntry(path: "up/src/" + path, name: RemotePath.lastComponent(path), size: directory ? nil : 1, modified: nil,
                        isDirectory: directory)
        }
        let sent: Set<String> = ["a.bin", "sub/b.bin", "sub/deep/c.bin"]
        let entries = ["a.bin", "a.bin.d63d7220.partial", "sub/b.bin.7fc39b29.partial", "sub/deep/c.bin.fbcfcff2.partial",
                       "sub/a.bin.d63d7220.partial", "b.bin.7fc39b29.partial", "a.bin.D63D7220.partial", "a.bin.d63d722.partial",
                       "other.bin.d63d7220.partial", "sub/b.bin.7fc39b29.partial.txt"].map { entry($0) }
            + [entry("sub/deep/c.bin.1a2b3c4d.partial", directory: true),
               RemoteEntry(path: "up/a.bin.d63d7220.partial", name: "a.bin.d63d7220.partial", size: 1, modified: nil, isDirectory: false)]
        #expect(RclonePartials.folderUploadLeftovers(sent: sent, root: "/up/src/", in: entries)
            == ["a.bin.d63d7220.partial", "sub/b.bin.7fc39b29.partial", "sub/deep/c.bin.fbcfcff2.partial"])
        #expect(RclonePartials.folderUploadLeftovers(sent: [], root: "up/src", in: entries).isEmpty)
        #expect(RclonePartials.basePath(of: "sub/b.bin.7fc39b29.partial") == "sub/b.bin" && RclonePartials.basePath(of: "sub/b.bin") == nil)
    }

    /// Madde 370: yalnızca rclone'un tam yarım dosya biçimi (`<ad>.<8 küçük onaltılık>.partial`) ve yalnızca `<ad>` yanında
    /// duruyorsa ya da kesilmiş bir çalışma sırasında oluştuysa artıktır; köke bağlı, kaçışlı bir kuralla dışlanır.
    @Test func onlyRclonesExactPartialNamesFromAnInterruptedRunOrBesideTheirFileAreLeftovers() throws {
        #expect(RclonePartials.baseName(of: "a.txt.1a2b3c4d.partial") == "a.txt")
        #expect(RclonePartials.baseName(of: "x.00000000.partial") == "x")
        for name in ["report.partial", "a.txt.partial", "a.txt.1A2B3C4G.partial", "a.txt.1A2B3C4D.partial", "a.txt.1a2b3c4.partial",
                     "a.txt.1a2b3c4d5.partial", "a.txt-1a2b3c4d.partial", ".1a2b3c4d.partial", "a.txt.1a2b3c4d.partial2", "a.txt.1a2b3c4d.PARTIAL"] {
            #expect(RclonePartials.baseName(of: name) == nil, "\(name)")
        }
        let start = Date(timeIntervalSince1970: 1_792_950_000)
        let run = DateInterval(start: start, duration: 60)
        let before = start - 3_600
        let during = start + 30
        let files: [String: Date] = [
            "big.bin.1a2b3c4d.partial": during,          // kesilmiş çalışmada oluştu, yanında dosyası yok: artık
            "alt/a.txt": before, "alt/a.txt.0badf00d.partial": before,  // yanında dosyası var: artık
            "a.txt.0badf00d.partial": before,            // dosyası başka klasörde: kullanıcının
            "old.bin.deadbeef.partial": before,          // biçime uyar ama çalışmadan önce oluştu: kullanıcının
            "notes.partial": during, "a.txt.partial": during, "a.txt.1A2B3C4G.partial": during,
        ]
        let scan = RclonePartials.leftovers(files: files, interruptedRuns: [run, DateInterval(start: start - 86_400, duration: 60)])
        #expect(scan.paths == ["alt/a.txt.0badf00d.partial", "big.bin.1a2b3c4d.partial"])
        #expect(scan.matchedRuns == [run], "a run that left nothing behind is forgotten")
        #expect(RclonePartials.leftovers(files: files, interruptedRuns: []).paths == ["alt/a.txt.0badf00d.partial"])

        // Kesilen aynı çalışma birleşir; sınırın ötesindekiler unutulur; eski kayıtlarda alan yok.
        var pair = SyncPair(localPath: "/x", remote: "srv", remotePath: "", mode: .twoWay)
        pair.noteInterruptedRun(run)
        pair.noteInterruptedRun(DateInterval(start: start, duration: 120))
        #expect(pair.interruptedRuns == [DateInterval(start: start, duration: 120)])
        for index in 1...RclonePartials.maxInterruptedRuns { pair.noteInterruptedRun(DateInterval(start: start + Double(index) * 1_000, duration: 1)) }
        #expect(pair.interruptedRuns.count == RclonePartials.maxInterruptedRuns && pair.interruptedRuns.first?.start == start + 1_000)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(SyncPair.self, from: encoder.encode(pair)).interruptedRuns == pair.interruptedRuns)
        let legacy = Data(#"{"id":"\#(UUID().uuidString)","localPath":"/x","remote":"srv"}"#.utf8)
        #expect(try decoder.decode(SyncPair.self, from: legacy).interruptedRuns.isEmpty)

        // Kural yalnızca o dosyayı dışlar (glob karakterleri kaçışlı, köke bağlı).
        #expect(RclonePartials.excludeRule("alt/a[1]{x,y}*?\\.txt.1a2b3c4d.partial") == #"/alt/a\[1\]\{x,y\}\*\?\\.txt.1a2b3c4d.partial"#)
        var sync = SyncRun.make(pair, backups: URL(fileURLWithPath: "/S"), links: URL(fileURLWithPath: "/L"), workdir: URL(fileURLWithPath: "/W"))
        sync.leftoverPartials = ["big.bin.1a2b3c4d.partial"]
        #expect(sync.call(dryRun: true, exclusions: [])
            .parameters["_filter"] == ["ExcludeRule": ["/.descarcator-sync-backups/**", "/big.bin.1a2b3c4d.partial"]])

        // Gerçek klasör: oluşturma zamanıyla.
        let workspace = try Workspace()
        try workspace.write("big.bin.1a2b3c4d.partial", Data("yarım".utf8))
        try workspace.write("notes.partial", Data("benim".utf8))
        try workspace.write("old.bin.deadbeef.partial", Data("benim".utf8))
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -3_600)], ofItemAtPath: workspace.url("old.bin.deadbeef.partial").path)
        let now = DateInterval(start: Date(timeIntervalSinceNow: -60), end: Date(timeIntervalSinceNow: 60))
        let found = RclonePartials.scan(workspace.root, interruptedRuns: [now])
        #expect(found.paths == ["big.bin.1a2b3c4d.partial"] && found.complete)
        #expect(!RclonePartials.scan(workspace.url("yok"), interruptedRuns: [now]).complete, "a missing folder never forgets a run")
    }

    /// Madde 410: rclone'u öldürülmüş çiftin sunucudan gelen yönleri yalnızca rclone'un yarım dosya desenini dışlar; Mac'ten
    /// sunucuya giden çalışma dışlamaz. Öldürülen iki yönlü çalışma karşılaştırma bekler; eski kayıtlar bayraksız açılır.
    @Test func z410KilledRunsLeaveRclonePartialsOutOfServerToMacDirections() throws {
        #expect(RclonePartials.patternRule == "*.[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f].partial")
        let folders = (URL(fileURLWithPath: "/S"), URL(fileURLWithPath: "/L"), URL(fileURLWithPath: "/W"))
        for mode in SyncMode.allCases {
            var pair = SyncPair(localPath: "/x", remote: "srv", remotePath: "p", mode: mode, hasBaseline: true, confirmed: true)
            let plain = SyncRun.make(pair, backups: folders.0, links: folders.1, workdir: folders.2)
            #expect(plain.excludesServerPartials == nil && plain.killed == nil && !plain.mustCompareBeforeResuming)
            #expect(plain.call(dryRun: true, exclusions: []).parameters["_filter"] == ["ExcludeRule": ["/.descarcator-sync-backups/**"]])
            pair.excludesServerPartials = true
            var run = SyncRun.make(pair, backups: folders.0, links: folders.1, workdir: folders.2)
            let rules: JSONValue = mode == .upload ? ["/.descarcator-sync-backups/**"]
                : ["/.descarcator-sync-backups/**", .string(RclonePartials.patternRule)]
            #expect(run.call(dryRun: false, exclusions: []).parameters["_filter"] == ["ExcludeRule": rules], "\(mode)")
            run.killed = true
            #expect(run.mustCompareBeforeResuming == (mode == .twoWay), "\(mode)")
        }
        let legacy = Data(#"{"id":"\#(UUID().uuidString)","localPath":"/x","remote":"srv"}"#.utf8)
        #expect(try JSONDecoder().decode(SyncPair.self, from: legacy).excludesServerPartials == false)
        #expect(FolderSync.failure(error: "prior lock file found: /w/x.lck", output: "") == .locked)
    }

    /// Madde 512: bisync oturum adı rclone v1.75.2'nin kuralıyla ölçülür (sınama klasörleri ve `alias` bağlantılarıyla
    /// ölçüldü) ve 255 baytı aşan adın kilit ya da liste dosyası hatası "kilit bulundu" ya da "taban çizgisi gerekir" değil,
    /// "yollar çok uzun" sayılır.
    @Test func z512SessionNamesFollowRclonesRuleAndTheirOverflowIsNamed() {
        // Ölçülen adlar: "private_tmp_z512c_l", "_local__private_tmp_z512c_l", "z512mem_bucket_sub"; `--local-no-clone`
        // ile "local__private_tmp_z512d_l" ve karşılaştırmanın aradığı eski "local{Qmlrs}__private_tmp_z512d_l".
        func part(_ current: String, _ legacy: String? = nil) -> (current: Int, legacy: Int) {
            (current.utf8.count, (legacy ?? current).utf8.count)
        }
        func same(_ a: (current: Int, legacy: Int), _ b: (current: Int, legacy: Int)) -> Bool { a.current == b.current && a.legacy == b.legacy }
        #expect(same(FolderSync.sessionPartLength(name: "local", root: "/private/tmp/z512c/l"), part("private_tmp_z512c_l")))
        #expect(same(FolderSync.sessionPartLength(name: ":local{fbZPM}", root: "/private/tmp/z512c/l"),
                     part("_local__private_tmp_z512c_l", "_local{fbZPM}__private_tmp_z512c_l")))
        #expect(same(FolderSync.sessionPartLength(name: "local{Qmlrs}", root: "/private/tmp/z512d/l"),
                     part("local__private_tmp_z512d_l", "local{Qmlrs}__private_tmp_z512d_l")))
        #expect(same(FolderSync.sessionPartLength(name: "z512mem", root: "bucket/sub"), part("z512mem_bucket_sub")))
        #expect(same(FolderSync.sessionPartLength(name: "local", root: "/a/şç/"), part("a_şç")))
        // Düz adlarla 237 baytlık oturum adı sığar, 238 sığmaz (karşılaştırmanın ".path1.lst-dry-new" dosyası).
        let root = "/" + String(repeating: "d", count: 200)
        #expect(FolderSync.sessionNameLength(path1: root, path2: "nas:" + String(repeating: "u", count: 31)) == 255)
        #expect(FolderSync.sessionNameLength(path1: root, path2: "nas:" + String(repeating: "u", count: 32)) == 256)
        // İki tarafı `local{Qmlrs}` olan uygulamada eski ad bağlar: bugünkü ad 231 baytta sığar, 232'de sığmaz (ölçüldü).
        #expect(FolderSync.sessionFileLength((100, 107), (129, 136)) == 255)
        #expect(FolderSync.sessionFileLength((100, 107), (130, 137)) == 256)

        let e = Self.esc
        let lock = "/W/bisync/a..b.lck"
        #expect(FolderSync.failure(error: "prior lock file found: \(lock) \nTip: this indicates that another bisync run", output: """
            2026/11/07 09:41:56 ERROR : \(lock): error reading lock file: open \(lock): file name too long
            2026/11/07 09:41:56 ERROR : \(lock): \(e)[31mLock file exists, but contents are unreadable. (decode error: invalid argument)\(e)[0m
            """) == .pathTooLong)
        #expect(FolderSync.failure(error: "cannot create lock file: \(lock): open \(lock): file name too long", output: "") == .pathTooLong)
        #expect(FolderSync.failure(error: "bisync aborted", output: """
            2026/11/07 09:46:36 ERROR : *bisync.fileList: error saving ls1 from resync: open /W/bisync/a..b.path1.lst-new: file name too long
            2026/11/07 09:46:36 ERROR : \(e)[31mBisync aborted. Must run --resync to recover.\(e)[0m
            """) == .pathTooLong)
        #expect(FolderSync.failure(error: "stat /W/bisync/a..b.path1.lst-dry: file name too long", output: "") == .pathTooLong)
        #expect(FolderSync.failure(error: "bisync aborted", output: """
            ERROR : Bisync critical error: cannot read prior listing of Path1: open /W/bisync/a..b.path1.lst: file name too long
            """) == .pathTooLong)
        // Eşitlenen bir dosyanın kendi adı çok uzunsa bu durum değildir.
        #expect(FolderSync.failure(error: "Failed to copy: open /x/notes.txt: file name too long", output: "") == nil)
    }

    /// Madde 410: bisync'in kilit dosyası adı (rclone v1.75.2'de ölçülen adlar, 2026-11-07) ve yalnızca çalışma klasörünün
    /// içindeki düzenli `.lck`'nın, şu anki rclone'un değilse kaldırılması. Bağ, klasör ve başka dosyalar kalır.
    @Test func z803BisyncLockNameAndOnlyTheStaleRegularLockIsRemoved() throws {
        #expect(FolderSync.lockFileName(("local{Qmlrs}", "/var/T/z803.7MV8/links/z803abcd"), ("local{Qmlrs}", "/var/T/z803.7MV8/S/srv"))
                == "local__var_T_z803.7MV8_links_z803abcd..local__var_T_z803.7MV8_S_srv.lck")
        #expect(FolderSync.sessionPart(name: "local{Qmlrs}", root: "/var/T/a b?c*d{ef}") == "local__var_T_a_b_c_d{ef}")
        #expect(FolderSync.sessionPart(name: "local", root: "/a/b/") == "a_b")
        #expect(FolderSync.sessionPart(name: "nas", root: "x y") == "nas_x_y")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("z803-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let workdir = root.appendingPathComponent("bisync", isDirectory: true)
        try FileManager.default.createDirectory(at: workdir, withIntermediateDirectories: true)
        let lock = workdir.appendingPathComponent("a..b.lck")
        func z803Lock(pid: Int32) throws {
            try Data(#"{"Session":"\#(workdir.path)/a..b","PID":"\#(pid)","TimeRenewed":"x","TimeExpires":"y"}"#.utf8).write(to: lock)
        }
        #expect(FolderSync.removeStaleLock(lock, workdir: workdir, livePID: 10) == .absent)
        try z803Lock(pid: 10)
        #expect(FolderSync.removeStaleLock(lock, workdir: workdir, livePID: 10) == .kept, "the running rclone's own lock stays")
        #expect(FolderSync.removeStaleLock(lock, workdir: root, livePID: 11) == .kept, "only inside the work folder")
        let other = workdir.appendingPathComponent("a..b.path1.lst")
        try Data("liste".utf8).write(to: other)
        #expect(FolderSync.removeStaleLock(other, workdir: workdir, livePID: 11) == .kept, "only a .lck")
        #expect(FolderSync.removeStaleLock(lock, workdir: workdir, livePID: 11) == .removed)
        #expect(!FileManager.default.fileExists(atPath: lock.path) && FileManager.default.fileExists(atPath: other.path))

        // Bağ ya da klasör olan kilit kalır (bağın gösterdiği dosya da).
        let target = root.appendingPathComponent("hedef.txt")
        try Data("z803".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: lock, withDestinationURL: target)
        #expect(FolderSync.removeStaleLock(lock, workdir: workdir, livePID: nil) == .kept)
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        #expect(FolderSync.removeStaleLock(lock, workdir: workdir, livePID: nil) == .kept)
        #expect(FileManager.default.fileExists(atPath: target.path) && FileManager.default.fileExists(atPath: lock.path))
    }
}
