// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Numaralı bağlantı kalıbı (madde 514): `https://example.org/bolum[01-12].zip` gibi bir satır her numara için bir
/// bağlantıya açılır. Yazım aria2'nin komut satırındaki `--parameterized-uri` seçeneğininkidir: `[başlangıç-bitiş]` ve
/// `[başlangıç-bitiş:adım]`, sayılarla ya da aynı türden tek harflerle; başında sıfır olan başlangıç genişliği korur
/// (`[08-10]` → 08, 09, 10). Kalıp yalnızca http, https ve ftp bağlantılarının sunucu adından sonraki kısmında aranır
/// (IPv6 adresleri köşeli ayraç kullanır). Açma her zaman kullanıcının isteğiyle yapılır (Bağlantı Ekle penceresindeki
/// düğme): başka bir uygulamadan gelen tek bir bağlantı kendiliğinden yüzlerce indirmeye dönüşmez (değişmez 16).
public enum LinkPattern {
    public enum Expansion: Equatable, Sendable {
        case links([String])
        /// Sınırdan çok bağlantı çıkardı.
        case tooMany
    }

    /// Metindeki kalıpların özeti.
    public struct Summary: Equatable, Sendable {
        /// Kalıp taşıyan satır sayısı (sınır aşıldıysa o ana kadar görülenler).
        public var patterns: Int
        /// Kalıpların açıldığı bağlantı sayısı; metnin toplamı sınırı aşıyorsa nil.
        public var links: Int?
    }

    /// Bir satırı açar; satırda kalıp yoksa nil.
    public static func expand(_ raw: String, limit: Int = LinkClassifier.maxLinks) -> Expansion? {
        switch parse(raw, limit: limit) {
        case nil: return nil
        case .tooMany: return .tooMany
        case .ranges(let prefix, let pieces, let tail, _):
            // İlk aralık en yavaş değişir (aria2'deki gibi).
            var links = [prefix]
            for piece in pieces {
                let values = piece.range.values()
                links = links.flatMap { head in values.map { head + piece.literal + $0 } }
            }
            return .links(links.map { $0 + tail })
        }
    }

    /// Metindeki kalıplı satırların sayımı; hiç yoksa nil. Pencere her çizimde çağırır: hiçbir bağlantı üretilmez, aralıklar
    /// yalnızca sayılır ve sınır aşılınca taramanın kalanı bırakılır (yapıştırılan çok uzun bir metin pencereyi dondurmaz).
    /// Açılmış bağlantıların toplam uzunluğu da sınırlıdır (`maxExpandedBytes`, bütün metin için): az sayıda çok uzun satır
    /// bağlantı sınırını aşmadan onlarca megabayta açılırdı.
    public static func summary(of text: String, limit: Int = LinkClassifier.maxLinks) -> Summary? {
        guard text.utf8.contains(UInt8(ascii: "[")) else { return nil }
        var patterns = 0
        var links = 0
        var fromPatterns = 0
        var expandedBytes = 0
        // Satırlar sırayla ayrılır (bütün metin önceden bölünmez): sınır aşılınca kalanı hiç okunmaz.
        var rest = text[...]
        while !rest.isEmpty {
            let end = rest.firstIndex(where: \.isNewline) ?? rest.endIndex
            let raw = rest[..<end]
            rest = end < rest.endIndex ? rest[rest.index(after: end)...] : rest[end...]
            guard let first = raw.first(where: { !$0.isWhitespace }), first != "#" else { continue }
            switch raw.utf8.contains(UInt8(ascii: "[")) ? parse(String(raw), limit: limit) : nil {
            case .ranges(_, _, _, let count):
                patterns += 1
                links += count
                fromPatterns += count
                expandedBytes += count * raw.utf8.count
                guard expandedBytes <= maxExpandedBytes else { return Summary(patterns: patterns, links: nil) }
            case .tooMany:
                return Summary(patterns: patterns + 1, links: nil)
            case nil:
                links += 1
            }
            guard links <= limit else { return patterns > 0 ? Summary(patterns: patterns, links: nil) : nil }
        }
        return patterns > 0 ? Summary(patterns: patterns, links: fromPatterns) : nil
    }

