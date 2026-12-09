// SPDX-License-Identifier: GPL-3.0-only
@testable import DescarcatorCore
import Foundation
import Testing

/// Madde 514: numaralı bağlantı kalıbı.
struct LinkPatternTests {
    @Test func numberAndLetterRangesExpandInOrder() {
        #expect(LinkPattern.expand("https://example.org/part[1-3].zip") == .links([
            "https://example.org/part1.zip", "https://example.org/part2.zip", "https://example.org/part3.zip",
        ]))
        #expect(LinkPattern.expand("  https://example.org/b[08-10].rar ") == .links([
            "https://example.org/b08.rar", "https://example.org/b09.rar", "https://example.org/b10.rar",
        ]), "baştaki sıfır genişliği korur")
        #expect(LinkPattern.expand("ftp://example.org/v[0-100:50]") == .links([
            "ftp://example.org/v0", "ftp://example.org/v50", "ftp://example.org/v100",
        ]))
        #expect(LinkPattern.expand("HTTP://example.org/[a-c]/[X-Y]") == .links([
            "HTTP://example.org/a/X", "HTTP://example.org/a/Y", "HTTP://example.org/b/X", "HTTP://example.org/b/Y",
            "HTTP://example.org/c/X", "HTTP://example.org/c/Y",
        ]), "ilk aralık en yavaş değişir")
        #expect(LinkPattern.expand("https://example.org/f[7-7].bin") == .links(["https://example.org/f7.bin"]))
    }

    /// Kalıp sayılmayanlar olduğu gibi kalır: sunucu adındaki ayraçlar (IPv6), ters ya da karışık aralıklar, sıfır adım,
    /// başka şemalar ve ayraçsız satırlar.
    @Test func whatIsNotAPatternIsLeftAlone() {
        for line in ["https://[2001:db8::1]/file.zip", "https://example.org/file.zip", "https://example.org/f[5-1].zip",
                     "https://example.org/f[a-Z].zip", "https://example.org/f[1-9:0].zip", "https://example.org/f[1-].zip",
                     "https://example.org", "magnet:?xt=urn:btih:[1-3]", "/Users/someone/part[1-3].torrent", "sftp://example.org/f[1-3]",
                     "https://example.org/f[x].zip", "", "# https://example.org/f[1-3].zip"] {
            #expect(LinkPattern.expand(line) == nil, "\(line)")
        }
        #expect(LinkPattern.expand("https://[2001:db8::1]/f[1-2]") == .links(["https://[2001:db8::1]/f1", "https://[2001:db8::1]/f2"]))
    }

    @Test func expansionsStayWithinTheLinkLimit() {
        #expect(LinkPattern.expand("https://example.org/f[1-1000]") != .tooMany)
        #expect(LinkPattern.expand("https://example.org/f[1-1001]") == .tooMany)
        #expect(LinkPattern.expand("https://example.org/f[0-999999999]") == .tooMany)
        #expect(LinkPattern.expand("https://example.org/[1-40]/[1-40]") == .tooMany)
        #expect(LinkPattern.expand("https://example.org/f[1-5]", limit: 4) == .tooMany)
    }

    @Test func summaryExpandsOnlyThePatternLines() throws {
        let text = "# liste\nhttps://example.org/a.zip\n\nhttps://example.org/p[01-03].zip\nmagnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567"
        let summary = try #require(LinkPattern.summary(of: text))
        #expect(summary.patterns == 1 && summary.links == 3)
        let expanded = try #require(LinkPattern.expandedText(of: text))
        #expect(expanded == "# liste\nhttps://example.org/a.zip\n\nhttps://example.org/p01.zip\nhttps://example.org/p02.zip\n"
                + "https://example.org/p03.zip\nmagnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567")
        #expect(LinkPattern.summary(of: expanded) == nil && LinkPattern.expandedText(of: expanded) == nil, "açılmış metinde kalıp kalmaz")
        #expect(LinkPattern.summary(of: "https://example.org/a.zip\n") == nil)

        let overText = "https://example.org/a.zip\nhttps://example.org/p[1-1000].zip"
        let over = try #require(LinkPattern.summary(of: overText))
        #expect(over.patterns == 1 && over.links == nil && LinkPattern.expandedText(of: overText) == nil, "kalıpsız satırlarla birlikte sınır aşılır")
        let huge = try #require(LinkPattern.summary(of: "https://example.org/p[1-5000].zip"))
        #expect(huge.links == nil && LinkPattern.expandedText(of: "https://example.org/p[1-5000].zip") == nil)
        #expect(LinkPattern.expandedText(of: "# [1-3]\nhttps://example.org/p[1-2]") == "# [1-3]\nhttps://example.org/p1\nhttps://example.org/p2",
                "yorum satırındaki kalıp açılmaz")
        let classified = LinkClassifier.classify(text: expanded)
        #expect(classified.count == 5 && !classified.contains { $0.kind == .unsupported })
    }

    /// Pencere özeti her çizimde ister: yapıştırılan çok uzun metin hiçbir bağlantı üretmeden, sınırda bırakılarak sayılır.
    @Test func summaryOfAHugeTextStopsAtTheLimitWithoutExpanding() throws {
        let many = String(repeating: "https://example.org/p[1-1000].zip\n", count: 50_000)
        let summary = LinkPattern.summary(of: many)
        #expect(summary?.links == nil && summary?.patterns == 2, "ikinci satırda sınır aşılır, kalanı taranmaz")
        #expect(LinkPattern.expandedText(of: many) == nil)
        let plain = String(repeating: "https://example.org/a.zip\n", count: 50_000)
        #expect(LinkPattern.summary(of: plain) == nil && LinkPattern.summary(of: plain + "https://example.org/p[1-3]") == nil,
                "sınırdan sonraki satırlar zaten alınmaz")
    }

    /// Geçersiz aralıklar (ters sıra, sıfır adım) da sayılır; açılmış metnin toplam uzunluğu sınırlıdır.
    @Test func hostileTextsAreBoundedInRangesAndExpandedSize() throws {
        let reversed = "https://h/" + String(repeating: "[9-1]", count: 12_000)
        #expect(LinkPattern.summary(of: reversed) == nil && LinkPattern.expand(reversed) == nil, "geçerli aralık yok: düz bağlantı")
        #expect(LinkPattern.expand("https://h/[1-2]" + String(repeating: "[1-1:0]", count: 40)) == .tooMany)
        #expect(LinkPattern.expand("https://h/[9-1]x[1-2]") == .links(["https://h/[9-1]x1", "https://h/[9-1]x2"]))
        // 32 satır × 31 bağlantı × 64 KiB: bağlantı sınırının altında, ama açılınca onlarca megabayt.
        let filler = String(repeating: "a", count: (60 << 10))
        let wide = String(repeating: "https://h/[1-31]\(filler)\n", count: 32)
        let summary = try #require(LinkPattern.summary(of: wide))
        #expect(summary.links == nil && LinkPattern.expandedText(of: wide) == nil)
        // Rakamlar yalnızca ASCII'dir; kapanmamış dış ayracın içindeki aralık kalıp değildir (madde 529).
        #expect(LinkPattern.expand("https://h/[1-3:٢]") == nil)
        #expect(LinkPattern.expand("https://h/[1-[1-2]]") == nil)
        // Çok sayıda iç içe ayraç da tek geçişte düz bağlantıdır.
        let nested = "https://h/" + String(repeating: "[1-", count: 8_000) + "[1-2]" + String(repeating: "]", count: 8_000)
        #expect(LinkPattern.summary(of: nested) == nil && LinkPattern.expand(nested) == nil)
    }

    /// Madde 529: açılmış metin hiçbir zaman yeniden kalıp taşımaz (Genişlet düğmesi geri gelmez); iç içe kalıp düz bağlantıdır.
    @Test func expandedTextNeverHoldsAPatternAgain() {
        let nestedPlain = ["https://h/[1-[1-3]]", "https://h/[[1-3]-5]", "https://h/[1-[1-3]0]", "https://h/[[a-c]-e]", "https://h/[1-[1-3]:2]"]
        for line in nestedPlain {
            #expect(LinkPattern.expand(line) == nil && LinkPattern.summary(of: line) == nil && LinkPattern.expandedText(of: line) == nil, "\(line)")
        }
        // Kapanmayan ya da kapanmış ayraç aralığı engellemez; bitişik aralıklar açılır.
        #expect(LinkPattern.expand("https://h/[[1-2]") == .links(["https://h/[1", "https://h/[2"]))
        #expect(LinkPattern.expand("https://h/a[b]/[1-2]") == .links(["https://h/a[b]/1", "https://h/a[b]/2"]))
        #expect(LinkPattern.expand("https://h/[1-2][a-b]") == .links(["https://h/1a", "https://h/1b", "https://h/2a", "https://h/2b"]))
        // Kapanmayan dış ayraç, ardından başka bir aralığın "]"i gelse de aralığı engellemez: iki aralık da açılır.
        #expect(LinkPattern.expand("https://h/a[b/f[1-3]/g[4-5]") == .links([
            "https://h/a[b/f1/g4", "https://h/a[b/f1/g5", "https://h/a[b/f2/g4", "https://h/a[b/f2/g5", "https://h/a[b/f3/g4", "https://h/a[b/f3/g5",
        ]))
        let texts = ["https://h/[[1-2]", "https://h/a[b]/[1-2]", "https://h/[1-2][a-b]", "https://h/[1-2]]", "https://h/x[1-2]-[3-4]y",
                     "https://h/[1-[1-3]]\nhttps://h/p[1-3]", "https://h/[1-2]\n# [1-3]\nhttps://h/[[1-3]-5]"]
        for text in texts {
            let expanded = LinkPattern.expandedText(of: text)
            #expect(expanded != nil, "\(text)")
            #expect(expanded.flatMap { LinkPattern.summary(of: $0) } == nil, "\(text)")
        }
    }
}
