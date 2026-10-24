// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Paylaşım bağlantılarının gerçek bitiş zamanı bağlantının kendisinden okunur; süre yalnızca imzalı bağlantı veren arka
/// uçlara gönderilir.
@Suite struct ShareLinkTests {
    @Test func signedLinksCarryTheirExpiry() throws {
        // rclone v1.75.2'nin `rclone serve s3`'e karşı verdiği ön imzalı adres (süre 1 saat).
        let s3 = try #require(URL(string: "http://127.0.0.1:52454/kova/rapor.txt?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=AK%2F20261024%2Fus-east-1%2Fs3%2Faws4_request&X-Amz-Date=20261024T182457Z&X-Amz-Expires=3600&X-Amz-SignedHeaders=host&x-id=GetObject&X-Amz-Signature=b8"))
        let issued = try #require(ISO8601DateFormatter().date(from: "2026-10-24T18:24:57Z"))
        #expect(RemoteShareLink.expiry(of: s3, type: "s3", requested: .hour) == issued.addingTimeInterval(3600))
        let azure = try #require(URL(string: "https://hesap.blob.core.windows.net/k/rapor.txt?sv=2023-11-03&se=2026-10-25T10%3A00%3A00Z&sr=b&sp=r&sig=x"))
        #expect(RemoteShareLink.expiry(of: azure, type: "azureblob", requested: .day) == ISO8601DateFormatter().date(from: "2026-10-25T10:00:00Z"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let b2 = try #require(URL(string: "https://f001.backblazeb2.com/file/kova/rapor.txt?Authorization=3_2026"))
        #expect(RemoteShareLink.expiry(of: b2, type: "b2", requested: .week, now: now) == now.addingTimeInterval(604_800))
        // Açık B2 kovasının yetkisiz bağlantısı ve herkese açık paylaşım bağlantıları süresizdir.
        let publicB2 = try #require(URL(string: "https://f001.backblazeb2.com/file/kova/rapor.txt"))
        #expect(RemoteShareLink.expiry(of: publicB2, type: "b2", requested: .week) == nil)
        let drive = try #require(URL(string: "https://drive.google.com/open?id=abc"))
        #expect(RemoteShareLink.expiry(of: drive, type: "drive", requested: nil) == nil)
    }

    @Test func onlySigningBackendsGetAnExpiry() {
        #expect(["s3", "b2", "azureblob"].allSatisfy(RemoteShareLink.signsLinks))
        #expect(!["drive", "dropbox", "onedrive", "box", "pcloud", "sftp"].contains(where: RemoteShareLink.signsLinks))
        #expect(ShareLinkExpiry.allCases.map(\.rawValue) == ["1h", "1d", "1w"])
        #expect(ShareLinkExpiry.week.seconds == 7 * 86_400)
    }
}
