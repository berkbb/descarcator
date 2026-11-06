// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Madde 113: eşitleme çiftinin "yalnızca bu türler ya da uzantılar" kuralı. Tür yalnızca uzantıdan bilinir (rclone'un
/// süzgeci dosyanın içine ya da macOS'in türlerine bakamaz): `FileKind`'ın yerleşik listesi, arşivlerde `ArchiveKinds`'in
/// listesi ve çok parçalı arşivlerin sonraki parçaları. Desenler büyük küçük harf ayrımsızdır ("jpg" → `*.[jJ][pP][gG]`).
public enum SyncIncludeRules {
    /// Bir türün uzantı desenleri (küçük harf; arşiv parçaları için rakam sınıfları), sıralı.
    static func extensions(of kind: FileKind) -> [String] {
        switch kind {
        case .archive:
            // ".002", ".r00", ".z01": çok parçalı arşivin parçaları da eşitlenir (ilk parça tek başına açılmaz).
            return ArchiveKinds.fileExtensions.sorted() + ["[0-9][0-9][0-9]", "r[0-9][0-9]", "z[0-9][0-9]"]
        default:
            return (FileKind.builtInExtensions[kind] ?? []).sorted()
        }
    }

    /// Harfleri büyük küçük harf ayrımsız karakter sınıfına çevirir; öteki karakterler (`[0-9]` sınıfları dahil) olduğu gibi.
    static func caseless(_ pattern: String) -> String {
        String(pattern.flatMap { character -> String in
            let lower = String(character).lowercased()
            let upper = String(character).uppercased()
            return character.isLetter && lower != upper ? "[" + lower + upper + "]" : String(character)
        })
    }

    /// rclone dahil desenleri (`+` kuralları için, "*.<uzantı>"); tür ve uzantı listeleri birleşir, her desen bir kez.
    /// Bilinmeyen türler (daha yeni bir sürümden) hiçbir şeye uymaz. İkisi de boşsa boş: her dosya eşitlenir.
    public static func patterns(kinds: [String], extensions: [String]) -> [String] {
        var seen = Set<String>()
        let known = kinds.compactMap(FileKind.init(rawValue:))
        let all = known.flatMap(Self.extensions(of:)) + DownloadFolderRules.cleanedExtensions(extensions)
        let patterns = all.filter { seen.insert($0).inserted }.map { "*." + caseless($0) }
        // Yalnızca bilinmeyen türler seçiliyse kural yine geçerlidir (hiçbir dosya eşitlenmez): sessizce "her dosya" olmaz.
        if patterns.isEmpty, !kinds.isEmpty { return ["/.descarcator-unknown-kind-matches-nothing"] }
        return patterns
    }
}
