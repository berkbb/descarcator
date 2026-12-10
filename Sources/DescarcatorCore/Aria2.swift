// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// aria2'nin JSON-RPC istemcisi (http://127.0.0.1:<kapı>/jsonrpc). Her çağrıda "token:<gizli>" ilk parametredir.
public struct Aria2Client: Sendable {
    public let endpoint: URL
    let secret: String
    let transport: any RPCTransport

    public init(port: UInt16, secret: String, transport: any RPCTransport) {
        endpoint = URL(string: "http://127.0.0.1:\(port)/jsonrpc")!
        self.secret = secret
        self.transport = transport
    }

    /// Durum sorgularında istenen alanlar (dosya listeleri dahil; aria2 kuyruğu küçüktür).
    public static let statusKeys: [JSONValue] = [
        "gid", "status", "totalLength", "completedLength", "uploadLength", "downloadSpeed", "uploadSpeed", "connections",
        "errorCode", "errorMessage", "dir", "files", "followedBy", "following", "bittorrent", "numSeeders",
        // Özet denetimi (madde 69): aria2 dosyayı denetlerken "verifiedLength" (denetlenen bayt), sırasını beklerken
        // "verifyIntegrityPending" bildirir; ikisi de yalnızca o sırada vardır.
        "verifiedLength", "verifyIntegrityPending",
    ]
    /// Bir sorguda istenen en çok bekleyen ve bitmiş indirme.
    public static let pageSize = 1000
    /// Bekleyenler için okunan en çok sayfa (bir Metalink en çok `MetalinkDocument.maxFiles` dosya taşır); hepsi tek
    /// istekte okunur.
    static let maxWaitingPages = 200

    func request(_ method: String, _ params: [JSONValue]) -> JSONValue {
        ["jsonrpc": "2.0", "id": .string(UUID().uuidString), "method": .string(method),
         "params": .array([.string("token:\(secret)")] + params)]
    }

    @discardableResult
    public func call(_ method: String, _ params: [JSONValue] = [], timeout: TimeInterval = 10) async throws -> JSONValue {
        let response = try await transport.post(endpoint, headers: [:], body: try request(method, params).data(), timeout: timeout)
        guard let json = try? JSONValue.decode(response.body) else { throw RPCError.http(response.status) }
        if let error = json["error"] {
            let message = error["message"]?.string ?? ""
            throw message == "Unauthorized" ? RPCError.unauthorized : RPCError.engine(message)
        }
        guard let result = json["result"] else { throw RPCError.invalidResponse }
        return result
    }

    public func version() async throws -> String {
        try await call("aria2.getVersion")["version"]?.string ?? ""
    }

    /// Bağlantıları tek bir indirme olarak ekler (aynı dosyanın yansıları). - Returns: GID.
    /// - Parameter paused: Duraklatılmış eklenir (aria2 klasöre dokunmaz); kum havuzu klasöre henüz izin vermiyorsa.
    /// - Parameter checksum: Beklenen özet (madde 69): aria2 dosya bitince karşılaştırır; uymazsa hata 32.
    /// - Parameter output: Dosyanın adı (`out`; madde 82: FAT ve exFAT disklerinde uygun ad). nil: aria2 adı adresten ya da
    ///   `Content-Disposition`'dan alır.
    /// Bağlantının açtığı Metalink'in (yönlendirme, `Content-Type`, `Accept`, ftp) indirmeleri duraklatılmış oluşur
    /// (`pause-metadata=true`, madde 482): uygulama adlarını klasörde denetledikten sonra sürdürür.
    /// - Parameter referer: Kaynak sayfa (madde 518; `LinkReferer` ile doğrulanmış): isteklerin `Referer` başlığı.
    public func addURIs(_ uris: [String], directory: URL, paused: Bool = false, checksum: ExpectedChecksum? = nil,
                        output: String? = nil, referer: String? = nil) async throws -> String {
        let result = try await call("aria2.addUri", [.array(uris.map(JSONValue.string)),
                                                     Self.options(directory, paused: paused, checksum: checksum, output: output,
                                                                  pauseMetadata: true, referer: referer, uris: uris)])
        guard let gid = result.string else { throw RPCError.invalidResponse }
        return gid
    }

    /// Metalink dosyasının içeriğini ekler. - Returns: Oluşan indirmelerin GID'leri.
    public func addMetalink(_ data: Data, directory: URL, paused: Bool = false, referer: String? = nil) async throws -> [String] {
        let result = try await call("aria2.addMetalink",
                                    [.string(data.base64EncodedString()), Self.options(directory, paused: paused, referer: referer)], timeout: 30)
        return result.array?.compactMap(\.string) ?? []
    }

