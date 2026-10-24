// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Eklenen bir bağlantının türü ve onu indirecek motor.
public enum LinkKind: Equatable, Sendable {
    /// magnet:?xt=urn:btih:… → Transmission.
    case magnet
    /// http(s) adresindeki .torrent dosyası → Transmission (dosyayı daemon indirir).
    case torrentURL
    /// Bu Mac'teki .torrent dosyası → Transmission.
    case torrentFile
    /// Bu Mac'teki .metalink / .meta4 dosyası → aria2.
    case metalinkFile
    /// http, https, ftp (Metalink adresleri dahil) → aria2.
    case web
    /// Desteklenmeyen biçim (ör. sftp://: SFTP sunucuları Bağlantılar'dan açılır).
    case unsupported

    public var engine: EngineKind? {
        switch self {
        case .magnet, .torrentURL, .torrentFile: .transmission
        case .metalinkFile, .web: .aria2
        case .unsupported: nil
        }
    }
}

public struct ClassifiedLink: Equatable, Sendable, Identifiable {
    /// Motora verilecek biçim (ör. yalın bilgi özeti magnet bağlantısına çevrilir).
    public let text: String
    public let kind: LinkKind
    /// Girişteki satır numarası (1'den başlar).
    public let line: Int

    public var id: Int { line }
}

/// Yapıştırılan metni satır satır bağlantılara ayırır.
public enum LinkClassifier {
    /// Bir eklemede en çok bağlantı ve bir bağlantının en çok uzunluğu (uzun magnet bağlantılarına yer bırakır).
    public static let maxLinks = 1000
    public static let maxLength = 64 << 10

    public static func classify(text: String) -> [ClassifiedLink] {
        var result: [ClassifiedLink] = []
        for (index, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            guard result.count < maxLinks else { break }
            if let link = classify(String(raw), line: index + 1) { result.append(link) }
        }
        return result
    }

    /// Boş satırlar ve yorumlar ("#") için nil.
    public static func classify(_ raw: String, line: Int = 1) -> ClassifiedLink? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        guard !text.isEmpty, !text.hasPrefix("#") else { return nil }
        guard text.count <= maxLength, !text.contains(where: \.isNewline) else {
            return ClassifiedLink(text: String(text.prefix(200)), kind: .unsupported, line: line)
        }
        let lowered = text.lowercased()

        if lowered.hasPrefix("magnet:?") {
            let valid = lowered.contains("xt=urn:btih:") || lowered.contains("xt=urn:btmh:")
            return ClassifiedLink(text: text, kind: valid ? .magnet : .unsupported, line: line)
        }
        // Yalın bilgi özeti: 40 onaltılık ya da 32 base32 karakter.
        if isInfoHash(text) {
            return ClassifiedLink(text: "magnet:?xt=urn:btih:\(text)", kind: .magnet, line: line)
        }
        if text.hasPrefix("/") || lowered.hasPrefix("file://") || text.hasPrefix("~/") {
            let path = localPath(text)
            let ext = (path as NSString).pathExtension.lowercased()
            if ext == "torrent" { return ClassifiedLink(text: path, kind: .torrentFile, line: line) }
            if ext == "metalink" || ext == "meta4" { return ClassifiedLink(text: path, kind: .metalinkFile, line: line) }
            return ClassifiedLink(text: path, kind: .unsupported, line: line)
        }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), url.host?.isEmpty == false else {
            return ClassifiedLink(text: text, kind: .unsupported, line: line)
        }
        switch scheme {
        case "http", "https":
            let ext = url.pathExtension.lowercased()
            return ClassifiedLink(text: text, kind: ext == "torrent" ? .torrentURL : .web, line: line)
        case "ftp":
            return ClassifiedLink(text: text, kind: .web, line: line)
        default:
            return ClassifiedLink(text: text, kind: .unsupported, line: line)
        }
    }

    static func isInfoHash(_ text: String) -> Bool {
        if text.count == 40, text.allSatisfy(\.isHexDigit) { return true }
        let base32 = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        return text.count == 32 && text.uppercased().allSatisfy { base32.contains($0) } && text.contains(where: \.isLetter)
    }

    static func localPath(_ text: String) -> String {
        if text.lowercased().hasPrefix("file://"), let url = URL(string: text), url.isFileURL { return url.path }
        if text.hasPrefix("~/") { return (text as NSString).expandingTildeInPath }
        return text
    }
}
