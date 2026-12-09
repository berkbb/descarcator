// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Saklama kuralı (madde 100): yalnızca uygulamanın kendi tarihli adları seçilir; en yeni öğe hep kalır.
@Suite struct RetentionTests {
    let utc = Retention.calendar(timeZone: TimeZone(identifier: "UTC")!)

    func stamp(_ text: String) -> String {
        let formatter = ISO8601DateFormatter()
        return FolderSync.stamp(formatter.date(from: text + "Z")!, timeZone: TimeZone(identifier: "UTC")!)
    }

    @Test func keepLastSelectsOnlyExactSyncBackupNames() {
        let valid = ["2026-10-31T10:00:00", "2026-10-30T10:00:00", "2026-10-29T10:00:00", "2026-10-28T10:00:00"].map(stamp)
        // Biçime tam uymayanlar: ek, eksik milisaniye, olmayan gün, "T", gizli dosya, kullanıcının klasörü.
        let foreign = [valid[3] + " kopya", "2026-10-26 17.33.00", "2026-02-30 10.00.00.000", "2026-10-26T17.33.00.123",
                       ".DS_Store", "Eski yedekler", "2026-10-26 25.00.00.000"]
        let names = foreign + valid.reversed()
        #expect(Retention.removals(names, format: .syncBackup, rule: RetentionRule(keepLast: 2), calendar: utc) == [valid[3], valid[2]])
        #expect(Retention.removals(names, format: .syncBackup, rule: .off, calendar: utc).isEmpty, "kural kapalı: hiçbir şey")
        #expect(Retention.removals(foreign, format: .syncBackup, rule: RetentionRule(keepLast: 1), calendar: utc).isEmpty)
        // Kurallar hiçbir zaman en yeniyi kaldırmaz; aynı ad iki kez verilse de bir kez seçilir.
        for rule in [RetentionRule(keepLast: 1), RetentionRule(keepDaily: 1), RetentionRule(keepWeekly: 1), RetentionRule(keepMonthly: 1)] {
            #expect(!Retention.removals(names + names, format: .syncBackup, rule: rule, calendar: utc).contains(valid[0]))
        }
        #expect(Retention.removals(names + [valid[3]], format: .syncBackup, rule: RetentionRule(keepLast: 3), calendar: utc) == [valid[3]])
    }

