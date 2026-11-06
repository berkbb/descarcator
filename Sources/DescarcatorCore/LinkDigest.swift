// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Darwin
import Foundation

// MARK: - Geçmişte bağlantının tuzlu özeti (madde 501)

/// Geçmiş (`history.json`, anayasa 11) tam adres saklamaz. Bağlantının tam adresinin (karşılaştırma biçiminde:
/// `DuplicateLinks.normalize`) HMAC-SHA256 özeti saklanabilir: anahtar, bu Mac'teki kuruluma özel, rastgele 32 baytlık bir
/// tuzdur (`<destek>/history-link-salt`, 0600). Tuz olmadan özetten adres bulunamaz, başka bir Mac'in özetiyle de
/// karşılaştırılamaz. Tuz hiçbir zaman dışarı verilmez: ayar dışa aktarımına, tanılama raporuna ve günlüğe girmez
/// (`description` onu göstermez). Özet yalnızca karşılaştırma içindir; bağlantıyı yeniden eklemeye yaramaz.
public struct LinkDigest: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public static let fileName = "history-link-salt"
    public static let saltLength = 32

    private let salt: Data

    public init?(salt: Data) {
        guard salt.count == Self.saltLength else { return nil }
        self.salt = salt
    }

    public var description: String { "LinkDigest(•••)" }
    public var debugDescription: String { description }

    /// Tuzu `directory`'den okur; yoksa ya da kullanılamıyorsa (boyutu yanlış, sıradan dosya değil, başkasının) CryptoKit'in
    /// rastgele anahtarıyla yenisini 0600 ve atomik olarak yazar. Okunamaz ve yazılamazsa nil: özet yazılmaz, eşleştirme
    /// sunucu adıyla sürer.
    public static func load(in directory: URL) -> LinkDigest? {
        let url = directory.appendingPathComponent(fileName)
        var info = stat()
        if lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_size == off_t(saltLength),
           let data = try? Data(contentsOf: url), let digest = LinkDigest(salt: data) {
            if info.st_mode & 0o077 != 0 { chmod(url.path, 0o600) }
            return digest
        }
        let fresh = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        guard let digest = LinkDigest(salt: fresh) else { return nil }
        do {
            try PrivateFiles.write(fresh, to: url)
        } catch {
            return nil
        }
        return digest
    }

    /// http, https, ftp ya da sftp bağlantısının (sunucu adı `TransferHistory.linkHost` ile okunabilen) özeti: 64 küçük
    /// onaltılık karakter. Parça ("#…") sayılmaz, şema ve sunucu küçük harfle. Başka bağlantılarda nil.
    public func digest(of link: String) -> String? {
        guard TransferHistory.linkHost(link) != nil else { return nil }
        let code = HMAC<SHA256>.authenticationCode(for: Data(DuplicateLinks.normalize(link).utf8), using: SymmetricKey(data: salt))
        return code.map { String(format: "%02x", $0) }.joined()
    }

    /// Geçmiş dosyasından okunan özet biçimi doğru mu (64 küçük onaltılık karakter).
    public static func isValid(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
