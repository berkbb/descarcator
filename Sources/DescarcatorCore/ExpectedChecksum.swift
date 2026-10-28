// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

// MARK: - Düz bağlantılarda beklenen özet (madde 69)

/// Kullanıcının bir bağlantıyla birlikte verdiği özet. aria2 dosyayı indirince kendisi karşılaştırır (indirmenin
/// `checksum=sha-256=<onaltılık>` seçeneği; 1.37.0'da ölçüldü: uyarsa "complete", uymazsa "error" ve `errorCode` "32",
/// dosya ve `.aria2` denetim dosyası yerinde kalır). Seçenek aria2'nin oturum dosyasına da yazılır; uygulama kaydı da
/// saklar (yeniden deneme, başka klasöre indirme, oturumu kaybolan indirme).
public struct ExpectedChecksum: Codable, Hashable, Sendable {
    /// Yalnızca güvenli özetler: MD5 ve SHA-1 bilerek değiştirilmiş bir dosyayı ayırt edemez, kabul edilmez.
    public enum Algorithm: String, Codable, CaseIterable, Sendable {
        case sha256 = "sha-256"
        case sha512 = "sha-512"

        /// Onaltılık özetin uzunluğu.
        public var hexLength: Int {
            switch self {
            case .sha256: 64
            case .sha512: 128
            }
        }

        /// Her dilde aynı ad ("SHA-256").
        public var displayName: String { rawValue.uppercased() }
    }

    public let algorithm: Algorithm
    /// Küçük harfli onaltılık özet.
    public let digest: String

    /// - Returns: nil: özet bu tür için onaltılık ve doğru uzunlukta değil.
    public init?(algorithm: Algorithm, digest: String) {
        let lower = digest.lowercased()
        guard lower.utf8.count == algorithm.hexLength, Self.isHex(lower) else { return nil }
        self.algorithm = algorithm
        self.digest = lower
    }

    /// aria2'nin `checksum` seçeneğinin değeri ("sha-256=<onaltılık>").
    public var aria2Value: String { "\(algorithm.rawValue)=\(digest)" }

    private enum CodingKeys: String, CodingKey { case algorithm, digest }

    /// Bilinmeyen tür (daha yeni bir sürüm) ya da bozuk özet okunmaz: kayıt onu yok sayar (`try?`), hiçbir şey çökmez.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try container.decode(String.self, forKey: .algorithm)
        let digest = try container.decode(String.self, forKey: .digest)
        guard let algorithm = Algorithm(rawValue: raw), let value = ExpectedChecksum(algorithm: algorithm, digest: digest) else {
            throw DecodingError.dataCorruptedError(forKey: .digest, in: container, debugDescription: "unsupported checksum")
        }
        self = value
    }

    static func isHex(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) }
    }
}

/// Bağlantı Ekle sayfasındaki özet alanının okunması. Kabul edilenler (boşluklar kırpılır, büyük-küçük harf fark etmez):
/// - yalnızca özet: 64 (SHA-256) ya da 128 (SHA-512) onaltılık karakter;
/// - türüyle: "sha256:<özet>", "sha-256=<özet>" (SHA-512 için de);
/// - `sha256sum`/`shasum` satırı: "<özet>  <ad>" ya da "<özet> *<ad>";
/// - BSD satırı: "SHA256 (<ad>) = <özet>";
/// - birden çok satır (ör. SHA256SUMS dosyasının tamamı): yalnızca adı bağlantının dosya adıyla aynı olan tek satır
///   seçilir; eşleşen satır yoksa ya da birden çoksa belirsizdir.
/// Özet yalnızca tek bir http, https ya da ftp bağlantısı için anlamlıdır (aria2'de indirme başına bir seçenek).
public enum ChecksumInput {
    public enum Problem: Equatable, Sendable {
        /// Özet değil: onaltılık değil ya da uzunluğu yanlış.
        case notAChecksum
        /// MD5 ya da SHA-1 ("MD5", "SHA-1").
        case weakAlgorithm(String)
        /// Birden çok satır var ve bağlantının dosya adına tek bir satır düşmüyor.
        case ambiguous
        /// Özet geçerli ama sayfada tam olarak bir http, https ya da ftp bağlantısı yok.
        case needsOneLink
    }

    public enum Outcome: Equatable, Sendable {
        case empty
        case valid(ExpectedChecksum)
        case invalid(Problem)

