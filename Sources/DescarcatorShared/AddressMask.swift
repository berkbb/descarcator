// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Önizlemede gösterilen adresler (madde 123): torrentlerin izleyicileri ve web kaynakları, Metalink'in kaynak adresi ve
/// yansılarının sunucuları. Özel izleyiciler kullanıcıya özgü anahtarı ("passkey") adresin yoluna ya da sorgusuna koyar ve
/// Hızlı Bakış penceresi ekran paylaşımında, ekran görüntülerinde de görünür; bu yüzden kural "gösterilmesi bilinen
/// güvenli olanı göster, gerisini gizle"dir:
/// - şema (küçük harf), sunucu (küçük harf; uluslararası adlar ASCII biçiminde, ör. `xn--80ak6aa92e.com`, çünkü Kiril
///   "аррӏе.com" Latin "apple.com" gibi görünür) ve kapı gösterilir; kullanıcı adı, parola ve parça (`#…`) hiç gösterilmez;
/// - yolun yalnızca bilinen izleyici sözcükleri (`pathWords`: `announce`, `scrape`, `tracker`, `a`… ve `.php` biçimleri)
///   olduğu gibi kalır; öbür her öğe (anahtarlar, sayılar, dosya adları) `hidden` olur;
/// - sorgu değerleri her zaman `hidden` olur; adları yalnızca harf, `_` ve `-` iken (en çok 24 karakter) kalır, yoksa ad da
///   gizlenir;
/// - ayrıştırılamayan, şeması izleyici ve indirme şemalarından (`schemes`) biri olmayan, sunucusu olmayan ya da sunucu adında
///   harf, rakam, `.`, `-`, `_` dışında bir karakter (ör. `%0a`) bulunan adres bütünüyle `hidden` olur.
/// `LogScrubber` izleyici adreslerini (yolunda `announce`/`scrape` olan) aynı kuralla gizler (madde 138), öbür adreslerde ise
/// günlükler yararlı kalsın diye yalnızca bilinen anahtar biçimlerini siler; burada adresin kendisi gösterildiği için her
/// adreste bilinmeyen her parça gizlenir.
public enum AddressMask {
    public static let hidden = "•••"

    public struct Masked: Equatable, Sendable {
        /// Gösterilecek metin.
        public var text: String
        /// Bir şey gizlendi mi (kullanıcı adı, parola, yol öğesi, sorgu değeri, parça ya da adresin tamamı).
        public var hidesSomething: Bool

        public init(text: String, hidesSomething: Bool) {
            self.text = text
            self.hidesSomething = hidesSomething
        }
    }

    /// İzleyici adreslerinde gösterilen yol öğeleri (küçük-büyük harf ayrımı yok).
    public static let pathWords: Set<String> = [
        "a", "an", "ann", "announce", "announce.php", "scrape", "scrape.php", "tracker", "tracker.php", "t", "tr", "bt", "api",
    ]
    /// Gösterilen şemalar: izleyiciler (http, https, udp, WebTorrent'in ws ve wss'i), web tohumları ve Metalink yansıları (ftp,
    /// ftps).
    public static let schemes: Set<String> = ["http", "https", "udp", "ws", "wss", "ftp", "ftps"]
    /// Gösterilen en çok yol öğesi ve sorgu öğesi; gösterilen metnin en çok karakteri.
    public static let maxPathItems = 8
    public static let maxQueryItems = 8
    public static let maxLength = 300

    public static func masked(_ address: String) -> Masked {
        let whole = Masked(text: hidden, hidesSomething: true)
        guard let components = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), schemes.contains(scheme), let host = host(of: components) else { return whole }
        var hides = components.user != nil || components.password != nil || components.fragment != nil
        var text = scheme + "://" + host
        if let port = components.port { text += ":\(port)" }
        let segments = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        for (index, segment) in segments.enumerated() {
            guard index < maxPathItems else {
                text += "/…"
                hides = true
                break
            }
            if segment.isEmpty || pathWords.contains(segment.lowercased()) {
                text += "/" + segment
            } else {
                text += "/" + hidden
                hides = true
            }
        }
        if let query = components.percentEncodedQuery, !query.isEmpty {
            var items: [String] = []
            for (index, item) in query.split(separator: "&", omittingEmptySubsequences: false).enumerated() {
                guard index < maxQueryItems else {
                    items.append("…")
                    hides = true
                    break
                }
                let parts = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let name = parts.first.map(String.init) ?? ""
                let shownName = isPlainName(name) ? name : hidden
                if shownName != name { hides = true }
                if parts.count > 1 {
                    let value = parts[1]
                    if !value.isEmpty { hides = true }
                    items.append(shownName + "=" + (value.isEmpty ? "" : hidden))
                } else {
                    items.append(shownName)
                }
            }
            text += "?" + items.joined(separator: "&")
        }
        if text.count > maxLength {
            text = String(text.prefix(maxLength - 1)) + "…"
            hides = true
        }
        return Masked(text: OpenSafety.visibleName(text), hidesSomething: hides)
    }

    /// Adresin sunucusu (küçük harf, ASCII biçiminde; kullanıcı adı, parola ve kapı olmadan); yoksa ya da geçersizse nil.
    public static func host(of address: String) -> String? {
        URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap(host(of:))
    }

    /// Sunucu adı: 1–253 karakter, yalnızca ASCII harf, rakam, `.`, `-`, `_`; ya da köşeli ayraç içinde bir IPv6 adresi.
    static func host(of components: URLComponents) -> String? {
        guard let host = components.encodedHost?.lowercased(), !host.isEmpty, host.count <= 253 else { return nil }
        let allowed: (Unicode.Scalar) -> Bool = { ("a"..."z").contains($0) || ("0"..."9").contains($0) || ".-_".unicodeScalars.contains($0) }
        if host.hasPrefix("[") {
            let inner = host.dropFirst().dropLast()
            guard host.hasSuffix("]"), !inner.isEmpty,
                  inner.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) || ":.".unicodeScalars.contains($0) })
            else { return nil }
            return host
        }
        return host.unicodeScalars.allSatisfy(allowed) ? host : nil
    }

    /// Sorgu adı gösterilir mi: 1–24 karakter, yalnızca ASCII harf, `_` ve `-`.
    static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 24
            && name.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0) || $0 == "_" || $0 == "-" }
    }
}
