// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Foundation

/// Madde 118 (Copiator'ın `DiagnosticMasker`'ından): tanılama raporundaki kişisel bilgileri maskeler. Ev klasörü "~" olur,
/// kullanıcı adı ‹user›; disk, klasör ve dosya adları rapor başına rastgele bir tuzla kısa özetlere (‹name-3fa2c1›.dmg)
/// dönüşür. Aynı ad bir raporda hep aynı özeti alır (satırlar birbirine bağlanabilir), ama tuz raporla birlikte
/// saklanmadığından ad geri bulunamaz. Süzgeç desenleri (kullanıcının yazdığı adlar içerebilir) ‹pattern› olur. macOS'un
/// standart klasör adları ve kısa uzantılar tanı için açık kalır.
public struct DiagnosticMasker: Sendable {
    /// Açık kalan standart klasör adları.
    public static let keptNames: Set<String> = [
        "Users", "Volumes", "Library", "Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", "Public",
        "Applications", "Application Support", "Containers", "Group Containers", "Mobile Documents", "CloudStorage", "Caches",
        "Preferences", "Logs", ".Trash", "private", "var", "tmp", "folders", "System", "opt", "usr", "bin", "sbin", "etc", "dev",
        "Descarcator", "aria2c", "transmission-daemon", "rclone", "sandbox-exec",
    ]
    public static let maskedPattern = "‹pattern›"
    public static let maskedUser = "‹user›"

    let home: String
    let userNames: [String]
    let salt: Data

    /// - Parameters:
    ///   - home: Ev klasörünün yolu ("~" ile değiştirilir).
    ///   - userNames: Kullanıcının kısa ve tam adı; tam adın üç harften uzun parçaları da maskelenir.
    ///   - salt: Özetlerin tuzu (testler sabit verir; uygulama her rapor için rastgele üretir).
    public init(home: String, userNames: [String], salt: Data = DiagnosticMasker.randomSalt()) {
        self.home = home.count > 1 && home.hasSuffix("/") ? String(home.dropLast()) : home
        let parts = userNames.flatMap { [$0] + $0.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "-" }).map(String.init) }
        self.userNames = Array(Set(parts.filter { $0.count >= 3 })).sorted { $0.count > $1.count }
        self.salt = salt
    }

    public static func randomSalt() -> Data { Data((0..<16).map { _ in UInt8.random(in: 0...255) }) }

    /// Bir yolun maskelenmiş hâli: ev klasörü "~", her öteki bileşen ayrı ayrı maskelenir.
    public func path(_ path: String) -> String {
        var rest = Substring(path)
        var prefix = ""
        if path == home || path.hasPrefix(home + "/") {
            prefix = "~"
            rest = path.dropFirst(home.count)
        } else if path.hasPrefix("~") {
            prefix = "~"
            rest = path.dropFirst()
        }
        let components = rest.split(separator: "/", omittingEmptySubsequences: false).map { component -> String in
            component.isEmpty ? "" : name(String(component))
        }
        return prefix + components.joined(separator: "/")
    }

    /// Tek bir ad (dosya, klasör ya da disk adı).
    public func name(_ name: String) -> String {
        // Standart adlar ve zaten maskelenmiş parçalar (tırnak içindeki yol önce, sonra metindeki yol olarak geçer) kalır.
        if Self.keptNames.contains(name) || name.hasPrefix("‹name-") || name == Self.maskedUser { return name }
        let ext = (name as NSString).pathExtension
        let keepsExtension = !ext.isEmpty && ext.count <= 10 && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let digest = SHA256.hash(data: salt + Data(name.precomposedStringWithCanonicalMapping.utf8))
        let token = "‹name-" + digest.prefix(3).map { String(format: "%02x", $0) }.joined() + "›"
        return keepsExtension ? token + "." + ext : token
    }

    /// Serbest metin (günlük satırı, hata iletisi): ev klasörü, kullanıcı adları, tırnak içindeki yollar ve adlar,
    /// tırnaksız yollar ve verilen bilinen yollar (boşluk içerseler de) maskelenir.
    public func text(_ text: String, knownPaths: [String] = []) -> String {
        var result = text
        for known in Set(knownPaths).sorted(by: { $0.count > $1.count }) where known.count > 1 {
            result = result.replacingOccurrences(of: known, with: path(known))
        }
        // Düz kesme işareti eşlenmez: "Descarcator'ın … rclone'un" gibi metinlerde iki kesme işaretinin arası bir ad değildir.
        for (open, close) in [("\"", "\""), ("“", "”"), ("‘", "’"), ("«", "»")] {
            result = replaceQuoted(result, open: open, close: close)
        }
        result = replacePaths(result)
        for user in userNames {
            result = result.replacingOccurrences(of: user, with: Self.maskedUser, options: [.caseInsensitive, .diacriticInsensitive])
        }
        return result
    }

    private func isPath(_ text: Substring) -> Bool { text.hasPrefix("/") || text.hasPrefix("~/") || text == "~" }

    private func replaceQuoted(_ text: String, open: String, close: String) -> String {
        var output = ""
        var rest = Substring(text)
        while let start = rest.range(of: open) {
            output += rest[..<start.upperBound]
            let afterOpen = rest[start.upperBound...]
            guard let end = afterOpen.range(of: close) else {
                rest = afterOpen
                continue
            }
            let inner = afterOpen[..<end.lowerBound]
            output += inner.isEmpty ? "" : (isPath(inner) ? path(String(inner)) : maskedWords(inner))
            output += close
            rest = afterOpen[end.upperBound...]
        }
        return output + rest
    }

    /// Tırnak içindeki yol olmayan metin bir dosya ya da klasör adı olabilir: ad olarak maskelenir.
    private func maskedWords(_ inner: Substring) -> String {
        let trimmed = inner.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("‹") || trimmed.allSatisfy({ $0.isNumber || $0 == "." || $0 == "," }) { return String(inner) }
        return name(String(inner))
    }

    private func replacePaths(_ text: String) -> String {
        var output = ""
        var token = ""
        var inPath = false
        var previous: Character = " "
        func flush() {
            output += inPath ? path(token) : token
            token = ""
            inPath = false
        }
        for character in text {
            if inPath {
                if character.isWhitespace || "\"“”'‘’«»(),;".contains(character) {
                    flush()
                    output.append(character)
                } else {
                    token.append(character)
                }
            } else if (character == "/" || character == "~") && (previous.isWhitespace || "\"“'‘«(=:".contains(previous)) {
                output += token
                token = String(character)
                inPath = true
            } else {
                output.append(character)
            }
            previous = character
        }
        flush()
        return output
    }
}
