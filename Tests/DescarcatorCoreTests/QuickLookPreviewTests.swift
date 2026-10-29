// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation
import Testing
@testable import DescarcatorCore
@testable import DescarcatorShared

/// Bencode yazıcısı: sözlük anahtarları verilen sırayla yazılır (sırasız ya da tekrarlı sözlükler de üretilebilsin).
indirect enum BValue {
    case int(Int64)
    case str(String)
    case bytes(Data)
    case list([BValue])
    case dict([(String, BValue)])

    var data: Data {
        switch self {
        case .int(let value): Data("i\(value)e".utf8)
        case .str(let text): BValue.bytes(Data(text.utf8)).data
        case .bytes(let bytes): Data("\(bytes.count):".utf8) + bytes
        case .list(let items): items.reduce(into: Data("l".utf8)) { $0 += $1.data } + Data("e".utf8)
        case .dict(let pairs): pairs.reduce(into: Data("d".utf8)) { $0 += BValue.str($1.0).data + $1.1.data } + Data("e".utf8)
        }
    }

    /// v1 torrenti: `files` verilirse çok dosyalı, yoksa tek dosya (`length`).
    static func torrent(name: String, files: [(path: [String], length: Int64)]? = nil, length: Int64 = 1_000, pieceLength: Int64 = 16_384,
                        pieces: Int = 3, isPrivate: Bool = false, top: [(String, BValue)] = []) -> Data {
        var info: [(String, BValue)] = []
        if let files {
            info.append(("files", .list(files.map { .dict([("length", .int($0.length)), ("path", .list($0.path.map(BValue.str)))]) })))
        } else {
            info.append(("length", .int(length)))
        }
        info.append(("name", .str(name)))
        info.append(("piece length", .int(pieceLength)))
        info.append(("pieces", .bytes(Data(repeating: 7, count: 20 * pieces))))
        if isPrivate { info.append(("private", .int(1))) }
        let pairs = (top + [("info", .dict(info))]).sorted { $0.0.utf8.lexicographicallyPrecedes($1.0.utf8) }
        return BValue.dict(pairs).data
    }
}

@Suite struct QuickLookPreviewTests {
    // MARK: Torrentler

