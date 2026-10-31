// SPDX-License-Identifier: GPL-3.0-or-later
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
}