    static func options(_ directory: URL, paused: Bool, checksum: ExpectedChecksum? = nil, output: String? = nil,
                        pauseMetadata: Bool = false, referer: String? = nil, uris: [String] = []) -> JSONValue {
        var options: [String: JSONValue] = ["dir": .string(directory.path)]
        // Madde 533: `ftp://` indirmesi sunucunun ortak sayacındaki payı kadar bağlantı açar.
        if !uris.isEmpty, uris.allSatisfy(ServerBusy.isFTP) {
            options["max-connection-per-server"] = .string(String(ServerBusy.ftpConnectionsPerDownload))
            options["split"] = .string(String(ServerBusy.ftpConnectionsPerDownload))
        }
        if paused { options["pause"] = "true" }
        if pauseMetadata { options["pause-metadata"] = "true" }
        if let checksum { options["checksum"] = .string(checksum.aria2Value) }
        if let output { options["out"] = .string(output) }
        if let referer = referer.flatMap(LinkReferer.validated) { options["referer"] = .string(referer) }
        return .object(options)
    }

    /// Bir indirmenin seçenekleri (`aria2.getOption`; değerler metindir).
    public func options(of gid: String) async throws -> [String: String] {
        (try await call("aria2.getOption", [.string(gid)]).object ?? [:]).compactMapValues(\.string)
    }

    public func pause(_ gid: String) async throws { try await call("aria2.forcePause", [.string(gid)]) }
    public func unpause(_ gid: String) async throws { try await call("aria2.unpause", [.string(gid)]) }
    public func pauseAll() async throws { try await call("aria2.forcePauseAll") }
    public func unpauseAll() async throws { try await call("aria2.unpauseAll") }

    /// İndirmeyi durdurup listeden kaldırır (bitmiş ya da hatalı olanın sonucu silinir). Dosyalara dokunmaz.
    public func remove(_ gid: String) async throws {
        do {
            try await call("aria2.forceRemove", [.string(gid)])
            // forceRemove eşzamanlı değildir; sonuç kaydı durduktan sonra silinebilir.
            for _ in 0..<20 {
                if (try? await call("aria2.removeDownloadResult", [.string(gid)])) != nil { return }
                try await Task.sleep(for: .milliseconds(50))
            }
        } catch RPCError.engine {
            // Etkin değilse (bitmiş, hatalı, kaldırılmış) yalnızca sonucu silinir.
            _ = try? await call("aria2.removeDownloadResult", [.string(gid)])
        }
    }

    /// Etkin, bekleyen ve bitmiş tüm indirmelerin durumu (tek istek: system.multicall).
    /// - Parameter timeout: Çıkıştaki son okuma (madde 59) daha kısa bekler.
    public func statuses(timeout: TimeInterval = 10) async throws -> [JSONValue] {
        let first = try await statusLists(waiting: Self.pageSize, timeout: timeout)
        // Bekleyenler tek sayfaya sığmadıysa (binden çok dosyalı bir Metalink, iki dolu ekleme) hepsi tek istekte yeniden
        // okunur: listede görünmeyen indirme "motorda yok" sayılır, hatalı gösterilir ve Listeyi Temizle onu aria2'den
        // kaldırırdı. Sayfa sayfa okumak anlık görüntü vermez (arada biri başlarsa sıradaki bir indirme iki sayfanın
        // arasına düşer).
        guard first.waiting >= Self.pageSize else { return first.all }
        return try await statusLists(waiting: Self.pageSize * Self.maxWaitingPages, timeout: timeout).all
    }

    /// Etkin, bekleyen (en çok `waiting`) ve bitmiş indirmeler tek `system.multicall` isteğiyle.
    private func statusLists(waiting: Int, timeout: TimeInterval) async throws -> (all: [JSONValue], waiting: Int) {
        func entry(_ method: String, _ extra: [JSONValue]) -> JSONValue {
            ["methodName": .string(method), "params": .array([.string("token:\(secret)")] + extra)]
        }
        let keys = JSONValue.array(Self.statusKeys)
        let calls: JSONValue = [
            entry("aria2.tellActive", [keys]),
            entry("aria2.tellWaiting", [0, .number(Double(waiting)), keys]),
            entry("aria2.tellStopped", [0, .number(Double(Self.pageSize)), keys]),
        ]
        let body: JSONValue = ["jsonrpc": "2.0", "id": .string(UUID().uuidString), "method": "system.multicall", "params": [calls]]
        let response = try await transport.post(endpoint, headers: [:], body: try body.data(), timeout: timeout)
        guard let json = try? JSONValue.decode(response.body) else { throw RPCError.http(response.status) }
        if let error = json["error"] {
            let message = error["message"]?.string ?? ""
            throw message == "Unauthorized" ? RPCError.unauthorized : RPCError.engine(message)
        }
        guard let results = json["result"]?.array else { throw RPCError.invalidResponse }
        var all: [JSONValue] = []
        for result in results {
            // Başarılı her çağrı tek öğeli bir dizi döndürür; hata ise {faultCode, faultString}.
            if let fault = result["faultString"]?.string { throw RPCError.engine(fault) }
            all += result.array?.first?.array ?? []
        }
        return (all, results[safe: 1]?.array?.first?.array?.count ?? 0)
    }

