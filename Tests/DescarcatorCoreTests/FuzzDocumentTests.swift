// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore
@testable import DescarcatorShared

/// Madde 135: dışarıdan gelen belgelerin tohumlu bulanıklık testleri (.torrent ve bencode, Metalink, Hızlı Bakış'ın önizleme
/// modeli). Her test `FuzzSeed.master`'a kendi kaydırmasını ekler; bir başarısızlık iletisi tohumu, yinelemeyi ve yeniden
/// üretme komutunu yazar. Ağaç kuran eski okuyucuyla karşılaştırma `QuickLookPreviewTests.scannerMatchesTheTreeReader`'dadır
/// (madde 123'ün testi, buradaki üreteçle genişletildi); burada sonuçların sınırları ve yeniden yazmanın gidiş-dönüşü denetlenir.
@Suite struct FuzzDocumentTests {
    // MARK: Torrentler

    /// Gerçeğe benzeyen torrentler: tek ve çok dosyalı v1, v2 ağacı, karma, izleyici katmanları, web kaynakları, yorum,
    /// gizli ve yön değiştiren karakterli adlar.
    static func torrentSamples() -> [Data] {
        let tiers: BValue = .list([.list([.str("https://tracker.example.org/abcdef0123456789abcd/announce"), .str("udp://t.example:6969")]),
                                   .list([.str("http://u:p@private.example/announce.php?passkey=0123456789abcdef")])])
        return [
            BValue.torrent(name: "ubuntu.iso", length: 6_114_656_256, pieceLength: 262_144, pieces: 4, top: [
                ("announce", .str("https://torrent.ubuntu.com/announce")), ("announce-list", tiers), ("comment", .str("Ubuntu\r\nline 2\tx")),
                ("created by", .str("mktorrent 1.1")), ("creation date", .int(1_776_000_000)),
                ("url-list", .list([.str("https://mirror.example.net/ubuntu.iso"), .str("ftp://f.example/x")])),
            ]),
            BValue.torrent(name: "albüm \u{202E}3pm.exe", files: [(["Disk 1", "01.flac"], 10), (["Disk 2", "02.flac"], 20), ([".pad", "8"], 3),
                                                               (["a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l.txt"], 1)],
                           isPrivate: true, top: [("announce", .str("udp://t.example:1/announce"))]),
            Data("d4:infod9:file treed1:ad1:cd0:d6:lengthi7eeee1:bd0:d6:lengthi5eeee12:meta versioni2e4:name1:t12:piece lengthi16384e7:privatei1eee".utf8),
            Data("d4:infod9:file treed1:td0:d6:lengthi7eeee12:meta versioni2e4:name1:t6:pieces20:aaaaaaaaaaaaaaaaaaaaee".utf8),
            BValue.dict([("info", .dict([("files", .list([.dict([("length", .int(4)), ("path", .list([.str("a")])), ("path.utf-8", .list([.str("ä")]))])])),
                                         ("name", .str("n")), ("name.utf-8", .str("ñ"))]))]).data,
            BValue.dict([("httpseeds", .list([.str("http://seed.example.net/s"), .int(3)])), ("info", .dict([("length", .int(-5)), ("name", .str(""))]))]).data,
        ]
    }