    /// Kalıpları açılmış metin (düğmeye basılınca); kalıp yoksa ya da sınır aşılıyorsa nil. Boş satırlar ve yorumlar ("#")
    /// olduğu gibi kalır.
    public static func expandedText(of text: String, limit: Int = LinkClassifier.maxLinks) -> String? {
        guard let summary = summary(of: text, limit: limit), summary.links != nil else { return nil }
        var lines: [String] = []
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(raw)
            if raw.utf8.contains(UInt8(ascii: "[")), raw.first(where: { !$0.isWhitespace }) != "#",
               case .links(let expanded) = expand(line, limit: limit) {
                lines.append(contentsOf: expanded)
            } else {
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Ayrıştırma

    private struct Interval {
        var start: Int
        var end: Int
        var step: Int
        /// Sayılarda baştaki sıfırlarla genişlik (0, yok); harflerde nil.
        var width: Int?

        var count: Int { (end - start) / step + 1 }

        func values() -> [String] {
            stride(from: start, through: end, by: step).map { value in
                guard let width else { return String(UnicodeScalar(UInt8(value))) }
                let digits = String(value)
                return String(repeating: "0", count: max(0, width - digits.count)) + digits
            }
        }
    }

    private enum Parsed {
        /// `prefix` + her parça için (`literal` + aralığın değeri) + `tail`; `count` bağlantı eder.
        case ranges(prefix: String, pieces: [(literal: String, range: Interval)], tail: String, count: Int)
        case tooMany
    }

    /// Bir satırdaki en çok aralık ve açılmış bağlantıların toplam uzunluğu: tek değerli aralıklar (`[0-0]`) bağlantı
    /// sayısını büyütmeden binlerce kez yinelenebilir; açma o zaman satır uzunluğu × aralık × bağlantı kadar kopyalar.
    /// Geçersiz aralıklar da (ters sıra, sıfır adım) sayılır.
    static let maxRanges = 16
    static let maxExpandedBytes = 4 << 20

    private static let trimmedCharacters = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)

    /// Satırdaki geçerli aralıklar, hiçbir bağlantı üretmeden; kalıp yoksa nil. Tarama baytlar üzerinde tek geçiştir (düzenli
    /// ifade megabaytlarca "[" taşıyan bir metinde her çizimi saniyelerce tutuyordu); rakamlar yalnızca ASCII'dir.
    private static func parse(_ raw: String, limit: Int) -> Parsed? {
        let text = raw.trimmingCharacters(in: trimmedCharacters)
        guard text.utf8.count <= LinkClassifier.maxLength, let pathStart = pathStart(of: text) else { return nil }
        let bytes = Array(text.utf8)
        func literal(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
        let start = text.utf8.distance(from: text.startIndex, to: pathStart)
        var pieces: [(literal: String, range: Interval)] = []
        var total = 1
        var seen = 0
        var cursor = start
        var index = start
        // Açık dış ayraçlar (aralık olmayan "["ler): onu gerçekten kapatan bir "]" (bir aralığın kendi "]"i değil) gelen dış
        // ayracın içindeki aralık ("[1-[1-3]]") kalıp sayılmaz; açılınca yeniden kalıp çıkardı ("[1-1]"). Kapanmayan dış ayraç
        // ("a[b/f[1-3]/g[4-5]") aralığı engellemez. Hangi dış ayracın kapandığı ilk geçişte bulunur; iki geçiş de doğrusaldır.
        let closed = closedBrackets(in: bytes, from: start)
        var open: [Int] = []
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "]") {
                _ = open.popLast()
                index += 1
                continue
            }
            guard bytes[index] == UInt8(ascii: "[") else {
                index += 1
                continue
            }
            guard let token = token(in: bytes, at: index) else {
                open.append(index)
                index += 1
                continue
            }
            if let outer = open.last, closed[outer] {
                index = token.end
                continue
            }
            seen += 1
            // Sınırdan çok aralık: geçerli biri görüldüyse açılamaz, hiçbiri geçerli değilse satır düz bir bağlantıdır.
            guard seen <= maxRanges else { return pieces.isEmpty ? nil : .tooMany }
            index = token.end
            // Geçerli bir aralık değilse (ters sıra, sıfır adım) olduğu gibi kalır.
            guard let range = token.range else { continue }
            let (product, overflow) = total.multipliedReportingOverflow(by: range.count)
            guard !overflow, product <= limit else { return .tooMany }
            total = product
            pieces.append((literal(cursor..<token.start), range))
            cursor = token.end
        }
        guard !pieces.isEmpty else { return nil }
        guard total * bytes.count <= maxExpandedBytes else { return .tooMany }
        return .ranges(prefix: literal(0..<start), pieces: pieces, tail: literal(cursor..<bytes.count), count: total)
    }

