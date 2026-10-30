// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Darwin
import Foundation

// MARK: - aria2'nin artık listelemediği bitmemiş kayıt (madde 59)

/// Kaydı bitmemiş görünen ama aria2'nin listelemediği bir indirme gerçekten bitti mi. aria2 1.37.0 bitmiş indirmeleri
/// oturum dosyasına (`aria2.session`) hiç yazmaz: son yenilemeden sonra biten indirme, uygulama kapanıp yeniden açılınca
/// (çıkışta son okuma da kaçırdıysa, çökmede ya da zorla kapatmada) aria2'de yoktur. Karar yalnızca güçlü kanıtla
/// "bitti"dir (2026-10-30, paketteki aria2 ile ölçüldü):
/// - Kayıtta aria2'nin bildirdiği yol ve boyut var. aria2 ikisini ilk yanıtla birlikte bildirir (önce `totalLength` "0",
///   yol ""): boyutu bilinen kaydın yolu, kendiliğinden yeniden adlandırılmış ("ad.1.uzantı") olsa da aria2'nin bu indirme
///   için açtığı dosyadır. Metalink'in her dosyası ayrı bir indirmedir (ayrı GID, tek dosya).
/// - O yolda bağlantı olmayan düzenli bir dosya tam o boyutta.
/// - Yanında `<ad>.aria2` denetim dosyası yok. aria2 onu ilk veriyle oluşturur ve yalnızca indirme bitince (özet denetimi
///   de geçince) siler; çıkarken ve çökünce yerinde kalır. Boyut tek başına kanıt değildir: çok bağlantılı indirmede
///   sonraki parçalar önce yazılınca yarım dosya tam boyuta yaklaşır ya da ulaşır (ölçüldü: 294 912 bayt inmişken dosya
///   5 275 648 / 6 000 000 bayttı ve APFS aradaki boşluğu da ayırmıştı, yani seyrek dosya denetimi de işe yaramaz);
///   önceden ayırmada (`file-allocation=prealloc|falloc`) yarım dosya baştan tam boyuttadır.
/// - Beklenen özet varsa (madde 69) dosyanın özeti ona uyar: dosya okunur. Uymazsa dosya beklenen dosya değildir.
public enum Aria2Leftover {
    /// Bitti denemeyişinin nedeni (uygulama günlüğü için; yol ya da ad içermez).
    public enum Reason: String, Equatable, Sendable {
        /// Kayıtta boyut yok (aria2 sunucunun yanıtını görmeden durdu): yol da aria2'nin değildir.
        case sizeUnknown = "size unknown"
        /// Kayıtta yol yok ya da mutlak değil.
        case noPath = "no path"
        case missing = "file missing"
        /// Klasör, bağlantı ya da başka bir öğe.
        case notAFile = "not a regular file"
        case sizeDiffers = "size differs"
        /// `<ad>.aria2` yerinde: indirme bitmedi (aria2 kaldığı yerden sürdürür).
        case controlFile = "control file present"
        case unreadable = "unreadable"
        case cancelled = "cancelled"
    }

    public enum Decision: Equatable, Sendable {
        /// Dosya tamam (beklenen özet varsa uydu). `changedAt`: dosyanın son durum değişikliği (`st_ctime`); aria2 bitişte
        /// dosyanın zamanını sunucununkine ayarlar, o an budur (bitiş zamanına en yakın bilinen an).
        case finished(URL, changedAt: Date?)
        /// Dosya tam boyutta ve denetim dosyası yok, ama özeti beklenene uymuyor.
        case checksumMismatch(URL)
        case unfinished(Reason)
    }

    /// aria2'nin denetim dosyası ("<yol>.aria2").
    public static func controlFile(for file: URL) -> URL { URL(fileURLWithPath: file.path + ".aria2") }

    /// Dosyaya bakar (yalnızca `lstat`; beklenen özet varsa dosyayı okur). Ana iş parçacığında çağrılmamalıdır: ölü bir ağ
    /// biriminde bekleyebilir, büyük bir dosyanın özeti saniyeler sürer.
    /// - Parameter isCancelled: Özet okunurken sorulur; doğruysa karar `.unfinished(.cancelled)`.
    public static func decide(localPath: String?, totalBytes: Int64?, expected: ExpectedChecksum?,
                              isCancelled: () -> Bool = { false }) -> Decision {
        guard let total = totalBytes, total > 0 else { return .unfinished(.sizeUnknown) }
        guard let path = localPath, path.hasPrefix("/") else { return .unfinished(.noPath) }
        var info = stat()
        guard lstat(path, &info) == 0 else { return .unfinished(errno == ENOENT ? .missing : .unreadable) }
        guard info.st_mode & S_IFMT == S_IFREG else { return .unfinished(.notAFile) }
        guard Int64(info.st_size) == total else { return .unfinished(.sizeDiffers) }
        // Herhangi bir öğe (bağlantı da) denetim dosyası sayılır; okunamayan durum bitti sayılmaz.
        var control = stat()
        if lstat(path + ".aria2", &control) == 0 { return .unfinished(.controlFile) }
        guard errno == ENOENT else { return .unfinished(.unreadable) }
        let file = URL(fileURLWithPath: path)
        if let expected {
            switch expected.matches(fileAt: file, isCancelled: isCancelled) {
            case true?: break
            case false?: return .checksumMismatch(file)
            case nil: return .unfinished(isCancelled() ? .cancelled : .unreadable)
            }
        }
        let changed = TimeInterval(info.st_ctimespec.tv_sec) + TimeInterval(info.st_ctimespec.tv_nsec) / 1_000_000_000
        return .finished(file, changedAt: changed > 0 ? Date(timeIntervalSince1970: changed) : nil)
    }

    /// Bitiş zamanı: dosyanın son durum değişikliği, eklenme ile şimdi arasına sıkıştırılmış (bilinmiyorsa şimdi).
    public static func finishDate(changedAt: Date?, addedAt: Date, now: Date) -> Date {
        guard let changedAt else { return now }
        return min(max(changedAt, addedAt), now)
    }
}

extension ExpectedChecksum {
    /// Dosyanın özeti beklenene uyuyor mu (1 MiB'lık parçalarla okunur, bellek sabit). - Returns: nil: dosya okunamadı ya
    /// da iş yarıda bırakıldı (`isCancelled` her parçada sorulur).
    public func matches(fileAt url: URL, isCancelled: () -> Bool = { false }) -> Bool? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var sha256 = SHA256()
        var sha512 = SHA512()
        do {
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                if isCancelled() { return nil }
                switch algorithm {
                case .sha256: sha256.update(data: chunk)
                case .sha512: sha512.update(data: chunk)
                }
            }
        } catch {
            return nil
        }
        if isCancelled() { return nil }
        let bytes: [UInt8] = switch algorithm {
        case .sha256: Array(sha256.finalize())
        case .sha512: Array(sha512.finalize())
        }
        return bytes.map { String(format: "%02x", $0) }.joined() == digest
    }
}
