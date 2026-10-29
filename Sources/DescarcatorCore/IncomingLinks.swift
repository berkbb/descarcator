// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorShared
import Foundation

/// Başka uygulamalardan gelen bağlantılar (madde 8): Hizmetler menüsündeki "Bağlantıları Descarcator ile İndir" seçilen
/// metni (düz metin, RTF'nin bağlantı öznitelikleri, HTML'nin `href` değerleri), Chrome ve Edge eklentisi bir `descarcator:`
/// adresini (`BrowserLinkRequest`) verir. Bu girdiye güvenilmez: her web sayfası seçilen metne görünmeyen bağlantılar
/// koyabilir ya da tarayıcıya bir `descarcator:` adresi açtırabilir. Bu yüzden yalnızca Bağlantı Ekle penceresinin de kabul
/// ettiği http, https, ftp ve magnet bağlantıları alınır (`ShortcutInput.link`, `LinkClassifier`'ın sınırları); yerel yollar,
/// `file:`, `javascript:`, `data:`, kullanıcı adı ya da parola taşıyan ve gizli ya da yön değiştiren karakterli bağlantılar
/// alınmaz, sunucu adları ASCII (punycode) biçimine çevrilir. Bağlantılar yalnızca Bağlantı Ekle penceresini doldurur:
/// kullanıcı Ekle'ye basana kadar hiçbir şey eklenmez, başlatılmaz ve hiçbir sunucuya bağlanılmaz.
///
/// HTML hiçbir zaman `NSAttributedString`'in HTML okuyucusuyla okunmaz (WebKit'i çalıştırır, uzak kaynak yükleyebilir):
/// sınırlı bir tarayıcı yalnızca `<a>` ve `<area>` etiketlerinin `href` değerlerini okur.
public enum IncomingLinks {
    /// Kabul edilen şemalar: Bağlantı Ekle penceresinin aria2'ye ve Transmission'a verdiği bağlantılar.
    public static let schemes = ShortcutInput.linkSchemes
    /// Okunan en uzun düz metin ya da HTML (UTF-8 bayt) ve okunan en büyük RTF; ötesine bakılmaz.
    public static let maxInputBytes = 1 << 20
    /// Bir girdiden toplanan en çok aday (kabul edilenler ayrıca `LinkClassifier.maxLinks` ile sınırlıdır).
    public static let maxCandidates = 20 * LinkClassifier.maxLinks

    /// Bir adayın neden alınmadığı.
    public enum Refusal: Error, Equatable, Sendable {
        /// Şeması http, https, ftp ya da magnet değil (`file:`, `javascript:`, `data:`, `mailto:`…), yerel yol, sunucusuz,
        /// çok uzun ya da bozuk.
        case unsupported
        /// Kullanıcı adı ya da parola taşıyor: "https://banka.example@kötü.example/" gibi bağlantılar gerçek sunucuyu gizler.
        case credentials
        /// Görünmeyen ya da yön değiştiren karakter (`OpenSafety.hasDeceptiveCharacters`), yüzde kodlamalı ya da ters bölülü
        /// sunucu adı: tarayıcının ve motorun okuduğu sunucu ayrışabilir.
        case deceptive
    }

    /// Kabul edilen bağlantılar (geldikleri sırayla, yinelenmeden, en çok `LinkClassifier.maxLinks`) ve alınmayanların sayısı.
    public struct Batch: Equatable, Sendable {
        public var links: [String]
        /// Alınmayan adaylar (şema, kullanıcı adı ya da parola, gizli karakter, uzunluk, okunamayan kodlama); aynı metin bir
        /// kez sayılır.
        public var refused: Int
        /// Sınır dolduğu için alınmayan bağlantılar.
        public var overLimit: Int

        public init(links: [String] = [], refused: Int = 0, overLimit: Int = 0) {
            self.links = links
            self.refused = refused
            self.overLimit = overLimit
        }