    /// Bekleyen (sıradaki ve duraklatılmış) indirmelerin sırası (`tellWaiting`; etkin indirmeler sırada değildir).
    public func waitingOrder() async throws -> [String] {
        let result = try await call("aria2.tellWaiting", [0, .number(Double(Self.pageSize)), ["gid"]])
        return result.array?.compactMap { $0["gid"]?.string } ?? []
    }

    /// Bekleyen indirmeyi sırada verilen yere taşır (`changePosition`, `POS_SET`; madde 18). - Returns: Yeni yeri.
    @discardableResult
    public func changePosition(_ gid: String, to position: Int) async throws -> Int {
        try await call("aria2.changePosition", [.string(gid), .number(Double(max(0, position))), "POS_SET"]).int ?? position
    }

    /// Tek indirmenin seçeneklerini değiştirir (`aria2.changeOption`; madde 112: `max-download-limit`).
    public func changeOptions(_ gid: String, _ options: [String: String]) async throws {
        try await call("aria2.changeOption", [.string(gid), .object(options.mapValues(JSONValue.string))])
    }

    /// Tek indirmenin şu an geçerli seçenekleri (`aria2.getOption`; değerler metindir).
    public func options(_ gid: String) async throws -> [String: String] {
        (try await call("aria2.getOption", [.string(gid)]).object ?? [:]).compactMapValues(\.string)
    }

    public func changeGlobalOptions(_ options: [String: String]) async throws {
        try await call("aria2.changeGlobalOption", [.object(options.mapValues(JSONValue.string))])
    }

    /// aria2'nin şu an kullandığı genel seçenekler (`aria2.getGlobalOption`; değerler metindir).
    public func globalOptions() async throws -> [String: String] {
        (try await call("aria2.getGlobalOption").object ?? [:]).compactMapValues(\.string)
    }

    /// Toplam hız sınırları (`max-overall-download-limit`, `max-overall-upload-limit`; bayt/sn, 0 sınırsız). Genel
    /// seçeneklerdir: indirmelerin kopyalarına ve oturum dosyasına yazılmazlar, çalışan indirmelere de hemen uygulanır.
    public func setSpeedLimits(_ limits: SpeedLimits) async throws {
        try await changeGlobalOptions(Aria2Configuration.speedOptions(limits))
    }

    public func saveSession() async throws { try await call("aria2.saveSession") }
    /// Bitmiş, hatalı ya da kaldırılmış indirmenin sonucunu aria2'nin belleğinden siler (dosyalara dokunmaz).
    public func removeDownloadResult(_ gid: String) async throws { try await call("aria2.removeDownloadResult", [.string(gid)]) }
    public func shutdown() async throws { try await call("aria2.shutdown") }
}

