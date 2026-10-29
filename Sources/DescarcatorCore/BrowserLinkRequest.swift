// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Chrome ve Edge eklentisinin açtığı adres (madde 8): `descarcator://add?url=<yüzdeyle kodlanmış bağlantı>`; `url`
/// öğesi tekrarlanabilir. Tarayıcı adresi macOS'e vermeden önce kullanıcıya sorar, Descarcator da yalnızca Bağlantı Ekle
/// penceresini doldurur: kullanıcı Ekle'ye basana kadar hiçbir şey eklenmez, başlatılmaz ve hiçbir sunucuya bağlanılmaz.
/// Ağa açık bir denetim yüzeyi değildir (kırmızı çizgi 4): adresi Launch Services yalnızca bu Mac'te verir; yerel
/// mesajlaşma (native messaging) bildirimine ve tarayıcıların profil klasörlerine yazmaya gerek yoktur, Chrome ve Edge için
/// aynıdır. Herhangi bir web sayfası da tarayıcıya bu adresi açtırabileceği için girdiye güvenilmez: yalnızca `add` eylemi
/// ve `url` öğeleri, `LinkClassifier`'ın sınırları içinde; her bağlantı `IncomingLinks` ile denetlenir, başka her şey
/// (başka eylem, başka öğe, kullanıcı adı, kapı, yol ya da parça) reddedilir.
public enum BrowserLinkRequest {
    public static let scheme = "descarcator"
    public static let addAction = "add"
    public static let linkItem = "url"
    /// Adresin en çok uzunluğu (UTF-8 bayt): Chrome'un adres sınırı, 2 MiB.
    public static let maxLength = 2 << 20

    public enum Failure: Error, Equatable, Sendable {
        /// `descarcator:` adresi değil.
        case notThisScheme
        /// Eylem `add` değil ya da adreste kullanıcı adı, kapı ya da bir yol var.
        case unknownAction
        /// `url` dışında bir öğe ya da adreste bir parça ("#…") var.
        case unknownItem
        /// Adres `maxLength`'ten uzun.
        case tooLong
        /// `LinkClassifier.maxLinks`'ten çok `url` öğesi.
        case tooMany
        /// Hiç `url` öğesi yok.
        case empty
    }

    /// Adres bu uygulamanın şemasında mı (`AppModel.open` onu öbür adreslerden ayırır).
    public static func isBrowserLink(_ url: URL) -> Bool { url.scheme?.lowercased() == scheme }

    public static func parse(_ url: URL) -> Result<IncomingLinks.Batch, Failure> { parse(url.absoluteString) }

    /// Adresi okur: her `url` değeri bir kez ve kesin olarak çözülür (geçersiz yüzde kodlaması ya da UTF-8 olmayan bayt o
    /// bağlantıyı alınmayanlara katar; "+" boşluk sayılmaz), sonra `IncomingLinks.batch` ile denetlenir. Bağlantıların
    /// hiçbiri alınmasa da adres geçerliyse başarılıdır (çağıran "hiçbir şey eklenmedi" der).
    public static func parse(_ text: String) -> Result<IncomingLinks.Batch, Failure> {
        guard text.utf8.count <= maxLength else { return .failure(.tooLong) }
        guard let colon = text.firstIndex(of: ":"), text[..<colon].lowercased() == scheme else { return .failure(.notThisScheme) }
        let rest = text[text.index(after: colon)...]
        guard rest.hasPrefix("//") else { return .failure(.unknownAction) }
        let address = rest.dropFirst(2)
        if address.contains("#") { return .failure(.unknownItem) }
        let queryStart = address.firstIndex(of: "?")
        let beforeQuery = address[..<(queryStart ?? address.endIndex)]
        let pathStart = beforeQuery.firstIndex(of: "/") ?? beforeQuery.endIndex
        let path = beforeQuery[pathStart...]
        guard beforeQuery[..<pathStart].lowercased() == addAction, path.isEmpty || path == "/" else { return .failure(.unknownAction) }
        guard let queryStart else { return .failure(.empty) }
        var candidates: [String] = []
        var undecodable = 0
        var items = 0
        for item in address[address.index(after: queryStart)...].split(separator: "&") {
            guard let equals = item.firstIndex(of: "="), item[..<equals] == linkItem else { return .failure(.unknownItem) }
            items += 1
            guard items <= LinkClassifier.maxLinks else { return .failure(.tooMany) }
            if let value = String(item[item.index(after: equals)...]).removingPercentEncoding {
                candidates.append(value)
            } else {
                undecodable += 1
            }
        }
        guard items > 0 else { return .failure(.empty) }
        var batch = IncomingLinks.batch(candidates)
        batch.refused += undecodable
        return .success(batch)
    }

    /// Eklentinin kurduğu adres (`background.js` aynısını `encodeURIComponent` ile yapar; testler ikisini karşılaştırır).
    public static func address(for links: [String]) -> String {
        "\(scheme)://\(addAction)?" + links.map { "\(linkItem)=" + ($0.addingPercentEncoding(withAllowedCharacters: componentAllowed) ?? "") }
            .joined(separator: "&")
    }

    /// `encodeURIComponent`'in kodlamadan bıraktığı karakterler.
    static let componentAllowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
}