        /// Pencerenin "alınmayan bağlantı" sayısı.
        public var leftOut: Int { refused + overLimit }
        public var isEmpty: Bool { links.isEmpty }

        /// Sonra gelen bir toplu gelişi ekler (açılış beklenirken gelen çağrılar tek pencerede birleşir).
        public mutating func merge(_ other: Batch) {
            var keys = Set(links.map(IncomingLinks.key(of:)))
            refused += other.refused
            overLimit += other.overLimit
            for link in other.links where keys.insert(IncomingLinks.key(of: link)).inserted {
                if links.count < LinkClassifier.maxLinks { links.append(link) } else { overLimit += 1 }
            }
        }
    }

    // MARK: Denetim

    /// Tek bir adayı denetler. - Returns: Pencereye yazılacak ve motora verilecek biçim (http, https ve ftp'de sunucu adı
    /// ASCII; geri kalanı olduğu gibi) ya da neden alınmadığı.
    public static func accept(_ raw: String) -> Result<String, Refusal> {
        // Görünmeyen ve yön değiştiren karakterler (denetim karakterleri dahil) kenarlarda da kırpılmaz: bağlantı reddedilir.
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if OpenSafety.hasDeceptiveCharacters(trimmed) { return .failure(.deceptive) }
        // Şema, uzunluk, tek satır ve sınıflandırma Kestirmeler'deki ve Bağlantı Ekle penceresindeki gibi.
        guard case .success(let link) = ShortcutInput.link(trimmed) else { return .failure(.unsupported) }
        let text = link.text
        // Kısaltılarak gösterilmiş ("…") bir adres gerçek bir adres değildir.
        if text.unicodeScalars.contains("\u{2026}") { return .failure(.unsupported) }
        if link.kind == .magnet { return .success(text) }
        guard let authority = authorityRange(in: text) else { return .failure(.unsupported) }
        let authorityText = text[authority]
        if authorityText.contains("@") { return .failure(.credentials) }
        if authorityText.contains(where: { $0 == "\\" || $0 == "%" }) { return .failure(.deceptive) }
        guard let components = URLComponents(string: text), components.user == nil, components.password == nil,
              let encodedHost = components.encodedHost, !encodedHost.isEmpty else { return .failure(.unsupported) }
        if let port = components.port, !(1...65_535).contains(port) { return .failure(.unsupported) }
        let host = hostRange(in: text, authority: authority)
        if text[host].unicodeScalars.allSatisfy(\.isASCII) { return .success(text) }
        // Başka alfabelerin benzer harfleriyle yazılmış adlar (ör. Kiril "аррӏе.com") ASCII biçimde gösterilir ve motora öyle
        // verilir ("xn--80ak6aa92e.com"): tarayıcıların karışık alfabeli adları gösterdiği gibi.
        guard encodedHost.unicodeScalars.allSatisfy(\.isASCII), !encodedHost.contains("%") else { return .failure(.deceptive) }
        var normalized = text
        normalized.replaceSubrange(host, with: encodedHost)
        guard normalized.count <= LinkClassifier.maxLength else { return .failure(.unsupported) }
        return .success(normalized)
    }

    /// Adayları sırayla denetler, yinelenenleri atar ve sınırı uygular. Şeması olmayan adaylar (göreli adresler, "#bölüm")
    /// sayılmadan atlanır: seçilen bir paragrafın sayfa içi bağlantıları "alınmayan bağlantı" değildir.
    public static func batch(_ candidates: some Sequence<String>) -> Batch {
        var batch = Batch()
        var seen = Set<String>()
        var refusedSeen = Set<String>()
        for candidate in candidates {
            switch accept(candidate) {
            case .success(let link):
                guard seen.insert(key(of: link)).inserted else { continue }
                if batch.links.count < LinkClassifier.maxLinks { batch.links.append(link) } else { batch.overLimit += 1 }
            case .failure:
                let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                guard hasScheme(trimmed), refusedSeen.insert(trimmed).inserted else { continue }
                batch.refused += 1
            }
        }
        return batch
    }

