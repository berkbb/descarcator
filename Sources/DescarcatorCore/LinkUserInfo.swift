// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Kullanıcı bilgisi (ad ya da parola) taşıyan bağlantılar (madde 142). Başka uygulamalardan gelenler zaten reddedilir
/// (`IncomingLinks.Refusal.credentials`); Bağlantı Ekle sayfasına yazılan ya da yapıştırılan `https://bank.example@evil.example/x`
/// gibi bir bağlantı ise tarayıcıların uyardığı gibi işaretlenir: sayfadaki listede kullanıcı bilgisi gizlenir ve gerçek ana
/// makine gösterilir. Kullanıcı bilgisi hiçbir zaman gösterilmez ve günlüğe yazılmaz.
public enum LinkUserInfo {
    /// Kullanıcı bilgisinin yerine gösterilen işaret.
    public static let mask = "•••"

    /// Yetki bölümü (`kullanıcı@ana-makine:kapı`) ve sınırları; `şema://` olmayan ya da kullanıcı bilgisi taşımayan bağlantıda nil.
    private static func userInfoRange(in link: String) -> (userInfo: Range<String.Index>, host: Substring)? {
        guard let scheme = link.range(of: "://"),
              link[..<scheme.lowerBound].allSatisfy({ $0.isLetter || $0.isNumber || "+-.".contains($0) }),
              !link[..<scheme.lowerBound].isEmpty else { return nil }
        let authorityStart = scheme.upperBound
        let authorityEnd = link[authorityStart...].firstIndex { "/?#\\".contains($0) } ?? link.endIndex
        let authority = link[authorityStart..<authorityEnd]
        guard let at = authority.lastIndex(of: "@") else { return nil }
        return (authorityStart..<at, authority[authority.index(after: at)...])
    }

    /// Bağlantı kullanıcı bilgisi taşıyorsa gerçekte gittiği ana makine (kapısıyla); taşımıyorsa nil.
    public static func realHost(of link: String) -> String? {
        userInfoRange(in: link).map { String($0.host) }
    }

    /// Kullanıcı bilgisi `mask` ile değiştirilmiş bağlantı (taşımıyorsa bağlantının kendisi).
    public static func masked(_ link: String) -> String {
        guard let range = userInfoRange(in: link)?.userInfo else { return link }
        return link.replacingCharacters(in: range, with: mask)
    }
}
