// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 8: Chrome ve Edge eklentisinin `descarcator://add?url=…` adresi. Yalnızca `add` eylemi ve `url` öğeleri,
/// `LinkClassifier`'ın sınırları; her bağlantı `IncomingLinks` ile denetlenir, başka her şey reddedilir.
@Suite struct BrowserLinkRequestTests {
    static let hash = "0123456789abcdef0123456789abcdef01234567"

    static func links(_ text: String) -> IncomingLinks.Batch? { try? BrowserLinkRequest.parse(text).get() }

    @Test func oneAndManyLinksRoundTrip() throws {
        let one = ["https://example.com/files/ubuntu 26.04 (desktop).iso?token=a+b&x=%41#part"
            .replacingOccurrences(of: " ", with: "%20")]
        #expect(Self.links(BrowserLinkRequest.address(for: one)) == IncomingLinks.Batch(links: one))
        let many = (0..<LinkClassifier.maxLinks).map { "https://mirror\($0 % 7).example.org/pub/file-\($0).bin?a=1&b=2" }
            + ["magnet:?xt=urn:btih:\(Self.hash)&dn=Ad&tr=udp%3A%2F%2Ft.example%3A1337"]
        let address = BrowserLinkRequest.address(for: Array(many.prefix(LinkClassifier.maxLinks)))
        #expect(address.hasPrefix("descarcator://add?url=https%3A%2F%2Fmirror0.example.org%2Fpub%2Ffile-0.bin%3Fa%3D1%26b%3D2&url="))
        #expect(Self.links(address) == IncomingLinks.Batch(links: Array(many.prefix(LinkClassifier.maxLinks))))
        #expect(try BrowserLinkRequest.parse(try #require(URL(string: address))).get().links.count == LinkClassifier.maxLinks)
        // Şema ve eylem büyük-küçük harf ayrımsız; "add/" de geçerli; boş öğeler (art arda "&") atlanır.
        #expect(Self.links("DESCARCATOR://ADD?url=https%3A%2F%2Fa.example%2F1")?.links == ["https://a.example/1"])
        #expect(Self.links("descarcator://add/?url=https%3A%2F%2Fa.example%2F1&&url=ftp%3A%2F%2Fb.example%2F2&")?.links
            == ["https://a.example/1", "ftp://b.example/2"])
        #expect(BrowserLinkRequest.isBrowserLink(try #require(URL(string: "DesCarcator://add?url=x"))))
        #expect(!BrowserLinkRequest.isBrowserLink(try #require(URL(string: "magnet:?xt=urn:btih:\(Self.hash)"))))
    }

    @Test(arguments: [
        ("https://add?url=https%3A%2F%2Fa.example%2F", BrowserLinkRequest.Failure.notThisScheme),
        ("magnet:?xt=urn:btih:\(hash)", .notThisScheme), ("descarcatorx://add?url=a", .notThisScheme), ("add?url=a", .notThisScheme),
        ("descarcator:add?url=https%3A%2F%2Fa.example%2F", .unknownAction), ("descarcator://remove?url=https%3A%2F%2Fa.example%2F", .unknownAction),
        ("descarcator://start?url=https%3A%2F%2Fa.example%2F", .unknownAction), ("descarcator://add/now?url=a", .unknownAction),
        ("descarcator://user@add?url=a", .unknownAction), ("descarcator://add:80?url=a", .unknownAction), ("descarcator:///add?url=a", .unknownAction),
        ("descarcator://add?url=a&start=1", .unknownItem), ("descarcator://add?URL=a", .unknownItem), ("descarcator://add?url", .unknownItem),
        ("descarcator://add?folder=%2FUsers%2Fme&url=a", .unknownItem), ("descarcator://add?url=a#fragment", .unknownItem),
        ("descarcator://add", .empty), ("descarcator://add?", .empty), ("descarcator://add?&&", .empty),
    ])
    func everyOtherShapeIsRefused(address: String, failure: BrowserLinkRequest.Failure) {
        #expect(BrowserLinkRequest.parse(address) == .failure(failure), "\(address)")
    }

    @Test func tooLongAndTooMany() {
        let long = "descarcator://add?url=" + String(repeating: "a", count: BrowserLinkRequest.maxLength)
        #expect(BrowserLinkRequest.parse(long) == .failure(.tooLong))
        let tooMany = "descarcator://add?" + (0...LinkClassifier.maxLinks).map { "url=https%3A%2F%2Fa.example%2F\($0)" }.joined(separator: "&")
        #expect(BrowserLinkRequest.parse(tooMany) == .failure(.tooMany))
        // Tek bir bağlantı sınırın ötesindeyse yalnızca o alınmaz.
        let overlong = "https://example.com/" + String(repeating: "a", count: LinkClassifier.maxLength)
        #expect(Self.links(BrowserLinkRequest.address(for: [overlong, "https://ok.example/1"]))
            == IncomingLinks.Batch(links: ["https://ok.example/1"], refused: 1))
    }

    /// Betik, dosya ve veri adresleri, kullanıcı adı ya da parola taşıyan bağlantılar ve gizli karakterler alınmaz; benzer
    /// görünen sunucu adları ASCII biçime çevrilir; yinelenenler atılır.
    @Test func linksAreCheckedLikeEveryOtherIncomingLink() {
        let refused = ["javascript:alert(document.cookie)", "file:///etc/passwd", "data:text/html;base64,PHNjcmlwdD4=",
                       "https://user:secret@example.com/x", "https://www.apple.com@evil.example/update.pkg",
                       "https://example.com/fatura\u{202E}fdp.exe", "vbscript:msgbox(1)"]
        #expect(Self.links(BrowserLinkRequest.address(for: refused)) == IncomingLinks.Batch(refused: refused.count))
        let batch = Self.links(BrowserLinkRequest.address(for: [
            "https://аррӏе.com/x.dmg", "https://xn--80ak6aa92e.com/x.dmg", "https://Example.com/a", "https://example.com/a",
            "https://example.com/a", "http://例え.テスト/パス",
        ]))
        #expect(batch == IncomingLinks.Batch(links: ["https://xn--80ak6aa92e.com/x.dmg", "https://Example.com/a", "http://xn--r8jz45g.xn--zckzah/パス"]))
    }

    /// Her değer bir kez ve kesin olarak çözülür: geçersiz yüzde kodlaması ve UTF-8 olmayan baytlar o bağlantıyı alınmayanlara
    /// katar, çift kodlama bir kez çözülür, "+" boşluk sayılmaz, küçük harfli onaltılık geçerlidir, "%00" ve satır sonu reddedilir.
    @Test func oddPercentEncoding() {
        #expect(Self.links("descarcator://add?url=%ZZ&url=https%3A%2F%2Fok.example%2F1") == IncomingLinks.Batch(links: ["https://ok.example/1"], refused: 1))
        #expect(Self.links("descarcator://add?url=https%3A%2F%2Fa.example%2F%E2%82") == IncomingLinks.Batch(refused: 1))
        #expect(Self.links("descarcator://add?url=https%3A%2F%2Fa.example%2F%2541")?.links == ["https://a.example/%41"])
        #expect(Self.links("descarcator://add?url=https%3a%2f%2fa.example%2fc++.pdf")?.links == ["https://a.example/c++.pdf"])
        #expect(Self.links("descarcator://add?url=https%3A%2F%2Fa.example%2Fx%00y") == IncomingLinks.Batch(refused: 1))
        #expect(Self.links("descarcator://add?url=https%3A%2F%2Fa.example%2Fx%0Ahttps%3A%2F%2Fb.example%2F") == IncomingLinks.Batch(refused: 1))
        #expect(Self.links("descarcator://add?url=100%") == IncomingLinks.Batch(refused: 1), "çözülemeyen değer sayılır")
        #expect(Self.links("descarcator://add?url=") == IncomingLinks.Batch())
        #expect(Self.links("descarcator://add?url=https://raw.example/a?b=1")?.links == ["https://raw.example/a?b=1"], "kodlanmamış ama geçerli")
    }
}
