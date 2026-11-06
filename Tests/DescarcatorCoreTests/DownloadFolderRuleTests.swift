// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 71: indirme klasörü kurallarının türleri, eşleşmesi, çok dosyalı indirmelerde çoğunluk, uzantı yazımı,
/// bağlantıdaki ad, Metalink dosyaları ve saklama (eski, yeni ve daha yeni bir sürümün ayarları).
@Suite struct DownloadFolderRuleTests {
    @Test func kindsComeFromTheExtensionOnly() {
        let expected: [String: FileKind?] = [
            "film.mkv": .video, "Klip.MP4": .video, "a.webm": .video, "b.mov": .video, "c.ts": .video,
            "şarkı.mp3": .audio, "x.flac": .audio, "y.m4a": .audio,
            "foto.HEIC": .image, "p.png": .image, "r.svg": .image,
            "a.zip": .archive, "b.7z": .archive, "c.tar.gz": .archive, "film.part1.rar": .archive, "film.part2.rar": .archive,
            "film.r00": .archive, "yedek.7z.002": .archive, "yedek.z01": .archive,
            "macOS.dmg": .diskImage, "ubuntu.iso": .diskImage, "disk.img": .diskImage, "vm.vmdk": .diskImage,
            "kitap.pdf": .document, "rapor.docx": .document, "tablo.xlsx": .document, "not.txt": .document, "e.epub": .document,
            "Kur.pkg": .application, "setup.exe": .application, "app.apk": .application, "x.deb": .application, "Xcode.xip": .application,
            "index.html": nil, "veri.json": nil, "alt.srt": nil, "README": nil, "notlar.nfo": nil, ".mkv": nil, "a.unknownext": nil,
        ]
        for (name, kind) in expected {
            #expect(FileKind.of(name: name) == kind, "\(name)")
        }
        // Torrent yolları: yalnızca son öğe.
        #expect(FileKind.of(name: "Dizi/Sezon 1/bölüm.mkv") == .video)
        #expect(FileKind.of(name: "klasör.iso/notlar.txt") == .document)
    }

    @Test func archiveVolumesFollowTheFirstPartButAreNeverExtracted() {
        let url = { (name: String) in URL(fileURLWithPath: "/tmp/" + name) }
        for name in ["film.part2.rar", "film.part01.rar", "film.r00", "film.r12", "yedek.z01", "yedek.7z.002", "bölüm.mkv.003"] {
            #expect(ArchiveKinds.isArchiveVolume(url(name)), "\(name)")
            #expect(!ArchiveKinds.isAutoExtractable(url(name)), "\(name)")
        }
        for name in ["a.rar", "a.zip", "a.mp3", "a.r0", "a.zip0", "a.1234"] {
            #expect(!ArchiveKinds.isArchiveVolume(url(name)), "\(name)")
        }
        // Madde 70'in davranışı değişmedi: sonraki parçalar arşiv değildir (menüde sunulmaz, çıkarılmaz).
        #expect(!ArchiveKinds.isArchive(url("film.part2.rar")) && !ArchiveKinds.isArchive(url("yedek.7z.002")))
    }

    @Test func extensionRulesMatchTheEndOfTheName() {
        let rule = DownloadFolderRule(kind: nil, extensions: ["MKV", ".tar.gz", "*.iso", "mkv", "bad/ext", ""], folder: "/tmp/x")
        #expect(rule.extensions == ["mkv", "tar.gz", "iso"])
        #expect(rule.matches("Film.MKV") && rule.matches("yedek.tar.gz") && rule.matches("dir/ubuntu.iso"))
        #expect(!rule.matches("yedek.gz") && !rule.matches("mkv") && !rule.matches(".mkv") && !rule.matches("film.mkv.part"))
        let empty = DownloadFolderRule(kind: nil, extensions: [], folder: "/tmp/x")
        #expect(!empty.matches("a.mkv"))
    }

    @Test func theFirstEnabledMatchingRuleWins() {
        let disabled = DownloadFolderRule(isEnabled: false, kind: .video, folder: "/k/kapali")
        let custom = DownloadFolderRule(kind: nil, extensions: ["mkv"], folder: "/k/mkv")
        let video = DownloadFolderRule(kind: .video, folder: "/k/Movies")
        let future = DownloadFolderRule(kind: nil, folder: "/k/gelecek")
        var unknown = future
        unknown.kindName = "hologram"
        let rules = [disabled, unknown, custom, video]
        #expect(DownloadFolderRules.firstMatch(for: "a.mkv", in: rules)?.folder == "/k/mkv")
        #expect(DownloadFolderRules.firstMatch(for: "a.mp4", in: rules)?.folder == "/k/Movies")
        #expect(DownloadFolderRules.firstMatch(for: "a.pdf", in: rules) == nil)
        #expect(DownloadFolderRules.firstMatch(for: "a.mp4", in: []) == nil)
        #expect(unknown.hasUnknownKind && !unknown.matches("a.hologram") && unknown.kind == nil)
    }