    /// Madde 529: yaz saati sonunda tekrarlanan saatte (New York, 1 Kasım 2026 01:00-02:00) biten çalışmanın yedeği (01.10) ilk
    /// geçişteki yedekten (01.50) eski sıralanır; korunan ad hiçbir kuralda seçilmez, ad biçimi ve diğer seçimler değişmez.
    @Test func protectedStampsAreNeverRemovedInTheRepeatedHourOfDaylightSavingEnd() {
        let newYork = Retention.calendar(timeZone: TimeZone(identifier: "America/New_York")!)
        let old = "2026-10-31 12.00.00.000"
        let firstPass = "2026-11-01 01.50.00.000"
        let finishing = "2026-11-01 01.10.00.000"
        let names = [old, firstPass, finishing]
        #expect(Retention.removals(names, format: .syncBackup, rule: RetentionRule(keepLast: 1), calendar: newYork) == [old, finishing])
        #expect(Retention.removals(names, format: .syncBackup, rule: RetentionRule(keepLast: 1), calendar: newYork, protecting: [finishing]) == [old])
        #expect(Retention.removals(names, format: .syncBackup, rule: RetentionRule(keepLast: 1), calendar: newYork,
                                   protecting: [finishing, old]).isEmpty)
        // Olmayan ya da biçime uymayan korunan adlar bir şeyi değiştirmez; kural kapalıyken hiçbir şey seçilmez.
        #expect(Retention.removals(names, format: .syncBackup, rule: RetentionRule(keepLast: 1), calendar: newYork,
                                   protecting: ["2026-11-02 01.00.00.000", "x"]) == [old, finishing])
        #expect(Retention.removals(names, format: .syncBackup, rule: .off, calendar: newYork, protecting: [finishing]).isEmpty)
    }

    @Test func onePerDayWeekAndMonthKeepTheNewestOfEachPeriod() {
        // 2026-10-31 cumartesi: 29–31 Ekim ISO haftası 44, 20 Ekim 43, 5 Ekim 41.
        let times = ["2026-10-31T10:00:00", "2026-10-31T09:00:00", "2026-10-30T23:00:00", "2026-10-30T08:00:00",
                     "2026-10-29T12:00:00", "2026-10-20T12:00:00", "2026-10-05T12:00:00", "2026-09-15T12:00:00",
                     "2026-09-01T12:00:00", "2026-08-01T12:00:00"]
        let names = times.map(stamp)
        func kept(_ rule: RetentionRule) -> [String] {
            let removed = Set(Retention.removals(names, format: .syncBackup, rule: rule, calendar: utc))
            return times.enumerated().filter { !removed.contains(names[$0.offset]) }.map(\.element)
        }
        #expect(kept(RetentionRule(keepDaily: 2)) == ["2026-10-31T10:00:00", "2026-10-30T23:00:00"])
        #expect(kept(RetentionRule(keepWeekly: 2)) == ["2026-10-31T10:00:00", "2026-10-20T12:00:00"])
        #expect(kept(RetentionRule(keepMonthly: 3)) == ["2026-10-31T10:00:00", "2026-09-15T12:00:00", "2026-08-01T12:00:00"])
        #expect(kept(RetentionRule(keepLast: 2, keepDaily: 3, keepMonthly: 2))
                == ["2026-10-31T10:00:00", "2026-10-31T09:00:00", "2026-10-30T23:00:00", "2026-10-29T12:00:00", "2026-09-15T12:00:00"])
        // Günler kuralın takvimine göre: İstanbul'da (UTC+3) 30 Ekim 23:00 UTC, 31 Ekim'dir.
        let istanbul = Retention.calendar(timeZone: TimeZone(identifier: "Europe/Istanbul")!)
        let local = times.prefix(3).map { FolderSync.stamp(ISO8601DateFormatter().date(from: $0 + "Z")!, timeZone: istanbul.timeZone) }
        #expect(Retention.removals(local, format: .syncBackup, rule: RetentionRule(keepDaily: 1), calendar: istanbul) == [local[1], local[2]])
    }

    @Test func versionsMatchOnlyTheirOwnFileAndEqualTimesAreOrderedByName() {
        let names = ["rapor-v2026-10-25-121000-000.pdf", "rapor-v2026-10-24-090000-000.pdf", "rapor-v2026-10-23-090000-000.pdf",
                     "rapor 2-v2026-10-20-090000-000.pdf", "rapor-v2026-10-25-250000-000.pdf", "rapor-v2026-10-22-090000-000.pdf.part",
                     "rapor.pdf", "notlar-v2026-10-01-090000-000.txt"]
        #expect(Retention.removals(names, format: .version(of: "rapor.pdf"), rule: RetentionRule(keepLast: 1), calendar: utc)
                == ["rapor-v2026-10-24-090000-000.pdf", "rapor-v2026-10-23-090000-000.pdf"])
        #expect(Retention.removals(names, format: .version(of: "rapor 2.pdf"), rule: RetentionRule(keepLast: 1), calendar: utc).isEmpty)
        // Aynı an, iki uzantı bölünmesi (rclone ikisini de yazabilir): sonuç ada göre her zaman aynı.
        let tied = ["arsiv-v2026-10-25-121000-000.tar.gz", "arsiv.tar-v2026-10-25-121000-000.gz"]
        for rule in [RetentionRule(keepLast: 1), RetentionRule(keepDaily: 1)] {
            #expect(Retention.removals(tied, format: .version(of: "arsiv.tar.gz"), rule: rule, calendar: utc) == [tied[0]])
            #expect(Retention.removals(tied.reversed(), format: .version(of: "arsiv.tar.gz"), rule: rule, calendar: utc) == [tied[0]])
        }
        #expect(Retention.removals(tied, format: .version(of: "arsiv.tar.gz"), rule: RetentionRule(keepLast: 2), calendar: utc).isEmpty)
    }

    /// Dosyaları bu Mac'te duran bağlantılar: local, alias ve yerel bir yolu ya da böyle bir bağlantıyı saranlar; belirsiz
    /// her durum "bu Mac'te" sayılır (sunucuda hiçbir şey kaldırılmaz).
    @Test func connectionsWhoseFilesAreOnThisMacAreRecognised() {
        let sections: [String: [String: String]] = [
            "disk": ["type": "local"], "yerel": ["type": "alias", "remote": "/Users/x/Sunucu"],
            "bulut": ["type": "s3"], "ftp": ["type": "ftp"], "bellek": ["type": "memory"],
            "sifreli": ["type": "crypt", "remote": "yerel:alt"], "sifreliYol": ["type": "crypt", "remote": "~/Kasa"],
            "sifreliGoreli": ["type": "crypt", "remote": "Kasa"], "sifreliBulut": ["type": "crypt", "remote": "bulut:kova/kasa"],
            "kat": ["type": "hasher", "remote": "sifreli:"], "birlik": ["type": "union", "upstreams": "bulut:a /Users/x/b:ro"],
            "birlikBulut": ["type": "union", "upstreams": "bulut:a ftp:b:ro"], "karma": ["type": "combine", "upstreams": "dir=bulut:a yerel=yerel:"],
            "karmaBulut": ["type": "combine", "upstreams": "a=bulut:a b=ftp:"], "yerinde": ["type": "crypt", "remote": ":local:/tmp"],
            "dongu": ["type": "crypt", "remote": "dongu:"], "eksik": ["type": "crypt", "remote": "yok:"], "turSuz": [:],
            "parametreli": ["type": "crypt", "remote": "bulut,region=x:kova"],
        ]
        let onThisMac = ["disk", "yerel", "sifreli", "sifreliYol", "sifreliGoreli", "kat", "birlik", "karma", "yerinde", "dongu", "eksik",
                         "turSuz", "hicYok"]
        let elsewhere = ["bulut", "ftp", "bellek", "sifreliBulut", "birlikBulut", "karmaBulut", "parametreli"]
        for name in onThisMac { #expect(RemoteLocality.isOnThisMac(name, sections: sections), "\(name)") }
        for name in elsewhere { #expect(!RemoteLocality.isOnThisMac(name, sections: sections), "\(name)") }
        let dump: JSONValue = ["yerel": ["type": "alias", "remote": "/x", "pass": "gizli"]]
        #expect(RemoteLocality.sections(from: dump) == ["yerel": ["type": "alias", "remote": "/x"]], "yalnızca gereken değerler")
    }

    @Test func rulesDecodeMissingOrInvalidValuesAsOff() throws {
        let decoded = try JSONDecoder().decode(RetentionRule.self, from: Data(#"{"keepLast": 5, "keepDaily": -3, "keepWeekly": "x"}"#.utf8))
        #expect(decoded == RetentionRule(keepLast: 5) && RetentionRule(keepMonthly: 5_000).keepMonthly == RetentionRule.range.upperBound)
        #expect(!RetentionRule.off.isActive && RetentionRule(keepWeekly: 1).isActive)
    }

    /// Madde 230: bir sürüm ağacında her dosyanın sürümleri kendi klasöründe ve kendi adıyla ayrı sayılır. Madde 231: daha
    /// az tutan (ya da kapalıdan açılan) kural düşürülmüş sayılır.
    @Test func versionTreesAreThinnedPerFileAndLoweredRulesAreDetected() {
        let days = ["2026-10-01-090000-000", "2026-10-02-090000-000", "2026-10-03-090000-000"]
        let index = days.map { "index-v\($0).html" }
        let nested = days.map { "css/index-v\($0).html" }
        let other = days.prefix(2).map { "css/app-v\($0).css" }
        let foreign = ["notes.txt", "css/index-v2026-02-30-090000-000.html", "../index-v2026-09-01-090000-000.html", "css//app-v2026-09-01-090000-000.css"]
        let removed = Retention.versionRemovals(index + nested + other + foreign, rule: RetentionRule(keepLast: 1), calendar: utc)
        #expect(removed == [other[0], nested[0], nested[1], index[0], index[1]].sorted(), "\(removed)")
        #expect(Retention.versionRemovals(index + nested, rule: .off, calendar: utc).isEmpty)
        #expect(Retention.versionedFile(of: "index-v2026-10-01-090000-000.html") == "index.html")
        #expect(Retention.versionedFile(of: "index-v2026-13-01-090000-000.html") == nil)

        let rule = RetentionRule(keepLast: 3, keepDaily: 7)
        #expect(RetentionRule.off.keepsAtLeast(rule) && !rule.keepsAtLeast(.off), "kapalı kural her şeyi tutar")
        #expect(RetentionRule(keepLast: 3, keepDaily: 8).keepsAtLeast(rule) && rule.keepsAtLeast(rule))
        #expect(!RetentionRule(keepLast: 2, keepDaily: 30).keepsAtLeast(rule) && !RetentionRule(keepLast: 3).keepsAtLeast(rule))
    }

    /// Madde 232: dosyaları bu Mac'te duran bağlantıda saklama klasörü ve içindeki öğeler gerçek yollarıyla denetlenir:
    /// bağlantı (symlink) olan saklama klasörü, bağlantı olan öğe ve klasörün dışına çıkan yol reddedilir.
    @Test func localRetentionFoldersRefuseLinksAndPathsOutside() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("r4ret-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let versions = root.appendingPathComponent("docs/.descarcator-versions/site/css", isDirectory: true)
        try FileManager.default.createDirectory(at: versions, withIntermediateDirectories: true)
        let personal = root.appendingPathComponent("Belgeler", isDirectory: true)
        try FileManager.default.createDirectory(at: personal, withIntermediateDirectories: true)
        let version = "app-v2026-10-01-090000-000.css"
        for folder in [versions, personal] { try Data("x".utf8).write(to: folder.appendingPathComponent(version)) }
        try FileManager.default.createSymbolicLink(at: versions.appendingPathComponent("bag"), withDestinationURL: personal)
        try FileManager.default.createSymbolicLink(at: versions.appendingPathComponent("bag-" + version),
                                                   withDestinationURL: personal.appendingPathComponent(version))
        let linked = root.appendingPathComponent("baska", isDirectory: true)
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linked.appendingPathComponent(".descarcator-versions"), withDestinationURL: personal)

        let folder = try #require(LocalRetentionFolder(root: root.path, base: "docs", inside: [".descarcator-versions", "site"]))
        #expect(folder.regularFiles() == ["css/" + version], "bağlantılar izlenmez ve sayılmaz")
        #expect(folder.item("css/" + version, isDirectory: false)?.lastPathComponent == version)
        #expect(folder.item("css/bag/" + version, isDirectory: false) == nil, "klasörün dışına çıkan yol")
        #expect(folder.item("css/bag-" + version, isDirectory: false) == nil, "bağlantı olan öğe")
        #expect(folder.item("../" + version, isDirectory: false) == nil && folder.item("css", isDirectory: false) == nil)
        #expect(LocalRetentionFolder(root: root.path, base: "baska", inside: [".descarcator-versions"]) == nil, "bağlantı olan saklama klasörü")
        #expect(LocalRetentionFolder(root: root.path, base: "docs", inside: [".."]) == nil)
    }
}