/// aria2 durumlarını ortak aktarım biçimine çevirir.
public enum Aria2Mapper {
    /// - Returns: nil: kaldırılmış indirmeler ve kendisi indirme olmayan Metalink üst kayıtları (`followedBy`).
    public static func transfer(from status: JSONValue) -> Transfer? {
        guard let gid = status["gid"]?.string, !gid.isEmpty else { return nil }
        let state = status["status"]?.string ?? ""
        if state == "removed" { return nil }
        if let followers = status["followedBy"]?.array, !followers.isEmpty { return nil }

        let total = status["totalLength"]?.int64 ?? 0
        let completed = status["completedLength"]?.int64 ?? 0
        let speed = status["downloadSpeed"]?.int64 ?? 0
        let directory = status["dir"]?.string.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        let files = status["files"]?.array ?? []
        let paths = files.compactMap { $0["path"]?.string }.filter { !$0.isEmpty }
        let firstURI = files.first?["uris"]?.array?.first?["uri"]?.string
        // Dosya başına standardizedFileURL yeniden hesaplanmaz: 5000 dosyalı bir indirmede her yenilemede ~10 ms tutuyordu.
        let directoryPrefix = directory.map { $0.standardizedFileURL.path + "/" }

        // Özet denetimi (madde 69, Metalink özetleri de): indirme "active" kalır, `verifiedLength` yalnızca denetlerken vardır.
        let verifying = status["verifiedLength"] != nil || status["verifyIntegrityPending"]?.bool == true
        let transferStatus: TransferStatus = switch state {
        case "active" where verifying && status["bittorrent"] == nil: .checking
        case "active": total > 0 && completed >= total && status["bittorrent"] != nil ? .seeding : .downloading
        case "waiting": .queued
        case "paused": .paused
        case "error": .failed
        case "complete": .completed
        default: .paused
        }

        let localPath = topLevelItem(paths: paths, directory: directory)
        let name = status["bittorrent"]?["info"]?["name"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            ?? localPath?.lastPathComponent
            ?? firstURI.flatMap(nameFromURI)
            ?? gid
        let errorCode = status["errorCode"]?.string ?? "0"
        let errorMessage = transferStatus == .failed || errorCode != "0" ? status["errorMessage"]?.string.flatMap { $0.isEmpty ? nil : $0 } : nil

        return Transfer(
            id: TransferID(engine: .aria2, native: gid),
            name: name,
            status: transferStatus,
            totalBytes: total > 0 ? total : nil,
            completedBytes: completed,
            uploadedBytes: status["uploadLength"]?.int64 ?? 0,
            downloadSpeed: transferStatus == .downloading ? speed : 0,
            uploadSpeed: status["uploadSpeed"]?.int64 ?? 0,
            etaSeconds: transferStatus == .downloading ? TransferMath.eta(total: total, completed: completed, speed: speed) : nil,
            connections: status["connections"]?.int,
            seeders: status["numSeeders"]?.int,
            directory: directory,
            localPath: localPath,
            source: firstURI,
            errorMessage: errorMessage,
            // Özet uymadı (hata 32; aria2 hata metni vermez, dosya ve `.aria2` yerinde kalır).
            // Klasör oluşturulamadı (hata 18, madde 474) ya da var olan klasöre yazılamadı (hata 16, madde 485; ileti yalnızca
            // "Download aborted.").
            noteKey: transferStatus != .failed ? nil : errorCode == Self.checksumMismatchCode ? .checksumMismatch
                : errorCode == Self.folderNotCreatedCode ? .folderNotCreated
                : errorCode == Self.folderNotWritableCode ? (Self.nameIsTooLong(localPath) ? .fileNameTooLong : .folderNotWritable) : nil,
            files: files.compactMap { file -> TransferFile? in
                guard let path = file["path"]?.string, !path.isEmpty else { return nil }
                return TransferFile(
                    path: relative(path, prefix: directoryPrefix), length: file["length"]?.int64 ?? 0,
                    completed: file["completedLength"]?.int64 ?? 0, isWanted: file["selected"]?.bool ?? true
                )
            },
            // Disk dolu (9) ya da yazılamadı (15–18): uygulama birime bakıp beklemeye alır (madde 67).
            diskProblem: transferStatus == .failed ? DiskProblem.aria2(errorCode: errorCode) : nil
        )
    }

    /// aria2'nin "checksum validation failed" çıkış kodu (1.37.0'da ölçüldü: `errorMessage` boş, `completedLength` "0").
    public static let checksumMismatchCode = "32"
    /// aria2'nin "could not create directory" çıkış kodu (1.37.0'da ölçüldü, madde 474: `errorMessage` "Download aborted.",
    /// neden yok; POSIX izni de kum havuzu da aynı biçimi verir).
    public static let folderNotCreatedCode = "18"
    /// aria2'nin "could not create new file" çıkış kodu: var olan ama yazılamayan klasöre indirme (1.37.0'da ölçüldü, madde
    /// 485: POSIX izni de kum havuzu da `errorMessage` "Download aborted.", neden yok).
    public static let folderNotWritableCode = "16"
    /// Dosya adının en çok bayt sayısı (`NAME_MAX`). Madde 498, 1.37.0'da ölçüldü: 300 baytlık ad adresten de `out` ile de
    /// hata 16 "Download aborted." verir (klasör hatasıyla aynı biçim); yazılamayan klasör de 16'dır, ayrımı ad yapar.
    public static let maxNameBytes = 255

    /// aria2'nin bildirdiği dosyanın adı diskin alabileceğinden uzun mu.
    static func nameIsTooLong(_ path: URL?) -> Bool {
        (path?.lastPathComponent.utf8.count ?? 0) > maxNameBytes
    }

    /// Tek dosyada dosyanın kendisi; çok dosyada indirme klasörünün altındaki ortak üst klasör.
    static func topLevelItem(paths: [String], directory: URL?) -> URL? {
        guard let first = paths.first else { return nil }
        if paths.count == 1 { return URL(fileURLWithPath: first) }
        guard let directory else { return URL(fileURLWithPath: first) }
        let prefix = directory.standardizedFileURL.path + "/"
        let components = paths.compactMap { path -> String? in
            guard path.hasPrefix(prefix) else { return nil }
            return path.dropFirst(prefix.count).split(separator: "/").first.map(String.init)
        }
        guard let top = components.first, components.count == paths.count, components.allSatisfy({ $0 == top }) else {
            return URL(fileURLWithPath: first)
        }
        return directory.appendingPathComponent(top)
    }

    /// - Parameter prefix: İndirme klasörünün standart yolu ve "/" (klasör yoksa nil).
    static func relative(_ path: String, prefix: String?) -> String {
        guard let prefix else { return path }
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    /// Bağlantının son bileşeni ("dosya.iso"); yoksa sunucu adı.
    public static func nameFromURI(_ uri: String) -> String? {
        guard let url = URL(string: uri) else { return nil }
        let last = url.lastPathComponent
        if !last.isEmpty, last != "/" { return last.removingPercentEncoding ?? last }
        return url.host
    }
}

/// aria2'nin oturum dosyası (`aria2.session`, madde 75). aria2 1.37.0 hatalı indirmeleri (404, reddedilen bağlantı, özet
/// uyuşmazlığı) de yazar ve bir sonraki açılışta yeniden başlatır. Paketteki aria2 ile ölçüldü (2026-10-31): hatalı kaydın
/// hiçbir işareti yoktur, sıradakiyle aynı biçimdedir (adres satırı, ardından boşlukla başlayan ` gid=<16 hex>` ve
/// seçenekler); duraklatılmış indirmede ` pause=true` vardır. Hatalı kayıt yalnızca GID'iyle tanınır.
public enum Aria2Session {
    /// GID'i verilenler arasında olan kayıtlar çıkarılır, kalan satırlar olduğu gibi kalır. Kayıt, boşlukla başlamayan bir
    /// adres satırı ve onu izleyen boşlukla (ya da sekmeyle) başlayan seçenek satırlarıdır; boş ve `#` satırları kayda ait
    /// değildir. - Returns: Yeni metin ve çıkarılan GID'ler (dosyadaki sırayla).
    public static func removingEntries(withGIDs gids: Set<String>, from text: String) -> (text: String, removed: [String]) {
        guard !gids.isEmpty else { return (text, []) }
        let wanted = Set(gids.map { $0.lowercased() })
        var kept = ""
        var removed: [String] = []
        var entry = ""
        var entryGID: String?
        func flush() {
            if let gid = entryGID, wanted.contains(gid) { removed.append(gid) } else { kept += entry }
            entry = ""
            entryGID = nil
        }
        // Satır sonları korunur (son satırın sonu olmasa da).
        let parts = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, part) in parts.enumerated() {
            let body = String(part)
            let line = index < parts.count - 1 ? body + "\n" : body
            if line.isEmpty { continue }
            if let first = body.first, first == " " || first == "\t" {
                guard !entry.isEmpty else {
                    kept += line
                    continue
                }
                entry += line
                let option = body.trimmingCharacters(in: .whitespaces)
                if option.hasPrefix("gid=") { entryGID = String(option.dropFirst(4)).lowercased() }
            } else {
                flush()
                if body.trimmingCharacters(in: .whitespaces).isEmpty || body.hasPrefix("#") {
                    kept += line
                } else {
                    entry = line
                }
            }
        }
        flush()
        return (kept, removed)
    }

    /// Dosyadaki kayıtlardan GID'i verilenler çıkarılır (yalnızca bir şey çıktıysa yeniden yazılır, 0600, atomik).
    /// - Returns: Çıkarılan GID'ler. Okunamayan ya da olmayan dosyada boş.
    @discardableResult
    public static func removeEntries(withGIDs gids: Set<String>, at url: URL) throws -> [String] {
        guard !gids.isEmpty, let data = FileManager.default.contents(atPath: url.path),
              let text = String(data: data, encoding: .utf8) else { return [] }
        let result = removingEntries(withGIDs: gids, from: text)
        guard !result.removed.isEmpty else { return [] }
        try PrivateFiles.write(Data(result.text.utf8), to: url)
        return result.removed
    }
}

/// aria2'nin yapılandırma dosyası (gizli RPC simgesi komut satırında görünmesin diye dosyayla verilir).
public enum Aria2Configuration {
    public struct Settings: Equatable, Sendable {
        public var maxConcurrent: Int
        public var connectionsPerServer: Int
        /// Bayt/saniye; 0 sınırsız.
        public var downloadLimit: Int64
        public var uploadLimit: Int64
        /// Sistem vekil sunucusu (madde 48); nil: doğrudan bağlantı. Yalnızca yapılandırma dosyasıyla verilir (değişince
        /// aria2 boştayken yeniden başlatılır): RPC ile değişen genel seçenekler indirmelerin kopyalarına ve oturum
        /// dosyasına yazılırdı.
        public var proxy: EngineProxy?
        /// Zaman aşımları ve yeniden denemeler (madde 49); yalnızca yapılandırma dosyasıyla.
        public var timeouts: Aria2Timeouts