    /// Bozulmuş torrentlerde okuyucunun sınırları ve önizleme modelinin kuralları; okunan her torrentin izleyicileri
    /// yeniden yazılınca bilgi özeti değişmez ve yeniden yazma kendisiyle aynıdır.
    @Test func torrentLimitsHoldOnMutatedFiles() {
        var run = FuzzRun("torrentLimitsHoldOnMutatedFiles", .torrentInvariants)
        let samples = Self.torrentSamples().map { [UInt8]($0) }
        let alphabet = Array("ldie0123456789:-x".utf8) + [0, 0xFF, 0xC3]
        let bombs = ["i99999999999999999999e", "i-0e", "i03e", "99999999999:", "18446744073709551616:", String(repeating: "l", count: 70),
                     "d4:infod", "4:name", "5:files", "6:lengthi", "12:piece length", "6:pieces", "13:announce-list", "8:url-list",
                     "7:comment", "10:created by", "13:creation date", "i32503680001e", "7:privatei1e", "12:meta versioni2e", "9:file tree"]
            .map { Array($0.utf8) }
        var parsed = 0
        run.loop(2_500) { run in
            var bytes = run.random.pick(samples)
            if run.iteration % 10 != 0 {
                bytes = run.random.mutate(bytes, alphabet: alphabet, donors: samples, bombs: bombs, operations: 1 + run.random.below(3))
            }
            let data = Data(bytes)
            let result = run.timed(1, "parse") { try? TorrentMetainfo.parse(data) }
            guard let metainfo = result else { return }
            parsed += 1
            run.check(!metainfo.files.isEmpty && metainfo.files.count <= TorrentMetainfo.maxFiles, "files \(metainfo.files.count)")
            run.check(metainfo.files.allSatisfy { $0.length >= 0 } && metainfo.totalSize >= 0, "negative sizes")
            run.check(metainfo.trackers.joined().count <= TorrentMetainfo.maxAddresses && metainfo.webSeeds.count <= TorrentMetainfo.maxAddresses,
                      "addresses \(metainfo.trackers.joined().count) \(metainfo.webSeeds.count)")
            run.check((metainfo.comment?.utf8.count ?? 0) <= TorrentMetainfo.maxTextBytes
                      && (metainfo.createdBy?.utf8.count ?? 0) <= TorrentMetainfo.maxTextBytes, "text over its limit")
            run.check(metainfo.pieceLength.map { $0 > 0 } ?? true && metainfo.pieceCount.map { $0 >= 0 } ?? true, "piece numbers")
            run.check(metainfo.infoHash.map { $0.count == 40 && $0.allSatisfy { "0123456789abcdef".contains($0) } } ?? true,
                      "hash \(metainfo.infoHash ?? "")")
            // Önizleme: satır, adres ve metin sınırları; görünen adlarda gizli karakter kalmaz.
            let preview = TorrentPreview(metainfo)
            run.check(preview.files.rows.count <= QuickLookPreview.maxRows && preview.files.rows.count + preview.files.more >= metainfo.files.count,
                      "rows \(preview.files.rows.count)+\(preview.files.more) for \(metainfo.files.count)")
            run.check(preview.trackers.shown.count <= QuickLookPreview.maxAddresses && preview.webSeeds.shown.count <= QuickLookPreview.maxAddresses,
                      "shown addresses")
            for address in preview.trackers.shown + preview.webSeeds.shown {
                run.check(address.count <= AddressMask.maxLength && !OpenSafety.hasDeceptiveCharacters(address), "address \(fuzzPreview(address))")
            }
            for text in [preview.name] + preview.files.rows.map(\.name) + [preview.creator, preview.comment].compactMap({ $0 }) {
                run.check(!OpenSafety.hasDeceptiveCharacters(text.replacingOccurrences(of: "\n", with: " ")), "visible text \(fuzzPreview(text))")
            }
            run.check(preview.name.count <= 2 * QuickLookPreview.maxTitleLength + 1, "title \(preview.name.count)")
            run.check(preview.files.rows.allSatisfy { $0.name.count <= 2 * QuickLookPreview.maxNameLength + 1 }, "row name length")
            run.check((preview.comment?.split(separator: "\n", omittingEmptySubsequences: false).count ?? 0) <= QuickLookPreview.maxCommentLines + 1,
                      "comment lines")
            // Yeniden yazma: bilgi sözlüğü bayt bayt kalır, izleyiciler ve yorum verilendir, ikinci yazma ilkinin aynısıdır.
            let tiers = (0..<run.random.below(3)).map { _ in (0..<1 + run.random.below(3)).map { _ in "udp://t\(run.random.below(99)).example:1/announce" } }
            let comment = run.random.chance(50) ? "" : "  yorum \(run.random.below(1000))  "
            guard let rewritten = try? TorrentMetainfo.rewritingTopLevel(of: data, trackers: tiers, comment: comment) else { return }
            let again = try? TorrentMetainfo.rewritingTopLevel(of: rewritten, trackers: tiers, comment: comment)
            run.check(again == rewritten, "rewriting twice differs")
            guard let reparsed = try? TorrentMetainfo.parse(rewritten) else { return run.check(false, "the rewritten torrent does not parse") }
            run.check(reparsed.infoHash == metainfo.infoHash && reparsed.files == metainfo.files && reparsed.name == metainfo.name,
                      "rewrite changed the info dictionary")
            // Okuyucu aynı adresi bir kez tutar (katmanlar arasında da) ve boşalan katmanı atar.
            var seen = Set<String>()
            let expected = tiers.map { $0.filter { seen.insert($0).inserted } }.filter { !$0.isEmpty }
            run.check(reparsed.trackers == (expected.joined().count > 1 ? expected : expected.isEmpty ? [] : [[expected[0][0]]]),
                      "trackers \(reparsed.trackers) vs \(tiers)")
            run.check(reparsed.comment == (comment.isEmpty ? metainfo.comment : comment.trimmingCharacters(in: .whitespaces)),
                      "comment \(reparsed.comment ?? "nil")")
        }
        #expect(parsed > 300, run.comment("only \(parsed) mutated torrents parsed: the mutations no longer reach the reader"))
    }