    @Test func singleFileTorrentShowsItsDetails() throws {
        let data = BValue.torrent(name: "ubuntu-26.04-desktop-amd64.iso", length: 6_114_656_256, pieceLength: 262_144, pieces: 23_326, top: [
            ("announce", .str("https://torrent.ubuntu.com/announce")),
            ("comment", .str("Ubuntu CD releases.ubuntu.com\r\nSecond\tline\n\n")),
            ("created by", .str("mktorrent 1.1")),
            ("creation date", .int(1_776_000_000)),
        ])
        guard case .torrent(let preview) = QuickLookPreview.content(of: data, kind: .torrent, fileName: "u.torrent") else {
            Issue.record("torrent bekleniyordu")
            return
        }
        #expect(preview.name == "ubuntu-26.04-desktop-amd64.iso")
        #expect(preview.totalSize == 6_114_656_256 && preview.fileCount == 1 && !preview.isPrivate)
        #expect(preview.pieceLength == 262_144 && preview.pieceCount == 23_326)
        #expect(preview.createdAt == Date(timeIntervalSince1970: 1_776_000_000))
        #expect(preview.creator == "mktorrent 1.1")
        // Satırlar korunur, sekme boşluk olur, sondaki boş satırlar atılır.
        #expect(preview.comment == "Ubuntu CD releases.ubuntu.com\nSecond line")
        #expect(preview.infoHash?.count == 40)
        #expect(preview.trackers == AddressList(shown: ["https://torrent.ubuntu.com/announce"], more: 0, hidesSomething: false))
        #expect(preview.webSeeds.isEmpty)
        #expect(preview.files.rows == [PreviewFileList.Row(id: 0, name: "ubuntu-26.04-desktop-amd64.iso", depth: 0, isFolder: false,
                                                           size: 6_114_656_256)])
        #expect(preview.files.more == 0 && !preview.hasDeceptiveNames)
    }

    /// Klasörler ağaçtır, her öğe torrentteki ilk görüldüğü sırada; klasörün boyutu içindekilerin toplamı.
    @Test func multiFileTorrentIsATreeInTorrentOrder() throws {
        let data = BValue.torrent(name: "Albüm", files: [(["CD1", "01.flac"], 10), (["Kapak.jpg"], 5), (["CD1", "02.flac"], 20),
                                                        (["CD2", "Ek", "03.flac"], 40)])
        let preview = try #require(torrentPreview(data))
        #expect(preview.fileCount == 4 && preview.totalSize == 75)
        let rows = preview.files.rows.map { "\(String(repeating: "  ", count: $0.depth))\($0.name)\($0.isFolder ? "/" : "") \($0.size ?? -1)" }
        #expect(rows == ["Albüm/ 75", "  CD1/ 30", "    01.flac 10", "    02.flac 20", "  Kapak.jpg 5", "  CD2/ 40", "    Ek/ 40",
                         "      03.flac 40"])
        #expect(preview.files.rows.map(\.id) == Array(0..<8) && preview.files.more == 0)
    }

    @Test func hugeFileListsAreCapped() throws {
        let files = (0..<5_000).map { (path: ["Klasör \($0 / 100)", "dosya-\($0).bin"], length: Int64($0)) }
        let started = Date()
        let preview = try #require(torrentPreview(BValue.torrent(name: "Çok", files: files)))
        #expect(Date().timeIntervalSince(started) < 10)
        #expect(preview.fileCount == 5_000)
        #expect(preview.files.rows.count == QuickLookPreview.maxRows)
        // Kök klasör + 50 klasör + 5 000 dosya.
        #expect(preview.files.more == 1 + 50 + 5_000 - QuickLookPreview.maxRows)
        #expect(preview.files.rows.first?.name == "Çok" && preview.files.rows[1].name == "Klasör 0")
    }

    /// Özel torrent: bayrak ve gerçek biçimli özel izleyici adresleri; hiçbir anahtar görünmez.
    @Test func privateTorrentHidesTrackerKeys() throws {
        let passkey = "0123456789abcdef0123456789abcdef"
        let trackers = ["https://flacsfor.me/\(passkey)/announce", "https://tracker.example.cc/a/\(passkey)/announce",
                        "http://bt.example.com:2710/announce.php?passkey=\(passkey)"]
        let data = BValue.torrent(name: "Gizli", isPrivate: true, top: [
            ("announce", .str("http://ignored.example.org/announce")),
            ("announce-list", .list([.list([.str(trackers[0]), .str(trackers[1])]), .list([.str(trackers[2]), .str(trackers[0])])])),
        ])
        let preview = try #require(torrentPreview(data))
        #expect(preview.isPrivate)
        #expect(preview.trackers.shown == ["https://flacsfor.me/•••/announce", "https://tracker.example.cc/a/•••/announce",
                                           "http://bt.example.com:2710/announce.php?passkey=•••"])
        #expect(preview.trackers.hidesSomething && preview.trackers.more == 0)
        #expect(!preview.trackers.shown.joined().contains(passkey))
        // BEP 12: announce-list varken announce kullanılmaz.
        #expect(!preview.trackers.shown.joined().contains("ignored"))
    }

    @Test func webSeedsTiersAndAddressLimits() throws {
        let one = BValue.torrent(name: "t", top: [("announce", .str("udp://tracker.opentrackr.org:1337/announce")),
                                                  ("url-list", .str("https://mirror.example.org/pub/t.iso"))])
        let single = try #require(torrentPreview(one))
        #expect(single.trackers.shown == ["udp://tracker.opentrackr.org:1337/announce"] && !single.trackers.hidesSomething)
        #expect(single.webSeeds.shown == ["https://mirror.example.org/•••/•••"] && single.webSeeds.hidesSomething)

        let seeds = BValue.torrent(name: "t", top: [("httpseeds", .list([.str("http://seed.example.net/s"), .int(3)])),
                                                    ("url-list", .list([.str("https://a.example.org/x"), .str("https://a.example.org/x"), .str("")]))])
        let metainfo = try TorrentMetainfo.parse(seeds)
        #expect(metainfo.webSeeds == ["http://seed.example.net/s", "https://a.example.org/x"])

        // 1 500 farklı izleyici: 1 000'i saklanır, gerisi sayılır; önizleme ilk 20'sini gösterir, gerisini sayar.
        let many = BValue.torrent(name: "t", top: [("announce-list", .list((0..<1_500).map { .list([.str("udp://t\($0).example.org:80/announce")]) }))])
        let parsed = try TorrentMetainfo.parse(many)
        #expect(parsed.trackers.flatMap { $0 }.count == TorrentMetainfo.maxAddresses && parsed.moreTrackers == 500)
        let preview = try #require(torrentPreview(many))
        #expect(preview.trackers.shown.count == QuickLookPreview.maxAddresses && preview.trackers.more == 1_500 - QuickLookPreview.maxAddresses)
        #expect(preview.trackers.shown.first == "udp://t0.example.org:80/announce")
        // Katmanlar arasında tekrar eden adres bir kez; liste olmayan katman atlanır.
        let tiers = BValue.torrent(name: "t", top: [("announce-list", .list([.list([.str("udp://a:1/announce")]), .str("udp://b:1/announce"),
                                                                             .list([.str("udp://a:1/announce"), .str("udp://c:1/announce")])]))])
        #expect(try TorrentMetainfo.parse(tiers).trackers == [["udp://a:1/announce"], ["udp://c:1/announce"]])
    }

    /// İzleyici adreslerini gizleme kuralı, gerçek biçimli özel ve açık izleyicilerle.
    @Test func trackerMaskingRule() {
        let cases: [(String, String, Bool)] = [
            ("udp://tracker.opentrackr.org:1337/announce", "udp://tracker.opentrackr.org:1337/announce", false),
            ("http://bt1.archive.org:6969/announce", "http://bt1.archive.org:6969/announce", false),
            ("wss://tracker.webtorrent.dev", "wss://tracker.webtorrent.dev", false),
            ("https://torrent.ubuntu.com/announce", "https://torrent.ubuntu.com/announce", false),
            ("http://[::1]:6969/announce", "http://[::1]:6969/announce", false),
            ("https://flacsfor.me/0123456789abcdef0123456789abcdef/announce", "https://flacsfor.me/•••/announce", true),
            ("https://tracker.example.cc/a/0123456789abcdef0123456789abcdef/announce", "https://tracker.example.cc/a/•••/announce", true),
            ("https://tracker.beyond-hd.me:2053/announce/0123456789abcdef0123456789abcdef", "https://tracker.beyond-hd.me:2053/announce/•••", true),
            ("https://t.myanonamouse.net/tracker.php/bc4iUE0nMd-ZKuaB_x7Q/announce", "https://t.myanonamouse.net/tracker.php/•••/announce", true),
            ("http://bt.example.com:2710/announce.php?passkey=0123456789abcdef", "http://bt.example.com:2710/announce.php?passkey=•••", true),
            ("https://tracker.example.org/announce.php?authkey=Ab12&torrent_pass=Cd34&uid=7&info",
             "https://tracker.example.org/announce.php?authkey=•••&torrent_pass=•••&uid=•••&info", true),
            ("http://tracker.example.org/announce?0123456789abcdef", "http://tracker.example.org/announce?•••", true),
            ("http://tracker.example.org/announce?uk2=abc", "http://tracker.example.org/announce?•••=•••", true),
            ("http://tracker.example.org/a1b2/announce", "http://tracker.example.org/•••/announce", true),
            ("https://user:secret@tracker.example.org/announce", "https://tracker.example.org/announce", true),
            ("https://tracker.example.org/announce#0123456789abcdef", "https://tracker.example.org/announce", true),
            ("HTTPS://TRACKER.Example.ORG/Announce", "https://tracker.example.org/Announce", false),
            ("http://xn--80ak6aa92e.com/announce", "http://xn--80ak6aa92e.com/announce", false),
            ("http://tracker.example.org/announce/", "http://tracker.example.org/announce/", false),
            ("http://e.org/1/2/3/4/5/6/7/8/9/announce", "http://e.org/•••/•••/•••/•••/•••/•••/•••/•••/…", true),
            ("tracker.example.org/announce", "•••", true),
            ("http:///announce", "•••", true),
            ("not a tracker", "•••", true),
            ("", "•••", true),
            ("magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567", "•••", true),
            ("javascript://%0aalert(1)", "•••", true),
            ("dht://0123456789abcdef", "•••", true),
            ("http://bad%0ahost.example.org/announce", "•••", true),
            ("http://192.168.1.10:8080/announce", "http://192.168.1.10:8080/announce", false),
        ]
        for (address, expected, hides) in cases {
            let masked = AddressMask.masked(address)
            #expect(masked.text == expected, "\(address)")
            #expect(masked.hidesSomething == hides, "\(address)")
        }
        // Gizli anahtarların hiçbiri sonuçta görünmez.
        for secret in ["0123456789abcdef", "bc4iUE0nMd", "Ab12", "Cd34", "secret", "user", "a1b2", "abc"] {
            let leaked = cases.map { AddressMask.masked($0.0).text }.filter { $0.contains(secret) }
            #expect(leaked.isEmpty, "\(secret): \(leaked)")
        }
        // Uluslararası adlar ASCII biçiminde kalır: Kiril "аррӏе.com" Latin "apple.com" gibi görünürdü.
        #expect(AddressMask.host(of: "http://xn--80ak6aa92e.com/x") == "xn--80ak6aa92e.com")
        #expect(AddressMask.host(of: "ftp://user:pass@FTP.Example.org:21/x") == "ftp.example.org")
        #expect(AddressMask.host(of: "relative/path") == nil)
        #expect(AddressMask.masked("https://e.org/" + String(repeating: "announce/", count: 5) + "?" + String(repeating: "a=1&", count: 20)).text.count
                <= AddressMask.maxLength)
    }

    // MARK: Metalink

    @Test func metalink4ShowsFilesHashesMirrorsAndPublishing() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <metalink xmlns="urn:ietf:params:xml:ns:metalink">
          <published>2026-10-29T12:23:23Z</published>
          <updated>yesterday</updated>
          <origin dynamic="true">https://dl.example.org/meta/0123456789abcdef0123/ubuntu.meta4?token=s3cr3t</origin>
          <generator>MirrorBrain/2.9.2</generator>
          <file name="ubuntu.iso">
            <size>3000</size>
            <hash type="sha-256">f0ad929cd259957e160ea442eb80986b5f01</hash>
            <hash type="md5">abc</hash>
            <hash type="SHA-256">dup</hash>
            <pieces length="262144" type="sha-1"><hash>a</hash><hash>b</hash></pieces>
            <url location="de" priority="1">ftp://anon:hunter2@ftp.example.org/pub/ubuntu.iso</url>
            <url location="fr" priority="2">https://mirror.example.net/ubuntu.iso</url>
            <url>https://mirror.example.net/again/ubuntu.iso</url>
            <url>not an address</url>
            <metaurl mediatype="torrent">https://example.org/ubuntu.torrent</metaurl>
          </file>
          <file name="notes/readme.txt"><url>http://127.0.0.1/readme.txt</url></file>
          <file name=""><size>1</size></file>
        </metalink>
        """
        let document = try MetalinkDocument.parse(Data(xml.utf8))
        #expect(document.version == 4 && document.files.count == 2)
        let iso = try #require(document.files.first)
        #expect(iso.name == "ubuntu.iso" && iso.length == 3000)
        #expect(iso.hashTypes == ["sha-256", "md5"] && iso.pieceHashType == "sha-1")
        #expect(iso.mirrorCount == 4 && iso.mirrorHosts == ["ftp.example.org", "mirror.example.net"])
        // Klasör kuralları (madde 71) aynı okuyucuyla aynı adları ve boyutları görür.
        #expect(MetalinkFiles.parse(Data(xml.utf8)) == [.init(name: "ubuntu.iso", length: 3000), .init(name: "notes/readme.txt", length: nil)])

        guard case .metalink(let preview) = QuickLookPreview.content(of: Data(xml.utf8), kind: .metalink, fileName: "ubuntu.meta4") else {
            Issue.record("metalink bekleniyordu")
            return
        }
        #expect(preview.title == "ubuntu.meta4" && preview.version == 4 && preview.fileCount == 2)
        #expect(preview.totalSize == 3000 && preview.unknownSizes == 1)
        #expect(preview.hashTypes == ["sha-256", "md5"])
        #expect(preview.published == .date(Date(timeIntervalSince1970: 1_793_276_603)))
        #expect(preview.updated == .text("yesterday"))
        #expect(preview.origin == AddressMask.Masked(text: "https://dl.example.org/•••/•••/•••?token=•••", hidesSomething: true))
        #expect(preview.generator == "MirrorBrain/2.9.2" && preview.publisher == nil)
        let all = "\(preview)"
        for secret in ["hunter2", "anon", "s3cr3t", "0123456789abcdef"] { #expect(!all.contains(secret), "\(secret)") }
        let rows = preview.files.rows
        #expect(rows.map(\.name) == ["ubuntu.iso", "notes", "readme.txt"] && rows.map(\.depth) == [0, 0, 1])
        #expect(rows[0].mirrorCount == 4 && rows[0].mirrorHosts == ["ftp.example.org", "mirror.example.net"])
        #expect(rows[1].isFolder && rows[1].size == nil && rows[2].size == nil && rows[2].mirrorCount == 1)
    }

    @Test func metalink3ShowsTheSameDetails() throws {
        let xml = """
        <?xml version="1.0"?>
        <metalink version="3.0" xmlns="http://www.metalinker.org/" origin="http://example.org/film.metalink"
                  pubdate="Sun, 15 May 2009 12:23:23 GMT" generator="Metalink Editor 2.0">
          <publisher><name>Örnek Yayıncı</name><url>http://example.org</url></publisher>
          <files>
            <file name="film.mkv">
              <size>9000</size>
              <verification>
                <hash type="md5">x</hash><hash type="sha1">y</hash>
                <pieces length="1024" type="sha1"><hash piece="0">z</hash></pieces>
              </verification>
              <resources>
                <url type="http" location="us" preference="100">http://us.example.org/film.mkv</url>
                <url type="ftp">ftp://eu.example.org/film.mkv</url>
                <url type="bittorrent">http://example.org/film.torrent</url>
              </resources>
            </file>
          </files>
        </metalink>
        """
        let preview = try #require(metalinkPreview(xml))
        #expect(preview.version == 3 && preview.fileCount == 1 && preview.totalSize == 9000)
        #expect(preview.hashTypes == ["md5", "sha1"])
        #expect(preview.published == .date(Date(timeIntervalSince1970: 1_242_390_203)))
        #expect(preview.origin == AddressMask.Masked(text: "http://example.org/•••", hidesSomething: true))
        #expect(preview.generator == "Metalink Editor 2.0" && preview.publisher == "Örnek Yayıncı")
        let row = try #require(preview.files.rows.first)
        #expect(row.mirrorCount == 2 && row.mirrorHosts == ["us.example.org", "eu.example.org"] && row.pieceHashType == "sha1")
    }

    // MARK: Düşmanca ve bozuk girdiler

    /// Ana daldaki okuyucu 19 basamaklı bir sayıda Int64'ü taşırıp çöküyordu (SIGTRAP); artık hata verir.
    @Test func nineteenDigitNumbersAreRefusedNotACrash() throws {
        for data in ["d4:infod6:lengthi9999999999999999999e4:name1:xee", "d4:info9999999999999999999:x",
                     "d4:infod6:lengthi-9999999999999999999e4:name1:xee", "d4:infod6:lengthi99999999999999999999999999e4:name1:xee"] {
            #expect(throws: TorrentMetainfo.ParseError.invalid) { try TorrentMetainfo.parse(Data(data.utf8)) }
            var reader = TorrentMetainfo.Reader(bytes: Array(data.utf8))
            #expect(throws: TorrentMetainfo.ParseError.invalid) { try reader.value(depth: 0) }
        }
        // Int64'e sığan en büyük değer okunur; toplam taşmaz.
        let big = BValue.torrent(name: "b", files: [(["a"], Int64.max), (["b"], Int64.max)])
        #expect(try TorrentMetainfo.parse(big).totalSize == Int64.max)
    }

    @Test func truncatedDeepAndOddTorrentsNeverCrash() throws {
        let valid = BValue.torrent(name: "Albüm", files: [(["CD1", "01.flac"], 10), (["02.flac"], 20)], top: [
            ("announce-list", .list([.list([.str("udp://a:1/announce")])])), ("comment", .str("c")), ("url-list", .str("http://s/x")),
        ])
        #expect(torrentPreview(valid) != nil)
        // Her önek: ya okunur ya bozuk sayılır.
        for count in 0..<valid.count {
            let content = QuickLookPreview.content(of: valid.prefix(count), kind: .torrent, fileName: "t.torrent")
            #expect(content == .failure(.damaged(.torrent)), "\(count)")
        }
        let deep = Data("d4:info".utf8) + Data(repeating: UInt8(ascii: "l"), count: 10_000) + Data(repeating: UInt8(ascii: "e"), count: 10_001)
        #expect(throws: TorrentMetainfo.ParseError.tooDeep) { try TorrentMetainfo.parse(deep) }
        let deepTree = Data("d4:infod9:file tree".utf8) + Data(repeating: UInt8(ascii: "d"), count: 0)
            + (0..<70).reduce(into: Data()) { data, _ in data += Data("d1:a".utf8) } + Data("de".utf8)
        #expect(throws: TorrentMetainfo.ParseError.tooDeep) { try TorrentMetainfo.parse(deepTree) }
        // Eksi uzunluklar sıfırdır; geçersiz UTF-8 adlar okunur (yerine � konur); gizli karakterler görünür.
        let odd = BValue.dict([("info", .dict([
            ("files", .list([.dict([("length", .int(-5)), ("path", .list([.bytes(Data([0x66, 0xFF, 0x6F]))]))]),
                             .dict([("length", .int(3)), ("path", .list([.str("fatura\u{202E}fdp.command")]))]),
                             .str("not a file"), .dict([("length", .int(1)), ("path", .list([]))])])),
            ("name", .str("Ad\u{200B}lı")),
        ]))]).data
        let preview = try #require(torrentPreview(odd))
        #expect(preview.fileCount == 2 && preview.totalSize == 3)
        #expect(preview.name == "Ad⟦U+200B⟧lı" && preview.hasDeceptiveNames)
        #expect(preview.files.rows.map(\.name) == ["Ad⟦U+200B⟧lı", "f\u{FFFD}o", "fatura⟦U+202E⟧fdp.command"])
        // Kök sözlük değilse, bilgi sözlüğü yoksa ya da dosyası yoksa bozuktur.
        for broken in ["le", "i3e", "d3:fooi1ee", "d4:infoi1ee", "d4:infod4:name1:xee", "", "d"] {
            #expect(QuickLookPreview.content(of: Data(broken.utf8), kind: .torrent, fileName: "x") == .failure(.damaged(.torrent)), "\(broken)")
        }
    }

    /// Ağaç kuran eski okuyucu 16 MiB'lık bir girdide 475 MB tutuyordu; tarayıcı bilinmeyen değerleri bellek ayırmadan
    /// atlar, yorum ve adres metinleri sınırlıdır.
    @Test func hostileSixteenMebibyteInputsAreReadQuickly() throws {
        // 8 milyon boş sözlük, bilinmeyen bir kök anahtarın listesinde.
        let body = Data(("d1:xl" + String(repeating: "de", count: (TorrentMetainfo.maxFileBytes - 64) / 2) + "e4:infod6:lengthi1e4:name1:xee").utf8)
        #expect(body.count <= TorrentMetainfo.maxFileBytes)
        let started = Date()
        let parsed = try TorrentMetainfo.parse(body)
        #expect(parsed.files.count == 1)
        #expect(Date().timeIntervalSince(started) < 20)

        let comment = String(repeating: "ğ", count: 100_000) + "\n" + String(repeating: "satır\n", count: 1_000)
        let long = BValue.torrent(name: String(repeating: "n", count: 5_000), top: [("comment", .str(comment)),
                                                                                    ("created by", .str(String(repeating: "c", count: 70_000)))])
        let metainfo = try TorrentMetainfo.parse(long)
        #expect((metainfo.comment?.utf8.count ?? 0) <= TorrentMetainfo.maxTextBytes)
        let preview = try #require(torrentPreview(long))
        #expect((preview.comment?.count ?? 0) <= QuickLookPreview.maxCommentLength + 1)
        #expect((preview.creator?.count ?? 0) <= QuickLookPreview.maxShortTextLength * 2 + 1)
        #expect(preview.name.count <= QuickLookPreview.maxTitleLength * 2 + 1)
        let lines = BValue.torrent(name: "l", top: [("comment", .str(String(repeating: "satır\n", count: 300)))])
        #expect(try #require(torrentPreview(lines)).comment?.split(separator: "\n").count == QuickLookPreview.maxCommentLines + 1)
    }

    @Test func hostileMetalinksNeverCrash() throws {
        let laughs = """
        <?xml version="1.0"?><!DOCTYPE lolz [<!ENTITY lol "lol"><!ENTITY lol2 "&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;">
        <!ENTITY lol3 "&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;"><!ENTITY lol4 "&lol3;&lol3;&lol3;&lol3;&lol3;&lol3;&lol3;&lol3;&lol3;&lol3;">
        <!ENTITY lol5 "&lol4;&lol4;&lol4;&lol4;&lol4;&lol4;&lol4;&lol4;&lol4;&lol4;"><!ENTITY lol6 "&lol5;&lol5;&lol5;&lol5;&lol5;&lol5;&lol5;&lol5;&lol5;&lol5;">
        <!ENTITY lol7 "&lol6;&lol6;&lol6;&lol6;&lol6;&lol6;&lol6;&lol6;&lol6;&lol6;"><!ENTITY lol8 "&lol7;&lol7;&lol7;&lol7;&lol7;&lol7;&lol7;&lol7;&lol7;&lol7;">
        <!ENTITY lol9 "&lol8;&lol8;&lol8;&lol8;&lol8;&lol8;&lol8;&lol8;&lol8;&lol8;">]>
        <metalink xmlns="urn:ietf:params:xml:ns:metalink"><file name="&lol9;"><size>1</size></file></metalink>
        """
        let started = Date()
        #expect(throws: MetalinkDocument.ParseError.unsupported) { try MetalinkDocument.parse(Data(laughs.utf8)) }
        #expect(Date().timeIntervalSince(started) < 5)
        #expect(MetalinkFiles.parse(Data(laughs.utf8)).isEmpty)
        let external = #"<?xml version="1.0"?><!DOCTYPE m [<!ENTITY x SYSTEM "file:///etc/hosts">]><metalink><file name="&x;"/></metalink>"#
        #expect(throws: MetalinkDocument.ParseError.unsupported) { try MetalinkDocument.parse(Data(external.utf8)) }
        let utf16 = Data([0xFF, 0xFE]) + #"<metalink xmlns="urn:ietf:params:xml:ns:metalink"><file name="a"/></metalink>"#.data(using: .utf16LittleEndian)!
        #expect(throws: MetalinkDocument.ParseError.unsupported) { try MetalinkDocument.parse(utf16) }

        let valid = #"<metalink xmlns="urn:ietf:params:xml:ns:metalink"><file name="a.iso"><size>5</size><url>http://m.example.org/a.iso</url></file></metalink>"#
        #expect(metalinkPreview(valid) != nil)
        for count in stride(from: 0, to: valid.utf8.count, by: 3) {
            let content = QuickLookPreview.content(of: Data(valid.utf8.prefix(count)), kind: .metalink, fileName: "x.meta4")
            #expect(content == .failure(.damaged(.metalink)), "\(count)")
        }
        // Bir <file> içindeki daha derin bir <file> dıştakini bitirmez.
        let nested = #"<metalink xmlns="urn:ietf:params:xml:ns:metalink"><file name="a"><size>5</size><x><file name="b"><size>9</size></file></x></file></metalink>"#
        #expect(try MetalinkDocument.parse(Data(nested.utf8)).files == [MetalinkDocument.File(name: "a", length: 5)])
        let notMetalink = #"<rss><file name="a"/></rss>"#
        #expect(throws: MetalinkDocument.ParseError.invalid) { try MetalinkDocument.parse(Data(notMetalink.utf8)) }
        let deep = "<metalink>" + String(repeating: "<a>", count: 100) + String(repeating: "</a>", count: 100) + "</metalink>"
        #expect(throws: MetalinkDocument.ParseError.tooLarge) { try MetalinkDocument.parse(Data(deep.utf8)) }
        var invalidUTF8 = Data(#"<metalink xmlns="urn:ietf:params:xml:ns:metalink"><file name="a"#.utf8)
        invalidUTF8 += Data([0xFF, 0xFE, 0x80]) + Data(#""/></metalink>"#.utf8)
        #expect(QuickLookPreview.content(of: invalidUTF8, kind: .metalink, fileName: "x") == .failure(.damaged(.metalink)))

        // Uzun metinler ve çok sayıda yansı, özet türü sınırlıdır; yansılar yine de sayılır.
        let hosts = (0..<50).map { "<url>http://m\($0).example.org/a</url><hash type=\"t\($0)\">x</hash>" }.joined()
        let huge = #"<metalink xmlns="urn:ietf:params:xml:ns:metalink"><generator>"# + String(repeating: "g", count: 100_000)
            + "</generator><file name=\"a\">\(hosts)<url>http://" + String(repeating: "h", count: 200_000) + "/x</url></file></metalink>"
        let document = try MetalinkDocument.parse(Data(huge.utf8))
        #expect((document.generator?.count ?? 0) <= MetalinkDocument.maxTextLength)
        let file = try #require(document.files.first)
        #expect(file.mirrorCount == 51 && file.mirrorHosts.count == MetalinkDocument.maxHosts && file.hashTypes.count == MetalinkDocument.maxHashTypes)
    }

    @Test func metalinkFileLimitIsEnforced() throws {
        let files = String(repeating: #"<file name="a"/>"#, count: MetalinkDocument.maxFiles + 1)
        let xml = #"<metalink xmlns="urn:ietf:params:xml:ns:metalink">"# + files + "</metalink>"
        #expect(throws: MetalinkDocument.ParseError.tooLarge) { try MetalinkDocument.parse(Data(xml.utf8), detailedFiles: 0) }
        #expect(MetalinkFiles.parse(Data(xml.utf8)).isEmpty)
    }

    // MARK: Dosyadan okuma

    @Test func previewsAreLoadedFromFilesWithLimits() throws {
        let workspace = try Workspace("QuickLookPreview")
        let torrent = BValue.torrent(name: "dosya.bin", length: 42)
        let metalink = Data(#"<metalink xmlns="urn:ietf:params:xml:ns:metalink"><file name="a.iso"><size>5</size></file></metalink>"#.utf8)
        func load(_ name: String, _ data: Data) throws -> QuickLookPreview.Content {
            QuickLookPreview.load(try workspace.write(name, data))
        }
        guard case .torrent(let preview) = try load("a.torrent", torrent) else { Issue.record("torrent"); return }
        #expect(preview.name == "dosya.bin" && preview.totalSize == 42)
        guard case .metalink(let fromMeta4) = try load("a.meta4", metalink) else { Issue.record("meta4"); return }
        #expect(fromMeta4.title == "a.meta4" && fromMeta4.totalSize == 5)
        guard case .metalink = try load("a.metalink", metalink) else { Issue.record("metalink"); return }
        // Bilinmeyen uzantıda tür içerikten anlaşılır.
        guard case .metalink = try load("a.xml", metalink), case .torrent = try load("adsız", torrent) else { Issue.record("sniff"); return }
        // Uzantısı torrent olan XML bozuk bir torrenttir.
        #expect(try load("x.torrent", metalink) == .failure(.damaged(.torrent)))
        #expect(try load("empty.meta4", Data()) == .failure(.damaged(.metalink)))
        #expect(QuickLookPreview.load(try workspace.mkdir("klasör.torrent")) == .failure(.unreadable))
        #expect(QuickLookPreview.load(workspace.url("yok.torrent")) == .failure(.unreadable))
        // Sınırdan büyük dosya okunmaz (seyrek dosya: diskte yer tutmaz).
        let large = workspace.url("büyük.torrent")
        FileManager.default.createFile(atPath: large.path, contents: torrent)
        let handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: UInt64(TorrentMetainfo.maxFileBytes + 1))
        try handle.close()
        #expect(QuickLookPreview.load(large) == .failure(.tooLarge))
        // Simgesel bağ çözülür.
        let link = workspace.url("bağ.torrent")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: workspace.url("a.torrent"))
        guard case .torrent = QuickLookPreview.load(link) else { Issue.record("bağ"); return }
    }

    // MARK: Eski okuyucuyla karşılaştırma

    /// Ağaç kurmadan okuyan `Scanner`, ana daldaki ağaç kuran okuyucuyla (`Reader` üzerinde aynı kurallar) aynı sonucu verir:
    /// geçerli torrentlerde ad, dosyalar ve sıraları, bilgi özeti ve özel bayrak birebir; rastgele bozulmuş baytlarda ikisi
    /// birlikte okur ya da birlikte reddeder (yalnızca v2 ağacında sıra karşılaştırılmaz: eski okuyucu anahtarları sıralıyordu).
    @Test func scannerMatchesTheTreeReader() throws {
        var samples: [Data] = [
            BValue.torrent(name: "tek.iso", length: 50_000),
            BValue.torrent(name: "albüm", files: [(["1.flac"], 10), (["Disk 2", "2.flac"], 20), ([".pad", "8"], 3)], isPrivate: true),
            Data("d4:infod9:file treed1:ad1:cd0:d6:lengthi7eeee1:bd0:d6:lengthi5eeee12:meta versioni2e4:name1:t7:privatei1eee".utf8),
            Data("d4:infod9:file treed1:td0:d6:lengthi7eeee12:meta versioni2e4:name1:tee".utf8),
            BValue.dict([("info", .dict([("files", .list([.dict([("length", .int(4)), ("path", .list([.str("a")])), ("path.utf-8", .list([.str("ä")]))])])),
                                         ("name", .str("n")), ("name.utf-8", .str("ñ"))]))]).data,
            BValue.dict([("info", .dict([("name", .str("x")), ("length", .int(1))])), ("info", .dict([("name", .str("y")), ("length", .int(2))]))]).data,
            BValue.dict([("info", .dict([("files", .str("bad")), ("length", .int(9)), ("name", .str("z"))]))]).data,
            // Tek öğesi boş olan v1 yolu "ad/" olur; v2 ağacının en üstündeki dosya yalnızca addır.
            BValue.dict([("info", .dict([("files", .list([.dict([("length", .int(1)), ("path", .list([.str("")]))])])), ("name", .str("e"))]))]).data,
            Data("d4:infod9:file treed0:d6:lengthi3eee12:meta versioni2e4:name1:nee".utf8),
        ]
        samples.append(try TorrentMetainfo.rewritingTopLevel(of: samples[1], trackers: [["udp://a:1/announce"]], comment: "c"))
        for sample in samples {
            let scanned = try TorrentMetainfo.parse(sample)
            let reference = try Self.referenceParse(sample)
            #expect(scanned.name == reference.name && scanned.infoHash == reference.infoHash && scanned.isPrivate == reference.isPrivate)
            #expect(scanned.files == reference.files)
        }
        // Rastgele bozulmalar, madde 135'in ortak tohumuyla (`FuzzSeed`, kaydırma `torrentDifferential`; başarısızlık iletisi
        // tohumu ve yeniden üretme komutunu yazar). Madde 123'ün üç işlemine (değiştir, ekle, sil) parça yineleme, kesme, başka
        // örnekten parça ekleme, takas, bit çevirme ve sayı, uzunluk ve derinlik bombaları eklendi; örnekler de çoğaldı.
        samples += FuzzDocumentTests.torrentSamples()
        let alphabet = Array("ldie0123456789:-x".utf8)
        let donors = samples.map { [UInt8]($0) }
        let bombs = ["i99999999999999999999e", "i-0e", "i-e", "18446744073709551616:", String(repeating: "l", count: 66), "4:info",
                     "9:file treed", "12:meta versioni2e", "6:lengthi", "4:path", "10:path.utf-8", "9:name.utf-8"].map { Array($0.utf8) }
        var run = FuzzRun("scannerMatchesTheTreeReader", .torrentDifferential)
        var agreed = 0
        run.loop(4_000) { run in
            let bytes = run.random.mutate(donors[run.iteration % donors.count], alphabet: alphabet, donors: donors, bombs: bombs,
                                          operations: 1 + run.random.below(3))
            let data = Data(bytes)
            let scanned = try? TorrentMetainfo.parse(data)
            let reference = try? Self.referenceParse(data)
            run.check((scanned == nil) == (reference == nil), "scanner \(scanned == nil ? "refused" : "read"), tree reader "
                      + "\(reference == nil ? "refused" : "read"): \(fuzzPreview(bytes, limit: 400))")
            guard let scanned, let reference else { return }
            agreed += 1
            run.check(scanned.name == reference.name && scanned.infoHash == reference.infoHash && scanned.isPrivate == reference.isPrivate,
                      "name, hash or private flag: \(fuzzPreview(bytes, limit: 400))")
            run.check(scanned.files.sorted { $0.path < $1.path || ($0.path == $1.path && $0.length < $1.length) }
                      == reference.files.sorted { $0.path < $1.path || ($0.path == $1.path && $0.length < $1.length) },
                      "files: \(fuzzPreview(bytes, limit: 400))")
        }
        #expect(agreed > 100, run.comment("only \(agreed) mutations were read by both"))
    }

    /// Ana daldaki `TorrentMetainfo.parse` (değer ağacı kurarak), karşılaştırma için.
    static func referenceParse(_ data: Data) throws -> TorrentMetainfo {
        typealias Bencode = TorrentMetainfo.Bencode
        var reader = TorrentMetainfo.Reader(bytes: [UInt8](data))
        guard case .dictionary(let root) = try reader.value(depth: 0) else { throw TorrentMetainfo.ParseError.invalid }
        guard let infoValue = root["info"], case .dictionary(let info) = infoValue else { throw TorrentMetainfo.ParseError.noInfo }
        let name = info["name.utf-8"]?.text ?? info["name"]?.text ?? ""
        var files: [TorrentMetainfo.File] = []
        if case .list(let list)? = info["files"] {
            for item in list {
                guard case .dictionary(let file) = item else { continue }
                guard case .list(let components)? = file["path.utf-8"] ?? file["path"] else { continue }
                let parts = components.compactMap(\.text)
                guard !parts.isEmpty else { continue }
                files.append(.init(path: ([name] + parts).joined(separator: "/"), length: max(0, file["length"]?.integer ?? 0)))
            }
        } else if let length = info["length"]?.integer {
            files = [.init(path: name, length: max(0, length))]
        } else if case .dictionary(let tree)? = info["file tree"] {
            func walk(_ node: [String: Bencode], _ prefix: [String]) {
                for key in node.keys.sorted() {
                    guard case .dictionary(let child)? = node[key] else { continue }
                    if key.isEmpty {
                        files.append(.init(path: prefix.joined(separator: "/"), length: max(0, child["length"]?.integer ?? 0)))
                    } else {
                        walk(child, prefix + [key])
                    }
                }
            }
            walk(tree, [name])
            if files.count == 1, files[0].path == "\(name)/\(name)" { files[0].path = name }
        }
        guard !files.isEmpty else { throw TorrentMetainfo.ParseError.noInfo }
        let hash = reader.infoRange.map { Insecure.SHA1.hash(data: data[data.startIndex + $0.lowerBound..<data.startIndex + $0.upperBound]) }
            .map { $0.map { String(format: "%02x", $0) }.joined() }
        return TorrentMetainfo(name: name, files: files, infoHash: info["meta version"]?.integer == 2 && info["pieces"] == nil ? nil : hash,
                               isPrivate: info["private"]?.integer == 1)
    }

    // MARK: Paket bildirimleri

    /// Eklentinin önizlediği türler, uygulamanın .torrent, .metalink ve .meta4 için bildirdiği türlerin tam listesidir
    /// (`verify_bundle.sh` aynı şeyi paket üzerinde denetler).
    @Test func extensionPreviewsExactlyTheAppsTypes() throws {
        func plist(_ path: String) throws -> [String: Any] {
            let data = try Data(contentsOf: packageRoot.appendingPathComponent(path))
            return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        }
        let app = try plist("Support/Info.plist")
        let declared = ((app["UTImportedTypeDeclarations"] as? [[String: Any]] ?? []) + (app["UTExportedTypeDeclarations"] as? [[String: Any]] ?? []))
            .filter { declaration in
                let tags = (declaration["UTTypeTagSpecification"] as? [String: Any])?["public.filename-extension"] as? [String] ?? []
                return !Set(tags).isDisjoint(with: ["torrent", "metalink", "meta4"])
            }
            .compactMap { $0["UTTypeIdentifier"] as? String }
        #expect(Set(declared) == ["org.bittorrent.torrent", "org.metalinker.metalink"])
        let appex = try plist("Support/QuickLook-Info.plist")
        let extensionInfo = try #require(appex["NSExtension"] as? [String: Any])
        let attributes = try #require(extensionInfo["NSExtensionAttributes"] as? [String: Any])
        let supported = try #require(attributes["QLSupportedContentTypes"] as? [String])
        #expect(supported.sorted() == declared.sorted())
        #expect(extensionInfo["NSExtensionPointIdentifier"] as? String == "com.apple.quicklook.preview")
        #expect(extensionInfo["NSExtensionPrincipalClass"] as? String == "DescarcatorPreviewViewController")
        #expect(appex["CFBundleIdentifier"] as? String == "\(app["CFBundleIdentifier"] as? String ?? "").QuickLook")
        #expect(appex["LSMinimumSystemVersion"] as? String == app["LSMinimumSystemVersion"] as? String)
        #expect(Set(appex["CFBundleLocalizations"] as? [String] ?? []) == Set(AppLanguage.supportedCodes))
        // Sürüm yalnızca uygulamada tutulur; build_app.sh eklentiye yazar.
        #expect(appex["CFBundleVersion"] == nil && appex["CFBundleShortVersionString"] == nil)
        let entitlements = try plist("Support/QuickLook.entitlements")
        #expect(Set(entitlements.keys) == ["com.apple.security.app-sandbox", "com.apple.security.files.user-selected.read-only"])
        #expect(entitlements.values.allSatisfy { ($0 as? Bool) == true })
    }

    /// Eklentinin adı her dilde kendi dosyasındadır, uygulamanın adından farklıdır ve çevrilmiştir.
    @Test func extensionNameIsLocalized1to1() throws {
        var names: [String: String] = [:]
        for code in AppLanguage.supportedCodes {
            let url = packageRoot.appendingPathComponent("Resources/QuickLook/\(code).lproj/InfoPlist.strings")
            let table = try #require(StringTable.load(contentsOf: url), "\(code)")
            #expect(Set(table.keys) == ["CFBundleDisplayName", "CFBundleName"], "\(code)")
            let name = try #require(table["CFBundleDisplayName"])
            #expect(name == table["CFBundleName"] && name.hasPrefix("Descarcator ") && name != "Descarcator", "\(code)")
            names[code] = name
        }
        #expect(Set(names.values).count == AppLanguage.supportedCodes.count)
    }

    // MARK: Yardımcılar

    private func torrentPreview(_ data: Data) -> TorrentPreview? {
        if case .torrent(let preview) = QuickLookPreview.content(of: data, kind: .torrent, fileName: "t.torrent") { return preview }
        return nil
    }

    private func metalinkPreview(_ xml: String) -> MetalinkPreview? {
        if case .metalink(let preview) = QuickLookPreview.content(of: Data(xml.utf8), kind: .metalink, fileName: "m.metalink") { return preview }
        return nil
    }
}