        public init(maxConcurrent: Int = 5, connectionsPerServer: Int = 8, downloadLimit: Int64 = 0, uploadLimit: Int64 = 0,
                    proxy: EngineProxy? = nil, timeouts: Aria2Timeouts = .standard) {
            self.maxConcurrent = maxConcurrent
            self.connectionsPerServer = connectionsPerServer
            self.downloadLimit = downloadLimit
            self.uploadLimit = uploadLimit
            self.proxy = proxy
            self.timeouts = timeouts
        }

        /// aria2'nin kabul ettiği aralıklar.
        public var clamped: Settings {
            var settings = self
            settings.maxConcurrent = min(max(maxConcurrent, 1), 50)
            settings.connectionsPerServer = min(max(connectionsPerServer, 1), 16)
            settings.downloadLimit = max(0, downloadLimit)
            settings.uploadLimit = max(0, uploadLimit)
            return settings
        }

        /// Çalışırken değiştirilebilen genel seçenekler.
        public var runtimeOptions: [String: String] {
            let settings = clamped
            return ["max-concurrent-downloads": String(settings.maxConcurrent)]
                .merging(Aria2Configuration.speedOptions(SpeedLimits(download: settings.downloadLimit, upload: settings.uploadLimit))) { _, new in new }
        }
    }