    /// Sınır bombaları: 64 düzeyden derin iç içe değerler reddedilir, 16 MiB'lık boş liste dizisi ve dev uzunluklar kısa
    /// sürede ve az bellekle okunur (alt süreçte ölçülür: öbür testlerin belleği karışmaz).
    @Test func bencodeBombsStayBoundedInTimeAndMemory() async {
        var run = FuzzRun("bencodeBombsStayBoundedInTimeAndMemory", .bencodeBombs)
        // Derinlik: tam sınırda okunur, bir fazlası `.tooDeep`.
        for depth in [TorrentMetainfo.maxDepth - 3, TorrentMetainfo.maxDepth + 1, 10_000] {
            let nested = "d4:infod6:lengthi1e4:name1:x5:extra" + String(repeating: "l", count: depth) + String(repeating: "e", count: depth) + "ee"
            let result = run.timed(1, "depth \(depth)") { Result { try TorrentMetainfo.parse(Data(nested.utf8)) } }
            switch result {
            case .success: run.check(depth < TorrentMetainfo.maxDepth, "depth \(depth) parsed")
            case .failure(let error): run.check(depth >= TorrentMetainfo.maxDepth && error as? TorrentMetainfo.ParseError == .tooDeep, "depth \(depth): \(error)")
            }
        }
        // Rastgele bomba biçimleri: hiçbiri bir saniyeden uzun sürmez.
        run.loop(40) { run in
            let unit = run.random.pick(["le", "de", "i1e", "0:", "1:a", "l0:e", "d1:ai1ee", "li1ei2ee"])
            let count = 1 + run.random.below(200_000)
            let body = String(repeating: unit, count: count)
            let data = Data(("d4:infod6:lengthi1e4:name1:x5:extral" + body + "eee").utf8)
            _ = run.timed(2, "bomb \(unit) x\(count)") { try? TorrentMetainfo.parse(data) }
        }
        await #expect(processExitsWith: .success, run.comment("memory bombs")) {
            // 8 MiB'lık bombalar: 4 milyon boş liste, 400 000 dosya (sınırın iki katı), 8 MiB'lık tek yorum.
            let budget: UInt64 = 200 << 20
            let before = fuzzFootprint()
            let empties = Data(("d4:infod6:lengthi1e4:name1:x5:extral" + String(repeating: "le", count: 4_000_000) + "eee").utf8)
            _ = try? TorrentMetainfo.parse(empties)
            let files = Data(("d4:infod5:filesl" + String(repeating: "d6:lengthi1e4:pathl1:aee", count: 400_000) + "e4:name1:xee").utf8)
            if let many = try? TorrentMetainfo.parse(files), many.files.count > TorrentMetainfo.maxFiles { exit(2) }
            let text = Data(("d7:comment8388608:" + String(repeating: "c", count: 8_388_608) + "4:infod6:lengthi1e4:name1:xee").utf8)
            let comment = try? TorrentMetainfo.parse(text).comment
            guard (comment?.utf8.count ?? 0) <= TorrentMetainfo.maxTextBytes else { exit(3) }
            let grown = fuzzFootprint() &- before
            exit(grown > budget ? 4 : 0)
        }
    }

    // MARK: Metalink

    /// Gerçeğe benzeyen Metalink 3 ve 4 belgeleri: yansılar, özetler, parça özetleri, yayıncı, iç içe dosya, ad alanı önekleri.
    static let metalinkSamples: [String] = [
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <metalink xmlns="urn:ietf:params:xml:ns:metalink"><generator>mirrorbrain/2.19</generator><origin dynamic="true">https://dl.example.org/a.meta4?key=s3cr3t</origin>
        <published>2026-10-29T10:11:12Z</published><publisher><name>Örnek \u{202E}fdp.exe</name></publisher>
        <file name="ubuntu-26.04.iso"><size>6114656256</size><hash type="sha-256">aa</hash><hash type="SHA-1">bb</hash>
        <pieces length="262144" type="sha-256"><hash>cc</hash><hash>dd</hash></pieces>
        <url location="de" priority="1">https://mirror1.example.de/ubuntu.iso</url><url>ftp://user:pw@ftp.example.com/ubuntu.iso</url>
        <metaurl mediatype="torrent">https://torrent.example/x.torrent</metaurl></file>
        <file name="notes/readme.txt"><size>-3</size></file></metalink>
        """,
        """
        <?xml version="1.0"?>
        <metalink version="3.0" xmlns="http://www.metalinker.org/" pubdate="Thu, 29 Oct 2026 10:11:12 GMT" generator="g">
        <files><file name="a.zip"><size>42</size><verification><hash type="md5">ee</hash></verification>
        <resources><url type="http">http://a.example/a.zip</url><url type="bittorrent">http://a.example/a.torrent</url>
        <url type="ftp">ftp://b.example/a.zip</url></resources></file><file name=""><size>1</size></file></files></metalink>
        """,
        """
        <ml:metalink xmlns:ml="urn:ietf:params:xml:ns:metalink"><ml:file name="x"><ml:size>5</ml:size><ml:file name="inner"/></ml:file></ml:metalink>
        """,
    ]

    /// Rastgele öğe ağaçları ve bozulmuş gerçek belgeler: okuyucunun sınırları, `MetalinkFiles` ile tutarlılık, önizleme
    /// kuralları; DTD ve varlık bildirimleri her yazımda reddedilir (dış varlık hiçbir zaman okunmaz).
    @Test func metalinkLimitsHoldOnRandomAndMutatedDocuments() {
        var run = FuzzRun("metalinkLimitsHoldOnRandomAndMutatedDocuments", .metalink)
        let samples = Self.metalinkSamples.map { [UInt8]($0.utf8) }
        let alphabet = Array("<>/=\"' metalinkfilesizehashurl:&;#x0".utf8)
        let bombs = ["<!DOCTYPE m [<!ENTITY a \"aaaa\">]>", "&a;", "&#0;", "&#x110000;", "<![CDATA[", "]]>", "<?xml version=\"1.1\"?>",
                     "<file name=\"\u{202E}x\">", "<size>99999999999999999999</size>", "<hash type=\"\(String(repeating: "x", count: 40))\">",
                     "\u{FEFF}", "\u{0000}", String(repeating: "<file name=\"f\">", count: 40)].map { Array($0.utf8) }
        var parsed = 0
        run.loop(1_500) { run in
            let bytes = run.random.chance(50)
                ? run.random.mutate(run.random.pick(samples), alphabet: alphabet, donors: samples, bombs: bombs, operations: 1 + run.random.below(5))
                : Array(Self.randomMetalink(&run.random).utf8)
            let data = Data(bytes)
            let result = run.timed(1, "parse \(fuzzPreview(bytes))") { Result { try MetalinkDocument.parse(data) } }
            let quick = MetalinkFiles.parse(data)
            guard case .success(let document) = result else {
                run.check(quick.isEmpty, "MetalinkFiles read a document the reader refused")
                return
            }
            parsed += 1
            run.check(document.files.count <= MetalinkDocument.maxFiles, "files")
            run.check(quick == document.files.map { MetalinkFiles.File(name: $0.name, length: $0.length) }, "MetalinkFiles differs")
            for file in document.files {
                run.check(!file.name.isEmpty && (file.length ?? 0) >= 0, "file \(fuzzPreview(file.name)) \(file.length ?? 0)")
                run.check(file.hashTypes.count <= MetalinkDocument.maxHashTypes && file.mirrorHosts.count <= MetalinkDocument.maxHosts
                          && file.mirrorHosts.count <= file.mirrorCount, "hash types or hosts")
                run.check(file.mirrorHosts.allSatisfy { AddressMask.host(of: "https://\($0)/") == $0 }, "mirror host \(file.mirrorHosts)")
                run.check((file.hashTypes + [file.pieceHashType].compactMap { $0 }).allSatisfy { $0.count <= 32 && $0 == $0.lowercased() },
                          "hash type names")
            }
            for text in [document.published, document.updated, document.origin, document.generator, document.publisher].compactMap({ $0 }) {
                run.check(text.count <= MetalinkDocument.maxTextLength, "text \(text.count)")
            }
            let preview = MetalinkPreview(document, fileName: "a.meta4")
            run.check(preview.files.rows.count <= QuickLookPreview.maxRows, "rows")
            run.check(preview.files.rows.allSatisfy { !OpenSafety.hasDeceptiveCharacters($0.name) }, "row names")
            run.check([preview.generator, preview.publisher].compactMap { $0 }.allSatisfy { !OpenSafety.hasDeceptiveCharacters($0) }, "texts")
            if let origin = preview.origin {
                run.check(origin.text.count <= AddressMask.maxLength && !OpenSafety.hasDeceptiveCharacters(origin.text), "origin \(origin.text)")
            }
        }
        #expect(parsed > 100, run.comment("only \(parsed) documents parsed"))
        // DTD, iç ve dış varlıklar ("milyar kahkaha", XXE) her yazımda reddedilir ve hiçbir dosya okunmaz.
        let secretFile = FileManager.default.temporaryDirectory.appendingPathComponent("descarcator-fuzz-xxe-\(UUID().uuidString)")
        try? Data("XXE-SECRET-CONTENT".utf8).write(to: secretFile)
        defer { try? FileManager.default.removeItem(at: secretFile) }
        let laughs = "<!ENTITY a \"aaaaaaaaaa\"><!ENTITY b \"&a;&a;&a;&a;&a;&a;&a;&a;&a;&a;\"><!ENTITY c \"&b;&b;&b;&b;&b;&b;&b;&b;&b;&b;\">"
        for prefix in ["", "\u{FEFF}", "<?xml version=\"1.0\"?>\n", "  \n"] {
            for declaration in ["<!DOCTYPE metalink [\(laughs)]>", "<!DOCTYPE metalink [<!ENTITY x SYSTEM \"\(secretFile.absoluteString)\">]>",
                                "<!DOCTYPE metalink SYSTEM \"\(secretFile.absoluteString)\">"] {
                let xml = prefix + declaration + "<metalink xmlns=\"urn:ietf:params:xml:ns:metalink\"><file name=\"&x;&c;\"><size>1</size></file></metalink>"
                let outcome = Result { try MetalinkDocument.parse(Data(xml.utf8)) }
                if case .success(let document) = outcome {
                    #expect(!document.files.contains { $0.name.contains("XXE") || $0.name.contains("aaaa") }, run.comment("entity expanded"))
                    Issue.record(run.comment("a document with a DTD was read: \(prefix.debugDescription)"))
                }
            }
        }
    }

    /// Metalink öğe ağacı üreteci: bilinen öğeler, rastgele öznitelikler ve metinler, derinlik sınırının çevresi.
    static func randomMetalink(_ random: inout FuzzRandom) -> String {
        let texts = ["", "5", "-1", "99999999999999999999", " 42 ", "sha-256", "https://m.example/a.iso", "ftp://u:p@f.example/x",
                     "magnet:?xt=urn:btih:00", "2026-10-29T10:11:12Z", "Thu, 29 Oct 2026 10:11:12 GMT", "a\u{202E}b", "&amp;&lt;&#65;", "\u{0007}"]
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&(?!amp;|lt;|#65;)", with: "&amp;", options: .regularExpression)
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        func element(_ depth: Int) -> String {
            guard depth < MetalinkDocument.maxDepth + 2, random.chance(depth < 3 ? 95 : 60) else { return escaped(random.pick(texts)) }
            let name = random.pick(["file", "size", "hash", "pieces", "url", "metaurl", "published", "updated", "origin", "generator",
                                    "publisher", "name", "files", "resources", "verification", "x:file", "description", "metalink"])
            var attributes = ""
            for _ in 0..<random.below(3) {
                attributes += " \(random.pick(["name", "type", "location", "priority", "length", "xmlns"]))=\"\(escaped(random.pick(texts + [random.unicode(maxLength: 12)])))\""
            }
            let children = (0..<random.below(depth < 4 ? 5 : 2)).map { _ in element(depth + 1) }.joined()
            return "<\(name)\(attributes)>\(children)</\(name)>"
        }
        let root = random.chance(50) ? "xmlns=\"urn:ietf:params:xml:ns:metalink\"" : "version=\"3.0\" xmlns=\"http://www.metalinker.org/\""
        return "<?xml version=\"1.0\" encoding=\"UTF-8\"?><metalink \(root)>" + (0..<random.below(6)).map { _ in element(1) }.joined() + "</metalink>"
    }
}