        public var checksum: ExpectedChecksum? {
            if case .valid(let checksum) = self { checksum } else { nil }
        }

        /// Eklemeyi engeller mi (boş alan hiçbir zaman engellemez).
        public var blocksAdding: Bool {
            if case .invalid = self { true } else { false }
        }
    }

    /// Okunan en uzun metin (bir SHA256SUMS dosyası sığar; daha uzunu özet sayılmaz).
    public static let maxLength = 64 << 10

    /// Sayfadaki desteklenen bağlantılarla birlikte: özet yalnızca tek bir `.web` bağlantısına verilir.
    public static func evaluate(_ text: String, links: [ClassifiedLink]) -> Outcome {
        let single = links.count == 1 && links[0].kind == .web ? links[0] : nil
        let outcome = parse(text, fileName: single.flatMap { Aria2Mapper.nameFromURI($0.text) })
        if case .valid = outcome, single == nil { return .invalid(.needsOneLink) }
        return outcome
    }

    /// - Parameter fileName: Bağlantının dosya adı (birden çok satırlı metinde doğru satırı seçmek için).
    public static func parse(_ text: String, fileName: String?) -> Outcome {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        guard trimmed.utf8.count <= maxLength else { return .invalid(.notAChecksum) }
        let lines = trimmed.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if lines.count == 1 {
            guard let entry = Entry(lines[0]) else { return .invalid(.notAChecksum) }
            return entry.outcome
        }
        // Birden çok satır: adıyla bağlantının dosyasına düşen tek satır (imza ve açıklama satırları yok sayılır).
        guard let fileName, !fileName.isEmpty else { return .invalid(.ambiguous) }
        let matching = lines.compactMap(Entry.init).filter { $0.name == fileName }
        guard matching.count == 1 else { return .invalid(.ambiguous) }
        return matching[0].outcome
    }

    /// Bir satır: özet, varsa adı ve türü.
    struct Entry {
        let hex: String
        let name: String?
        /// Satırın söylediği tür ("SHA256", "sha-256"…); nil: uzunluktan.
        let hint: String?

        init?(_ line: String) {
            if let match = line.wholeMatch(of: #/(?i)(sha-?256|sha-?512|sha-?1|md5)\s*\((.*)\)\s*=\s*([0-9a-f]+)/#) {
                hint = String(match.1)
                name = Self.cleanName(String(match.2))
                hex = String(match.3)
            } else if let match = line.wholeMatch(of: #/(?i)(sha-?256|sha-?512|sha-?1|md5)\s*[:=]\s*([0-9a-f]+)/#) {
                hint = String(match.1)
                name = nil
                hex = String(match.2)
            } else if let match = line.wholeMatch(of: #/\\?([0-9a-fA-F]+)(?:[ \t]+\*?(.+))?/#) {
                hint = nil
                name = match.2.map { Self.cleanName(String($0)) }
                hex = String(match.1)
            } else {
                return nil
            }
        }

        /// "./klasör/ad" ve "*ad" → "ad" (sha256sum'ın ikili kipi, alt klasörlerdeki dosyalar).
        static func cleanName(_ raw: String) -> String {
            var name = raw.trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("*") { name.removeFirst() }
            return (name as NSString).lastPathComponent
        }

        var outcome: ChecksumInput.Outcome {
            let normalizedHint = hint?.lowercased().replacingOccurrences(of: "-", with: "")
            switch normalizedHint {
            case "md5": return .invalid(.weakAlgorithm("MD5"))
            case "sha1": return .invalid(.weakAlgorithm("SHA-1"))
            default: break
            }
            let algorithm: ExpectedChecksum.Algorithm?
            switch hex.utf8.count {
            case 64: algorithm = .sha256
            case 128: algorithm = .sha512
            case 32 where hint == nil: return .invalid(.weakAlgorithm("MD5"))
            case 40 where hint == nil: return .invalid(.weakAlgorithm("SHA-1"))
            default: algorithm = nil
            }
            guard let algorithm, normalizedHint == nil || normalizedHint == algorithm.rawValue.replacingOccurrences(of: "-", with: ""),
                  let checksum = ExpectedChecksum(algorithm: algorithm, digest: hex) else { return .invalid(.notAChecksum) }
            return .valid(checksum)
        }
    }
}
