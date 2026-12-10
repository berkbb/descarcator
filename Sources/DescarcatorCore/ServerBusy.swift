// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorShared
import Foundation

/// aria2'nin "sunucu şu an bağlantı almıyor" hataları (madde 532; 1.37.0'da yerel sunucularla ölçüldü, 2026-12-10).
///
/// Adres başına bağlantıyı sınırlayan bir sunucuda aria2 bir indirmenin fazladan bağlantılarının reddedilmesini kendisi
/// atlatır (indirme izin verilenlerle sürer). Ama ilk bağlantısı reddedilen indirme hataya düşer: aynı sunucudan 8
/// bağlantıyla süren bir indirme varken eklenen ikinci indirme böyle biter.
/// - FTP (Pure-FTPd "421 Too many connections (8) from this IP"): karşılama 220 değildir, aria2 yeniden denemez; hata 21,
///   ileti "Connection failed.". Yanlış parola ya da olmayan dosya başka iletiler ve kodlar verir.
/// - HTTP 503 (nginx `limit_conn`): aria2 `max-tries` kez `retry-wait` arayla dener, sonra hata 29.
public enum ServerBusy {
    /// aria2'nin sonucu sunucunun bağlantıyı reddettiğini mi söylüyor.
    public static func isRefusal(errorCode: String, message: String?) -> Bool {
        switch errorCode {
        case "29": true
        case "21": message?.contains("Connection failed") == true
        default: false
        }
    }

    /// aria2'nin bir `ftp://` indirmesinde açtığı bağlantı sayısı (madde 533; `split` ve `max-connection-per-server`).
    /// FTP sunucuları adres başına bağlantıyı sınırlar (yaygın sınır 8) ve aynı sunucuda rclone da çalışır: indirme
    /// Ayarlar'daki sayı (varsayılan 8) yerine bununla eklenir ve bu kadar bağlantı sunucunun ortak sayacına yazılır
    /// (`ServerConnectionQueue.tryBeginExternal`).
    public static let ftpConnectionsPerDownload = 2

    /// `ftp://` bağlantısı mı (aria2'nin FTP'ye giden tek yolu).
    public static func isFTP(_ source: String?) -> Bool {
        source.flatMap { URLComponents(string: $0.trimmingCharacters(in: .whitespacesAndNewlines))?.scheme?.lowercased() } == "ftp"
    }

    /// Bağlantının sunucusu (küçük harf; `ServerConnectionQueue`'nun FTP sunucularıyla aynı biçim).
    public static func server(of source: String?) -> String? {
        source.flatMap(AddressMask.host(of:))
    }
}
