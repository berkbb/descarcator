// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// transmission-daemon RPC istemcisi (http://127.0.0.1:<kapı>/transmission/rpc). Temel kimlik doğrulama ve CSRF
/// koruması için `X-Transmission-Session-Id` başlığı kullanılır: 409 yanıtında yeni kimlik alınıp istek yinelenir.
/// Klasik (kebab-case) yöntem adları Transmission 3.x ve 4.x'te aynıdır.
public actor TransmissionClient {
    public let endpoint: URL
    private let authorization: String
    private let transport: any RPCTransport
    private var sessionID: String?

    public init(port: UInt16, user: String, password: String, transport: any RPCTransport) {
        endpoint = URL(string: "http://127.0.0.1:\(port)/transmission/rpc")!
        authorization = BasicAuth.header(user: user, password: password)
        self.transport = transport
    }

    /// Listede istenen alanlar (dosya listeleri yalnızca ayrıntıda istenir).
    public static let listFields: [JSONValue] = [
        "hashString", "name", "status", "error", "errorString", "totalSize", "sizeWhenDone", "leftUntilDone",
        "percentDone", "metadataPercentComplete", "rateDownload", "rateUpload", "eta", "uploadedEver", "uploadRatio",
        "peersConnected", "peersSendingToUs", "peersGettingFromUs", "downloadDir", "addedDate", "doneDate",
        "magnetLink", "queuePosition", "isFinished", "downloadedEver", "isStalled", "labels",
    ]
    /// Ayrıntılar: dosyalar ve seçimleri, eşler, izleyiciler ve torrentin kendi ayarları.
    public static let detailFields: [JSONValue] = listFields + ["files", "fileStats", "peers", "trackerStats"] + TorrentOptions.fields
        + ["pieces", "pieceCount", "availability"]

    @discardableResult
    public func call(_ method: String, _ arguments: JSONValue = [:], timeout: TimeInterval = 15) async throws -> JSONValue {
        let body = try (["method": .string(method), "arguments": arguments] as JSONValue).data()
        for _ in 0..<2 {
            var headers = ["Authorization": authorization]
            if let sessionID { headers["X-Transmission-Session-Id"] = sessionID }
            let response = try await transport.post(endpoint, headers: headers, body: body, timeout: timeout)
            switch response.status {
            case 409:
                guard let id = response.headers["x-transmission-session-id"], !id.isEmpty else { throw RPCError.invalidResponse }
                sessionID = id
                continue
            case 401, 403: throw RPCError.unauthorized
            case 200: break
            default: throw RPCError.http(response.status)
            }
            guard let json = try? JSONValue.decode(response.body) else { throw RPCError.invalidResponse }
            let result = json["result"]?.string ?? ""
            guard result == "success" else { throw RPCError.engine(result) }
            return json["arguments"] ?? [:]
        }
        throw RPCError.invalidResponse
    }

    public func version() async throws -> String {
        let version = try await call("session-get", ["fields": ["version"]])["version"]?.string ?? ""
        return version.split(separator: " ").first.map(String.init) ?? version
    }

    /// - Parameter timeout: Çıkıştaki son okuma (madde 153) daha kısa bekler.
    public func torrents(fields: [JSONValue] = TransmissionClient.listFields, hashes: [String]? = nil,
                         timeout: TimeInterval = 15) async throws -> [JSONValue] {
        var arguments: [String: JSONValue] = ["fields": .array(fields)]
        if let hashes { arguments["ids"] = .array(hashes.map(JSONValue.string)) }
        return try await call("torrent-get", .object(arguments), timeout: timeout)["torrents"]?.array ?? []
    }

    /// Eklenen ya da zaten listede olan torrent.
    public struct Added: Equatable, Sendable {
        public let hash: String
        public let name: String
        public let isDuplicate: Bool
    }

    /// Magnet bağlantısı ya da .torrent adresi ekler (adresi daemon indirir).
    /// - Parameter paused: Durdurulmuş eklenir; kum havuzu klasöre henüz izin vermiyorsa.
    /// - Parameter labels: Etiketler (madde 21); zaten listedeki torrentte değişmez.
    public func add(link: String, directory: URL, paused: Bool = false, labels: [String] = []) async throws -> Added {
        try Self.added(try await call("torrent-add", Self.addArguments(["filename": .string(link)], directory, paused: paused,
                                                                       labels: labels), timeout: 60))
    }

    /// .torrent dosyasının içeriğini ekler.
    public func add(metainfo: Data, directory: URL, paused: Bool = false, labels: [String] = []) async throws -> Added {
        try Self.added(try await call(
            "torrent-add", Self.addArguments(["metainfo": .string(metainfo.base64EncodedString())], directory, paused: paused,
                                             labels: labels)
        ))
    }

    static func addArguments(_ source: [String: JSONValue], _ directory: URL, paused: Bool, labels: [String] = []) -> JSONValue {
        var arguments = source
        arguments["download-dir"] = .string(directory.path)
        // Her zaman açıkça gönderilir: daemon'un `start-added-torrents` ayarına bırakılmaz.
        arguments["paused"] = .bool(paused)
        let labels = TransferLabels.normalized(labels)
        if !labels.isEmpty { arguments["labels"] = .array(labels.map(JSONValue.string)) }
        return .object(arguments)
    }

    /// Torrentin etiketlerini yazar (madde 21; `torrent-set` `labels`, boş dizi hepsini kaldırır). Etiketler önce daemon'un
    /// kabul ettiği biçime getirilir: 4.1.4 virgüllü ya da boş etiketi bütün isteğiyle reddeder.
    public func setLabels(_ hash: String, _ labels: [String]) async throws {
        try await set([hash], ["labels": .array(TransferLabels.normalized(labels).map(JSONValue.string))])
    }

    static func added(_ arguments: JSONValue) throws -> Added {
        if let torrent = arguments["torrent-added"], let hash = torrent["hashString"]?.string {
            return Added(hash: hash, name: torrent["name"]?.string ?? hash, isDuplicate: false)
        }
        if let torrent = arguments["torrent-duplicate"], let hash = torrent["hashString"]?.string {
            return Added(hash: hash, name: torrent["name"]?.string ?? hash, isDuplicate: true)
        }
        throw RPCError.invalidResponse
    }

    /// `hashes` nil ise tüm torrentler.
    public func start(_ hashes: [String]?) async throws { try await call("torrent-start", Self.ids(hashes)) }
    public func stop(_ hashes: [String]?) async throws { try await call("torrent-stop", Self.ids(hashes)) }
    public func verify(_ hashes: [String]) async throws { try await call("torrent-verify", Self.ids(hashes)) }

    /// Durdurur ve torrent gerçekten durana kadar bekler. Transmission 4.1.4'te `torrent-stop` ertelenir (`stop_soon`): durdurma
    /// bir sonraki 500 ms'lik turda uygulanır (`do_idle_work` → `tr_torrentStop`, `start_when_stable_` da silinir). Bu arada
    /// gönderilen `torrent-start` önce işlenir, ardından bekleyen durdurma torrenti yine durdurur ve başlatma kaybolur
    /// (reflexion episode 46).
    ///
    /// Çalışan ya da sırada bekleyen torrentin (durum 3–6) durumu ancak durdurma uygulanınca 0 olur. Denetimdeki torrent
    /// (1, 2) hiçbir zaman çalışmıyordur (`tr_torrentVerify` önce durdurur), ama ona gönderilen durdurma da bekler: denetim
    /// bitince durum durdurma uygulanmadan 0 olur ve sonraki `torrent-start`'ı bir sonraki tur siler. Duraklatılmış eklenen
    /// torrent eklenirken denetlenir; doğrulama işçisi meşgulken bu denetim sırada beklediği için `performNameCheck`'in
    /// durdurması ona denk geliyordu ve "var olan veriyi kullan" ile eklenen torrent bir an gönderip verisi tam, durmuş
    /// kaldı (tam test koşularında görüldü; işçi büyük bir denetimle meşgulken 12 eklemenin 8'inde yeniden üretildi:
    /// `TorrentLiveTests.aStopSentDuringTheAddCheckNeverCancelsTheStart`, reflexion episode 98). Bu yüzden denetimdeki
    /// torrente durdurma gönderilmez, denetimin bitmesi beklenir; bitince `start_when_stable_` ile yeniden başlayan torrent
    /// 3–6 olur ve o zaman durdurulur. Süre dolarsa kalanlara yine durdurma gönderilir (eski yol).
    public func stopAndWait(_ hashes: [String], timeout: TimeInterval = 10) async throws {
        guard !hashes.isEmpty else { return }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let listed = try await torrents(fields: ["hashString", "status"], hashes: hashes)
            let statuses = Dictionary(listed.compactMap { torrent in torrent["hashString"]?.string.map { ($0, torrent["status"]?.int ?? 0) } },
                                      uniquingKeysWith: { first, _ in first })
            if statuses.values.allSatisfy({ $0 == 0 }) { return }
            let active = hashes.filter { (3...6).contains(statuses[$0] ?? 0) }
            if !active.isEmpty { try await stop(active) }
            try await Task.sleep(for: .milliseconds(100))
        }
        let remaining = try await torrents(fields: ["hashString", "status"], hashes: hashes)
            .filter { ($0["status"]?.int ?? 0) != 0 }.compactMap { $0["hashString"]?.string }
        if !remaining.isEmpty { try await stop(remaining) }
    }
    public func reannounce(_ hashes: [String]) async throws { try await call("torrent-reannounce", Self.ids(hashes)) }

    /// Sırayı beklemeden başlatır (`torrent-start-now`, madde 18): indirme ve gönderim sırasının sınırı bu torrente uygulanmaz.
    public func startNow(_ hashes: [String]) async throws {
        guard !hashes.isEmpty else { return }
        try await call("torrent-start-now", Self.ids(hashes))
    }

    /// Torrentleri sırada taşır (`queue-move-top/up/down/bottom`). Sıra bütün torrentleri kapsar.
    public func moveInQueue(_ hashes: [String], _ move: QueueMove) async throws {
        guard !hashes.isEmpty else { return }
        try await call(move.transmissionMethod, Self.ids(hashes))
    }

    /// Torrentin sıradaki yeri (0'dan; `torrent-set` `queuePosition`): öbür torrentler kayar.
    public func setQueuePosition(_ hash: String, _ position: Int) async throws {
        try await set([hash], ["queuePosition": .number(Double(max(0, position)))])
    }

    /// Torrentlerin sıradaki yerlerine göre özetleri (en baştaki önce).
    public func queueOrder() async throws -> [String] {
        try await torrents(fields: ["hashString", "queuePosition"])
            .compactMap { torrent in torrent["hashString"]?.string.map { ($0, torrent["queuePosition"]?.int ?? Int.max) } }
            .sorted { ($0.1, $0.0) < ($1.1, $1.0) }
            .map(\.0)
    }

    /// Torrenti listeden kaldırır. Veriyi daemon hiçbir zaman silmez (`delete-local-data` her zaman false);
    /// istenirse dosyaları uygulama Çöp Sepeti'ne taşır.
    public func remove(_ hashes: [String]) async throws {
        var arguments = Self.ids(hashes)
        if case .object(var object) = arguments {
            object["delete-local-data"] = false
            arguments = .object(object)
        }
        try await call("torrent-remove", arguments)
    }

    public func setSession(_ values: [String: JSONValue]) async throws { try await call("session-set", .object(values)) }

    /// Daemon'un şu an kullandığı eş kapısı (rastgele kapıda açılışta seçilen).
    public func peerPort() async throws -> Int? {
        try await call("session-get", ["fields": ["peer-port"]])["peer-port"]?.int
    }

    /// Engelleme listesini adresinden indirir ve yükler (`blocklist-update`, madde 20). İndirmeyi Transmission yapar (gzip
    /// açılır; P2P, DAT ve CIDR satırları); yalnızca kullanıcı listeyi açtığında çağrılır. - Returns: Yüklenen kural sayısı.
    public func updateBlocklist() async throws -> Int {
        let result = try await call("blocklist-update", [:], timeout: 180)
        guard let size = result["blocklist-size"]?.int else { throw RPCError.invalidResponse }
        return size
    }

    /// Transmission'ın bildiği ek izleyiciler (`default-trackers`, madde 513).
    public func defaultTrackers() async throws -> String? {
        try await call("session-get", ["fields": ["default-trackers"]])["default-trackers"]?.string
    }

    /// Yüklü engelleme kuralı sayısı (`blocklist-size`).
    public func blocklistSize() async throws -> Int? {
        try await call("session-get", ["fields": ["blocklist-size"]])["blocklist-size"]?.int
    }

    /// Eş kapısı dışarıdan açık mı (`port-test`, madde 17). Transmission bunun için kendi sınama hizmetine
    /// (portcheck.transmissionbt.com) bağlanır: yalnızca kullanıcı isteyince çağrılır, testlerde hiç.
    public func portTest() async throws -> Bool {
        let result = try await call("port-test", [:], timeout: 40)
        guard let open = result["port-is-open"]?.bool else { throw RPCError.invalidResponse }
        return open
    }

    /// Torrentlerin kendi ayarları (`torrent-set`): dosya seçimi, öncelikler, hız ve gönderim sınırları. Boş değer listesi
    /// gönderilmez (hiçbir şey değişmez).
    public func set(_ hashes: [String], _ values: [String: JSONValue]) async throws {
        guard !values.isEmpty, !hashes.isEmpty else { return }
        var arguments = values
        arguments["ids"] = .array(hashes.map(JSONValue.string))
        try await call("torrent-set", .object(arguments))
    }

    /// Dosyaları seçer ya da seçimini kaldırır (dosya sırası, 0'dan). Boş dizi Transmission'da "bütün dosyalar"
    /// demektir; bu yüzden boş liste hiç gönderilmez.
    public func setFiles(_ hash: String, indices: [Int], wanted: Bool) async throws {
        guard !indices.isEmpty else { return }
        try await set([hash], [wanted ? "files-wanted" : "files-unwanted": TorrentFileChoice.indices(indices)])
    }

    /// Torrentin kendi ayarları (madde 13): hız sınırları, oran ve boşta kalma sınırı, bant genişliği önceliği.
    public func setOptions(_ hash: String, _ options: TorrentOptions) async throws {
        try await set([hash], options.values)
    }

    /// Dosyaların indirme önceliği.
    public func setPriority(_ hash: String, indices: [Int], priority: TorrentPriority) async throws {
        guard !indices.isEmpty else { return }
        try await set([hash], [priority.rpcKey: TorrentFileChoice.indices(indices)])
    }

    /// Torrentin içindeki bir yolu yeniden adlandırır (`torrent-rename-path`). Transmission diskte o yolda bir öğe (ya da
    /// ".part" dosyası) bulursa onu da taşır: kullanıcının aynı adlı öğesini taşımasın diye yalnızca torrent henüz boş bir
    /// hazırlık klasöründeyken çağrılır (`AppModel.finishNameCheck`).
    /// - Returns: Transmission'ın kullandığı yeni ad.
    @discardableResult
    public func renamePath(_ hash: String, path: String, to name: String) async throws -> String {
        let result = try await call("torrent-rename-path", ["ids": [.string(hash)], "path": .string(path), "name": .string(name)])
        return result["name"]?.string ?? name
    }

    /// Torrentin klasörünü değiştirir (`torrent-set-location`). `move: false` hiçbir dosyaya dokunmaz, yalnızca yolu yazar.
    /// `move: true` verileri taşır (madde 15): Transmission 4.1.4 dosyaları `rename(2)` ile (başka diskte kopyalayıp silerek,
    /// `copyfile` `COPYFILE_ALL`: genişletilmiş öznitelikler ve karantina korunur) taşır ve hedefte aynı adlı bir dosya varsa
    /// sormadan üzerine yazar; bu yüzden uygulama hedefi önce denetler (`AppModel.moveTorrentData`). Taşıma daemon'un oturum
    /// iş parçacığında yapılır: çağrı hemen döner, `downloadDir` taşıma bitince değişir.
    public func setLocation(_ hashes: [String], to directory: URL, move: Bool = false) async throws {
        guard !hashes.isEmpty else { return }
        try await call("torrent-set-location", ["ids": .array(hashes.map(JSONValue.string)), "location": .string(directory.path),
                                                "move": .bool(move)])
    }

    /// Daemon'u düzgünce kapatır (durum dosyalarını yazar).
    public func closeSession() async throws { try await call("session-close") }

    static func ids(_ hashes: [String]?) -> JSONValue {
        guard let hashes else { return [:] }
        return ["ids": .array(hashes.map(JSONValue.string))]
    }
}

