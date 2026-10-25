// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation

/// Yerel bir dosyanın içerik özeti: düzenleyicinin kaydettiği dosya gerçekten değişti mi (zaman damgası ya da yalnızca
/// yeniden yazma değil, içerik).
public enum FileDigest {
    /// SHA-256 (onaltılık); dosya okunamazsa (ör. düzenleyici kaydederken bir anlığına yoksa) nil.
    public static func sha256(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            // Dosyanın sonunda `read` nil (ya da boş veri) döndürür.
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
        } catch {
            return nil
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Uzak dosyanın düzenleme başladığında (ya da son yüklemede) görülen hâli: boyut ve değişiklik zamanı. Sunucudaki dosya
/// bu arada değiştiyse yüklemeden önce sorulur. Özet kullanılmaz: FTP gibi arka uçlar özet vermez, verenlerde de pahalıdır.
public struct RemoteFileState: Equatable, Sendable {
    public let size: Int64?
    public let modified: Date?

    public init(size: Int64?, modified: Date?) {
        self.size = size
        self.modified = modified
    }

    public init(_ entry: RemoteEntry) {
        self.init(size: entry.size, modified: entry.modified)
    }

    /// `current` bu hâlden farklı mı: dosya silinmiş, boyutu ya da (ikisi de biliniyorsa) değişiklik zamanı değişmiş.
    /// Zamanlar saniyenin altında karşılaştırılmaz (FTP saniye verir).
    public func differs(from current: RemoteEntry?) -> Bool {
        guard let current else { return true }
        if let size, let other = current.size, size != other { return true }
        if let modified, let other = current.modified, abs(modified.timeIntervalSince(other)) >= 1 { return true }
        return false
    }
}