    /// Yinelenenleri ayırt eden anahtar: http, https ve ftp adreslerinde şema ve yetki bölümü (sunucu) küçük harfle; magnet
    /// bağlantıları olduğu gibi.
    public static func key(of link: String) -> String {
        guard let colon = link.firstIndex(of: ":") else { return link }
        let scheme = link[..<colon].lowercased()
        guard scheme != "magnet", let authority = authorityRange(in: link) else { return scheme + link[colon...] }
        return scheme + link[colon..<authority.lowerBound] + link[authority].lowercased() + link[authority.upperBound...]
    }

    /// "şema:" ile başlıyor mu (RFC 3986: harf, sonra harf, rakam, "+", "-", ".").
    static func hasScheme(_ text: String) -> Bool {
        guard let colon = text.firstIndex(of: ":"), colon != text.startIndex else { return false }
        let scheme = text[..<colon]
        guard let first = scheme.first, first.isASCII, first.isLetter else { return false }
        return scheme.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == ".") }
    }

    /// "://" ile ilk "/", "?" ya da "#" arasındaki yetki bölümü (http, https, ftp).
    static func authorityRange(in text: String) -> Range<String.Index>? {
        guard let separator = text.range(of: "://") else { return nil }
        let rest = text[separator.upperBound...]
        let end = rest.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? rest.endIndex
        return separator.upperBound..<end
    }

    /// Yetki bölümündeki sunucu adı: kapı numarası dışarıda, IPv6 adresi köşeli ayraçlarıyla.
    static func hostRange(in text: String, authority: Range<String.Index>) -> Range<String.Index> {
        let authorityText = text[authority]
        if authorityText.hasPrefix("[") {
            let close = authorityText.firstIndex(of: "]").map { authorityText.index(after: $0) } ?? authorityText.endIndex
            return authority.lowerBound..<close
        }
        if let colon = authorityText.lastIndex(of: ":"),
           authorityText[authorityText.index(after: colon)...].allSatisfy({ $0.isASCII && $0.isNumber }) {
            return authority.lowerBound..<colon
        }
        return authority
    }

    // MARK: Açık pencereye ekleme

    /// Açık Bağlantı Ekle penceresinin metnine yeni bağlantıları ekler: yazılanın yerine geçmez, pencerede zaten olanları
    /// (aynı anahtar) atlar ve pencerenin gösterdiği en çok `LinkClassifier.maxLinks` satırı aşmaz.
    /// - Returns: Yeni metin, eklenen ve sınır yüzünden eklenmeyen bağlantı sayısı.
    public static func appending(_ links: [String], to text: String) -> (text: String, added: Int, overLimit: Int) {
        let existing = LinkClassifier.classify(text: text)
        var keys = Set(existing.map { key(of: $0.text) })
        var room = LinkClassifier.maxLinks - existing.count
        var added: [String] = []
        var overLimit = 0
        for link in links where keys.insert(key(of: link)).inserted {
            if room > 0 {
                added.append(link)
                room -= 1
            } else {
                overLimit += 1
            }
        }
        guard !added.isEmpty else { return (text, 0, overLimit) }
        let separator = text.isEmpty || text.hasSuffix("\n") ? "" : "\n"
        return (text + separator + added.joined(separator: "\n"), added.count, overLimit)
    }

    /// Ekleme sürerken pencereye gelen satırlar: `before`'da olmayan bağlantılar, sırayla. Pencere onlarla açık kalır, böylece
    /// Ekle'ye basıldıktan sonra gelen bağlantılar kaybolmaz.
    public static func arrivedLines(since before: String, in after: String) -> String {
        guard after != before else { return "" }
        let known = Set(LinkClassifier.classify(text: before).map { key(of: $0.text) })
        return LinkClassifier.classify(text: after).map(\.text).filter { !known.contains(key(of: $0)) }.joined(separator: "\n")
    }

    // MARK: Düz metin

    /// Düz metindeki bağlantı adayları: boşluklarla, denetim karakterleriyle, açılı ayraçlarla ve tırnaklarla ayrılmış
    /// parçalarda "http://", "https://", "ftp://" ya da "magnet:?" ile başlayan her şey. Cümle sonundaki noktalama ve eşi
    /// olmayan kapanış ayraçları atılır ("(bkz. https://x.example/a_(b).zip)." → "https://x.example/a_(b).zip"). Yalnızca
    /// ilk `maxInputBytes` okunur; orada kesilen son parça atılır.
    public static func candidates(inText text: String) -> [String] {
        var result: [String] = []
        var token: [Unicode.Scalar] = []
        var bytes = 0
        var truncated = false
        for scalar in text.unicodeScalars {
            bytes += UTF8.width(scalar)
            if bytes > maxInputBytes {
                truncated = true
                break
            }
            if isTextSeparator(scalar) {
                if !token.isEmpty { result += candidates(inToken: token) }
                token.removeAll(keepingCapacity: true)
                if result.count >= maxCandidates { break }
            } else {
                token.append(scalar)
            }
        }
        if !truncated, !token.isEmpty { result += candidates(inToken: token) }
        return Array(result.prefix(maxCandidates))
    }

    /// Bağlantıyı bitiren karakterler: boşluklar, denetim karakterleri, satır ayırıcıları, açılı ayraçlar ve tırnaklar.
    static func isTextSeparator(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isWhitespace { return true }
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator:
            return true
        default:
            return textSeparators.contains(scalar)
        }
    }

    static let textSeparators = Set("<>\"`\u{2018}\u{2019}\u{201A}\u{201C}\u{201D}\u{201E}\u{00AB}\u{00BB}\u{2039}\u{203A}\u{300C}\u{300D}\u{300E}\u{300F}".unicodeScalars)
    static let textPrefixes: [[Unicode.Scalar]] = ["https://", "http://", "ftp://", "magnet:?"].map { Array($0.unicodeScalars) }
    static let trailingPunctuation = Set(".,;:!?'*".unicodeScalars)
    static let closers: [Unicode.Scalar: Unicode.Scalar] = [")": "(", "]": "[", "}": "{"]

    /// Bir parçadaki adaylar: her şema başlangıcından bir sonrakine kadar ("https://a.example/x,https://b.example/y" iki
    /// adaydır). Şemanın önünde harf ya da rakam varsa ("xhttp://") başlangıç sayılmaz.
    static func candidates(inToken token: [Unicode.Scalar]) -> [String] {
        var starts: [(index: Int, length: Int)] = []
        var index = 0
        while index < token.count {
            if let length = prefixLength(in: token, at: index), index == 0 || !isSchemeCharacter(token[index - 1]) {
                starts.append((index, length))
                index += length
            } else {
                index += 1
            }
        }
        var result: [String] = []
        for (position, start) in starts.enumerated() {
            let end = position + 1 < starts.count ? starts[position + 1].index : token.count
            let trimmed = trimTrailing(token[start.index..<end])
            // Yalnızca "https://" yazan bir cümle bağlantı değildir.
            guard trimmed.count > start.length else { continue }
            var view = String.UnicodeScalarView()
            view.append(contentsOf: trimmed)
            result.append(String(view))
        }
        return result
    }

    static func prefixLength(in token: [Unicode.Scalar], at index: Int) -> Int? {
        for prefix in textPrefixes where index + prefix.count <= token.count {
            var matches = true
            for offset in prefix.indices where lowercasedASCII(token[index + offset]) != prefix[offset] {
                matches = false
                break
            }
            if matches { return prefix.count }
        }
        return nil
    }

    static func lowercasedASCII(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        (65...90).contains(scalar.value) ? Unicode.Scalar(scalar.value + 32)! : scalar
    }

    static func isSchemeCharacter(_ scalar: Unicode.Scalar) -> Bool {
        scalar.isASCII && (scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || scalar == "+" || scalar == "-" || scalar == ".")
    }

    /// Sondaki noktalama ve eşi olmayan kapanış ayraçları. Ayraçlar bir kez sayılır: her kırpmada parçanın tamamını yeniden
    /// saymak, 1 MiB'a kadar uzayabilen "https://a.example)))…" gibi bir parçada kareli zaman alıyordu (16 000 ayraç 11 sn;
    /// Hizmetler menüsü ana iş parçacığında okur; madde 135'in bulanıklık testi buldu).
    static func trimTrailing(_ scalars: ArraySlice<Unicode.Scalar>) -> ArraySlice<Unicode.Scalar> {
        var result = scalars
        var counts: [Unicode.Scalar: Int] = [:]
        for scalar in result {
            switch scalar {
            case "(", ")", "[", "]", "{", "}": counts[scalar, default: 0] += 1
            default: break
            }
        }
        while let last = result.last {
            if trailingPunctuation.contains(last) {
                result.removeLast()
            } else if let open = closers[last], counts[open, default: 0] < counts[last, default: 0] {
                result.removeLast()
                counts[last, default: 0] -= 1
            } else {
                break
            }
        }
        return result
    }

    // MARK: Zengin metin (RTF)

    /// Zengin metnin bağlantı öznitelikleri (`NSLink`: URL ya da metin), belgedeki sırayla. RTF'yi uygulama AppKit'in RTF
    /// okuyucusuyla açar (HTML okuyucusuyla hiçbir zaman); öznitelik anahtarı AppKit'siz yazılır.
    public static func candidates(inAttributedString text: NSAttributedString) -> [String] {
        var result: [String] = []
        let key = NSAttributedString.Key("NSLink")
        text.enumerateAttribute(key, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            switch value {
            case let url as URL: result.append(url.absoluteString)
            case let string as String: result.append(string)
            default: break
            }
            if result.count >= maxCandidates { stop.pointee = true }
        }
        return result
    }

    // MARK: HTML

    /// HTML'deki `<a href>` ve `<area href>` değerleri, belgedeki sırayla (karakter başvuruları çözülür, sekme ve satır
    /// sonları atılır). Yorumlar, `<script>`, `<style>`, `<textarea>` ve `<title>` içi atlanır; kapanmayan bir etiket ya da
    /// tırnak, tarayıcılarda olduğu gibi belgenin geri kalanını yutar. Yalnızca ilk `maxInputBytes` okunur ve tarama
    /// doğrusaldır (kapanmayan tırnaklar ve etiketler onu kareli zamana sokmaz).
    public static func candidates(inHTML html: String) -> [String] {
        var scanner = HTMLScanner(bytes: Array(html.utf8.prefix(maxInputBytes)))
        return scanner.hrefs()
    }

    struct HTMLScanner {
        let bytes: [UInt8]
        var index = 0
        var result: [String] = []
        /// Bir baytın aranıp bulunamadığı en erken konum: oradan sonra aramak boşunadır (kapanmayan tırnaklar tarayıcıyı
        /// kareli zamana sokmaz).
        var missing: [UInt8: Int] = [:]

        static let rawTextTags: Set<String> = ["script", "style", "textarea", "title", "xmp", "noscript"]
        static let linkTags: Set<String> = ["a", "area"]

        init(bytes: [UInt8]) { self.bytes = bytes }

        mutating func hrefs() -> [String] {
            while index < bytes.count, result.count < IncomingLinks.maxCandidates {
                guard bytes[index] == UInt8(ascii: "<") else {
                    index += 1
                    continue
                }
                if starts(with: "<!--", at: index) {
                    index = find(sequence: "-->", from: index + 4).map { $0 + 3 } ?? bytes.count
                    continue
                }
                let next = index + 1 < bytes.count ? bytes[index + 1] : 0
                if next == UInt8(ascii: "!") || next == UInt8(ascii: "?") || next == UInt8(ascii: "/") {
                    guard let close = find(UInt8(ascii: ">"), from: index + 1) else { break }
                    index = close + 1
                    continue
                }
                guard Self.isLetter(next) else {
                    index += 1
                    continue
                }
                var cursor = index + 1
                while cursor < bytes.count, Self.isTagNameByte(bytes[cursor]) { cursor += 1 }
                let name = Self.lowercased(bytes[(index + 1)..<cursor])
                // Kapanmayan bir etiket ya da tırnak, tarayıcılarda olduğu gibi belgenin geri kalanını yutar: tarama biter
                // (her bayta en çok bir kez bakılır).
                guard let end = attributes(from: cursor, collectsHref: Self.linkTags.contains(name)) else { break }
                index = end
                if Self.rawTextTags.contains(name) { index = skipRawText(name, from: index) }
            }
            return result
        }

        /// Etiketin özniteliklerini ">"ye kadar okur. - Returns: ">"den sonraki konum; etiket kapanmıyorsa nil.
        mutating func attributes(from start: Int, collectsHref: Bool) -> Int? {
            var cursor = start
            var href: String?
            while cursor < bytes.count {
                while cursor < bytes.count, Self.isSpace(bytes[cursor]) || bytes[cursor] == UInt8(ascii: "/") { cursor += 1 }
                guard cursor < bytes.count else { return nil }
                if bytes[cursor] == UInt8(ascii: ">") {
                    if let href { result.append(href) }
                    return cursor + 1
                }
                let nameStart = cursor
                while cursor < bytes.count, !Self.isSpace(bytes[cursor]), bytes[cursor] != UInt8(ascii: "="),
                      bytes[cursor] != UInt8(ascii: ">"), bytes[cursor] != UInt8(ascii: "/") {
                    cursor += 1
                }
                // "=" ile başlayan ad: bayt atlanır (sonsuz döngü olmasın).
                if cursor == nameStart { cursor += 1 }
                let attribute = Self.lowercased(bytes[nameStart..<cursor])
                while cursor < bytes.count, Self.isSpace(bytes[cursor]) { cursor += 1 }
                guard cursor < bytes.count, bytes[cursor] == UInt8(ascii: "=") else { continue }
                cursor += 1
                while cursor < bytes.count, Self.isSpace(bytes[cursor]) { cursor += 1 }
                guard cursor < bytes.count else { return nil }
                let value: ArraySlice<UInt8>
                let quote = bytes[cursor]
                if quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
                    guard let close = find(quote, from: cursor + 1) else { return nil }
                    value = bytes[(cursor + 1)..<close]
                    cursor = close + 1
                } else {
                    let valueStart = cursor
                    while cursor < bytes.count, !Self.isSpace(bytes[cursor]), bytes[cursor] != UInt8(ascii: ">") { cursor += 1 }
                    value = bytes[valueStart..<cursor]
                }
                // HTML'de aynı öznitelik iki kez yazılırsa ilki geçerlidir.
                if collectsHref, attribute == "href", href == nil { href = Self.decodeHref(value) }
            }
            return nil
        }

        /// `<script>` gibi etiketlerin içi metindir: kapanış etiketine kadar atlanır.
        mutating func skipRawText(_ name: String, from start: Int) -> Int {
            var cursor = start
            while let open = find(UInt8(ascii: "<"), from: cursor) {
                let nameStart = open + 2
                if open + 1 < bytes.count, bytes[open + 1] == UInt8(ascii: "/"), nameStart + name.utf8.count <= bytes.count,
                   Self.lowercased(bytes[nameStart..<(nameStart + name.utf8.count)]) == name {
                    return open
                }
                cursor = open + 1
            }
            return bytes.count
        }

        func starts(with text: String, at position: Int) -> Bool {
            let pattern = Array(text.utf8)
            guard position + pattern.count <= bytes.count else { return false }
            return bytes[position..<(position + pattern.count)].elementsEqual(pattern)
        }

        func find(sequence text: String, from start: Int) -> Int? {
            let pattern = Array(text.utf8)
            guard let first = pattern.first, start < bytes.count else { return nil }
            var cursor = start
            while cursor + pattern.count <= bytes.count {
                if bytes[cursor] == first, bytes[cursor..<(cursor + pattern.count)].elementsEqual(pattern) { return cursor }
                cursor += 1
            }
            return nil
        }

        /// Tek bir bayt arar; bulunamadıysa sonraki aramalar o konumdan sonrası için hemen biter.
        mutating func find(_ byte: UInt8, from start: Int) -> Int? {
            if let known = missing[byte], start >= known { return nil }
            var cursor = start
            while cursor < bytes.count {
                if bytes[cursor] == byte { return cursor }
                cursor += 1
            }
            missing[byte] = min(missing[byte] ?? start, start)
            return nil
        }

        static func isSpace(_ byte: UInt8) -> Bool {
            byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0C || byte == 0x0D
        }

        static func isLetter(_ byte: UInt8) -> Bool { (65...90).contains(byte) || (97...122).contains(byte) }

        static func isTagNameByte(_ byte: UInt8) -> Bool { isLetter(byte) || (48...57).contains(byte) || byte == UInt8(ascii: "-") }

        static func lowercased(_ bytes: ArraySlice<UInt8>) -> String {
            String(decoding: bytes.map { (65...90).contains($0) ? $0 + 32 : $0 }, as: UTF8.self)
        }

        /// Öznitelik değeri adres olarak: karakter başvuruları çözülür, sekme ve satır sonları atılır (adres ayrıştırıcısının
        /// yaptığı gibi), baştaki ve sondaki boşluklar kırpılır.
        static func decodeHref(_ value: ArraySlice<UInt8>) -> String {
            let decoded = decodeCharacterReferences(String(decoding: value, as: UTF8.self))
            var view = String.UnicodeScalarView()
            view.append(contentsOf: decoded.unicodeScalars.filter { $0 != "\t" && $0 != "\n" && $0 != "\r" })
            return String(view).trimmingCharacters(in: CharacterSet(charactersIn: " \u{0C}"))
        }

        static func decodeCharacterReferences(_ text: String) -> String {
            guard text.contains("&") else { return text }
            var result = String.UnicodeScalarView()
            var scalars = Array(text.unicodeScalars)[...]
            while let scalar = scalars.popFirst() {
                guard scalar == "&", let end = scalars.prefix(32).firstIndex(of: ";") else {
                    result.append(scalar)
                    continue
                }
                var nameView = String.UnicodeScalarView()
                nameView.append(contentsOf: scalars[scalars.startIndex..<end])
                guard let decoded = reference(String(nameView)) else {
                    result.append(scalar)
                    continue
                }
                result.append(decoded)
                scalars = scalars[(end + 1)...]
            }
            return String(result)
        }

        /// "amp", "#38", "#x26" gibi bir başvurunun karakteri; bilinmeyen adlar olduğu gibi kalır.
        static func reference(_ name: String) -> Unicode.Scalar? {
            switch name {
            case "amp": return "&"
            case "lt": return "<"
            case "gt": return ">"
            case "quot": return "\""
            case "apos": return "'"
            case "nbsp": return "\u{00A0}"
            default:
                guard name.hasPrefix("#") else { return nil }
                let digits = name.dropFirst()
                let value: UInt32? = if digits.first == "x" || digits.first == "X" {
                    digits.count > 1 && digits.count <= 7 ? UInt32(digits.dropFirst(), radix: 16) : nil
                } else {
                    !digits.isEmpty && digits.count <= 8 ? UInt32(digits, radix: 10) : nil
                }
                guard let value, value != 0, let scalar = Unicode.Scalar(value) else { return nil }
                return scalar
            }
        }
    }
}
