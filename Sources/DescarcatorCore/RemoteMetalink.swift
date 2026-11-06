// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Metalink eklenemedi (madde 470 ve 471). `name`: kullanıcıya gösterilen ad (dosyanın ya da adresin son bileşeni).
public enum MetalinkAddError: Error, Equatable, Sendable {
    /// Okuyucunun okumadığı belge (DTD ya da varlık bildirimi, UTF-8 olmayan kodlama, `maxFiles`'tan çok dosya, bozuk ya da
    /// Metalink olmayan XML): klasör adları denetlenemez, belge aria2'ye verilmez.
    case refused(name: String)
    /// Bağlantının belgesi indirilemedi: sunucu 2xx dışında yanıt verdi.
    case httpStatus(name: String, status: Int)
    /// Belge `limit` bayttan büyük.
    case tooLarge(name: String, limit: Int)
    /// Bağlantı kurulamadı ya da yarıda kaldı (sistemin iletisiyle).
    case unreachable(name: String, message: String)
    /// Yeniden Dene bir Metalink'ten gelen dosyayı yeniden eklemez (madde 483): bağlantıyı ya da belgeyi yeniden eklemek
    /// aria2'ye bütün belgeyi yeniden açtırırdı. `name`: dosyanın satırdaki adı.
    case retryRefused(name: String)
}

/// Web bağlantısıyla gelen Metalink belgesi (madde 470). aria2 `follow-metalink=true` ile bir `.meta4` bağlantısını kendisi
/// açar ve dosyalarını belgedeki adlarla yazar: var olan "Project/" klasörüne de (aria2 1.37.0 ile ölçüldü; uzantıyla ve
/// `Content-Type: application/metalink4+xml` ile). Bu yüzden adresi `.meta4` ya da `.metalink` ile biten http ve https
/// bağlantılarının belgesini uygulama indirir (aria2'nin vekil sunucusuyla, önbelleksiz, çerezsiz, boyutu sınırlı) ve yerel
/// Metalink gibi ekler: üst öğe adları klasörde denetlenir (madde 441).
public enum RemoteMetalink {
    /// Belgenin indirilme süresi (saniye).
    public static let timeout: TimeInterval = 30

    /// http ya da https adresinin yolu `.meta4` ya da `.metalink` ile biter (büyük küçük harf ayrımsız; sorgu sayılmaz).
    public static func isMetalinkURL(_ link: String) -> Bool {
        guard let components = URLComponents(string: link), let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return false }
        let ext = (components.path as NSString).pathExtension.lowercased()
        return ext == "meta4" || ext == "metalink"
    }

    /// Belgeyi indirir. - Parameter maxBytes: Yerel Metalink dosyalarıyla aynı sınır (`AppModel.maxMetadataFileBytes`).
    /// - Throws: `MetalinkAddError` (`httpStatus`, `tooLarge`, `unreachable`).
    public static func fetch(_ link: String, name: String, proxy: EngineProxy?, maxBytes: Int,
                             timeout: TimeInterval = timeout) async throws -> Data {
        guard let url = URL(string: link) else { throw MetalinkAddError.unreachable(name: name, message: link) }
        let delegate = ServerFileName.ProxyCredentials(proxy)
        let session = URLSession(configuration: ServerFileName.configuration(proxy: proxy, timeout: timeout), delegate: delegate,
                                 delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("aria2/1.37.0", forHTTPHeaderField: "User-Agent")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw MetalinkAddError.unreachable(name: name, message: link) }
            guard (200..<300).contains(http.statusCode) else { throw MetalinkAddError.httpStatus(name: name, status: http.statusCode) }
            guard http.expectedContentLength <= Int64(maxBytes) else { throw MetalinkAddError.tooLarge(name: name, limit: maxBytes) }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes { throw MetalinkAddError.tooLarge(name: name, limit: maxBytes) }
            }
            return data
        } catch let error as MetalinkAddError {
            throw error
        } catch {
            throw MetalinkAddError.unreachable(name: name, message: error.localizedDescription)
        }
    }
}
