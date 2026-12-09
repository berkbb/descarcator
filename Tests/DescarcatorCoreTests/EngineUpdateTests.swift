// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Motor güncellemelerini denetleme: etiketten sürüm, GitHub yanıtının okunması ve sürüm karşılaştırması. Ağa çıkmaz.
@Suite struct EngineUpdateTests {
    private func reply(tag: String, page: String, draft: Bool = false, prerelease: Bool = false) -> Data {
        let object: [String: Any] = ["tag_name": tag, "html_url": page, "draft": draft, "prerelease": prerelease]
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    @Test func everyEngineReadsItsOwnTagForm() {
        #expect(EngineUpdateChecker.version(fromTag: "release-1.37.0", kind: .aria2) == "1.37.0")
        #expect(EngineUpdateChecker.version(fromTag: "4.1.4", kind: .transmission) == "4.1.4")
        #expect(EngineUpdateChecker.version(fromTag: "v1.75.2", kind: .rclone) == "1.75.2")
        // aria2'nin ön eki yalnızca aria2'de atılır; sürüm numarası olmayan etiket kabul edilmez.
        #expect(EngineUpdateChecker.version(fromTag: "release-1.37.0", kind: .rclone) == nil)
        for junk in ["", "release-", "nightly", "v", "1.2.3 beta", "1.2.3\n4", String(repeating: "1", count: 41)] {
            #expect(EngineUpdateChecker.version(fromTag: junk, kind: .aria2) == nil, "\(junk.debugDescription)")
        }
        #expect(Set(EngineKind.allCases.map(EngineUpdateChecker.repository)).count == EngineKind.allCases.count)
    }

    @Test func onlyAStableReleaseOnTheEnginesOwnPageIsAccepted() throws {
        let page = "https://github.com/rclone/rclone/releases/tag/v1.76.0"
        let release = try EngineUpdateChecker.parse(reply(tag: "v1.76.0", page: page), kind: .rclone)
        #expect(release == EngineRelease(kind: .rclone, version: "1.76.0", pageURL: URL(string: page)!))
        let aria2 = try EngineUpdateChecker.parse(
            reply(tag: "release-1.38.0", page: "https://github.com/aria2/aria2/releases/tag/release-1.38.0"), kind: .aria2)
        #expect(aria2.version == "1.38.0")

        let rejected: [Data] = [
            reply(tag: "v1.76.0", page: page, draft: true),
            reply(tag: "v1.76.0", page: page, prerelease: true),
            // Başka bir deponun, başka bir sunucunun ya da şifresiz bir adresin sayfası açılmaz.
            reply(tag: "v1.76.0", page: "https://github.com/someone/rclone/releases/tag/v1.76.0"),
            reply(tag: "v1.76.0", page: "https://example.com/rclone/rclone/releases/tag/v1.76.0"),
            reply(tag: "v1.76.0", page: "http://github.com/rclone/rclone/releases/tag/v1.76.0"),
            reply(tag: "latest", page: page),
            Data("not json".utf8),
            Data("{}".utf8),
        ]
        for data in rejected {
            #expect(throws: AppUpdateChecker.CheckError.invalidData) { try EngineUpdateChecker.parse(data, kind: .rclone) }
        }
    }

    @Test func theInstalledVersionIsComparedAsTheEngineReportsIt() {
        let page = URL(string: "https://github.com/rclone/rclone/releases/tag/v1.76.0")!
        let rclone = EngineRelease(kind: .rclone, version: "1.76.0", pageURL: page)
        #expect(EngineUpdateChecker.isNewer(rclone, than: "v1.75.2"))
        #expect(!EngineUpdateChecker.isNewer(rclone, than: "v1.76.0") && !EngineUpdateChecker.isNewer(rclone, than: "v1.77.0"))
        let transmission = EngineRelease(kind: .transmission, version: "4.1.5", pageURL: page)
        #expect(EngineUpdateChecker.isNewer(transmission, than: "4.1.4 (a1b2c3)"))
        #expect(!EngineUpdateChecker.isNewer(transmission, than: "4.1.5 (a1b2c3)"))
    }
}
