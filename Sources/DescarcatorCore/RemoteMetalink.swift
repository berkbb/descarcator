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

    /// Belgeyi paketteki aria2 ile indirmek için gerekenler (`fetch(…engine:)`).
    public struct EngineFetch: Sendable {
        /// aria2c (paketteki ya da Ayarlar'da seçilen).
        public var executable: URL
        /// Belgenin indiği özel klasörlerin açıldığı klasör (aria2'nin kendi durum klasöründe; 0700).
        public var folder: URL
        /// aria2'nin kum havuzu ayarı (nil: kullanıcı aria2'nin kum havuzunu kapattı).
        public var sandbox: SandboxSetup?

        public init(executable: URL, folder: URL, sandbox: SandboxSetup?) {
            self.executable = executable
            self.folder = folder
            self.sandbox = sandbox
        }
    }

    /// Yükleme, App Transport Security düz http'yi engellediği için hiç yapılmadı (`NSURLErrorAppTransportSecurityRequiresSecureConnection`).
    /// Uygulamanın Info.plist'i yalnızca yerel ağa izin verir (`NSAllowsLocalNetworking`): alan adlı bir `http://` adresini
    /// URLSession indirmez.
    static func isBlockedByTransportSecurity(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSURLErrorDomain && error.code == NSURLErrorAppTransportSecurityRequiresSecureConnection
    }

    /// Belgeyi indirir. - Parameter maxBytes: Yerel Metalink dosyalarıyla aynı sınır (`AppModel.maxMetadataFileBytes`).
    /// - Parameter engine: Verilirse, App Transport Security'nin engellediği düz http belgesini paketteki aria2 indirir
    ///   (madde 470'ten önce bu belgeleri aria2 indiriyordu); App Transport Security'ye istisna eklenmez.
    /// - Parameter referer: Kaynak sayfa (madde 518; `LinkReferer.validated`'ten geçmiş): belge isteğine `Referer` olarak
    ///   gider; URLSession'ın isteğinde başka sunucuya yönlendirmede düşer. Düz http belgesini indiren aria2 (`engine`) onu,
    ///   gerçek indirmedeki aria2 gibi, yönlendirilen her isteğe gönderir. Günlüğe yazılmaz.
    /// - Parameter load: Belgeyi isteyen çağrı (testler App Transport Security'nin hatasını verir).
    /// - Throws: `MetalinkAddError` (`httpStatus`, `tooLarge`, `unreachable`).
    public static func fetch(_ link: String, name: String, proxy: EngineProxy?, maxBytes: Int,
                             timeout: TimeInterval = timeout, engine: EngineFetch? = nil, referer: String? = nil,
                             load: @Sendable (URLRequest, URLSession) async throws -> (URLSession.AsyncBytes, URLResponse)
                                 = { try await $1.bytes(for: $0) }) async throws -> Data {
        guard let url = URL(string: link) else { throw MetalinkAddError.unreachable(name: name, message: link) }
        let delegate = ServerFileName.ProxyCredentials(proxy)
        let session = URLSession(configuration: ServerFileName.configuration(proxy: proxy, timeout: timeout), delegate: delegate,
                                 delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("aria2/1.37.0", forHTTPHeaderField: "User-Agent")
        if let referer { request.setValue(referer, forHTTPHeaderField: "Referer") }
        do {
            let (bytes, response) = try await load(request, session)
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
            if let engine, isBlockedByTransportSecurity(error) {
                return try await fetch(link, name: name, proxy: proxy, maxBytes: maxBytes, timeout: timeout, referer: referer, with: engine)
            }
            throw MetalinkAddError.unreachable(name: name, message: error.localizedDescription)
        }
    }

    /// Belgeyi aria2'nin tek seferlik bir süreciyle özel bir klasöre indirir ve okur. Süreç RPC açmaz, oturum yazmaz, belgeyi
    /// açmaz (`follow-metalink=false`: yalnızca dosya olarak iner; adları uygulama denetler, madde 441) ve aria2'nin kum
    /// havuzu ayarıyla, yalnızca bu klasöre yazarak çalışır. Adres ve vekil sunucu parolası komut satırına değil 0600
    /// dosyalara yazılır; klasör sonunda silinir. Boyut hız sınırıyla ve dosya izlenerek, süre uygulamada sınırlanır.
    static func fetch(_ link: String, name: String, proxy: EngineProxy?, maxBytes: Int, timeout: TimeInterval,
                      referer: String? = nil, with engine: EngineFetch) async throws -> Data {
        guard !link.contains(where: \.isNewline) else { throw MetalinkAddError.unreachable(name: name, message: link) }
        let id = UUID().uuidString
        let folder = engine.folder.appendingPathComponent(id, isDirectory: true)
        let document = folder.appendingPathComponent("document")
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
                try SandboxLaunch.prepare(name: "aria2-metalink-" + id, executable: engine.executable, writableFolders: [folder],
                                          temporaryDirectory: folder.appendingPathComponent("tmp", isDirectory: true), setup: $0)
            }
            profile = launch?.profile
            var options: [(String, String)] = [
                ("input-file", input.path),
                ("dir", folder.path),
                ("follow-metalink", "false"),
                ("follow-torrent", "false"),
                ("continue", "false"),
                ("allow-overwrite", "false"),
                ("auto-file-renaming", "false"),
                ("file-allocation", "none"),
                ("check-certificate", "true"),
                ("enable-dht", "false"),
                ("enable-dht6", "false"),
                ("split", "1"),
                ("max-connection-per-server", "1"),
                ("max-tries", "1"),
                ("timeout", String(max(1, Int(timeout)))),
                ("connect-timeout", String(max(1, Int(timeout)))),
                // Sınırdan büyük belge, dosya izlenirken en çok bir yoklama aralığı kadar taşar.
                ("max-overall-download-limit", String(max(1, maxBytes))),
                ("disk-cache", "0"),
                ("stop-with-process", String(ProcessInfo.processInfo.processIdentifier)),
                ("quiet", "true"),
                ("summary-interval", "0"),
                ("console-log-level", "error"),
            ]
            if let referer { options.append(("referer", referer)) }
            options += proxy?.aria2Options(includeCredentials: true) ?? []
            for (key, value) in options where value.contains(where: \.isNewline) { throw EngineError.invalidPath(key) }
            try PrivateFiles.write(Data((options.map { "\($0.0)=\($0.1)" }.joined(separator: "\n") + "\n").utf8), to: configuration)
            try PrivateFiles.write(Data((link + "\n  out=\(document.lastPathComponent)\n").utf8), to: input)
            let secrets = [proxy?.httpCredential?.password, proxy?.httpsCredential?.password].compactMap { $0 }
            process = EngineProcess(executableURL: engine.executable, arguments: ["--conf-path=\(configuration.path)"],
                                    environment: EngineProcess.baseEnvironment(), workingDirectory: folder, sandbox: launch,
                                    scrubber: LogScrubber(secrets: secrets))
            try process.start()
        } catch {
            throw MetalinkAddError.unreachable(name: name, message: String(describing: error))
        }
        func size() -> Int {
            ((try? FileManager.default.attributesOfItem(atPath: document.path))?[.size] as? NSNumber)?.intValue ?? 0
        }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning {
            let tooLarge = size() > maxBytes
            if tooLarge || Task.isCancelled || Date() > deadline {
                await process.terminate(gracePeriod: 1)
                if tooLarge { throw MetalinkAddError.tooLarge(name: name, limit: maxBytes) }
                throw MetalinkAddError.unreachable(name: name, message: URLError(Task.isCancelled ? .cancelled : .timedOut).localizedDescription)
            }
            // İptal edilmiş görevde `Task.sleep` hemen döner: bekleme ayrı bir görevde yapılır (döngü boşa dönmesin).
            await Task.detached { try? await Task.sleep(for: .milliseconds(50)) }.value
        }
        // Biten indirmenin denetim dosyası (.aria2) kalmaz; kaldıysa ya da dosya yoksa aria2'nin (arındırılmış) son satırı.
        guard FileManager.default.fileExists(atPath: document.path), !FileManager.default.fileExists(atPath: document.path + ".aria2") else {
            let diagnostic = process.sandboxFailure ?? process.diagnostic(lines: 1)
            throw MetalinkAddError.unreachable(name: name, message: diagnostic.isEmpty ? link : diagnostic)
        }
        guard size() <= maxBytes else { throw MetalinkAddError.tooLarge(name: name, limit: maxBytes) }
        do {
            return try Data(contentsOf: document)
        } catch {
            throw MetalinkAddError.unreachable(name: name, message: error.localizedDescription)
        }
    }
}