    /// `parse` ile aynı tarama: aralık olmayan her "[" için, onu kapatan ve bir aralığa ait olmayan bir "]" geliyor mu
    /// (dizin "[" yeri). Aralıkların içinde "[" olmaz; her "]" en içteki açık "["i kapatır.
    private static func closedBrackets(in bytes: [UInt8], from start: Int) -> [Bool] {
        var closed = [Bool](repeating: false, count: bytes.count)
        var open: [Int] = []
        var index = start
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "]") {
                if let outer = open.popLast() { closed[outer] = true }
                index += 1
            } else if bytes[index] == UInt8(ascii: "["), let token = token(in: bytes, at: index) {
                index = token.end
            } else {
                if bytes[index] == UInt8(ascii: "[") { open.append(index) }
                index += 1
            }
        }
        return closed
    }

    /// `at` yerindeki "[" ile başlayan aralık: `[sayı-sayı]`, `[harf-harf]`, isteğe bağlı `:adım`. Yazım uymuyorsa nil;
    /// uyuyor ama aralık geçersizse `range` nil. En çok 28 bayt okunur.
    private static func token(in bytes: [UInt8], at start: Int) -> (start: Int, end: Int, range: Interval?)? {
        var index = start + 1
        func digits(atMost count: Int) -> Substring? {
            let from = index
            while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 { index += 1 }
            guard index > from, index - from <= count else { return nil }
            return Substring(String(decoding: bytes[from..<index], as: UTF8.self))
        }
        func letter() -> Character? {
            guard index < bytes.count, (bytes[index] | 0x20) >= 0x61, (bytes[index] | 0x20) <= 0x7A else { return nil }
            index += 1
            return Character(UnicodeScalar(bytes[index - 1]))
        }
        func skip(_ byte: Character) -> Bool {
            guard index < bytes.count, bytes[index] == byte.asciiValue else { return false }
            index += 1
            return true
        }
        let numeric = index < bytes.count && bytes[index] >= 0x30 && bytes[index] <= 0x39
        var ends: (Substring, Substring)?
        var letters: (Character, Character)?
        if numeric {
            guard let first = digits(atMost: 9), skip("-"), let last = digits(atMost: 9) else { return nil }
            ends = (first, last)
        } else {
            guard let first = letter(), skip("-"), let last = letter() else { return nil }
            letters = (first, last)
        }
        var step = 1
        if skip(":") {
            guard let value = digits(atMost: 6).flatMap({ Int($0) }) else { return nil }
            step = value
        }
        guard skip("]") else { return nil }
        if let ends { return (start, index, numbers(from: ends.0, to: ends.1, step: step)) }
        if let letters { return (start, index, Self.letters(from: letters.0, to: letters.1, step: step)) }
        return nil
    }

    /// Sunucu adından sonraki ilk "/" (http, https ve ftp bağlantılarında); yoksa nil.
    private static func pathStart(of text: String) -> String.Index? {
        let scheme = text.prefix(8).lowercased()
        guard let length = ["http://", "https://", "ftp://"].first(where: scheme.hasPrefix)?.count else { return nil }
        return text[text.index(text.startIndex, offsetBy: length)...].firstIndex(of: "/")
    }

    private static func numbers(from first: Substring, to last: Substring, step: Int) -> Interval? {
        guard let start = Int(first), let end = Int(last), start <= end, step >= 1 else { return nil }
        return Interval(start: start, end: end, step: step, width: first.count > 1 && first.hasPrefix("0") ? first.count : 0)
    }

    private static func letters(from first: Character, to last: Character, step: Int) -> Interval? {
        guard let start = first.asciiValue, let end = last.asciiValue, start <= end, step >= 1, first.isUppercase == last.isUppercase else {
            return nil
        }
        return Interval(start: Int(start), end: Int(end), step: step, width: nil)
    }
}
