// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Aktarım etiketleri (madde 21). Torrentlerde etiketleri Transmission saklar (`labels`, `torrent-add` ve `torrent-set`);
/// aria2 ve rclone aktarımlarında `TransferRecord.labels`. Kurallar paketteki transmission-daemon 4.1.4'ün kabul ettikleriyle
/// aynıdır (doğrulandı): virgül ("labels cannot contain comma (,) character") ve boş etiket reddedilir, baştaki ve sondaki
/// boşluklar atılır, aynı etiket bir kez tutulur. Uygulama etiketi göndermeden önce aynı biçime getirir; böylece daemon'un
/// sakladığı ile uygulamanın gösterdiği hiç ayrışmaz.
public enum TransferLabels {
    /// Bir etiketin en çok karakteri (daemon sınır koymaz; kenar çubuğu ve menüler için).
    public static let maxLength = 64
    /// Bir aktarımın en çok etiketi.
    public static let maxLabels = 32

    public enum Problem: Error, Equatable, Sendable {
        case empty
        /// Transmission virgülü reddeder (etiketleri virgülle ayırır).
        case comma
        case tooLong
        /// Satır sonu ve öbür denetim karakterleri.
        case control
    }

    /// Etiketin saklanacak biçimi ya da sorunu.
    public static func validate(_ text: String) -> Result<String, Problem> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .failure(.empty) }
        if trimmed.contains(",") { return .failure(.comma) }
        if trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) {
            return .failure(.control)
        }
        if trimmed.count > maxLength { return .failure(.tooLong) }
        return .success(trimmed)
    }

    public static func isValid(_ text: String) -> Bool { if case .success = validate(text) { true } else { false } }

    /// Geçerli etiketler, sırası korunarak, her biri bir kez (geçersizler atılır).
    public static func normalized(_ labels: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for label in labels {
            guard case .success(let value) = validate(label), seen.insert(value).inserted else { continue }
            result.append(value)
            if result.count == maxLabels { break }
        }
        return result
    }

    /// Etiketi ekler ya da kaldırır.
    public static func setting(_ label: String, _ applied: Bool, in labels: [String]) -> [String] {
        guard case .success(let value) = validate(label) else { return normalized(labels) }
        let rest = normalized(labels).filter { $0 != value }
        return applied ? normalized(rest + [value]) : rest
    }

    /// Kenar çubuğunun sırası (Finder'daki gibi doğal sıralama).
    public static func sorted<S: Sequence>(_ labels: S) -> [String] where S.Element == String {
        Set(labels).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

/// Etiket grubu (madde 21): bir etiket ve isteğe bağlı indirme klasörü. O etiketle eklenen aktarım (bağlantı, torrent) bu
/// klasöre iner; klasör motorun kum havuzuna olağan izin akışıyla girer (`prepareFolderAccess`).
public struct LabelGroup: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    /// Mutlak yol; nil: varsayılan indirme klasörü.
    public var downloadFolder: String?

    public var id: String { name }

    public init(name: String, downloadFolder: String? = nil) {
        self.name = name
        self.downloadFolder = downloadFolder.flatMap { $0.hasPrefix("/") ? $0 : nil }
    }

    private enum CodingKeys: String, CodingKey { case name, downloadFolder }

    /// Eksik ya da bozuk değerler varsayılanlarla okunur.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? ""
        self.init(name: name, downloadFolder: try? container.decodeIfPresent(String.self, forKey: .downloadFolder))
    }

    public var folderURL: URL? { downloadFolder.map { URL(fileURLWithPath: $0, isDirectory: true) } }

    /// Saklanan gruplar: geçersiz adlar atılır, her ad bir kez (ilk gelen kalır).
    public static func cleaned(_ groups: [LabelGroup]) -> [LabelGroup] {
        var seen = Set<String>()
        return groups.compactMap { group in
            guard case .success(let name) = TransferLabels.validate(group.name), seen.insert(name).inserted else { return nil }
            return LabelGroup(name: name, downloadFolder: group.downloadFolder)
        }
    }

    /// UserDefaults'ta JSON olarak saklanır; okunamayan veri boş liste verir (ayar dosyası bozulsa da uygulama açılır).
    public static func decode(_ data: Data?) -> [LabelGroup] {
        guard let data, let groups = try? JSONDecoder().decode([LabelGroup].self, from: data) else { return [] }
        return cleaned(groups)
    }

    public static func encode(_ groups: [LabelGroup]) -> Data? { try? JSONEncoder().encode(cleaned(groups)) }
}