    @Test func multiFileDownloadsFollowTheRuleHoldingMoreThanHalfOfTheData() {
        let video = DownloadFolderRule(kind: .video, folder: "/k/Movies")
        let image = DownloadFolderRule(kind: .image, folder: "/k/Pictures")
        let rules = [video, image]
        // Film ve küçük ekleri: video kuralı.
        let film = [("Film/film.mkv", Int64(2_000_000_000)), ("Film/film.srt", 80_000), ("Film/poster.jpg", 500_000), ("Film/info.nfo", 2_000)]
        #expect(DownloadFolderRules.dominantMatch(files: film.map { (name: $0.0, length: $0.1) }, in: rules)?.id == video.id)
        // Yarısı tam: çoğunluk yok, varsayılan klasör.
        let half = [("a.mkv", Int64(500)), ("b.pdf", 500)]
        #expect(DownloadFolderRules.dominantMatch(files: half.map { (name: $0.0, length: $0.1) }, in: rules) == nil)
        // Kurala uymayan veri çoğunluktaysa yine varsayılan klasör.
        let mostlyOther = [("a.mkv", Int64(300)), ("b.jpg", 300), ("c.bin", 400)]
        #expect(DownloadFolderRules.dominantMatch(files: mostlyOther.map { (name: $0.0, length: $0.1) }, in: rules) == nil)
        // Boyutlar bilinmiyorsa dosya sayısı.
        let unsized = [("a.jpg", Int64(0)), ("b.jpg", 0), ("c.mkv", 0)]
        #expect(DownloadFolderRules.dominantMatch(files: unsized.map { (name: $0.0, length: $0.1) }, in: rules)?.id == image.id)
        // Tek dosya, boş liste, kural yok.
        #expect(DownloadFolderRules.dominantMatch(files: [(name: "x.mp4", length: 1)], in: rules)?.id == video.id)
        #expect(DownloadFolderRules.dominantMatch(files: [], in: rules) == nil)
        #expect(DownloadFolderRules.dominantMatch(files: [(name: "x.mp4", length: 1)], in: []) == nil)
        // Taşmayan toplam.
        let huge = [("a.mkv", Int64.max), ("b.mkv", Int64.max), ("c.jpg", 10)]
        #expect(DownloadFolderRules.dominantMatch(files: huge.map { (name: $0.0, length: $0.1) }, in: rules)?.id == video.id)
    }

    @Test func typedExtensionsAreNormalizedAndBadOnesReported() {
        let parsed = DownloadFolderRules.parseExtensions(" mkv, .MP4; *.avi\ntar.gz  mkv a/b .. ok- ")
        #expect(parsed.extensions == ["mkv", "mp4", "avi", "tar.gz", "ok-"])
        #expect(parsed.invalid == ["a/b", ".."])
        let many = DownloadFolderRules.parseExtensions((0..<70).map { "e\($0)" }.joined(separator: ","))
        #expect(many.extensions.count == DownloadFolderRules.maxExtensions && many.invalid.count == 6)
        #expect(DownloadFolderRules.parseExtensions(String(repeating: "a", count: 33)).extensions.isEmpty)
    }

    @Test func theLinkNameIsThePathsLastComponent() {
        #expect(DownloadFolderRules.nameInLink("https://example.org/a/b/Film%20Adı.mkv?token=1#x") == "Film Adı.mkv")
        #expect(DownloadFolderRules.nameInLink("ftp://example.org/pub/ubuntu.iso") == "ubuntu.iso")
        #expect(DownloadFolderRules.nameInLink("https://videos.example.mkv/") == nil)
        #expect(DownloadFolderRules.nameInLink("https://example.org") == nil)
        #expect(DownloadFolderRules.nameInLink("https://example.org/download?id=7") == "download")
        #expect(DownloadFolderRules.nameInLink("magnet:?xt=urn:btih:00&dn=a.mkv") == nil)
    }

