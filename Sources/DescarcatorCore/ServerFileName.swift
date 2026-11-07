// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// MARK: - Sunucunun verdiği ad (madde 201)

/// aria2 dosyanın adını `Content-Disposition`'dan yanıt gelince alır ve veriyi hemen o ada yazar: FAT ve exFAT diskinde
/// (madde 82) `c:d?.txt` gibi bir ad, eklemeden sonra değiştirilemez. Bu yüzden böyle bir diske eklenen bağlantı için önce
/// bir HEAD isteği gönderilir; sunucunun verdiği ad uygun değilse aria2'ye `out` ile uygun, boş bir ad verilir.
/// HEAD'i reddeden (405, 501), adı HEAD yanıtında vermeyen ya da adı yalnızca GET yanıtında (yönlendirmeden sonra da) veren
/// sunucuya ikinci olarak tek baytlık bir GET (`Range: bytes=0-0`) gönderilir ve yalnızca başlıkları okunur (madde 391:
/// aria2 adı GET yanıtından alır, 1.37.0 ile ölçüldü). HEAD'in `Content-Disposition`'ında ad yoksa (`attachment`) da GET
/// gönderilir; aralığı 416 ile reddeden sunucuya (boş dosya) bir kez de aralıksız GET. Yine adı vermeyen ya da yanıt vermeyen
/// sunucuda aria2 adı kendisi seçer.
public enum ServerFileName {
    /// HEAD isteğinin süresi (saniye): yanıt vermeyen sunucu eklemeyi uzun süre bekletmez.
    public static let timeout: TimeInterval = 8
    /// Aynı anda en çok bu kadar HEAD isteği.
    public static let concurrency = 6

