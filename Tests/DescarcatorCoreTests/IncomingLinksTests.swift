// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 8: başka uygulamalardan gelen bağlantılar (Hizmetler menüsü, tarayıcı eklentisi). Düz metin, adres listeleri,
/// zengin metnin bağlantı öznitelikleri ve HTML'nin `href` değerleri; kabul kuralları (şema, kullanıcı adı ve parola, gizli
/// karakterler, benzer görünen sunucu adları), sınırlar, yinelenenler ve açık sayfaya ekleme.
@Suite struct IncomingLinksTests {
    static let hash = "0123456789abcdef0123456789abcdef01234567"

    // MARK: Düz metin

    @Test func plainTextLinksAreFoundWithoutTheirPunctuation() {
        let text = """
        Download it here: https://example.com/files/ubuntu-26.04.iso. Or the mirror (https://mirror.example.org/a_(b).zip).
        See <https://angle.example.net/x?y=1&z=2>, "https://quoted.example.org/q" and “https://curly.example.org/c”.
        [Markdown](https://md.example.com/m.dmg "title") and HTTPS://UPPER.EXAMPLE.COM/U and ftp://ftp.example.org/pub/x.tar.gz;
        magnet:?xt=urn:btih:\(Self.hash)&dn=Ad. Not a link: xhttps://glued.example.com/g or just https:// alone.
        list:https://one.example.com/1,https://two.example.com/2
        """
        #expect(IncomingLinks.candidates(inText: text) == [
            "https://example.com/files/ubuntu-26.04.iso", "https://mirror.example.org/a_(b).zip", "https://angle.example.net/x?y=1&z=2",
            "https://quoted.example.org/q", "https://curly.example.org/c", "https://md.example.com/m.dmg", "HTTPS://UPPER.EXAMPLE.COM/U",
            "ftp://ftp.example.org/pub/x.tar.gz", "magnet:?xt=urn:btih:\(Self.hash)&dn=Ad", "https://one.example.com/1",
            "https://two.example.com/2",
        ])
    }

    /// Satır başına bir adres (CRLF, sekme, bölünmez boşluk ve Unicode satır ayırıcısı da ayırır).
    @Test func urlListsKeepTheirOrder() {
        let links = (1...5).map { "https://list.example.com/file-\($0).bin" }
        let text = links[0] + "\r\n" + links[1] + "\t" + links[2] + "\u{00A0}" + links[3] + "\u{2028}" + links[4] + "\n"
        #expect(IncomingLinks.candidates(inText: text) == links)
        #expect(IncomingLinks.batch(IncomingLinks.candidates(inText: text)) == IncomingLinks.Batch(links: links))
    }

    /// Yalnızca ilk `maxInputBytes` okunur; orada kesilen son parça (yarım bir adres) alınmaz.
    @Test func onlyTheFirstMebibyteOfTextIsRead() {
        let filler = String(repeating: "a ", count: IncomingLinks.maxInputBytes / 2 - 20)
        let cut = filler + "https://cut.example.com/" + String(repeating: "x", count: 200)
        #expect(cut.utf8.count > IncomingLinks.maxInputBytes)
        #expect(IncomingLinks.candidates(inText: cut).isEmpty, "kesilen yarım adres alınmaz")
        let fits = "https://first.example.com/f " + filler
        #expect(IncomingLinks.candidates(inText: fits) == ["https://first.example.com/f"])
        let started = Date()
        let many = String(repeating: "https://x.example.com/a ", count: 40_000)
        #expect(IncomingLinks.candidates(inText: many).count == IncomingLinks.maxCandidates)
        #expect(Date().timeIntervalSince(started) < 30, "doğrusal tarama (kareli zamanlı bir tarama dakikalar sürerdi)")
    }

    /// Sondaki eşi olmayan kapanış ayraçları bir kez sayılarak kırpılır (madde 135'in bulanıklık testi buldu): her kırpmada
    /// parçayı yeniden saymak 16 000 ayraçta 11 sn sürüyordu, 1 MiB'lık bir seçimde saatler sürerdi ve Hizmetler menüsü metni
    /// ana iş parçacığında okur. Eşli ayraçlar ve noktalama eskisi gibi kalır.
    @Test func trailingClosersAreTrimmedInLinearTime() {
        // 100 000 ayraç: eski kırpma ~7 dakika sürerdi.
        let started = Date()
        let closers = String(repeating: ")", count: 100_000)
        #expect(IncomingLinks.candidates(inText: "https://x.example.com/a" + closers) == ["https://x.example.com/a"])
        let mixed = String(repeating: ")].}", count: 25_000)
        #expect(IncomingLinks.candidates(inText: "https://y.example.com/b" + mixed) == ["https://y.example.com/b"])
        #expect(Date().timeIntervalSince(started) < 10, "\(Date().timeIntervalSince(started)) s")
        #expect(IncomingLinks.candidates(inText: "(https://z.example.com/a_(b)_(c)).),") == ["https://z.example.com/a_(b)_(c)"])
        #expect(IncomingLinks.candidates(inText: "https://z.example.com/((a)))]") == ["https://z.example.com/((a))"])
        #expect(IncomingLinks.candidates(inText: "https://z.example.com/[a]{b}).") == ["https://z.example.com/[a]{b}"])
    }

    // MARK: Kabul

    /// Bağlantı Ekle penceresinin aria2'ye ve Transmission'a verdiği bağlantılar alınır; motora verilecek biçim aynıdır.
    @Test(arguments: [
        "http://example.com/file.iso", "https://example.com/a/b.zip?token=abc&x=1#part", "HTTPS://Example.com/Mixed.Case",
        "ftp://ftp.example.org/pub/x.tar.gz", "https://example.com/dizi.torrent", "magnet:?xt=urn:btih:\(hash)&dn=Ad",
        "https://[::1]:8443/local.bin", "http://127.0.0.1:8080/x", "https://example.com:443/x",
    ])
    func acceptsWhatTheAddLinksWindowAdds(link: String) {
        #expect(IncomingLinks.accept(link) == .success(link))
        #expect(IncomingLinks.accept("  \(link)\n") == .success(link), "kenarlardaki boşluk kırpılır")
    }

    @Test(arguments: [
        ("javascript:alert(document.cookie)", IncomingLinks.Refusal.unsupported), ("JavaScript:alert(1)", .unsupported),
        ("file:///etc/passwd", .unsupported), ("file:///Users/me/a.torrent", .unsupported), ("data:text/html,<script>x</script>", .unsupported),
        ("data:application/x-bittorrent;base64,ZDQ=", .unsupported), ("mailto:me@example.com", .unsupported), ("sftp://nas.local/x", .unsupported),
        ("descarcator://add?url=https%3A%2F%2Fx.example%2F", .unsupported), ("/Users/me/Downloads/a.torrent", .unsupported),
        ("~/a.metalink", .unsupported), (hash, .unsupported), ("magnet:?dn=no-hash", .unsupported), ("http://", .unsupported),
        ("http:/example.com/no-host", .unsupported), ("https://example.com/a b", .unsupported), ("https://example.com/a\u{0}b", .deceptive),
        ("https://example.com/long…", .unsupported), ("https://example.com:0/x", .unsupported), ("https://example.com:99999/x", .unsupported),
        ("https://user:secret@example.com/x.iso", .credentials), ("https://www.apple.com@evil.example/update.pkg", .credentials),
        ("ftp://anonymous:guest@ftp.example.org/pub/x", .credentials), ("https://user@example.com/x", .credentials),
        ("https://%65vil.example/x", .deceptive), ("https://evil.example\\@apple.com/x", .credentials),
        ("https://example.com/fatura\u{202E}fdp.exe", .deceptive), ("https://exa\u{200B}mple.com/x", .deceptive),
        ("https://example.com/a\u{00AD}b", .deceptive), ("magnet:?xt=urn:btih:\(hash)&dn=Ad\u{202E}", .deceptive),
    ])
    func refusesEverythingElse(link: String, reason: IncomingLinks.Refusal) {
        #expect(IncomingLinks.accept(link) == .failure(reason), "\(link.debugDescription)")
    }

    /// Başka alfabelerin benzer harfleriyle yazılmış ya da Unicode sunucu adları ASCII (punycode) biçime çevrilir: Kiril
    /// "аррӏе.com" pencerede "xn--80ak6aa92e.com" olarak görünür, yolu ve sorgusu değişmez.
    @Test func lookAlikeHostsAreShownInTheirASCIIForm() {
        #expect(IncomingLinks.accept("https://аррӏе.com/download/x.dmg") == .success("https://xn--80ak6aa92e.com/download/x.dmg"))
        #expect(IncomingLinks.accept("https://Аpple.com/x") == .success("https://xn--pple-43d.com/x"), "Kiril A ve Latin harfler")
        #expect(IncomingLinks.accept("https://例え.テスト:8080/パス?q=値") == .success("https://xn--r8jz45g.xn--zckzah:8080/パス?q=値"))
        #expect(IncomingLinks.accept("https://xn--80ak6aa92e.com/a") == .success("https://xn--80ak6aa92e.com/a"), "zaten ASCII")
        let batch = IncomingLinks.batch(["https://аррӏе.com/a", "https://xn--80ak6aa92e.com/a"])
        #expect(batch.links == ["https://xn--80ak6aa92e.com/a"], "iki yazım aynı bağlantıdır")
    }

    @Test func emptyAndOverlongCandidates() {
        #expect(IncomingLinks.accept("") == .failure(.unsupported))
        #expect(IncomingLinks.batch([]) == IncomingLinks.Batch())
        #expect(IncomingLinks.batch(["", "  ", "\n"]) == IncomingLinks.Batch(), "boş adaylar sayılmaz")
        let long = "https://example.com/" + String(repeating: "a", count: LinkClassifier.maxLength)
        #expect(IncomingLinks.accept(long) == .failure(.unsupported))
        let longest = "https://example.com/" + String(repeating: "a", count: LinkClassifier.maxLength - 20)
        #expect(IncomingLinks.accept(longest) == .success(longest))
    }

    // MARK: Toplu geliş

    /// Yinelenenler (sunucu adı büyük-küçük harf ayrımsız) atılır; alınmayanlar aynı metin bir kez sayılır, şemasız adaylar
    /// (göreli adresler, sayfa içi bağlantılar) hiç sayılmaz; sınırın ötesi ayrı sayılır.
    @Test func batchesDropDuplicatesCountRefusalsAndKeepTheLimit() {
        let batch = IncomingLinks.batch([
            "https://Example.com/a.iso", "https://example.com/a.iso", "HTTPS://EXAMPLE.COM/a.iso", "https://example.com/A.iso",
            "javascript:alert(1)", "javascript:alert(1)", "file:///etc/hosts", "/relative/path", "#section", "page.html",
            "magnet:?xt=urn:btih:\(Self.hash)", "magnet:?xt=urn:btih:\(Self.hash)",
        ])
        #expect(batch.links == ["https://Example.com/a.iso", "https://example.com/A.iso", "magnet:?xt=urn:btih:\(Self.hash)"])
        #expect(batch.refused == 2 && batch.overLimit == 0 && batch.leftOut == 2)

        let many = (0..<1_500).map { "https://example.com/file-\($0).bin" }
        let limited = IncomingLinks.batch(many + many)
        #expect(limited.links == Array(many.prefix(LinkClassifier.maxLinks)))
        #expect(limited.overLimit == 500 && limited.refused == 0)

        var merged = IncomingLinks.Batch(links: ["https://a.example/1"], refused: 1)
        merged.merge(IncomingLinks.Batch(links: ["https://A.example/1", "https://a.example/2"], refused: 2, overLimit: 1))
        #expect(merged == IncomingLinks.Batch(links: ["https://a.example/1", "https://a.example/2"], refused: 3, overLimit: 1))
        var full = IncomingLinks.Batch(links: Array(many.prefix(LinkClassifier.maxLinks)))
        full.merge(IncomingLinks.Batch(links: ["https://late.example/x"]))
        #expect(full.links.count == LinkClassifier.maxLinks && full.overLimit == 1)
    }

    // MARK: Zengin metin

    /// RTF'nin bağlantı öznitelikleri (AppKit'in RTF okuyucusu `NSLink`'i URL ya da metin olarak verir): seçilen "Buradan
    /// indirin" gibi bir bağlantının adresi yalnızca burada vardır.
    @Test func attributedStringLinksAreReadInOrder() {
        let text = NSMutableAttributedString(string: "Buradan indirin, ayna ve düz metin; bir de betik.")
        let key = NSAttributedString.Key("NSLink")
        text.addAttribute(key, value: URL(string: "https://example.com/indir.zip")!, range: NSRange(location: 0, length: 15))
        text.addAttribute(key, value: "https://mirror.example.org/indir.zip", range: NSRange(location: 17, length: 4))
        text.addAttribute(key, value: "javascript:alert(1)", range: NSRange(location: 39, length: 5))
        text.addAttribute(.init("NSColor"), value: "kırmızı", range: NSRange(location: 22, length: 3))
        let candidates = IncomingLinks.candidates(inAttributedString: text)
        #expect(candidates == ["https://example.com/indir.zip", "https://mirror.example.org/indir.zip", "javascript:alert(1)"])
        #expect(IncomingLinks.batch(candidates) == IncomingLinks.Batch(links: Array(candidates.prefix(2)), refused: 1))
        #expect(IncomingLinks.candidates(inAttributedString: NSAttributedString(string: "bağlantısız")).isEmpty)
    }

    // MARK: HTML

    @Test func htmlHrefsAreReadFromLinksOnly() {
        let html = """
        <html><head><title><a href="https://title.example/t">x</a></title><link rel="stylesheet" href="https://css.example/s.css">
        <style>a[href="https://style.example/s"] { color: red }</style><script>var s = '<a href="https://script.example/j">';</script></head>
        <body><!-- <a href="https://comment.example/c">gizli</a> -->
        <A HREF="https://upper.example/U.ISO">büyük</A> <a href='https://single.example/s.zip'>tek</a> <a href=https://bare.example/b.bin>yalın</a>
        <a class="x" data-href="https://data.example/d" href = "https://spaced.example/s?a=1&amp;b=2&#38;c=&#x33;">boşluklu</a>
        <a href="https://first.example/1" href="https://second.example/2">iki kez</a>
        <a title="<a href='https://inside.example/i'>" href="https://after.example/a">tırnak içi</a>
        <a href="  https://trimmed.example/t\n  ">kırpılır</a> <a href="ht&#x9;tps://tab.example/t">sekme</a>
        <map><area shape="rect" href="https://area.example/a.dmg"></map> <img src="https://img.example/i.png">
        <a href="/relative">göreli</a> <a href="#top">yukarı</a> <a href="javascript:void(0)">betik</a> <a>adressiz</a>
        <a href="mailto:me@example.com">posta</a> <a href="magnet:?xt=urn:btih:\(Self.hash)&amp;dn=Ad">magnet</a>
        </body></html>
        """
        let candidates = IncomingLinks.candidates(inHTML: html)
        #expect(candidates == [
            "https://upper.example/U.ISO", "https://single.example/s.zip", "https://bare.example/b.bin",
            "https://spaced.example/s?a=1&b=2&c=3", "https://first.example/1", "https://after.example/a", "https://trimmed.example/t",
            "https://tab.example/t", "https://area.example/a.dmg", "/relative", "#top", "javascript:void(0)", "mailto:me@example.com",
            "magnet:?xt=urn:btih:\(Self.hash)&dn=Ad",
        ])
        let batch = IncomingLinks.batch(candidates)
        #expect(batch.links.count == 10 && batch.refused == 2, "betik ve posta bağlantıları sayılır; göreli adresler sayılmaz")
        #expect(batch.links.last == "magnet:?xt=urn:btih:\(Self.hash)&dn=Ad")
    }

    /// Bozuk HTML: kapanmayan tırnak ya da etiket belgenin geri kalanını yutar (tarayıcılardaki gibi), karışık tırnaklar
    /// adresi bozmaz, eksik noktalı virgüllü başvurular olduğu gibi kalır; hiçbir girdi taramayı kareli zamana sokmaz.
    @Test func malformedAndOddlyQuotedHTML() {
        #expect(IncomingLinks.candidates(inHTML: "<a href=\"https://ok.example/1\">a</a><a href=\"https://open.example/2>b</a><a href=\"https://x.example/3\">c</a>")
            == ["https://ok.example/1", "https://open.example/2>b</a><a href="], "kapanmayan tırnak bir sonraki tırnağa kadar sürer")
        #expect(IncomingLinks.candidates(inHTML: "<a href='https://ok.example/1'>a</a><a href=\"https://never.example/2") == ["https://ok.example/1"])
        #expect(IncomingLinks.candidates(inHTML: "<a href=https://ok.example/1>a</a><a href=https://unclosed.example/2") == ["https://ok.example/1"])
        #expect(IncomingLinks.candidates(inHTML: "<a href=“https://curly.example/c”>c</a>") == ["“https://curly.example/c”"])
        #expect(IncomingLinks.batch(["“https://curly.example/c”"]) == IncomingLinks.Batch(), "şemasız: sayılmaz")
        #expect(IncomingLinks.candidates(inHTML: "<a href=\"https://amp.example/?a=1&ampb=2&unknown;&#0;&#x110000;\">x</a>")
            == ["https://amp.example/?a=1&ampb=2&unknown;&#0;&#x110000;"])
        #expect(IncomingLinks.candidates(inHTML: "<a href='x'<a href='https://y.example/'>").isEmpty == false)
        #expect(IncomingLinks.candidates(inHTML: "<!-- açık yorum <a href='https://c.example/'>").isEmpty)
        #expect(IncomingLinks.candidates(inHTML: "<script><a href='https://s.example/'>").isEmpty)
        #expect(IncomingLinks.candidates(inHTML: "<a =\"x\" href=\"https://eq.example/\">").first == "https://eq.example/")
        #expect(IncomingLinks.candidates(inHTML: "").isEmpty && IncomingLinks.candidates(inHTML: "<").isEmpty)
        #expect(IncomingLinks.candidates(inHTML: "<a href").isEmpty && IncomingLinks.candidates(inHTML: "<a href=").isEmpty)

        // Kötü niyetli büyük girdiler: kapanmayan tırnaklar, kapanmayan etiketler, 1 MiB'lık bağlantı dizisi.
        let started = Date()
        let quotes = String(repeating: "<a x=\"", count: 180_000)
        let tags = String(repeating: "<a ", count: 350_000)
        let links = String(repeating: "<a href=\"https://h.example/x\">h</a>", count: 40_000)
        #expect(IncomingLinks.candidates(inHTML: quotes).isEmpty)
        #expect(IncomingLinks.candidates(inHTML: tags).isEmpty)
        let found = IncomingLinks.candidates(inHTML: links)
        #expect(found.count == IncomingLinks.maxCandidates)
        #expect(IncomingLinks.batch(found).links == ["https://h.example/x"])
        #expect(Date().timeIntervalSince(started) < 30, "doğrusal tarama (kareli zamanlı bir tarama saatler sürerdi)")
    }

    // MARK: Açık sayfaya ekleme

    /// Yazılan metin kalır, sayfada zaten olanlar (sunucu adı büyük-küçük harf ayrımsız) eklenmez, satır sınırı aşılmaz.
    @Test func appendingKeepsWhatWasTypedAndTheLimit() {
        let typed = "https://typed.example/a.iso\nbir not, bağlantı değil"
        let result = IncomingLinks.appending(["https://TYPED.example/a.iso", "https://new.example/b.zip", "https://new.example/b.zip"], to: typed)
        #expect(result.text == typed + "\nhttps://new.example/b.zip" && result.added == 1 && result.overLimit == 0)
        let fresh = IncomingLinks.appending(["https://x.example/1"], to: "")
        #expect(fresh.text == "https://x.example/1" && fresh.added == 1 && fresh.overLimit == 0)
        #expect(IncomingLinks.appending(["https://x.example/1"], to: "satır\n").text == "satır\nhttps://x.example/1")
        let nothing = IncomingLinks.appending([], to: typed)
        #expect(nothing.text == typed && nothing.added == 0 && nothing.overLimit == 0)

        let almostFull = (0..<(LinkClassifier.maxLinks - 1)).map { "https://full.example/\($0)" }.joined(separator: "\n")
        let limited = IncomingLinks.appending(["https://late.example/1", "https://late.example/2", "https://late.example/3"], to: almostFull)
        #expect(limited.added == 1 && limited.overLimit == 2)
        #expect(LinkClassifier.classify(text: limited.text).count == LinkClassifier.maxLinks)
    }

    /// Ekle sürerken gelenler: önceki metinde olmayan satırlar (gelenler ve o arada yazılanlar), sırayla.
    @Test func linesThatArrivedWhileAddingAreKept() {
        let before = "https://a.example/1\nsftp://desteklenmeyen/x"
        #expect(IncomingLinks.arrivedLines(since: before, in: before).isEmpty)
        let after = before + "\nhttps://b.example/2\nhttps://A.EXAMPLE/1\n\(Self.hash)"
        #expect(IncomingLinks.arrivedLines(since: before, in: after) == "https://b.example/2\nmagnet:?xt=urn:btih:\(Self.hash)")
    }
}