    @Test func metalinkFilesAreReadInBothVersions() {
        let v4 = """
        <?xml version="1.0" encoding="UTF-8"?>
        <metalink xmlns="urn:ietf:params:xml:ns:metalink">
          <file name="ubuntu.iso"><size>3000</size><url>http://127.0.0.1/ubuntu.iso</url></file>
          <file name="notes/readme.txt"><url>http://127.0.0.1/readme.txt</url></file>
        </metalink>
        """
        #expect(MetalinkFiles.parse(Data(v4.utf8)) == [.init(name: "ubuntu.iso", length: 3000), .init(name: "notes/readme.txt", length: nil)])
        let v3 = """
        <?xml version="1.0"?>
        <metalink version="3.0" xmlns="http://www.metalinker.org/"><files>
          <file name="film.mkv"><size>9000</size><resources><url type="http">http://127.0.0.1/film.mkv</url></resources></file>
        </files></metalink>
        """
        #expect(MetalinkFiles.parse(Data(v3.utf8)) == [.init(name: "film.mkv", length: 9000)])
        #expect(MetalinkFiles.parse(Data("not xml".utf8)).isEmpty)
        // Dış varlıklar çözülmez.
        let entity = """
        <?xml version="1.0"?><!DOCTYPE m [<!ENTITY x SYSTEM "file:///etc/hosts">]>
        <metalink xmlns="urn:ietf:params:xml:ns:metalink"><file name="a&x;.iso"><size>1</size></file></metalink>
        """
        #expect(MetalinkFiles.parse(Data(entity.utf8)).allSatisfy { !$0.name.contains("localhost") })
    }

    @Test func rulesPersistBackwardAndForwardCompatibly() throws {
        // Eski ayarlar: anahtar yok.
        #expect(DownloadFolderRules.decode(nil).isEmpty)
        #expect(DownloadFolderRules.decode(Data("bozuk".utf8)).isEmpty)
        // Yeni: gidiş dönüş.
        let rules = [DownloadFolderRule(kind: .video, folder: "/Users/test/Movies"),
                     DownloadFolderRule(isEnabled: false, kind: nil, extensions: ["iso", "img"], folder: "/Volumes/USB/Görüntüler")]
        let data = try #require(DownloadFolderRules.encode(rules))
        #expect(DownloadFolderRules.decode(data) == rules)
        // Daha yeni bir sürüm: bilinmeyen tür ve alan kalır; eksik alanlar varsayılanla; göreli yol ve bozuk kural atılır.
        let id = UUID()
        let future = """
        [{"id":"\(id.uuidString)","enabled":true,"kind":"hologram","extensions":[],"folder":"/k/h","priority":3},
         {"kind":"audio","folder":"/k/Music"},
         {"kind":"video","folder":"göreli/yol"},
         {"kind":7,"folder":"/k/x","enabled":"evet"},
         "bozuk"]
        """
        let decoded = DownloadFolderRules.decode(Data(future.utf8))
        #expect(decoded.count == 3)
        #expect(decoded[0].id == id && decoded[0].kindName == "hologram" && decoded[0].hasUnknownKind)
        #expect(decoded[1].kind == .audio && decoded[1].isEnabled && decoded[1].folder == "/k/Music")
        #expect(decoded[2].usesExtensions && decoded[2].isEnabled && decoded[2].folder == "/k/x")
        // Bu sürüm kaydederken bilinmeyen türü silmez.
        let again = DownloadFolderRules.decode(DownloadFolderRules.encode(decoded))
        #expect(again.first?.kindName == "hologram")
    }

    @Test func torrentNameChecksFromOlderVersionsDoNotFollowRules() throws {
        let old = Data(#"{"choice":"keepBoth","starts":true,"staging":"/x/adding/1"}"#.utf8)
        let check = try JSONDecoder().decode(TorrentNameCheck.self, from: old)
        #expect(!check.followsFolderRules && check.starts)
        let new = TorrentNameCheck(choice: .skip, starts: false, staging: "/s", followsFolderRules: true)
        #expect(try JSONDecoder().decode(TorrentNameCheck.self, from: JSONEncoder().encode(new)) == new)
    }
}

/// Madde 78: adresinde dosya adı olmayan bağlantılarda kural sunucunun verdiği ada bakar.
@Suite struct ServerNamedLinkTests {
    @Test func onlyHTTPLinksWithoutAFileNameAskTheServer() {
        for link in ["https://example.org/dl?id=7", "http://example.org/", "https://example.org", "https://example.org/get/download",
                     "https://example.org/download.PHP?file=9", "https://example.org/a/b.aspx"] {
            #expect(DownloadFolderRules.needsServerName(link), "\(link)")
        }
        for link in ["https://example.org/film.mkv", "https://example.org/get/video.mp4?x=1", "ftp://example.org/dl",
                     "magnet:?xt=urn:btih:abc", "/Users/someone/dl", "file:///tmp/dl"] {
            #expect(!DownloadFolderRules.needsServerName(link), "\(link)")
        }
    }
}
