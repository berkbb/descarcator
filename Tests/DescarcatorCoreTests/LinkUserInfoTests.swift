// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 142: kullanıcı bilgisi taşıyan bağlantının gerçek ana makinesi ve gizlenmiş hâli; kullanıcı bilgisi hiçbir zaman
/// gösterilen metinde kalmaz.
@Suite struct LinkUserInfoTests {
    @Test func userInfoIsMaskedAndTheRealHostNamed() {
        let cases: [(link: String, host: String?, masked: String)] = [
            ("https://bank.example@evil.example/x", "evil.example", "https://•••@evil.example/x"),
            ("ftp://user:s3cr3t@ftp.example.org:2121/pub/a.tar", "ftp.example.org:2121", "ftp://•••@ftp.example.org:2121/pub/a.tar"),
            ("HTTPS://a@b@host.example?x=1", "host.example", "HTTPS://•••@host.example?x=1"),
            ("http://@host.example/", "host.example", "http://•••@host.example/"),
            ("https://user:pw@[::1]:8080/a", "[::1]:8080", "https://•••@[::1]:8080/a"),
            ("https://example.com/a@b", nil, "https://example.com/a@b"),
            ("https://example.com?mail=a@b.example", nil, "https://example.com?mail=a@b.example"),
            ("https://example.com#a@b", nil, "https://example.com#a@b"),
            ("https://evil.example\\@bank.example/", nil, "https://evil.example\\@bank.example/"),
            ("magnet:?xt=urn:btih:0123&tr=udp://a@b", nil, "magnet:?xt=urn:btih:0123&tr=udp://a@b"),
            ("mailto:a@b.example", nil, "mailto:a@b.example"),
            ("", nil, ""),
        ]
        for item in cases {
            #expect(LinkUserInfo.realHost(of: item.link) == item.host, "\(item.link)")
            #expect(LinkUserInfo.masked(item.link) == item.masked, "\(item.link)")
        }
        #expect(!LinkUserInfo.masked("ftp://user:s3cr3t@ftp.example.org/").contains("s3cr3t"))
    }
}
