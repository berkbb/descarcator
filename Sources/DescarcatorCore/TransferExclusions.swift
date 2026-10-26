// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Aktarım süzgeci (madde 40): klasör yüklemelerinde, indirmelerinde ve klasör eşitlemelerinde atlanan adlar. Her desen bir
/// ad (rclone'un glob sözdizimiyle: `*`, `?`, `[…]`, `{a,b}`) ya da "/" içeriyorsa aktarılan klasörün köküne göre bir
/// yoldur; eşleşen dosyalar ve aynı adlı klasörlerin bütün içeriği aktarılmaz. rclone'a işin `_filter` seçeneğiyle
/// (`ExcludeRule`) verilir; uygulamanın kendi dosya taramasına gerek kalmaz.
public enum TransferExclusions {
    /// Varsayılan desenler: AppleDouble dosyaları, macOS'in birimlere yazdığı üst veri (Finder birimlerinin yükleme
    /// süzgeciyle aynı liste: `VolumeUploadFilter`, iki liste ayrışmaz) ve Git klasörleri.
    public static var defaultPatterns: [String] {
        [VolumeUploadFilter.appleDoublePrefix + "*"] + VolumeUploadFilter.macOSMetadataNames.sorted() + [".git"]
    }

    /// En çok desen ve bir desenin en büyük uzunluğu (ayarlar dosyası ve rclone'a giden istek küçük kalsın).
    public static let maxPatterns = 200
    public static let maxLength = 255

    /// Desen geçerli mi: boş değil, satır sonu ya da NUL yok, köşeli ve kıvırcık ayraçlar dengeli (rclone dengesiz bir
    /// deseni derleyemez ve bütün işi hatayla durdurur).
    public static func isValid(_ pattern: String) -> Bool {
        guard !pattern.isEmpty, pattern.count <= maxLength,
              !pattern.contains(where: { $0.isNewline || $0 == "\0" }) else { return false }
        var braces = 0
        var inBrackets = false
        var escaped = false
        for character in pattern {
            if escaped {
                escaped = false
                continue
            }
            switch character {
            case "\\": escaped = true
            case "[" where !inBrackets: inBrackets = true
            case "]" where inBrackets: inBrackets = false
            case "{" where !inBrackets: braces += 1
            case "}" where !inBrackets:
                braces -= 1
                if braces < 0 { return false }
            default: break
            }
        }
        return braces == 0 && !inBrackets && !escaped
    }

    /// Ayarlardaki metinden (her satırda bir desen; "#" ile başlayan satırlar açıklamadır) desenler ve geçersiz satırlar.
    /// Boşluklar kırpılır, tekrarlar atılır.
    public static func parse(_ text: String) -> (patterns: [String], invalid: [String]) {
        var patterns: [String] = []
        var invalid: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let pattern = line.trimmingCharacters(in: .whitespaces)
            guard !pattern.isEmpty, !pattern.hasPrefix("#") else { continue }
            if !isValid(pattern) {
                invalid.append(pattern)
            } else if !patterns.contains(pattern), patterns.count < maxPatterns {
                patterns.append(pattern)
            }
        }
        return (patterns, invalid)
    }

    /// rclone dışlama kuralları: her desen bir ad (her derinlikte) ve o adlı klasörün içindekiler.
    public static func rules(_ patterns: [String]) -> [String] {
        patterns.filter(isValid).flatMap { pattern -> [String] in
            pattern.hasSuffix("/**") ? [pattern] : [pattern, pattern.hasSuffix("/") ? pattern + "**" : pattern + "/**"]
        }
    }

    /// İşin `_filter` değeri; desen yoksa nil (süzgeç gönderilmez). `extraRules` (ör. eşitlemenin yedek klasörü) önce gelir.
    public static func filter(_ patterns: [String], extraRules: [String] = []) -> JSONValue? {
        let all = extraRules + rules(patterns)
        return all.isEmpty ? nil : .object(["ExcludeRule": .array(all.map(JSONValue.string))])
    }
}
