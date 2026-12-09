// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// MARK: - Sunucunun verdiği ad (madde 201)

/// aria2 dosyanın adını `Content-Disposition`'dan yanıt gelince alır ve veriyi hemen o ada yazar: FAT ve exFAT diskinde
/// (madde 82) `c:d?.txt` gibi bir ad, eklemeden sonra değiştirilemez. Bu yüzden böyle bir diske eklenen bağlantı için önce
/// bir HEAD isteği gönderilir; sunucunun verdiği ad uygun değilse aria2'ye `out` ile uygun, boş bir ad verilir.
/// Yalnızca HEAD (2026-11-07): adı HEAD'de vermeyen sunucuya artık tek baytlık GET gönderilmez, böylece tek kullanımlık bir
/// bağlantı olağan durumda bir kez alınır. aria2'nin GET yanıtından aldığı uygun olmayan ad (madde 391) iki yolla düzelir:
/// en çok 32 MiB yazmışken görülen indirme uygun adla yeniden eklenir (`restartUnportableAria2Names`, diskin reddettiği ad
/// için hata 16 ve 17 de), daha hızlı biten indirmenin dosyası bitince aynı klasörde uygun ada taşınır
/// (`renameFinishedUnportableAria2Names`).
/// Düz `http://` bağlantısı (2026-12-01): App Transport Security alan adlı bir düz http sunucusuna giden HEAD'i hiç
/// göndermez (hata -1022), bu yüzden böyle bağlantıların adı bilinmez, klasör kuralı (madde 78) uygulanmaz ve indirme
/// varsayılan klasöre inerdi. Bu hatada soruyu paketteki aria2 tek seferlik bir denemeyle (`dry-run=true`) sorar: aria2
/// de yalnızca bir HEAD gönderir, gövdeyi indirmez ve dosya yazmaz. App Transport Security'ye istisna eklenmez.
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
    /// - Parameter engine: Verilirse, App Transport Security'nin engellediği düz http bağlantısının adını paketteki aria2
    ///   sorar (`name(of:proxy:timeout:with:)`).
    /// - Parameter referer: Kaynak sayfa (madde 518; `LinkReferer.validated`'ten geçmiş): HEAD'e `Referer` olarak gider;
    ///   URLSession'ın isteğinde başka sunucuya yönlendirmede düşer. Düz http bağlantısını soran aria2 (`engine`) onu, gerçek
    ///   indirmedeki aria2 gibi, yönlendirilen her isteğe gönderir. Günlüğe yazılmaz.
    /// - Parameter load: HEAD'i gönderen çağrı (testler App Transport Security'nin hatasını verir).
    public static func names(for links: [String], proxy: EngineProxy?, timeout: TimeInterval = timeout,
                             engine: RemoteMetalink.EngineFetch? = nil, referer: String? = nil,
                             load: @escaping Load = { try await $1.data(for: $0) }) async -> [String: String] {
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
                group.addTask { (link, await name(of: link, session: session, proxy: proxy, timeout: timeout, engine: engine, referer: referer, load: load)) }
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

    public typealias Load = @Sendable (URLRequest, URLSession) async throws -> (Data, URLResponse)

    static func name(of link: String, session: URLSession, proxy: EngineProxy?, timeout: TimeInterval,
                     engine: RemoteMetalink.EngineFetch?, referer: String? = nil, load: Load) async -> String? {
        guard let url = URL(string: link) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "HEAD"
        request.setValue("aria2/1.37.0", forHTTPHeaderField: "User-Agent")
        if let referer { request.setValue(referer, forHTTPHeaderField: "Referer") }
        let response: URLResponse
        do {
            response = try await load(request, session).1
        } catch {
            // İstek hiç gönderilmedi: aynı tek HEAD'i paketteki aria2 gönderir.
            guard let engine, RemoteMetalink.isBlockedByTransportSecurity(error) else { return nil }
            return await name(of: link, proxy: proxy, timeout: timeout, referer: referer, with: engine)
        }
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode), let header = http.value(forHTTPHeaderField: "Content-Disposition") else {
            return nil
        }
        return fromContentDisposition(header)
    }

    /// Adı aria2'nin tek seferlik bir süreciyle sorar (`RemoteMetalink.fetch(…with:)` gibi): süreç RPC açmaz, oturum yazmaz,
    /// aria2'nin kum havuzu ayarıyla ve yalnızca kendi özel klasörüne yazabilerek çalışır; adres ve vekil sunucu parolası
    /// komut satırına değil 0600 dosyalara yazılır ve klasör sonunda silinir. `dry-run=true` ile aria2 1.37.0 yalnızca bir
    /// HEAD gönderir (ölçüldü 2026-12-01; kılavuz: "just checks whether the remote file is available and doesn't download
    /// data"), yönlendirmeleri izler ve hiçbir dosya oluşturmaz. Ad, aria2'nin kendi günlük satırından okunur (`log=-`:
    /// yalnızca borulara, hiçbir dosyaya değil; çıktı bellekte kalır, deftere ve günlük dosyasına gitmez): gerçek indirmede
    /// kullanacağı adın aynısıdır. HEAD'i reddeden (405), adı vermeyen ya da yanıt vermeyen sunucuda nil.
    static func name(of link: String, proxy: EngineProxy?, timeout: TimeInterval, referer: String? = nil,
                     with engine: RemoteMetalink.EngineFetch) async -> String? {
        guard !link.contains(where: \.isNewline) else { return nil }
        let id = UUID().uuidString
        let folder = engine.folder.appendingPathComponent(id, isDirectory: true)
        let configuration = folder.appendingPathComponent("aria2.conf")
        let input = folder.appendingPathComponent("input.txt")
        var profile: URL?
        defer {
            try? FileManager.default.removeItem(at: folder)
            if let profile { try? FileManager.default.removeItem(at: profile) }
        }
        let process: EngineProcess
        do {
            try PrivateFiles.directory(engine.folder)
            try PrivateFiles.directory(folder)
            // Tek seferlik süreç indirme klasörlerine yazamaz: yalnızca kendi klasörüne.
            var setup = engine.sandbox
            setup?.writableFolders = []
            let launch = try setup.map {
                try SandboxLaunch.prepare(name: "aria2-name-" + id, executable: engine.executable, writableFolders: [folder],
                                          temporaryDirectory: folder.appendingPathComponent("tmp", isDirectory: true), setup: $0)
            }
            profile = launch?.profile
            var options: [(String, String)] = [
                ("input-file", input.path),
                ("dir", folder.path),
                ("dry-run", "true"),
                ("follow-metalink", "false"),
                ("follow-torrent", "false"),
                ("continue", "false"),
                ("allow-overwrite", "false"),
                ("auto-file-renaming", "false"),
                ("file-allocation", "none"),
                ("check-certificate", "true"),
                ("content-disposition-default-utf8", "true"),
                ("enable-dht", "false"),
                ("enable-dht6", "false"),
                ("split", "1"),
                ("max-connection-per-server", "1"),
                ("max-tries", "1"),
                ("timeout", String(max(1, Int(timeout)))),
                ("connect-timeout", String(max(1, Int(timeout)))),
                ("disk-cache", "0"),
                ("stop-with-process", String(ProcessInfo.processInfo.processIdentifier)),
                ("quiet", "true"),
                ("summary-interval", "0"),
                ("console-log-level", "error"),
                ("log", "-"),
                ("log-level", "info"),
            ]
            if let referer { options.append(("referer", referer)) }
            options += proxy?.aria2Options(includeCredentials: true) ?? []
            for (key, value) in options where value.contains(where: \.isNewline) { throw EngineError.invalidPath(key) }
            try PrivateFiles.write(Data((options.map { "\($0.0)=\($0.1)" }.joined(separator: "\n") + "\n").utf8), to: configuration)
            try PrivateFiles.write(Data((link + "\n").utf8), to: input)
            let secrets = [proxy?.httpCredential?.password, proxy?.httpsCredential?.password].compactMap { $0 }
            process = EngineProcess(executableURL: engine.executable, arguments: ["--conf-path=\(configuration.path)"],
                                    environment: EngineProcess.baseEnvironment(), workingDirectory: folder, sandbox: launch,
                                    scrubber: LogScrubber(secrets: secrets))
            try process.start()
        } catch {
            return nil
        }
        let deadline = Date().addingTimeInterval(timeout + 2)
        while process.isRunning {
            if Task.isCancelled || Date() > deadline {
                await process.terminate(gracePeriod: 1)
                return nil
            }
            // İptal edilmiş görevde `Task.sleep` hemen döner: bekleme ayrı bir görevde yapılır (döngü boşa dönmesin).
            await Task.detached { try? await Task.sleep(for: .milliseconds(50)) }.value
        }
        // Süreç bitti; çıktının son satırları okuyucu iş parçacığından biraz sonra gelebilir.
        for _ in 0..<20 {
            let output = process.outputTail
            if let finished = engineFinished(in: output) { return finished ? engineName(in: output) : nil }
            await Task.detached { try? await Task.sleep(for: .milliseconds(50)) }.value
        }
        return nil
    }

    /// aria2'nin denemeyi bitirdiğini söyleyen satır (aria2 1.37.0, `RequestGroup.cc` ve `RequestGroupMan.cc`): sunucu
    /// dosyayı verdi mi; nil, satır henüz çıktıda yok.
    static func engineFinished(in output: String) -> Bool? {
        if output.contains("] Download complete: ") { return true }
        if output.contains(" not complete: ") { return false }
        return nil
    }

    /// aria2'nin `Content-Disposition`'dan aldığı ad (aria2 1.37.0, `HttpResponse.cc`: "Content-Disposition detected. Use
    /// <ad> as filename"); yönlendirmelerden sonra son yanıtınki. Başlıkta ad yoksa satır yazılmaz: nil.
    static func engineName(in output: String) -> String? {
        let prefix = "Content-Disposition detected. Use ", suffix = " as filename"
        for line in output.split(whereSeparator: \.isNewline).reversed() {
            guard line.hasSuffix(suffix), let start = line.range(of: prefix) else { continue }
            let name = String(line[start.upperBound...].dropLast(suffix.count))
            return name.isEmpty ? nil : name
        }
        return nil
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

    /// Parolalı vekil sunucunun kimlik bilgisi (407'de); başka hiçbir kimlik isteği yanıtlanmaz. Kaynak sayfa başlığı
    /// (`Referer`) URLSession'ın isteğinde başka bir sunucuya yönlendirmede düşürülür (aria2'ye geçen istekte düşürülmez).
    final class ProxyCredentials: NSObject, URLSessionTaskDelegate, Sendable {
        let proxy: EngineProxy?

        init(_ proxy: EngineProxy?) { self.proxy = proxy }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            var next = request
            if next.url?.host?.lowercased() != task.originalRequest?.url?.host?.lowercased() { next.setValue(nil, forHTTPHeaderField: "Referer") }
            return next
        }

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