    /// `Content-Disposition` değerindeki dosya adı (RFC 6266: önce `filename*`, yoksa `filename`); yoksa nil. Yüzde kodlu
    /// `filename*` UTF-8 ya da ISO-8859-1 olarak çözülür; düz `filename`'deki ham baytlar aria2 gibi
    /// (`content-disposition-default-utf8=true`) UTF-8 sayılır.
    public static func fromContentDisposition(_ header: String) -> String? {
        var plain: String?
        var extended: String?
        for parameter in parameters(header) {
            guard let equals = parameter.firstIndex(of: "=") else { continue }
            let key = parameter[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            let value = parameter[parameter.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "filename*":
                let parts = value.components(separatedBy: "'")
                guard parts.count >= 3 else { continue }
                let encoded = parts[2...].joined(separator: "'")
                let charset = parts[0].lowercased()
                if charset == "utf-8" {
                    extended = encoded.removingPercentEncoding
                } else if charset == "iso-8859-1", let bytes = percentDecodedBytes(encoded) {
                    extended = String(bytes: bytes, encoding: .isoLatin1)
                }
            case "filename":
                plain = utf8Bytes(unquoted(value))
            default:
                continue
            }
        }
        guard let name = extended ?? plain, !name.isEmpty else { return nil }
        return name
    }

    /// `;` ile ayrılmış parametreler (tırnak içindeki `;` ayırmaz).
    static func parameters(_ header: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quoted = false
        var escaped = false
        for character in header {
            if escaped {
                escaped = false
            } else if character == "\\" && quoted {
                escaped = true
            } else if character == "\"" {
                quoted.toggle()
            } else if character == ";" && !quoted {
                result.append(current)
                current = ""
                continue
            }
            current.append(character)
        }
        result.append(current)
        return result
    }

    static func unquoted(_ value: String) -> String {
        guard value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") else { return value }
        var result = ""
        var escaped = false
        for character in value.dropFirst().dropLast() {
            if !escaped && character == "\\" {
                escaped = true
                continue
            }
            escaped = false
            result.append(character)
        }
        return result
    }

    /// Başlık ISO-8859-1 olarak okunduysa (her karakter ≤ U+00FF) baytları UTF-8 olarak yeniden çözülür.
    static func utf8Bytes(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard scalars.contains(where: { $0.value > 0x7F }), scalars.allSatisfy({ $0.value <= 0xFF }) else { return text }
        return String(bytes: scalars.map { UInt8($0.value) }, encoding: .utf8) ?? text
    }

    static func percentDecodedBytes(_ text: String) -> [UInt8]? {
        var bytes: [UInt8] = []
        var iterator = Array(text.utf8).makeIterator()
        while let byte = iterator.next() {
            if byte == UInt8(ascii: "%") {
                guard let high = iterator.next(), let low = iterator.next(),
                      let value = UInt8(String(decoding: [high, low], as: UTF8.self), radix: 16) else { return nil }
                bytes.append(value)
            } else {
                bytes.append(byte)
            }
        }
        return bytes
    }

    /// Bağlantıların sunucunun verdiği adları (HEAD; yalnızca http ve https). Adı vermeyen ya da yanıt vermeyen bağlantı
    /// sözlükte yoktur.
    /// - Parameter proxy: Uygulamanın aria2'ye verdiği vekil sunucu (nil: doğrudan bağlanılır, sistem ayarı kullanılmaz).
    public static func names(for links: [String], proxy: EngineProxy?, timeout: TimeInterval = timeout) async -> [String: String] {
        let links = Array(Set(links.filter { URL(string: $0).flatMap(\.scheme).map { ["http", "https"].contains($0.lowercased()) } ?? false }))
        guard !links.isEmpty else { return [:] }
        let delegate = ProxyCredentials(proxy)
        let session = URLSession(configuration: configuration(proxy: proxy, timeout: timeout), delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return await withTaskGroup(of: (String, String?).self) { group in
            var result: [String: String] = [:]
            var pending = links.makeIterator()
            func next() -> Bool {
                guard let link = pending.next() else { return false }
                group.addTask { (link, await name(of: link, session: session, timeout: timeout)) }
                return true
            }
            for _ in 0..<concurrency {
                guard next() else { break }
            }
            while let answer = await group.next() {
                if let name = answer.1 { result[answer.0] = name }
                _ = next()
            }
            return result
        }
    }

    static func name(of link: String, session: URLSession, timeout: TimeInterval) async -> String? {
        guard let url = URL(string: link) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "HEAD"
        request.setValue("aria2/1.37.0", forHTTPHeaderField: "User-Agent")
        if let (_, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse,
           (200..<300).contains(http.statusCode), let header = http.value(forHTTPHeaderField: "Content-Disposition"),
           let name = fromContentDisposition(header) {
            return name
        }
        // Madde 391: HEAD adı vermedi (reddetti, yanıt vermedi, başlık yok ya da başlıkta ad yok: `attachment`). Tek baytlık
        // GET'in yalnızca başlıkları okunur; gövde beklenmeden istek iptal edilir (aralığı yok sayıp bütün dosyayı gönderen
        // sunucudan da en çok ilk parça gelir).
        request.httpMethod = "GET"
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        guard let (status, header) = await headers(of: request, session: session) else { return nil }
        if status == 416 {
            // Boş dosya ya da aralığı reddeden sunucu (416): aria2'nin kendi GET'inde `Range` yoktur (1.37.0 ile ölçüldü), bu
            // yüzden bir kez aralıksız GET gönderilir ve yine yalnızca başlıkları okunur.
            request.setValue(nil, forHTTPHeaderField: "Range")
            guard let (plainStatus, plainHeader) = await headers(of: request, session: session),
                  (200..<300).contains(plainStatus) else { return nil }
            return plainHeader.flatMap(fromContentDisposition)
        }
        guard (200..<300).contains(status) else { return nil }
        return header.flatMap(fromContentDisposition)
    }

    /// GET yanıtının durum kodu ve `Content-Disposition` başlığı; gövde beklenmeden istek iptal edilir. Yanıt yoksa nil.
    static func headers(of request: URLRequest, session: URLSession) async -> (status: Int, disposition: String?)? {
        guard let (bytes, response) = try? await session.bytes(for: request) else { return nil }
        bytes.task.cancel()
        guard let http = response as? HTTPURLResponse else { return nil }
        return (http.statusCode, http.value(forHTTPHeaderField: "Content-Disposition"))
    }

    /// Önbelleksiz, çerezsiz oturum; vekil sunucu aria2'ninkiyle aynıdır (TLS sertifikaları aria2 gibi her zaman denetlenir:
    /// `check-certificate=true`, sistemin güven ayarları).
    static func configuration(proxy: EngineProxy?, timeout: TimeInterval) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = proxyDictionary(proxy)
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        return configuration
    }

    /// `connectionProxyDictionary` (CFNetwork anahtarları); vekil sunucu yoksa boş (doğrudan).
    public static func proxyDictionary(_ proxy: EngineProxy?) -> [AnyHashable: Any] {
        guard let proxy, !proxy.isEmpty else { return [:] }
        var dictionary: [AnyHashable: Any] = [:]
        if let http = proxy.http {
            dictionary["HTTPEnable"] = 1
            dictionary["HTTPProxy"] = http.host
            dictionary["HTTPPort"] = http.port
        }
        if let https = proxy.https {
            dictionary["HTTPSEnable"] = 1
            dictionary["HTTPSProxy"] = https.host
            dictionary["HTTPSPort"] = https.port
        }
        // Motorların biçimi (".örnek.com") macOS'inkine ("*.örnek.com") döner.
        dictionary["ExceptionsList"] = proxy.noProxy.map { $0.hasPrefix(".") ? "*" + $0 : $0 }
        return dictionary
    }

    /// Parolalı vekil sunucunun kimlik bilgisi (407'de); başka hiçbir kimlik isteği yanıtlanmaz.
    final class ProxyCredentials: NSObject, URLSessionTaskDelegate, Sendable {
        let proxy: EngineProxy?

        init(_ proxy: EngineProxy?) { self.proxy = proxy }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            let space = challenge.protectionSpace
            guard space.isProxy(), challenge.previousFailureCount == 0, let proxy else { return (.performDefaultHandling, nil) }
            let candidates: [(ProxyServer?, ProxyCredential?)] = [(proxy.https, proxy.httpsCredential), (proxy.http, proxy.httpCredential)]
            for (server, credential) in candidates {
                guard let server, let credential, server.host == space.host, server.port == space.port else { continue }
                return (.useCredential, URLCredential(user: credential.user, password: credential.password, persistence: .forSession))
            }
            return (.performDefaultHandling, nil)
        }
    }
}