    /// Tek indirmenin hız sınırı (madde 112): KB/sn (1000 bayt); nil ya da 0 sınırsız.
    public static func itemLimitOptions(kilobytes: Int?) -> [String: String] {
        ["max-download-limit": String(max(0, kilobytes ?? 0).multipliedReportingOverflow(by: 1000).partialValue)]
    }

    /// Toplam hız sınırları (bayt/sn; 0 sınırsız).
    public static func speedOptions(_ limits: SpeedLimits) -> [String: String] {
        ["max-overall-download-limit": String(max(0, limits.download)), "max-overall-upload-limit": String(max(0, limits.upload))]
    }

    /// Vekil sunucu kimlik bilgisi satırları: dosyada yalnızca aria2 açılırken durur (`scrubCredentials`).
    static let credentialKeys = ["http-proxy-user", "http-proxy-passwd", "https-proxy-user", "https-proxy-passwd"]

    /// Yapılandırma dosyasından vekil sunucu kullanıcı adı ve parolası satırlarını siler (aria2 dosyayı yalnızca açılırken
    /// okur; değerler bellekte kalır).
    public static func scrubCredentials(at url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let kept = lines.filter { line in !credentialKeys.contains { line.hasPrefix($0 + "=") } }
        guard kept.count != lines.count else { return }
        try? PrivateFiles.write(Data(kept.joined(separator: "\n").utf8), to: url)
    }

