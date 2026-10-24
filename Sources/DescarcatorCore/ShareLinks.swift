// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Paylaşım bağlantısının geçerlilik süresi (rclone `operations/publiclink` `expire`).
public enum ShareLinkExpiry: String, CaseIterable, Identifiable, Sendable {
    case hour = "1h"
    case day = "1d"
    case week = "1w"

    public var id: String { rawValue }

    public var seconds: TimeInterval {
        switch self {
        case .hour: 3600
        case .day: 86_400
        case .week: 604_800
        }
    }
}

/// Uzak bir öğenin paylaşım bağlantısı ve (biliniyorsa) gerçek bitiş zamanı.
public struct RemoteShareLink: Equatable, Sendable {
    public let url: URL
    /// Bağlantının geçersiz olacağı an; süresiz ya da bilinmiyorsa nil.
    public let expires: Date?

    public init(url: URL, expires: Date?) {
        self.url = url
        self.expires = expires
    }

    /// İmzalı bağlantı veren arka uçlar: bağlantı süre dolunca çalışmaz, sunucuda hiçbir şey değişmez (S3 ön imzalı
    /// adresleri, B2 indirme yetkisi, Azure SAS). Diğerleri (Google Drive, Dropbox, OneDrive, Box, pCloud…) öğeyi
    /// herkese açık paylaşır; süre seçeneği gönderilmez.
    public static func signsLinks(type: String) -> Bool { ["s3", "b2", "azureblob"].contains(type) }

    /// Bitiş zamanı bağlantının kendisinden okunur: S3 `X-Amz-Date` + `X-Amz-Expires`, Azure SAS `se`. B2 yetkili
    /// bağlantısında (`Authorization`) istenen süre geçerlidir; açık kovanın yetkisiz bağlantısı süresizdir.
    public static func expiry(of url: URL, type: String, requested: ShareLinkExpiry?, now: Date = Date()) -> Date? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value }
        if let date = value("X-Amz-Date"), let seconds = value("X-Amz-Expires").flatMap(TimeInterval.init) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
            return formatter.date(from: date).map { $0.addingTimeInterval(seconds) }
        }
        if type == "azureblob", let end = value("se") {
            let formatter = ISO8601DateFormatter()
            return formatter.date(from: end)
        }
        if type == "b2", value("Authorization") != nil, let requested { return now.addingTimeInterval(requested.seconds) }
        return nil
    }
}

extension RcloneClient {
    /// Arka ucun desteklediği özellikler (`operations/fsinfo` → `Features` içinde `true` olanlar, ör. `PublicLink`).
    public func features(_ remote: RemoteConnection) async throws -> Set<String> {
        let features = try await call("operations/fsinfo", ["fs": .string(remote.fs)], timeout: 60)["Features"]?.object ?? [:]
        return Set(features.compactMap { $0.value.bool == true ? $0.key : nil })
    }

    /// Öğenin paylaşım bağlantısı (`operations/publiclink`). Süre yalnızca imzalı bağlantı veren arka uçlara gönderilir.
    public func publicLink(_ remote: RemoteConnection, path: String, expire: ShareLinkExpiry?) async throws -> RemoteShareLink {
        var parameters: [String: JSONValue] = ["fs": .string(remote.fs), "remote": .string(RemotePath.normalized(path))]
        let requested = RemoteShareLink.signsLinks(type: remote.type) ? expire : nil
        if let requested { parameters["expire"] = .string(requested.rawValue) }
        let result = try await call("operations/publiclink", .object(parameters), timeout: 120)
        guard let text = result["url"]?.string, let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { throw RPCError.invalidResponse }
        return RemoteShareLink(url: url, expires: RemoteShareLink.expiry(of: url, type: remote.type, requested: requested))
    }
}
