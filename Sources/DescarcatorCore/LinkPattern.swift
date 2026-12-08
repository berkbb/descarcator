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
        /// Kalıp taşıyan satır sayısı.
        public var patterns: Int
        /// Kalıpların açıldığı bağlantı sayısı; metnin toplamı sınırı aşıyorsa nil.
        public var links: Int?
        /// Kalıpları açılmış metin; sınır aşıldıysa nil.
        public var expandedText: String?
    }

    /// Bir satırı açar; satırda kalıp yoksa nil.
    public static func expand(_ raw: String, limit: Int = LinkClassifier.maxLinks) -> Expansion? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        guard text.count <= LinkClassifier.maxLength, let pathStart = pathStart(of: text) else { return nil }
        var segments: [[String]] = []
        var total = 1
        var cursor = pathStart
        for match in text[pathStart...].matches(of: #/\[(?:(\d{1,9})-(\d{1,9})|([A-Za-z])-([A-Za-z]))(?::(\d{1,6}))?\]/#) {
            let step = match.output.5.flatMap { Int($0) } ?? 1
            let values: [String]?
            if let first = match.output.1, let last = match.output.2 {
                values = numbers(from: String(first), to: String(last), step: step, limit: limit)
            } else if let first = match.output.3, let last = match.output.4 {
                values = letters(from: Character(String(first)), to: Character(String(last)), step: step)
            } else {
                values = nil
            }
            guard let values else {
                // Geçerli bir aralık değilse (ters sıra, sıfır adım) olduğu gibi kalır; çok büyükse sınır aşılmıştır.
                if isOversized(match.output.1, match.output.2, step: step, limit: limit) { return .tooMany }
                continue
            }
            let (product, overflow) = total.multipliedReportingOverflow(by: values.count)
            guard !overflow, product <= limit else { return .tooMany }
            total = product
            segments.append([String(text[cursor..<match.range.lowerBound])])
            segments.append(values)
            cursor = match.range.upperBound
        }
        guard !segments.isEmpty else { return nil }
        segments.append([String(text[cursor...])])
        let prefix = String(text[..<pathStart])
        // İlk aralık en yavaş değişir (aria2'deki gibi).
        let links = segments.reduce([prefix]) { partial, segment in partial.flatMap { head in segment.map { head + $0 } } }
        return .links(links)
    }

    /// Metindeki kalıplı satırlar; hiç yoksa nil. Boş satırlar ve yorumlar ("#") olduğu gibi kalır.
    public static func summary(of text: String, limit: Int = LinkClassifier.maxLinks) -> Summary? {
        var patterns = 0
        var links = 0
        var fromPatterns = 0
        var tooMany = false
        var lines: [String] = []
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else {
                lines.append(line)
                continue
            }
            switch line.contains("[") ? expand(line, limit: limit) : nil {
            case .links(let expanded):
                patterns += 1
                links += expanded.count
                fromPatterns += expanded.count
                lines.append(contentsOf: expanded)
            case .tooMany:
                patterns += 1
                tooMany = true
            case nil:
                links += 1
                lines.append(line)
            }
        }
        guard patterns > 0 else { return nil }
        guard !tooMany, links <= limit else { return Summary(patterns: patterns, links: nil, expandedText: nil) }
        return Summary(patterns: patterns, links: fromPatterns, expandedText: lines.joined(separator: "\n"))
    }

    /// Sunucu adından sonraki ilk "/" (http, https ve ftp bağlantılarında); yoksa nil.
    private static func pathStart(of text: String) -> String.Index? {
        let lowered = text.lowercased()
        guard let scheme = ["http://", "https://", "ftp://"].first(where: lowered.hasPrefix) else { return nil }
        let afterScheme = text.index(text.startIndex, offsetBy: scheme.count)
        return text[afterScheme...].firstIndex(of: "/")
    }

    private static func numbers(from first: String, to last: String, step: Int, limit: Int) -> [String]? {
        guard let start = Int(first), let end = Int(last), start <= end, step >= 1, (end - start) / step < limit else { return nil }
        let width = first.count > 1 && first.hasPrefix("0") ? first.count : 0
        return stride(from: start, through: end, by: step).map { value in
            let digits = String(value)
            return String(repeating: "0", count: max(0, width - digits.count)) + digits
        }
    }

    private static func isOversized(_ first: Substring?, _ last: Substring?, step: Int, limit: Int) -> Bool {
        guard let first, let last, let start = Int(first), let end = Int(last), start <= end, step >= 1 else { return false }
        return (end - start) / step >= limit
    }

    private static func letters(from first: Character, to last: Character, step: Int) -> [String]? {
        guard let start = first.asciiValue, let end = last.asciiValue, start <= end, step >= 1, first.isUppercase == last.isUppercase else {
            return nil
        }
        return stride(from: Int(start), through: Int(end), by: step).map { String(UnicodeScalar(UInt8($0))) }
    }
}
