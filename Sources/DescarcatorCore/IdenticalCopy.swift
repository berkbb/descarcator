// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// Madde 456: aria2'nin aynı adlı bir dosya bulduğu için başka adla kaydettiği indirme (`ad.1.uzantı`) özgün dosyayla
/// karşılaştırılır: önce boyut, sonra SHA-256 (Copiator Find Duplicate Files, Curatare `DuplicateFinder`). Aynı dosyanın
/// iki adı (sabit bağlantı: aynı aygıt ve inode) ya da bir APFS klonu (aynı `fileContentIdentifier`) bir dosya sayılır:
/// birini Çöp Sepeti'ne taşımak yer açmaz, kopya sunulmaz. Bağlantılar izlenmez; okuma ana iş parçacığının dışındadır.
public enum IdenticalCopy {
    public enum Verdict: Equatable, Sendable {
        /// İki ayrı dosya, içerikleri aynı: yeni kopya Çöp Sepeti'ne taşınabilir.
        case identical
        /// Aynı veri (sabit bağlantı ya da APFS klonu).
        case sameFile
        /// Farklı, okunamayan ya da sıradan dosya olmayan.
        case different
    }

    public static func compare(_ copy: URL, _ original: URL) -> Verdict {
        var first = stat()
        var second = stat()
        guard lstat(copy.path, &first) == 0, lstat(original.path, &second) == 0,
              first.st_mode & S_IFMT == S_IFREG, second.st_mode & S_IFMT == S_IFREG else { return .different }
        if first.st_dev == second.st_dev, first.st_ino == second.st_ino { return .sameFile }
        guard first.st_size == second.st_size else { return .different }
        if first.st_dev == second.st_dev, let one = contentIdentifier(copy), one == contentIdentifier(original) { return .sameFile }
        guard let one = try? FileChecksum.digest(of: copy), let two = try? FileChecksum.digest(of: original) else { return .different }
        return one == two ? .identical : .different
    }

    /// APFS'in içerik kimliği: yalnızca klonlar ve özgünleri aynı kimliği taşır (öbür birimlerde nil).
    static func contentIdentifier(_ url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.fileContentIdentifierKey]))?.fileContentIdentifier
    }
}
