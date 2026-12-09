// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Bir motorun kaynak deposundaki son kararlı sürüm.
public struct EngineRelease: Sendable, Equatable {
    public let kind: EngineKind
    /// Sürüm numarası, etiketin ön eki olmadan ("1.37.0", "4.1.4", "1.75.2").
    public let version: String
    public let pageURL: URL

    public init(kind: EngineKind, version: String, pageURL: URL) {
        self.kind = kind
        self.version = version
        self.pageURL = pageURL
    }
}

/// Motorların (aria2, Transmission, rclone) kaynak depolarındaki son kararlı sürümü GitHub'dan sorar (kardeş
/// uygulamalardaki "motor güncellemelerini denetle" menü öğesinin karşılığı). Yalnızca sorar: hiçbir şey indirilmez,
/// derlenmez ya da kurulmaz; motorlar uygulamayla birlikte gelir ve Descarcator güncellemesiyle yenilenir. Yanıttan
/// yalnızca kısa bir sürüm numarası ve deponun kendi sürüm sayfası kabul edilir (`AppUpdateChecker` ile aynı kurallar).
public enum EngineUpdateChecker {
    public static func repository(for kind: EngineKind) -> String {
        switch kind {
        case .aria2: "aria2/aria2"
        case .transmission: "transmission/transmission"
        case .rclone: "rclone/rclone"
        }
    }

    /// Etiketten sürüm numarası: aria2 "release-1.37.0", Transmission "4.1.4", rclone "v1.75.2". Tanınmayan etiket nil.
    public static func version(fromTag tag: String, kind: EngineKind) -> String? {
        var text = tag
        if kind == .aria2, text.hasPrefix("release-") { text.removeFirst("release-".count) }
        text = AppUpdateChecker.normalizedVersion(text)
        return AppUpdateChecker.isVersionText(text) ? text : nil
    }

    public static func parse(_ data: Data, kind: EngineKind) throws -> EngineRelease {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AppUpdateChecker.CheckError.invalidData
        }
        guard let tag = object["tag_name"] as? String, let version = version(fromTag: tag, kind: kind),
              let page = (object["html_url"] as? String).flatMap(URL.init(string:)),
              object["draft"] as? Bool != true, object["prerelease"] as? Bool != true,
              AppUpdateChecker.isReleaseURL(page, repository: repository(for: kind), download: false) else {
            throw AppUpdateChecker.CheckError.invalidData
        }
        return EngineRelease(kind: kind, version: version, pageURL: page)
    }

    public static func latest(_ kind: EngineKind, session: URLSession = .shared) async throws -> EngineRelease {
        guard let url = AppUpdateChecker.latestReleaseURL(repository: repository(for: kind)) else {
            throw AppUpdateChecker.CheckError.invalidData
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { throw AppUpdateChecker.CheckError.noReleases }
        guard (200..<300).contains(status) else { throw AppUpdateChecker.CheckError.badResponse(status) }
        return try parse(data, kind: kind)
    }

    /// Çalışan motorun bildirdiği sürüm ("1.37.0", "4.1.4 (abc123)", "v1.75.2") depodaki sürümden eski mi.
    public static func isNewer(_ release: EngineRelease, than installed: String) -> Bool {
        AppUpdateChecker.isNewer(release.version, than: installed)
    }
}