/// Transmission durumlarını ortak aktarım biçimine çevirir.
public enum TransmissionMapper {
    /// Ad indirme klasörünün içinde kalan bir yol mu: her parçası dolu, "." ya da ".." değil ("a/b" içeride kalır;
    /// "..", "../x", "/x" ve "a//b" kalmaz).
    static func staysInsideFolder(_ name: String) -> Bool {
        name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// tr_torrent_activity: 0 durdu, 1 denetim sırası, 2 denetleniyor, 3 indirme sırası, 4 indiriyor, 5 gönderme sırası,
    /// 6 gönderiyor. `error`: 0 yok, 1 izleyici uyarısı, 2 izleyici hatası, 3 yerel hata (aktarım durur).
    public static func transfer(from torrent: JSONValue) -> Transfer? {
        guard let hash = torrent["hashString"]?.string, !hash.isEmpty else { return nil }
        let code = torrent["status"]?.int ?? 0
        let sizeWhenDone = torrent["sizeWhenDone"]?.int64 ?? 0
        let left = torrent["leftUntilDone"]?.int64 ?? 0
        let metadataDone = (torrent["metadataPercentComplete"]?.double ?? 1) >= 1
        let percentDone = torrent["percentDone"]?.double ?? 0
        let complete = metadataDone && sizeWhenDone > 0 && left == 0 && percentDone >= 1
        let error = torrent["error"]?.int ?? 0

        var status: TransferStatus = switch code {
        case 1, 2: .checking
        case 3: .queued
        case 4: metadataDone ? .downloading : .fetchingMetadata
        case 5, 6: .seeding
        default: complete ? .completed : .paused
        }
        if error == 3 { status = .failed }
        if status == .queued, !metadataDone { status = .fetchingMetadata }

        let speed = torrent["rateDownload"]?.int64 ?? 0
        let eta = torrent["eta"]?.int ?? -1
        let ratio = torrent["uploadRatio"]?.double ?? -1
        let directory = torrent["downloadDir"]?.string.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        let name = torrent["name"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? hash
        let message = torrent["errorString"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        // 5: bitti, gönderim sırasında bekliyor; bir süredir veri alıp göndermeyen torrent sırada yerini bırakır (madde 16).
        let note: TransferNote? = if code == 5 {
            .queuedToSeed
        } else if code == 4 || code == 6, torrent["isStalled"]?.bool == true {
            .stalled
        } else {
            nil
        }
        let files = (torrent["files"]?.array ?? []).enumerated().map { index, file in
            TransferFile(
                path: file["name"]?.string ?? "",
                length: file["length"]?.int64 ?? 0,
                completed: file["bytesCompleted"]?.int64 ?? 0,
                isWanted: torrent["fileStats"]?.array?[safe: index]?["wanted"]?.bool ?? true,
                priority: (torrent["fileStats"]?.array?[safe: index]?["priority"]?.int).flatMap(TorrentPriority.init(rawValue:)) ?? .normal
            )
        }
        return Transfer(
            id: TransferID(engine: .transmission, native: hash),
            name: name,
            status: status,
            totalBytes: metadataDone && sizeWhenDone > 0 ? sizeWhenDone : nil,
            // Taşmayan çıkarma: Int64'e sığmayan ya da negatif bir sayı uygulamayı çökertmesin (madde 135'in bulanıklık testi).
            completedBytes: max(0, sizeWhenDone.saturatingSubtracting(left)),
            uploadedBytes: torrent["uploadedEver"]?.int64 ?? 0,
            downloadSpeed: speed,
            uploadSpeed: torrent["rateUpload"]?.int64 ?? 0,
            etaSeconds: status == .downloading && eta >= 0 ? eta : nil,
            connections: torrent["peersConnected"]?.int,
            seeders: torrent["peersSendingToUs"]?.int,
            leechers: torrent["peersGettingFromUs"]?.int,
            ratio: ratio >= 0 ? ratio : nil,
            directory: directory,
            // Ad torrentin içinden gelir: klasörün içinde kalmıyorsa ("..", "../Belgeler/x.zip") indirme klasörünün dışını
            // gösterirdi ve bitiş işleri (karantina, açma, arşiv çıkarma) kullanıcının öbür dosyalarında çalışırdı.
            localPath: directory.flatMap { metadataDone && staysInsideFolder(name) ? $0.appendingPathComponent(name) : nil },
            source: torrent["magnetLink"]?.string,
            errorMessage: error != 0 ? message : nil,
            noteKey: status == .failed ? nil : note,
            addedAt: date(torrent["addedDate"]),
            finishedAt: date(torrent["doneDate"]),
            queuePosition: torrent["queuePosition"]?.int,
            files: files,
            isWarning: error == 1 || error == 2,
            receivedBytes: torrent["downloadedEver"]?.int64 ?? 0,
            // `isFinished`: oran ya da boşta kalma sınırına ulaşıldı; Transmission torrenti durdurdu.
            seedLimitReached: code == 0 && torrent["isFinished"]?.bool == true,
            labels: TransferLabels.normalized((torrent["labels"]?.array ?? []).compactMap(\.string)),
            // Yerel hata: veri bulunamadı, yazılamadı ya da disk doldu (madde 67).
            diskProblem: error == 3 ? DiskProblem.transmission(message: message) : nil
        )
    }

    static func date(_ value: JSONValue?) -> Date? {
        guard let seconds = value?.int64, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }
}

/// transmission-daemon ayarları (settings.json). Daemon dosyayı kapanırken yeniden yazar; uygulama her açılışta kendi
/// değerlerini (RPC kapısı, parola, klasörler) üzerine yazar. Çalışırken değişen ayarlar `session-set` ile gönderilir.
public enum TransmissionConfiguration {
    /// Günlük düzeyleri (4.1.4: 0 kapalı, 1 critical, 2 error, 3 warn, 4 info, 5 debug, 6 trace). `trace` izleyici
    /// adreslerini passkey'leriyle yazar ve çok gürültülüdür; ayrıntılı günlük `debug` kullanır (madde 51).
    public static let errorMessageLevel = 2
    public static let debugMessageLevel = 5

    public enum Encryption: Int, Codable, CaseIterable, Sendable {
        case allowed = 0
        case preferred = 1
        case required = 2
    }

    public struct Settings: Equatable, Sendable {
        public var downloadQueueSize: Int
        /// Bayt/saniye; 0 sınırsız.
        public var downloadLimit: Int64
        public var uploadLimit: Int64
        /// nil: oran sınırı yok (gönderim elle durdurulana kadar sürer).
        public var seedRatioLimit: Double?
        public var peerPort: Int
        public var portForwarding: Bool
        public var dht: Bool
        public var pex: Bool
        public var lpd: Bool
        public var encryption: Encryption
        /// Eklenen torrentler hemen başlar (madde 23). Uygulama her eklemede durumu açıkça gönderir; ayar daemon'a da yazılır.
        public var startAddedTorrents: Bool
        /// Dakika; nil: gönderim boşta kaldı diye durmaz (`idle-seeding-limit(-enabled)`, madde 16).
        public var idleSeedingLimit: Int?
        /// Aynı anda en çok kaç torrent gönderir; nil: sınırsız (`seed-queue-enabled`, `seed-queue-size`).
        public var seedQueueSize: Int?
        /// Dakika; bu kadar süre veri alıp göndermeyen torrent sırada yer tutmaz; nil: kapalı (`queue-stalled-*`).
        public var stalledMinutes: Int?
        /// µTP (UDP üzerinden, yavaş bağlantıları boğmayan aktarım; `utp-enabled`).
        public var utp: Bool
        /// Bütün torrentlerde ve torrent başına en çok eş bağlantısı (`peer-limit-global`, `peer-limit-per-torrent`).
        public var peerLimitGlobal: Int
        public var peerLimitPerTorrent: Int
        /// Eş engelleme listesinin adresi (yalnızca https, `Blocklist.validatedURL`); nil: engelleme kapalı (madde 20).
        public var blocklistURL: URL?
        /// Ek izleyiciler (madde 513; `ExtraTrackers.parse` ile doğrulanmış adresler): her açık torrente kendi
        /// izleyicilerinin yanında eklenir (`default-trackers`). Boş: yok.
        public var extraTrackers: [String]
        /// Alternatif hız kipi (madde 14; `alt-speed-enabled`) ve sınırları (bayt/sn, `alt-speed-down/up` KB/sn). Kipi
        /// uygulama açıp kapatır; Transmission'ın kendi zamanlayıcısı (`alt-speed-time-enabled`) her zaman kapalıdır.
        public var altSpeedEnabled: Bool
        public var altDownloadLimit: Int64
        public var altUploadLimit: Int64

        public static let idleRange = 1...40_320
        public static let peerLimitGlobalRange = 1...3_000
        public static let peerLimitPerTorrentRange = 1...1_000
        public static let queueRange = 1...50
        public static let stalledRange = 1...1_440

        public init(downloadQueueSize: Int = 5, downloadLimit: Int64 = 0, uploadLimit: Int64 = 0, seedRatioLimit: Double? = nil,
                    peerPort: Int = 51413, portForwarding: Bool = true, dht: Bool = true, pex: Bool = true, lpd: Bool = true,
                    encryption: Encryption = .preferred, startAddedTorrents: Bool = true, idleSeedingLimit: Int? = nil,
                    seedQueueSize: Int? = nil, stalledMinutes: Int? = 30, utp: Bool = true,
                    peerLimitGlobal: Int = 200, peerLimitPerTorrent: Int = 50, blocklistURL: URL? = nil,
                    altSpeedEnabled: Bool = false, altDownloadLimit: Int64 = 50_000, altUploadLimit: Int64 = 50_000,
                    extraTrackers: [String] = []) {
            self.downloadQueueSize = downloadQueueSize
            self.downloadLimit = downloadLimit
            self.uploadLimit = uploadLimit
            self.seedRatioLimit = seedRatioLimit
            self.peerPort = peerPort
            self.portForwarding = portForwarding
            self.dht = dht
            self.pex = pex
            self.lpd = lpd
            self.encryption = encryption
            self.startAddedTorrents = startAddedTorrents
            self.idleSeedingLimit = idleSeedingLimit
            self.seedQueueSize = seedQueueSize
            self.stalledMinutes = stalledMinutes
            self.utp = utp
            self.peerLimitGlobal = peerLimitGlobal
            self.peerLimitPerTorrent = peerLimitPerTorrent
            self.blocklistURL = blocklistURL.flatMap { Blocklist.validatedURL($0.absoluteString) }
            self.altSpeedEnabled = altSpeedEnabled
            self.altDownloadLimit = altDownloadLimit
            self.altUploadLimit = altUploadLimit
            self.extraTrackers = ExtraTrackers.parse(extraTrackers.joined(separator: "\n")).addresses
        }

        static func clamp(_ value: Int?, _ range: ClosedRange<Int>, fallback: Int) -> Int {
            min(max(value ?? fallback, range.lowerBound), range.upperBound)
        }

        /// Hız sınırları (normal ve alternatif; settings.json ve `session-set` adları aynı, KB/sn = 1000 bayt). Alternatif
        /// kip açıkken Transmission alternatif sınırları normal sınırların yerine kullanır (4.1.4'te doğrulandı).
        public var speedValues: [String: JSONValue] {
            let down = max(0, downloadLimit) / 1000
            let up = max(0, uploadLimit) / 1000
            let range = Int64(AlternativeSpeed.limitRange.lowerBound)...Int64(AlternativeSpeed.limitRange.upperBound)
            return [
                "speed-limit-down-enabled": .bool(downloadLimit > 0),
                "speed-limit-down": .number(Double(max(1, down))),
                "speed-limit-up-enabled": .bool(uploadLimit > 0),
                "speed-limit-up": .number(Double(max(1, up))),
                "alt-speed-enabled": .bool(altSpeedEnabled),
                "alt-speed-down": .number(Double(min(max(altDownloadLimit / 1000, range.lowerBound), range.upperBound))),
                "alt-speed-up": .number(Double(min(max(altUploadLimit / 1000, range.lowerBound), range.upperBound))),
                // Zamanlamayı uygulama yapar: daemon kipi kendiliğinden açıp kapatmaz.
                "alt-speed-time-enabled": false,
            ]
        }

        /// Çalışırken değiştirilebilen değerler (settings.json ile aynı adlar). Hız sınırları KB/sn'dir (1000 bayt).
        public var sessionValues: [String: JSONValue] {
            var values: [String: JSONValue] = [
                "download-queue-enabled": true,
                "download-queue-size": .number(Double(min(max(downloadQueueSize, 1), 50))),
                "seedRatioLimited": .bool(seedRatioLimit != nil),
                "seedRatioLimit": .number(max(0, seedRatioLimit ?? 2)),
                "peer-port": .number(Double(min(max(peerPort, 1024), 65535))),
                "port-forwarding-enabled": .bool(portForwarding),
                "dht-enabled": .bool(dht),
                "pex-enabled": .bool(pex),
                "lpd-enabled": .bool(lpd),
                "encryption": .string(["tolerated", "preferred", "required"][encryption.rawValue]),
                "start-added-torrents": .bool(startAddedTorrents),
            ]
            let peers: [String: JSONValue] = [
                "utp-enabled": .bool(utp),
                "peer-limit-global": .number(Double(Self.clamp(peerLimitGlobal, Self.peerLimitGlobalRange, fallback: 200))),
                "peer-limit-per-torrent": .number(Double(Self.clamp(peerLimitPerTorrent, Self.peerLimitPerTorrentRange, fallback: 50))),
            ]
            let queues: [String: JSONValue] = [
                // Kapalıyken de değer yazılır: açılınca son seçilen değer geçerlidir. Adlar settings.json'dakiyle aynıdır
                // (4.1.4'te doğrulandı).
                "idle-seeding-limit-enabled": .bool(idleSeedingLimit != nil),
                "idle-seeding-limit": .number(Double(Self.clamp(idleSeedingLimit, Self.idleRange, fallback: 30))),
                "seed-queue-enabled": .bool(seedQueueSize != nil),
                "seed-queue-size": .number(Double(Self.clamp(seedQueueSize, Self.queueRange, fallback: 10))),
                "queue-stalled-enabled": .bool(stalledMinutes != nil),
                "queue-stalled-minutes": .number(Double(Self.clamp(stalledMinutes, Self.stalledRange, fallback: 30))),
            ]
            values.merge(speedValues) { _, new in new }
            values.merge(peers) { _, new in new }
            values.merge(queues) { _, new in new }
            // Kapalıyken adres değişmez (Transmission'ın son bildiği adres kalır; liste kullanılmaz).
            values["blocklist-enabled"] = .bool(blocklistURL != nil)
            if let blocklistURL { values["blocklist-url"] = .string(blocklistURL.absoluteString) }
            // Boş metin listeyi siler (Transmission'ın son bildiği liste kalmaz).
            values["default-trackers"] = .string(ExtraTrackers.sessionValue(extraTrackers))
            return values
        }
    }

    /// settings.json içeriği: var olan dosyanın değerleri korunur, uygulamanın değerleri üzerine yazılır.
    /// - Parameter verboseLog: Ayrıntılı günlük (madde 51): `message-level` 5 (`debug`), yoksa 2 (`error`). Daemon
    ///   `--foreground` ile günlüğü standart hataya yazar; günlük dosyası (`--logfile`) hiçbir zaman verilmez.
    public static func settings(existing: JSONValue?, port: UInt16, user: String, password: String,
                                downloadDirectory: URL, settings: Settings, verboseLog: Bool = false) -> JSONValue {
        var values = existing?.object ?? [:]
        // 4.1'in `proxy_url` ayarı ortam değişkenlerinin yerine geçer ve daemon onu kapanırken bu dosyaya yazar (bir parola
        // diskte kalırdı): uygulama vekil sunucuyu yalnızca ortam değişkenleriyle verir (madde 48).
        values.removeValue(forKey: "proxy_url")
        let fixed: [String: JSONValue] = [
            "rpc-enabled": true,
            "rpc-bind-address": "127.0.0.1",
            "rpc-port": .number(Double(port)),
            "rpc-authentication-required": true,
            "rpc-username": .string(user),
            // Daemon düz parolayı ilk açılışta tuzlu özetiyle değiştirir.
            "rpc-password": .string(password),
            "rpc-whitelist-enabled": true,
            "rpc-whitelist": "127.0.0.1,::1",
            "rpc-host-whitelist-enabled": true,
            "rpc-host-whitelist": "",
            "download-dir": .string(downloadDirectory.path),
            // Yarım dosyalar indirme klasöründe ".part" uzantısıyla durur; başka bir klasöre (ör. ~/Downloads) yazılmaz.
            "incomplete-dir-enabled": false,
            "rename-partial-files": true,
            "trash-original-torrent-files": false,
            "watch-dir-enabled": false,
            // Rastgele kapıyı uygulama seçer (`PeerPort.random`, madde 17): Transmission 4.1.4 kendi seçtiği rastgele kapıyı
            // ayarlarına yazmaz ve sonraki her µTP, DHT, LPD ya da kapı değişikliğinde ayarlardaki kapıyı yeniden bağlar.
            "peer-port-random-on-start": false,
            "script-torrent-added-enabled": false,
            "script-torrent-done-enabled": false,
            "script-torrent-done-seeding-enabled": false,
            "umask": "022",
            // Daemon `--log-level` ile verilen düzeyi de bu anahtara yazar; her açılışta yeniden belirlenir.
            "message-level": .number(Double(verboseLog ? debugMessageLevel : errorMessageLevel)),
            "ratio-limit-enabled": .bool(settings.seedRatioLimit != nil),
            "ratio-limit": .number(max(0, settings.seedRatioLimit ?? 2)),
            "encryption": .number(Double(settings.encryption.rawValue)),
        ]
        values.merge(fixed) { _, new in new }
        var session = settings.sessionValues
        // settings.json'da oran ve şifreleme adları farklıdır (yukarıda yazıldı).
        session.removeValue(forKey: "seedRatioLimited")
        session.removeValue(forKey: "seedRatioLimit")
        session.removeValue(forKey: "encryption")
        values.merge(session) { _, new in new }
        return .object(values)
    }
}

/// Eş engelleme listesi (madde 20): adres kullanıcınındır ve yalnızca https kabul edilir (liste düz metinle değiştirilip
/// engellenmesi gereken eşler açılabilirdi). Transmission indirirken yönlendirmeleri izleyebilir; ilk adres https olmalıdır.
public enum Blocklist {
    /// Haftalık güncelleme aralığı.
    public static let updateInterval: TimeInterval = 7 * 24 * 3_600
    public static let maxLength = 2_048

    /// Geçerli https adresi; değilse nil (boşluk, satır sonu, başka şema, sunucusuz adres, kullanıcı adı ve parola içeren adres).
    public static func validatedURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= maxLength,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              let components = URLComponents(string: trimmed), components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
              let url = components.url else { return nil }
        return url
    }

    /// Haftalık güncellemenin zamanı geldi mi.
    public static func isDue(lastUpdate: Date?, now: Date = Date()) -> Bool {
        guard let lastUpdate else { return true }
        return now.timeIntervalSince(lastUpdate) >= updateInterval || lastUpdate > now
    }
}

/// Ek izleyiciler (madde 513): kullanıcının listesi her açık torrente kendi izleyicilerinin yanında eklenir. Bunu
/// Transmission yapar (`default-trackers`); özel torrentler yalnızca kendi izleyicilerini kullanır. Yalnızca http, https ve
/// udp adresleri kabul edilir; kullanıcı adı ya da parola taşıyan adres reddedilir.
public enum ExtraTrackers {
    public static let maxCount = 200
    public static let maxAddressLength = 2_048
    public static let maxTextLength = 200_000

    public struct Parsed: Equatable, Sendable {
        /// Geçerli adresler, yazıldıkları sırayla ve yinelenmeden.
        public var addresses: [String]
        /// Kullanılmayan satırlar (geçersiz adres ya da `maxCount` üstü), yazıldıkları gibi.
        public var rejected: [String]
    }

    /// Her satırda bir adres; boş satırlar atlanır.
    public static func parse(_ text: String) -> Parsed {
        var seen = Set<String>()
        var parsed = Parsed(addresses: [], rejected: [])
        for line in text.prefix(maxTextLength).split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            guard let address = validated(trimmed), parsed.addresses.count < maxCount || seen.contains(address) else {
                parsed.rejected.append(trimmed)
                continue
            }
            if seen.insert(address).inserted { parsed.addresses.append(address) }
        }
        return parsed
    }

    static func validated(_ text: String) -> String? {
        guard text.count <= maxAddressLength,
              !text.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              let components = URLComponents(string: text), let scheme = components.scheme?.lowercased(),
              ["http", "https", "udp"].contains(scheme), let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else { return nil }
        return text
    }

    /// Transmission'ın biçimi: aralarında boş satır olan adresler ayrı katmanlardır (hepsi birlikte kullanılır).
    public static func sessionValue(_ addresses: [String]) -> String { addresses.joined(separator: "\n\n") }
}

/// transmission-daemon sürecini başlatır, yönetir ve kapatır.
public actor TransmissionService {
    public nonisolated let configDirectory: URL
    private let transport: any RPCTransport
    private var process: EngineProcess?
    public private(set) var client: TransmissionClient?
    /// Çalışan motorun kum havuzu (nil: kum havuzu yok).
    public private(set) var sandbox: EngineSandbox?

    public init(configDirectory: URL, transport: any RPCTransport = LoopbackTransport()) {
        self.configDirectory = configDirectory
        self.transport = transport
    }

    public var isRunning: Bool { process?.isRunning == true }
    /// Çalışan motorun bilinen gizli değerleri (bu açılışın RPC parolası, vekil sunucu parolaları): uygulama günlüğü de
    /// bunları siler (`AppLog.addSecrets`).
    public var logSecrets: [String] { process?.scrubber.secrets ?? [] }
    public var pid: Int32? { process?.pid }

    /// - Parameter sandbox: Kum havuzu (madde 1): daemon yalnızca yapılandırma klasörüne, indirme klasörüne ve verilen
    ///   klasörlere yazabilir (`.part` dosyaları torrentin klasöründedir); ağ (eş kapısı, UPnP/NAT-PMP, LPD çoklu yayını)
    ///   açıktır; izleme klasörü kapalıdır. nil: kum havuzu yok.
    /// - Parameter environment: Ek ortam değişkenleri: vekil sunucu (`http_proxy`, `https_proxy`, `no_proxy`; libcurl
    ///   izleyicilere, web tohumlarına ve torrent adreslerine bunlarla gider; madde 48). Hiçbir zaman parola içermez.
    public func start(executable: URL, downloadDirectory: URL, settings: TransmissionConfiguration.Settings, sandbox setup: SandboxSetup?,
                      environment extra: [String: String] = [:], logging: EngineLogging = EngineLogging(),
                      backgroundPriority: Bool = false, onExit: @escaping @Sendable (String) -> Void) async throws -> String {
        await stop()
        try PrivateFiles.directory(configDirectory)
        try FileManager.default.createDirectory(at: downloadDirectory, withIntermediateDirectories: true)
        let launch = try setup.map {
            try SandboxLaunch.prepare(name: "transmission", executable: executable, writableFolders: [configDirectory, downloadDirectory],
                                      temporaryDirectory: configDirectory.appendingPathComponent("tmp", isDirectory: true), setup: $0)
        }
        let user = "descarcator"
        let password = Secret.token()
        let scrubber = LogScrubber(secrets: [password] + logging.secrets)
        let configDirectory = self.configDirectory
        let transport = self.transport
        let settingsFile = configDirectory.appendingPathComponent("settings.json")
        let started = try await EngineLaunch.start(
            makeProcess: { port in
                let existing = (try? Data(contentsOf: settingsFile)).flatMap { try? JSONValue.decode($0) }
                let values = TransmissionConfiguration.settings(
                    existing: existing, port: port, user: user, password: password,
                    downloadDirectory: downloadDirectory, settings: settings, verboseLog: logging.verbose
                )
                try PrivateFiles.write(try values.data(), to: settingsFile)
                return EngineProcess(
                    executableURL: executable,
                    arguments: ["--foreground", "--config-dir", configDirectory.path, "--log-level=\(logging.verbose ? "debug" : "error")"],
                    environment: EngineProcess.baseEnvironment(extra: extra.merging(["TRANSMISSION_HOME": configDirectory.path]) { _, own in own }),
                    workingDirectory: configDirectory, sandbox: launch, scrubber: scrubber, logBook: logging.book,
                    backgroundPriority: backgroundPriority
                )
            },
            makeClient: { TransmissionClient(port: $0, user: user, password: password, transport: transport) },
            isReady: { (try? await $0.version()) != nil }
        )
        // Bu başlatma beklerken başka bir başlatma bitmiş olabilir (aktör yeniden girişi): öncekini durdur, yetim kalmasın.
        await EngineProcess.replace(process, with: started.process)
        process = started.process
        client = started.client
        sandbox = launch?.sandbox
        let watched = started.process
        watched.onExit { [weak watched] _ in onExit(watched?.diagnostic() ?? "") }
        return (try? await started.client.version()) ?? ""
    }

    /// İlk SIGTERM'den sonra izleyicilere "stopped" duyurusu için beklenen en uzun süre (önceki `session-close`
    /// beklemesiyle aynı); sonra ikinci bir SIGTERM gönderilir.
    public static let announceWait: TimeInterval = 8
    /// İkinci SIGTERM'den sonra beklenen en uzun süre (sonra SIGKILL).
    public static let stopGracePeriod: TimeInterval = 5

    /// Daemon'u SIGTERM ile kapatır. transmission-daemon 4.1.4 SIGTERM'de `session-close` ile aynı kapanışı yapar
    /// (`tr_sessionClose`). Paketteki daemon ile ölçüldü (2026-10-27): .resume dosyaları ve settings.json ilk SIGTERM'den
    /// 25–30 ms sonra yazılır; sonra daemon izleyicilere "stopped" duyurur ve stats.json'ı en sonda yazar. Boştayken
    /// SIGTERM'de 0,1–0,2 sn'de (`session-close` ile 1,0 sn), yanıt vermeyen bir izleyiciyle kendiliğinden ancak 16 sn'de
    /// çıkar; ikinci SIGTERM'de duyuruları beklemeden 20–30 ms'de çıkar (stats.json o oturum için yazılmaz; eski
    /// `session-close` + 8 sn + SIGTERM yolu da aynıydı). Bu yüzden `announceWait`'ten sonra ikinci SIGTERM, en son SIGKILL.
    public func stop() async {
        guard let process else { return }
        self.process = nil
        client = nil
        sandbox = nil
        process.onExit { _ in }
        await process.terminate(gracePeriod: Self.stopGracePeriod, repeatAfter: Self.announceWait)
    }
}

extension Array {
    public subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
