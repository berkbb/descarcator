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
        #expect(summary.expandedText == "# liste\nhttps://example.org/a.zip\n\nhttps://example.org/p01.zip\nhttps://example.org/p02.zip\n"
                + "https://example.org/p03.zip\nmagnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567")
        #expect(LinkPattern.summary(of: summary.expandedText ?? "") == nil, "açılmış metinde kalıp kalmaz")
        #expect(LinkPattern.summary(of: "https://example.org/a.zip\n") == nil)

        let over = try #require(LinkPattern.summary(of: "https://example.org/a.zip\nhttps://example.org/p[1-1000].zip"))
        #expect(over.patterns == 1 && over.links == nil && over.expandedText == nil, "kalıpsız satırlarla birlikte sınır aşılır")
        let huge = try #require(LinkPattern.summary(of: "https://example.org/p[1-5000].zip"))
        #expect(huge.links == nil && huge.expandedText == nil)
        let classified = LinkClassifier.classify(text: summary.expandedText ?? "")
        #expect(classified.count == 5 && !classified.contains { $0.kind == .unsupported })
    }
}