    /// Yapılandırma metni. Değerlerde satır sonu bulunamaz (yeni bir seçenek eklenemesin).
    /// - Parameter includeProxyCredentials: Vekil sunucu parolası da yazılır (yalnızca aria2'yi başlatırken; hemen
    ///   ardından `scrubCredentials`).
    /// - Parameter verboseLog: Ayrıntılı günlük (madde 51): `log=-` ile standart çıktıya, `log-level=debug`. aria2 hiçbir
    ///   zaman günlük dosyası yazmaz; uygulama satırları arındırıp kendi günlük klasörüne yazar.
    public static func text(port: UInt16, secret: String, downloadDirectory: URL, session: URL, sessionExists: Bool,
                            parentPID: Int32, settings: Settings, includeProxyCredentials: Bool = false,
                            verboseLog: Bool = false) throws -> String {
        let settings = settings.clamped
        var options: [(String, String)] = [
            ("enable-rpc", "true"),
            ("rpc-listen-port", String(port)),
            ("rpc-listen-all", "false"),
            ("rpc-allow-origin-all", "false"),
            ("rpc-secret", secret),
            ("rpc-max-request-size", "16M"),
            ("dir", downloadDirectory.path),
            // "continue" kapalı: denetim dosyası (.aria2) olmayan aynı adlı bir dosyaya kaldığı yerden yazılmaz (ilgisiz bir
            // dosya bozulurdu). aria2 kendi yarım indirmelerini denetim dosyasıyla yine sürdürür.
            ("continue", "false"),
            ("max-concurrent-downloads", String(settings.maxConcurrent)),
            ("max-connection-per-server", String(settings.connectionsPerServer)),
            ("split", String(settings.connectionsPerServer)),
            ("min-split-size", "1M"),
            ("max-overall-download-limit", String(settings.downloadLimit)),
            ("max-overall-upload-limit", String(settings.uploadLimit)),
            // Var olan dosyanın üzerine yazılmaz: aynı adlı dosya varsa yeni ad verilir ("dosya.1.iso").
            ("auto-file-renaming", "true"),
            ("allow-overwrite", "false"),
            ("file-allocation", "none"),
            ("remote-time", "true"),
            ("content-disposition-default-utf8", "true"),
            ("check-certificate", "true"),
            // .torrent bağlantıları dosya olarak iner; torrentleri Transmission yönetir. Metalink izlenir.
            ("follow-torrent", "false"),
            ("follow-metalink", "true"),
            ("enable-dht", "false"),
            ("enable-dht6", "false"),
            ("bt-enable-lpd", "false"),
            ("enable-peer-exchange", "false"),
        ]
        options += settings.timeouts.options
        options += [
            // Disk önbelleği kapalı (2026-10-28, madde 67): disk dolunca önbellek boşaltılamadığı hâlde parçalar denetim
            // dosyasına (.aria2) bitmiş yazılıyordu; kaldığı yerden süren indirme 1 MiB'lık sıfır dolu bir boşlukla
            // "tamamlandı" oluyordu (DiskWaitLiveAppTests, 16M ile 4/4 bozuk, 0 ile 4/4 bayt bayt aynı).
            ("disk-cache", "0"),
            ("save-session", session.path),
            ("save-session-interval", "15"),
            ("force-save", "false"),
            // Uygulama SIGKILL ile kapansa da aria2 kendiliğinden kapanır.
            ("stop-with-process", String(parentPID)),
            ("quiet", "true"),
            ("summary-interval", "0"),
            ("console-log-level", "error"),
        ]
        // `quiet` yalnızca konsol iletilerini kapatır; `log=-` günlüğü standart çıktıya yazar (1.37.0'da denendi).
        if verboseLog { options += [("log", "-"), ("log-level", "debug")] }
        if sessionExists { options.append(("input-file", session.path)) }
        // Vekil sunucu (madde 48): aria2 kullanıcının ortam değişkenlerini görmez (`baseEnvironment`), yalnızca bunları.
        options += settings.proxy?.aria2Options(includeCredentials: includeProxyCredentials) ?? []
        for (key, value) in options where value.contains(where: \.isNewline) {
            throw EngineError.invalidPath("\(key)")
        }
        return options.map { "\($0.0)=\($0.1)" }.joined(separator: "\n") + "\n"
    }
}

/// aria2 sürecini başlatır, yönetir ve kapatır.
public actor Aria2Service {
    public nonisolated let stateDirectory: URL
    private let transport: any RPCTransport
    private var process: EngineProcess?
    public private(set) var client: Aria2Client?
    /// Çalışan motorun kum havuzu (nil: kum havuzu yok).
    public private(set) var sandbox: EngineSandbox?
    /// Son başlatmada oturum dosyasından çıkarılan hatalı indirmeler (madde 75).
    public private(set) var sessionEntriesLeftOut = 0

    public init(stateDirectory: URL, transport: any RPCTransport = LoopbackTransport()) {
        self.stateDirectory = stateDirectory
        self.transport = transport
    }

    var session: URL { stateDirectory.appendingPathComponent("aria2.session") }
    var configuration: URL { stateDirectory.appendingPathComponent("aria2.conf") }

    public var isRunning: Bool { process?.isRunning == true }
    /// Çalışan motorun bilinen gizli değerleri (bu açılışın RPC parolası, vekil sunucu parolaları): uygulama günlüğü de
    /// bunları siler (`AppLog.addSecrets`).
    public var logSecrets: [String] { process?.scrubber.secrets ?? [] }
    public var pid: Int32? { process?.pid }

    /// - Parameters:
    ///   - sandbox: Kum havuzu (madde 1): aria2 yalnızca durum klasörüne, indirme klasörüne ve verilen klasörlere
    ///     yazabilir, kişisel veri klasörlerini okuyamaz, başka program çalıştıramaz. nil: kum havuzu yok.
    ///   - onExit: Motor beklenmedik biçimde kapanırsa çağrılır (son çıktı satırlarıyla).
    ///   - logging: Ayrıntılı günlük ve arındırılmış çıktının defteri (madde 51); RPC simgesi her satırdan silinir.
    ///   - failedGIDs: Uygulamanın hatalı bildiği indirmeler (madde 75): önceki aria2 durdurulup oturumu yazıldıktan sonra,
    ///     aria2 `input-file` olarak okumadan önce oturumdan çıkarılır; aria2 onları kendiliğinden yeniden başlatmaz.
    ///   - backgroundPriority: Madde 119: macOS'un arka plan sınıfında (`EngineProcess.backgroundPriority`).
    public func start(executable: URL, downloadDirectory: URL, settings: Aria2Configuration.Settings, sandbox setup: SandboxSetup?,
                      logging: EngineLogging = EngineLogging(), failedGIDs: Set<String> = [], backgroundPriority: Bool = false,
                      onExit: @escaping @Sendable (String) -> Void) async throws -> String {
        await stop()
        try PrivateFiles.directory(stateDirectory)
        sessionEntriesLeftOut = (try? Aria2Session.removeEntries(withGIDs: failedGIDs, at: session).count) ?? 0
        try FileManager.default.createDirectory(at: downloadDirectory, withIntermediateDirectories: true)
        let launch = try setup.map {
            try SandboxLaunch.prepare(name: "aria2", executable: executable, writableFolders: [stateDirectory, downloadDirectory],
                                      temporaryDirectory: stateDirectory.appendingPathComponent("tmp", isDirectory: true), setup: $0)
        }
        let secret = Secret.token()
        let scrubber = LogScrubber(secrets: [secret] + logging.secrets)
        let session = self.session
        let configuration = self.configuration
        let stateDirectory = self.stateDirectory
        let transport = self.transport
        let started: EngineLaunch.Started<Aria2Client>
        do {
            started = try await EngineLaunch.start(
                makeProcess: { port in
                    let text = try Aria2Configuration.text(
                        port: port, secret: secret, downloadDirectory: downloadDirectory, session: session,
                        sessionExists: FileManager.default.fileExists(atPath: session.path),
                        parentPID: ProcessInfo.processInfo.processIdentifier, settings: settings, includeProxyCredentials: true,
                        verboseLog: logging.verbose
                    )
                    try PrivateFiles.write(Data(text.utf8), to: configuration)
                    return EngineProcess(
                        executableURL: executable, arguments: ["--conf-path=\(configuration.path)"],
                        environment: EngineProcess.baseEnvironment(), workingDirectory: stateDirectory, sandbox: launch,
                        scrubber: scrubber, logBook: logging.book, backgroundPriority: backgroundPriority
                    )
                },
                makeClient: { Aria2Client(port: $0, secret: secret, transport: transport) },
                isReady: { (try? await $0.version()) != nil }
            )
        } catch {
            Aria2Configuration.scrubCredentials(at: configuration)
            throw error
        }
        // aria2 yanıt verdi: yapılandırmayı okudu. Vekil sunucu parolası dosyadan hemen silinir (madde 48).
        Aria2Configuration.scrubCredentials(at: configuration)
        // Bu başlatma beklerken başka bir başlatma bitmiş olabilir (aktör yeniden girişi): öncekini durdur, yetim kalmasın.
        await EngineProcess.replace(process, with: started.process)
        process = started.process
        client = started.client
        sandbox = launch?.sandbox
        let watched = started.process
        watched.onExit { [weak watched] _ in onExit(watched?.diagnostic() ?? "") }
        return (try? await started.client.version()) ?? ""
    }

    /// SIGTERM'den sonra aria2'nin kapanması için beklenen en uzun süre (sonra SIGKILL).
    public static let stopGracePeriod: TimeInterval = 5

    /// Oturumu kaydedip aria2'yi SIGTERM ile kapatır; süre dolarsa süreç SIGKILL ile durdurulur.
    ///
    /// aria2 1.37.0 SIGTERM'de `aria2.shutdown` ile aynı düzenli kapanışı yapar (indirmeleri durdurur, `.aria2` denetim
    /// dosyalarını ve oturumu yazar) ama hemen çıkar: paketteki aria2 ile ölçüldü (2026-10-27), RPC `aria2.shutdown` ya da
    /// `aria2.forceShutdown` sonrasında çıkış 3,9–4,9 sn sürüyordu, SIGTERM'den sonra boştayken 1,0 sn, indirirken 0,1 sn;
    /// dört yolda da yarım indirme oturumda ve `.aria2` dosyası yerindeydi. Oturum yine önce RPC ile kaydedilir.
    public func stop() async {
        guard let process else { return }
        self.process = nil
        let client = self.client
        self.client = nil
        sandbox = nil
        process.onExit { _ in }
        if process.isRunning, let client {
            _ = try? await client.call("aria2.saveSession", timeout: 5)
        }
        await process.terminate(gracePeriod: Self.stopGracePeriod)
    }
}
