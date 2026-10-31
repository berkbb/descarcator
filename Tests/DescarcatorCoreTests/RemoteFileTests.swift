// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Önceki sürümlerin adları ve yerleri, rclone `_config` değerleri, uzak adlar (motor gerekmez).
@Suite struct RemoteVersionTests {
    @Test func backupsUseRclonesVersionNamesInTheItemsFolder() throws {
        let remote = RemoteConnection(name: "babadogan2", type: "ftp")
        let date = try #require(ISO8601DateFormatter().date(from: "2026-10-25T09:10:07Z")).addingTimeInterval(0.042)
        #expect(RemoteBackup.suffix(for: date) == "-v2026-10-25-091007-042")
        let file = RemoteBackup.item(named: "index.php", isDirectory: false, in: "public_html", on: remote, at: date)
        #expect(file.directory == "babadogan2:public_html/.descarcator-versions")
        #expect(file.config == ["BackupDir": "babadogan2:public_html/.descarcator-versions", "Suffix": "-v2026-10-25-091007-042",
                                "SuffixKeepExtension": true])
        // Klasörlerde rclone yolları klasörün içinden verir: yedek klasörüne klasörün adı eklenir.
        let folder = RemoteBackup.item(named: "css", isDirectory: true, in: "public_html", on: remote, at: date)
        #expect(folder.directory == "babadogan2:public_html/.descarcator-versions/css")
        #expect(RemoteBackup.item(named: "a.txt", isDirectory: false, in: "", on: remote, at: date).directory == "babadogan2:.descarcator-versions")
    }

    @Test func versionDatesAreReadFromNames() throws {
        let expected = try #require(ISO8601DateFormatter().date(from: "2023-07-17T16:10:32Z"))
        // rclone'un S3 belgelerindeki biçim ve Descarcator'ın yedekleri.
        #expect(RemoteVersions.date(of: "file-v2023-07-17-161032-000.txt", versionOf: "file.txt") == expected)
        #expect(RemoteVersions.date(of: "index-v2023-07-17-161032-250.php", versionOf: "index.php") == expected.addingTimeInterval(0.25))
        // Uzantı rclone'a göre farklı bölünebilir; uzantısız adlar.
        #expect(RemoteVersions.date(of: "arsiv.tar-v2023-07-17-161032-000.gz", versionOf: "arsiv.tar.gz") == expected)
        #expect(RemoteVersions.date(of: "arsiv-v2023-07-17-161032-000.tar.gz", versionOf: "arsiv.tar.gz") == expected)
        #expect(RemoteVersions.date(of: "Makefile-v2023-07-17-161032-000", versionOf: "Makefile") == expected)
        // Başka bir dosyanın sürümü, sürüm olmayan adlar ve geçersiz tarihler.
        #expect(RemoteVersions.date(of: "file-v2023-07-17-161032-000.txt", versionOf: "other.txt") == nil)
        #expect(RemoteVersions.date(of: "file.txt", versionOf: "file.txt") == nil)
        #expect(RemoteVersions.date(of: "file-v2023-13-40-161032-000.txt", versionOf: "file.txt") == nil)
        #expect(RemoteVersions.date(of: "-v2023-07-17-161032-000.txt", versionOf: ".txt") == nil)
    }

    /// Gerçek `operations/list` yanıtı biçiminde (rclone v1.75.2, `versions=true` ile S3): şimdiki dosya ve iki sürüm.
    @Test func serverVersionsAreParsedFromAListing() throws {
        let listing = try JSONValue.decode(Data(#"""
        {"list":[
          {"Path":"kova/dir/rapor.txt","Name":"rapor.txt","Size":3,"MimeType":"text/plain; charset=utf-8","ModTime":"2026-10-25T07:05:00Z","IsDir":false},
          {"Path":"kova/dir/rapor-v2026-10-24-101500-000.txt","Name":"rapor-v2026-10-24-101500-000.txt","Size":5,"MimeType":"text/plain; charset=utf-8","ModTime":"2026-10-24T10:15:00Z","IsDir":false},
          {"Path":"kova/dir/rapor-v2026-10-25-070000-000.txt","Name":"rapor-v2026-10-25-070000-000.txt","Size":4,"MimeType":"text/plain; charset=utf-8","ModTime":"2026-10-25T07:00:00Z","IsDir":false},
          {"Path":"kova/dir/not-v2026-10-25-070000-000.txt","Name":"not-v2026-10-25-070000-000.txt","Size":1,"MimeType":"text/plain; charset=utf-8","ModTime":"2026-10-25T07:00:00Z","IsDir":false}
        ]}
        """#.utf8))
        let entries = (listing["list"]?.array ?? []).compactMap(RcloneClient.entry)
        let remote = RemoteConnection(name: "s3", type: "s3")
        let versions = RemoteVersions.versions(in: entries, of: "rapor.txt", fs: RemoteVersions.versionsFs(of: remote), source: .server)
        #expect(versions.map(\.path) == ["kova/dir/rapor-v2026-10-25-070000-000.txt", "kova/dir/rapor-v2026-10-24-101500-000.txt"])
        #expect(versions.map(\.size) == [4, 5])
        #expect(versions.allSatisfy { $0.fs == "s3,versions=true:" && $0.source == .server })
        #expect(RemoteVersions.serverKeepsVersions(type: "s3") && RemoteVersions.serverKeepsVersions(type: "b2"))
        #expect(!RemoteVersions.serverKeepsVersions(type: "ftp"))
    }

    @Test func transferSpecsCarryTheirRcloneOptions() throws {
        let remote = RemoteConnection(name: "nas", type: "sftp")
        var spec = RcloneSpec.upload(URL(fileURLWithPath: "/tmp/a/index.php"), isDirectory: false, to: remote, folder: "www")
        #expect(spec.dstFs == "nas:www" && spec.dstRemote == "index.php" && spec.config.isEmpty)
        spec.replaces = true
        spec.backup = RemoteBackup(directory: "nas:www/.descarcator-versions", suffix: "-v2026-10-25-091007-000")
        #expect(spec.config == ["IgnoreTimes": true, "BackupDir": "nas:www/.descarcator-versions", "Suffix": "-v2026-10-25-091007-000",
                                "SuffixKeepExtension": true])
        let folder = RcloneSpec(srcFs: "/tmp/site", srcRemote: nil, dstFs: "nas:www/site", dstRemote: nil, isDirectory: true, onlyMissing: true)
        #expect(folder.config == ["IgnoreExisting": true])
        // Eski kayıtlar (yeni alanlar yok) okunur.
        let old = try JSONDecoder().decode(RcloneSpec.self, from: Data(#"{"srcFs":"/tmp","srcRemote":"a","dstFs":"nas:","dstRemote":"a","isDirectory":false}"#.utf8))
        #expect(old.backup == nil && old.replaces == nil && old.onlyMissing == nil && old.config.isEmpty)
        let renamed = RcloneSpec.upload(URL(fileURLWithPath: "/tmp/a/index.php"), isDirectory: false, to: remote, folder: "", name: "index 2.php")
        #expect(renamed.dstFs == "nas:" && renamed.dstRemote == "index 2.php")
    }

    @Test func remoteNamesAreFreeAndValid() {
        #expect(UniqueName.free("index.php", taken: ["index.php", "index 2.php"]) == "index 3.php")
        #expect(UniqueName.free("css", taken: []) == "css")
        #expect(UniqueName.copyName(of: "index.php", word: "kopya", taken: []) == "index kopya.php")
        #expect(UniqueName.copyName(of: "css", word: "copy", taken: ["css copy"]) == "css copy 2")
        #expect(UniqueName.isValidRemoteName("yeni.php"))
        for bad in ["", "  ", ".", "..", "a/b"] { #expect(!UniqueName.isValidRemoteName(bad), "\(bad)") }
    }

    /// Madde 93: yazılan adlarda denetim karakterleri (C0, DEL, C1, satır ve paragraf ayırıcıları, U+202E gibi biçim
    /// denetimleri) reddedilir ve ayrı bir sorun olarak bildirilir; Türkçe ve Romence harfler, emoji (birleştiricili diziler
    /// dahil) ve boşluklar kabul edilir.
    @Test func typedNamesRefuseControlCharacters() {
        let refused: [(String, String)] = [
            ("rapor\u{0}.pdf", "NUL"), ("rapor\nyeni.pdf", "LF"), ("rapor\r.pdf", "CR"), ("rapor\tyeni.pdf", "TAB"),
            ("rapor\u{1B}.pdf", "ESC"), ("rapor\u{7F}.pdf", "DEL"), ("rapor\u{85}yeni.pdf", "NEL"), ("rapor\u{9B}.pdf", "CSI"),
            ("fatura\u{202E}fdp.command", "RLO"), ("a\u{200E}b", "LRM"), ("a\u{2066}b", "LRI"), ("a\u{200B}b", "ZWSP"),
            ("a\u{FEFF}b", "BOM"), ("a\u{AD}b", "SHY"), ("a\u{2028}b", "LS"), ("a\u{2029}b", "PS"), ("\u{0}", "yalnız NUL"),
        ]
        for (name, label) in refused {
            #expect(!UniqueName.isValidRemoteName(name), "\(label)")
            #expect(UniqueName.remoteNameProblem(name) == .controlCharacters, "\(label)")
            #expect(UniqueName.hasControlCharacters(name), "\(label)")
        }
        let accepted = ["Şirket Raporu ğüşıöç İ.pdf", "Țară și ăâî ș ț.txt", "tatil 🏖️ 2026.jpg",
                        "aile \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} \u{1F44D}\u{1F3FD}.png", "  boşluklu ad  ", "دفتر\u{200C}ها",
                        "日本語のファイル", "a b  c"]
        for name in accepted {
            #expect(UniqueName.isValidRemoteName(name), "\(name)")
            #expect(UniqueName.remoteNameProblem(name) == nil, "\(name)")
        }
        // Boş, "." ya da "/" içeren ad eski sorundur; boşluklar atılınca kalan satır sonu sorun değildir.
        #expect(UniqueName.remoteNameProblem("a/b\n") == .invalidName)
        #expect(UniqueName.remoteNameProblem("\n\t ") == .invalidName)
        #expect(UniqueName.remoteNameProblem("rapor.pdf\n") == nil)
    }

    /// Madde 86: yüklemelerin yeni adı büyük küçük harf ayrımsız boştur ("Rapor 2.pdf" alınmışsa "rapor 2.pdf" de alınmış
    /// sayılır); karşılaştırma dile bağlı değildir (Türkçe "I" da "i" olur).
    @Test func uploadNamesIgnoreCase() {
        #expect(UniqueName.free("rapor.pdf", taken: ["Rapor.pdf"]) == "rapor.pdf", "varsayılan ayrımlı")
        #expect(UniqueName.free("rapor.pdf", taken: ["Rapor.pdf"], ignoringCase: true) == "rapor 2.pdf")
        #expect(UniqueName.free("rapor.pdf", taken: ["RAPOR.PDF", "Rapor 2.pdf", "rapor 3.PDF"], ignoringCase: true) == "rapor 4.pdf")
        #expect(UniqueName.free("Klasor", taken: ["klasor", "KLASOR 2"], ignoringCase: true) == "Klasor 3")
        #expect(UniqueName.caseFolded("IŞIK.txt") == "işik.txt")
        #expect(UniqueName.caseFolded("Rapor.PDF") == "rapor.pdf")
        // NFC ile NFD aynı addır (APFS ikisini aynı dosya sayar).
        #expect(UniqueName.caseFolded("Gu\u{0308}l.txt") == UniqueName.caseFolded("G\u{00FC}l.txt"))
    }

    /// Madde 136: `operations/fsinfo` `Features.CaseInsensitive` okunur. Yalnızca açık bir `false` büyük küçük harfi ayıran
    /// sunucudur; özellik yoksa, sayı ya da metinse, `Features` yoksa ayrımsız sayılır (fazladan soru, üzerine yazma değil).
    @Test func serverNameCaseComesFromFsinfo() {
        func answer(_ features: JSONValue?) -> RemoteFeatureSet {
            var fsinfo: [String: JSONValue] = ["Name": "sunucu"]
            fsinfo["Features"] = features
            return RemoteFeatureSet(fsinfo: .object(fsinfo))
        }
        let insensitive = answer(["CaseInsensitive": true, "PublicLink": false, "Copy": true])
        #expect(insensitive == RemoteFeatureSet(enabled: ["CaseInsensitive", "Copy"], nameCase: .insensitive))
        let sensitive = answer(["CaseInsensitive": false, "PublicLink": true])
        #expect(sensitive == RemoteFeatureSet(enabled: ["PublicLink"], nameCase: .sensitive))
        #expect(!sensitive.nameCase.ignoresCase && insensitive.nameCase.ignoresCase)
        for unclear: JSONValue? in [nil, ["PublicLink": true], ["CaseInsensitive": "false"], ["CaseInsensitive": 0], ["CaseInsensitive": .null], "Features"] {
            let features = answer(unclear)
            #expect(features.nameCase == .unreported && features.nameCase.ignoresCase, "\(String(describing: unclear))")
        }
        #expect(RemoteFeatureSet(fsinfo: .null).nameCase == .unreported)
    }

    /// Madde 150: yerel klasöre giden bağlantıların kökleri `config/dump`'tan (alias zinciri, `local` bağlantı ve rclone'un
    /// çalışma klasörüne göre göreli yollar). crypt, bağlantı dizgesi, "~", döngü ve bilinmeyen ad kök vermez (rclone'un
    /// yanıtı kalır).
    @Test func localFolderRootsComeFromTheConfigDump() throws {
        let dump = try JSONValue.decode(Data(#"""
            {"yol": {"type": "alias", "remote": "/Volumes/Disk/srv/"},
             "alt": {"type": "alias", "remote": "yol:sub/../in"},
             "altalt": {"type": "alias", "remote": "alt:/x"},
             "yerel": {"type": "local"},
             "mutlak": {"type": "alias", "remote": "yerel:/Volumes/Disk/b"},
             "goreli": {"type": "alias", "remote": "yerel:r"},
             "duz": {"type": "alias", "remote": "data"},
             "sifre": {"type": "crypt", "remote": "/Volumes/Disk/c", "password": "x"},
             "ustsifre": {"type": "alias", "remote": "sifre:a"},
             "dizge": {"type": "alias", "remote": "yerel,case_sensitive=true:/a"},
             "ev": {"type": "alias", "remote": "~/a"},
             "dongu1": {"type": "alias", "remote": "dongu2:"},
             "dongu2": {"type": "alias", "remote": "dongu1:"},
             "yok": {"type": "alias", "remote": "olmayan:a"},
             "s3": {"type": "s3", "provider": "AWS"}}
            """#.utf8))
        let work = URL(fileURLWithPath: "/state/rclone", isDirectory: true)
        #expect(LocalFolderNameCase.roots(from: dump, workingDirectory: work) == [
            "yol": "/Volumes/Disk/srv", "alt": "/Volumes/Disk/srv/in", "altalt": "/Volumes/Disk/srv/in/x",
            "yerel": "/state/rclone", "mutlak": "/Volumes/Disk/b", "goreli": "/state/rclone/r", "duz": "/state/rclone/data",
        ])
        // Çalışma klasörü bilinmiyorsa yalnızca mutlak yollar.
        #expect(LocalFolderNameCase.roots(from: dump, workingDirectory: nil) == [
            "yol": "/Volumes/Disk/srv", "alt": "/Volumes/Disk/srv/in", "altalt": "/Volumes/Disk/srv/in/x", "mutlak": "/Volumes/Disk/b",
        ])
        #expect(LocalFolderNameCase.volumeRule(at: "/nonexistent-\(UUID().uuidString)") == nil)
    }

    /// Madde 136: yüklenen adın sunucuda karşılaşacağı öğe. Ayrımsız sunucuda "Rapor.pdf" sunucudaki "rapor.pdf"dir (NFC ve
    /// NFD de aynı ad); ayrımlı sunucuda yalnızca tam ad.
    @Test func uploadNamesMeetServerItemsByTheServersRule() {
        let entries = [RemoteEntry(path: "p/rapor.pdf", name: "rapor.pdf", size: 3, modified: nil, isDirectory: false),
                       RemoteEntry(path: "p/Klasor", name: "Klasor", size: nil, modified: nil, isDirectory: true),
                       RemoteEntry(path: "p/G\u{00FC}l.txt", name: "G\u{00FC}l.txt", size: 1, modified: nil, isDirectory: false)]
        let insensitive = RemoteNameIndex(entries, ignoringCase: true)
        #expect(insensitive.entry(named: "Rapor.pdf")?.name == "rapor.pdf" && insensitive.entry(named: "RAPOR.PDF")?.name == "rapor.pdf")
        #expect(insensitive.entry(named: "klasor")?.isDirectory == true)
        #expect(insensitive.entry(named: "gu\u{0308}l.TXT")?.name == "G\u{00FC}l.txt")
        #expect(insensitive.entry(named: "rapor 2.pdf") == nil)
        let sensitive = RemoteNameIndex(entries, ignoringCase: false)
        #expect(sensitive.entry(named: "rapor.pdf")?.name == "rapor.pdf")
        #expect(sensitive.entry(named: "Rapor.pdf") == nil && sensitive.entry(named: "klasor") == nil)
        // Ayrımlı sunucuda iki ad birden olabilir; ikisi de alınmış sayılır.
        let both = entries + [RemoteEntry(path: "p/Rapor.pdf", name: "Rapor.pdf", size: 4, modified: nil, isDirectory: false)]
        #expect(RemoteNameIndex(both, ignoringCase: false).entry(named: "Rapor.pdf")?.size == 4)
        #expect(RemoteNameIndex(both, ignoringCase: true).names.isSuperset(of: ["rapor.pdf", "Rapor.pdf", "Klasor"]))
        // "İkisini de tut" adı sunucudaki her adla büyük küçük harf ayrımsız boştur.
        #expect(UniqueName.free("Rapor.pdf", taken: insensitive.names.union(["Rapor.pdf"]), ignoringCase: true) == "Rapor 2.pdf")
    }

    /// Madde 136: bölümlerin parmak izi değerler değişince değişir, OAuth belirtecinin yenilenmesiyle değişmez.
    @Test func configSectionFingerprintsIgnoreTokenRefreshes() {
        let dump: JSONValue = [
            "takma": ["type": "alias", "remote": "/Volumes/Arsiv"],
            "bulut": ["type": "onedrive", "token": "{\"access_token\":\"bir\"}", "drive_id": "abc"],
        ]
        let fingerprints = RcloneClient.sectionFingerprints(from: dump)
        #expect(Set(fingerprints.keys) == ["takma", "bulut"])
        let refreshed: JSONValue = [
            "takma": ["type": "alias", "remote": "/Volumes/Arsiv"],
            "bulut": ["type": "onedrive", "token": "{\"access_token\":\"iki\"}", "drive_id": "abc"],
        ]
        #expect(RcloneClient.sectionFingerprints(from: refreshed) == fingerprints)
        let edited: JSONValue = [
            "takma": ["type": "alias", "remote": "kova:yedek"],
            "bulut": ["type": "onedrive", "token": "{\"access_token\":\"bir\"}", "drive_id": "abc"],
        ]
        let changed = RcloneClient.sectionFingerprints(from: edited)
        #expect(changed["takma"] != fingerprints["takma"] && changed["bulut"] == fingerprints["bulut"])
        #expect(RcloneClient.sectionFingerprints(from: .null).isEmpty)
    }
}

/// Uzak öğelerin adresleri: bağlantı bölümünden, parolasız.
@Suite struct RemoteAddressTests {
    @Test func addressesNameTheServerButNeverTheSecrets() {
        let secrets = ["pass": "OBSCUREDSECRET", "key_file_pass": "OBSCUREDKEY", "secret_access_key": "S3SECRET", "token": "TOKENVALUE"]
        func url(_ type: String, _ values: [String: String], _ path: String) -> String? {
            RemoteAddress.url(type: type, section: values.merging(secrets) { $1 }.merging(["type": type]) { $1 }, path: path)?.absoluteString
        }
        #expect(url("sftp", ["host": "example.org", "user": "berk", "port": "22"], "public_html/index.php")
                == "sftp://berk@example.org/~/public_html/index.php")
        #expect(url("sftp", ["host": "example.org", "user": "berk", "port": "2222"], "Belgeler/yıl 2026/rapor.pdf")
                == "sftp://berk@example.org:2222/~/Belgeler/y%C4%B1l%202026/rapor.pdf")
        #expect(url("ftp", ["host": "ftp.example.org", "user": "babadogan2"], "public_html/index.php")
                == "ftp://babadogan2@ftp.example.org/public_html/index.php")
        #expect(url("ftp", ["host": "ftp.example.org", "user": "u", "explicit_tls": "true", "port": "2121"], "a.txt")
                == "ftps://u@ftp.example.org:2121/a.txt")
        #expect(url("ftp", ["host": "ftp.example.org", "tls": "true"], "") == "ftps://ftp.example.org/")
        #expect(url("smb", ["host": "nas.local", "user": "berk"], "Paylaşım/belge.docx") == "smb://berk@nas.local/Payla%C5%9F%C4%B1m/belge.docx")
        #expect(url("sftp", ["host": "::1", "user": "berk"], "a") == "sftp://berk@[::1]/~/a")
        // Adresteki kullanıcı adı, parola ve sorgu atılır.
        #expect(url("webdav", ["url": "https://user:password@dav.example.org/remote.php/dav/files/berk?token=x#y"], "Belgeler/a b.txt")
                == "https://dav.example.org/remote.php/dav/files/berk/Belgeler/a%20b.txt")
        #expect(url("http", ["url": "https://mirror.example.org/pub/"], "iso/x.iso") == "https://mirror.example.org/pub/iso/x.iso")
        #expect(url("s3", ["provider": "AWS", "region": "eu-west-1"], "kova/dir/rapor.txt") == "https://kova.s3.eu-west-1.amazonaws.com/dir/rapor.txt")
        #expect(url("s3", ["provider": "AWS"], "kova/rapor.txt") == "https://kova.s3.amazonaws.com/rapor.txt")
        #expect(url("s3", ["provider": "Minio", "endpoint": "minio.local:9000"], "kova/rapor.txt") == "https://minio.local:9000/kova/rapor.txt")
        #expect(url("s3", ["provider": "Rclone", "endpoint": "http://127.0.0.1:8080"], "kova/a.txt") == "http://127.0.0.1:8080/kova/a.txt")
        // Adres biçimi olmayan türler ve sunucusu olmayan bölümler.
        #expect(url("drive", [:], "a.txt") == nil && url("sftp", [:], "a.txt") == nil && url("s3", ["provider": "Minio"], "kova/a") == nil)
        #expect(!RemoteAddress.hasURL(type: "onedrive") && RemoteAddress.hasURL(type: "sftp"))
        #expect(RemoteAddress.rclonePath(of: "/public_html//index.php", on: RemoteConnection(name: "babadogan2", type: "ftp"))
                == "babadogan2:public_html/index.php")
        for type in ["sftp", "ftp", "smb", "webdav", "s3"] {
            let text = url(type, ["host": "h", "url": "https://h/", "endpoint": "h"], "a") ?? ""
            #expect(!text.isEmpty && !secrets.values.contains { text.contains($0) }, "\(type)")
        }
    }
}

/// Düzenleme oturumunun değişiklik denetimleri: yerel içerik özeti ve sunucudaki dosyanın hâli.
@Suite struct RemoteEditingTests {
    @Test func digestsReadWholeFiles() throws {
        let workspace = try Workspace("digest")
        let abc = try workspace.write("abc.txt", Data("abc".utf8))
        #expect(FileDigest.sha256(of: abc) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let empty = try workspace.write("empty.txt", Data())
        #expect(FileDigest.sha256(of: empty) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        // Bir okumadan büyük dosya da baştan sona özetlenir.
        let big = try workspace.write("big.bin", pseudoRandomData(count: 3_000_000))
        let changed = try workspace.write("changed.bin", pseudoRandomData(count: 3_000_000) + Data([1]))
        #expect(FileDigest.sha256(of: big) != nil && FileDigest.sha256(of: big) != FileDigest.sha256(of: changed))
        #expect(FileDigest.sha256(of: workspace.url("none.txt")) == nil)
    }

    @Test func remoteChangesAreSeenFromSizeAndTime() {
        let time = Date(timeIntervalSince1970: 1_792_900_000)
        let state = RemoteFileState(size: 13, modified: time)
        func entry(_ size: Int64?, _ modified: Date?) -> RemoteEntry {
            RemoteEntry(path: "public_html/index.php", name: "index.php", size: size, modified: modified, isDirectory: false)
        }
        #expect(!state.differs(from: entry(13, time)))
        #expect(!state.differs(from: entry(13, time.addingTimeInterval(0.4))), "saniyenin altı sayılmaz")
        #expect(state.differs(from: entry(14, time)))
        #expect(state.differs(from: entry(13, time.addingTimeInterval(2))))
        #expect(state.differs(from: nil), "silinen dosya")
        // Zamanı bilinmeyen arka uçlarda yalnızca boyut karşılaştırılır.
        #expect(!RemoteFileState(size: 13, modified: nil).differs(from: entry(13, time)))
    }
}

/// Gerçek rclone ile uzak dosya işlemleri, yerel `rclone serve ftp` üzerinde (FTP'de değişiklik zamanı ayarlanamaz ve özet
/// yoktur: rclone aynı boyutlu dosyaları aynı sayar).
@Suite(.serialized, .enabled(if: vendoredEngine(.rclone) != nil))
struct RemoteFileLiveTests {
    /// Yerel FTP sunucusu ve ona bağlı bir rclone rcd.
    final class FTPFixture: @unchecked Sendable {
        let workspace: Workspace
        let served: URL
        let service: RcloneService
        let server: EngineProcess
        let client: RcloneClient
        let remote = RemoteConnection(name: "ftp", type: "ftp")
        /// Klasör önbelleği tutan sunucunun kendi rc'si (`keepsFolderCache`).
        let folderCache: RcloneClient?

        /// - Parameter keepsFolderCache: Sunucuda klasör taşıyan testler için. Varsayılan sunucu klasör önbelleği tutmaz
        ///   (`--dir-cache-time 0s`, diske yazılan hemen görünür), ama rclone v1.75.2'nin VFS'i o zaman her klasör
        ///   okumasından hemen sonra önbellek temizliğini başlatır ve klasör adı değişirken çökebilir ("concurrent map
        ///   iteration and map write", ayrıntı `Fixture.serveFTP`). `true` ise önbellek bir saat tutulur; test diske
        ///   yazdıklarını `forgetFolderCache()` ile gösterir.
        init(keepsFolderCache: Bool = false) async throws {
            workspace = try Workspace("remote-files")
            served = try workspace.mkdir("served")
            let rclone = try #require(vendoredEngine(.rclone))
            let port = try #require(LoopbackPort.free())
            // Kullanıcı ve deneme parolası komut satırına değil ortama yazılır.
            var environment = ["RCLONE_USER": "deneme", "RCLONE_PASS": "deneme-parola"]
            var arguments = ["serve", "ftp", served.path, "--addr", "127.0.0.1:\(port)", "--config", "/dev/null"]
            if keepsFolderCache {
                let rcPort = try #require(LoopbackPort.free())
                let rcPassword = Secret.token()
                environment["RCLONE_RC_USER"] = "test"
                environment["RCLONE_RC_PASS"] = rcPassword
                arguments += ["--dir-cache-time", "1h", "--rc", "--rc-addr", "127.0.0.1:\(rcPort)"]
                folderCache = RcloneClient(port: rcPort, user: "test", password: rcPassword, transport: LoopbackTransport())
            } else {
                arguments += ["--dir-cache-time", "0s"]
                folderCache = nil
            }
            server = EngineProcess(executableURL: rclone, arguments: arguments,
                                   environment: EngineProcess.baseEnvironment(extra: environment))
            try server.start()
            service = RcloneService(stateDirectory: workspace.url("state"))
            _ = try await service.start(executable: rclone, configFile: workspace.url("config/rclone.conf"),
                                        sandbox: testSandbox(workspace, writable: [workspace.url("cache")]), onExit: { _ in })
            client = try #require(await service.client)
            try await client.createRemote(name: "ftp", type: "ftp", parameters: ["host": "127.0.0.1", "port": String(port),
                                                                                  "user": "deneme", "pass": "deneme-parola"])
            let client = self.client
            let remote = self.remote
            let ready = await eventually(timeout: 15) { (try? await client.list(remote, path: "")) != nil }
            #expect(ready, "FTP sunucusu açılmadı: \(server.diagnostic())")
        }

        func stop() async {
            await service.stop()
            await server.terminate(gracePeriod: 2)
        }

        func text(_ path: String) -> String? { try? String(contentsOf: served.appendingPathComponent(path), encoding: .utf8) }

        /// Test diske kendisi yazdıktan sonra sunucu klasörleri yeniden okur (`vfs/forget`; klasör taşınırken çağrılmaz).
        func forgetFolderCache() async throws {
            if let folderCache { _ = try await folderCache.call("vfs/forget") }
        }

        /// Sunucu ve rcd, test yarıda kalsa da durdurulur.
        static func run(keepsFolderCache: Bool = false, _ body: (FTPFixture) async throws -> Void) async throws {
            let fixture = try await FTPFixture(keepsFolderCache: keepsFolderCache)
            do {
                try await body(fixture)
            } catch {
                await fixture.stop()
                throw error
            }
            await fixture.stop()
        }
    }

    @Test func replacingKeepsThePreviousVersionEvenWhenSizesMatch() async throws {
        try await FTPFixture.run { fixture in
            let client = fixture.client
            try fixture.workspace.write("served/public_html/index.php", Data("<?php echo 1;".utf8))
            let local = try fixture.workspace.write("local/index.php", Data("<?php echo 2;".utf8))

            // Belgelenen rclone davranışı: aynı boyutlu dosya, bilerek üzerine yazılmazsa "aynı" sayılıp atlanır.
            let plain = RcloneSpec.upload(local, isDirectory: false, to: fixture.remote, folder: "public_html")
            let job = try await plain.start(with: client)
            #expect(await eventually { (try? await client.jobStatus(job))?.finished == true })
            #expect(fixture.text("public_html/index.php") == "<?php echo 1;")

            let date = Date(timeIntervalSince1970: 1_792_900_000)
            let backup = RemoteBackup.item(named: "index.php", isDirectory: false, in: "public_html", on: fixture.remote, at: date)
            try await client.replace(fixture.remote, path: "public_html/index.php", with: local, backup: backup)
            #expect(fixture.text("public_html/index.php") == "<?php echo 2;")
            #expect(fixture.text("public_html/.descarcator-versions/index\(RemoteBackup.suffix(for: date)).php") == "<?php echo 1;")

            // Sürümler listelenir; en eskisi geri yüklenince şimdiki dosya da sürüm olarak saklanır.
            try fixture.workspace.write("local/index.php", Data("<?php echo 3;".utf8))
            try await client.replace(fixture.remote, path: "public_html/index.php", with: local,
                                     backup: RemoteBackup.item(named: "index.php", isDirectory: false, in: "public_html", on: fixture.remote,
                                                               at: date.addingTimeInterval(60)))
            let versions = try await client.versions(of: "public_html/index.php", on: fixture.remote)
            #expect(versions.count == 2 && versions.allSatisfy { $0.source == .descarcator && $0.fs == "ftp:" })
            #expect(versions.first?.date == date.addingTimeInterval(60))
            let oldest = try #require(versions.last)
            try await client.restore(oldest, to: "public_html/index.php", on: fixture.remote,
                                     backup: RemoteBackup.item(named: "index.php", isDirectory: false, in: "public_html", on: fixture.remote,
                                                               at: date.addingTimeInterval(120)))
            #expect(fixture.text("public_html/index.php") == "<?php echo 1;")
            let after = try await client.versions(of: "public_html/index.php", on: fixture.remote)
            #expect(after.count == 3)
            #expect(fixture.text("public_html/.descarcator-versions/index\(RemoteBackup.suffix(for: date.addingTimeInterval(120))).php") == "<?php echo 3;")
            // Sürümü olmayan dosya ve sürüm klasörü olmayan klasör.
            try fixture.workspace.write("served/other/a.txt", Data("a".utf8))
            #expect(try await client.versions(of: "other/a.txt", on: fixture.remote).isEmpty)
        }
    }

    @Test func movesAndCopiesNeverReplaceAnExistingName() async throws {
        // Klasör sunucuda taşınır: sunucu klasör önbelleği tutar (`FTPFixture.init`).
        try await FTPFixture.run(keepsFolderCache: true) { fixture in
            let client = fixture.client
            let remote = fixture.remote
            try fixture.workspace.write("served/www/new.php", Data("NEW".utf8))
            try fixture.workspace.write("served/www/old.php", Data("OLD".utf8))
            try fixture.workspace.write("served/www/css/site.css", Data("body{}".utf8))
            try await fixture.forgetFolderCache()

            #expect(try await client.stat(remote, path: "www/new.php")?.size == 3)
            #expect(try await client.stat(remote, path: "www/none.php") == nil)
            // Aynı boyutlu hedefe taşımak rclone'da kaynağı silerdi; reddedilir ve iki dosya da kalır.
            await #expect(throws: RemoteFileError.exists("old.php")) {
                try await client.move(remote, from: "www/new.php", to: "www/old.php", isDirectory: false)
            }
            #expect(fixture.text("www/new.php") == "NEW" && fixture.text("www/old.php") == "OLD")

            try await client.move(remote, from: "www/new.php", to: "www/home.php", isDirectory: false)
            #expect(fixture.text("www/home.php") == "NEW" && fixture.text("www/new.php") == nil)
            try await client.move(remote, from: "www/css", to: "www/styles", isDirectory: true)
            #expect(fixture.text("www/styles/site.css") == "body{}")
            #expect(!FileManager.default.fileExists(atPath: fixture.served.appendingPathComponent("www/css").path))
            try await client.move(remote, from: "www/home.php", to: "archive/home.php", isDirectory: false)
            #expect(fixture.text("archive/home.php") == "NEW")

            try await client.copy(remote, from: "www/old.php", to: "www/old kopya.php", isDirectory: false)
            try await client.copy(remote, from: "www/styles", to: "www/styles kopya", isDirectory: true)
            #expect(fixture.text("www/old kopya.php") == "OLD" && fixture.text("www/styles kopya/site.css") == "body{}")
            await #expect(throws: RemoteFileError.exists("styles")) {
                try await client.copy(remote, from: "www/styles kopya", to: "www/styles", isDirectory: true)
            }

            try await client.createEmptyFile(remote, path: "www/yeni.html", staging: fixture.workspace.url("staging"))
            #expect(fixture.text("www/yeni.html") == "")
            await #expect(throws: RemoteFileError.exists("yeni.html")) {
                try await client.createEmptyFile(remote, path: "www/yeni.html", staging: fixture.workspace.url("staging"))
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.workspace.url("staging").path).isEmpty)
        }
    }

    /// Hızlı Bakış indirmesi sınırda durur (`MaxTransfer`, boyutu bilinmese de); yarım dosya kalmaz.
    @Test func downloadsStopAtTheSizeLimit() async throws {
        try await FTPFixture.run { fixture in
            try fixture.workspace.write("served/buyuk.bin", pseudoRandomData(count: 2_000_000))
            let target = fixture.workspace.url("cache/buyuk.bin")
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            await #expect(throws: RPCError.self) {
                try await fixture.client.download(fixture.remote, path: "buyuk.bin", to: target, maxBytes: 100_000)
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path).isEmpty)
            try await fixture.client.download(fixture.remote, path: "buyuk.bin", to: target, maxBytes: 3_000_000)
            #expect(try Data(contentsOf: target) == pseudoRandomData(count: 2_000_000))
            // Var olan yerel dosyanın üzerine indirilmez.
            await #expect(throws: RemoteFileError.exists("buyuk.bin")) {
                try await fixture.client.download(fixture.remote, path: "buyuk.bin", to: target)
            }
        }
    }
}

