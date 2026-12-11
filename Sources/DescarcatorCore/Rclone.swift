// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Uzak depodaki bir öğe (rclone `operations/list`).
public struct RemoteEntry: Identifiable, Hashable, Sendable {
    /// Uzak kökten göreli tam yol ("Belgeler/rapor.pdf").
    public let path: String
    public let name: String
    public let size: Int64?
    public let modified: Date?
    public let isDirectory: Bool
    public let mimeType: String?

    public var id: String { path }

    public init(path: String, name: String, size: Int64?, modified: Date?, isDirectory: Bool, mimeType: String? = nil) {
        self.path = path
        self.name = name
        self.size = size
        self.modified = modified
        self.isDirectory = isDirectory
        self.mimeType = mimeType
    }
}

/// Bir rclone bağlantısı (yapılandırmadaki "[ad]" bölümü).
public struct RemoteConnection: Identifiable, Hashable, Sendable {
    public let name: String
    /// Arka uç türü ("sftp", "s3", "drive"…).
    public let type: String
    /// Bölümde kendi OAuth istemci kimliği (`client_id`) ya da bir Google hizmet hesabı var.
    public let hasOwnClient: Bool
    /// Bölümdeki OAuth istemci kimliği (gizli değildir; boşsa nil).
    public let clientID: String?

    public var id: String { name }

    public init(name: String, type: String, hasOwnClient: Bool = false, clientID: String? = nil) {
        self.name = name
        self.type = type
        self.hasOwnClient = hasOwnClient || clientID?.isEmpty == false
        self.clientID = clientID?.isEmpty == false ? clientID : nil
    }

    /// rclone'un "fs" adı: "ad:".
    public var fs: String { "\(name):" }

    /// Tarayıcıda oturum açılan bir hizmetin bağlantısı (Google Drive, OneDrive, Dropbox, Box, pCloud, GCS).
    public var oauthService: OAuthService? { OAuthService.forBackend(type) }

    /// Tarayıcıda oturum açılan bağlantı rclone'un paylaşılan OAuth istemcisini kullanıyor (kendi istemci kimliği ya da
    /// hizmet hesabı yok). Paylaşılan kayıtlar sınırlanabilir ya da kapatılabilir.
    public var usesRcloneSharedClient: Bool { oauthService != nil && !hasOwnClient }

    /// Google Drive bağlantısı rclone'un paylaşılan istemci kimliğini kullanıyor: kullanımdan kaldırılıyor ve çalışmayı
    /// bırakacak.
    public var usesSharedGoogleClient: Bool { type == "drive" && !hasOwnClient }

    /// Bağlantı Descarcator'ın kendi OAuth kaydıyla kurulmuş.
    public func usesDescarcatorClient(_ registrations: OAuthRegistrations) -> Bool {
        guard let clientID, let own = registrations.client(forBackend: type) else { return false }
        return own.id == clientID
    }
}

/// Uzak yollar ("klasör/alt/dosya"). Bileşenler "/" ile ayrılır; ".." ve boş bileşenler atılır.
public enum RemotePath {
    public static func components(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    public static func normalized(_ path: String) -> String { components(path).joined(separator: "/") }

    public static func join(_ base: String, _ name: String) -> String {
        normalized((components(base) + components(name)).joined(separator: "/"))
    }

    public static func parent(_ path: String) -> String { components(path).dropLast().joined(separator: "/") }

    public static func lastComponent(_ path: String) -> String { components(path).last ?? "" }
}

/// rclone'un etkileşimsiz yapılandırma akışında bir adım (`config/create` / `config/update` yanıtı, rclone `ConfigOut`).
public struct RcloneConfigStep: Equatable, Sendable {
    public struct Choice: Equatable, Hashable, Sendable {
        public let value: String
        public let help: String

        public init(value: String, help: String) {
            self.value = value
            self.help = help
        }
    }

    /// Yanıtla birlikte geri gönderilen durum.
    public let state: String
    /// Sorulan seçeneğin adı ("config_is_local", "config_change_team_drive"…); nil ise akış bitti.
    public let option: String?
    /// rclone'un soru metni (İngilizce).
    public let help: String
    /// "bool", "string"…
    public let type: String
    public let defaultValue: String
    public let choices: [Choice]
    /// Yalnızca seçeneklerden biri seçilebilir.
    public let isExclusive: Bool
    /// Boş yanıt kabul edilmez.
    public let isRequired: Bool
    public let isPassword: Bool
    /// Sorudan önce gösterilecek rclone hatası (ya da akış hatayla bittiyse açıklaması).
    public let error: String?

    /// Akış bitti: ne soru ne de gidilecek durum var.
    public var isFinished: Bool { option == nil && state.isEmpty }

    /// Soru yok ama durum var: rclone hatayı gösterip o duruma geçer (rclone `ConfigError`, ör. OneDrive drive'ları
    /// listelenemeyince "driveid"). rclone'un kendi `config` komutu gibi bu durumdan boş yanıtla sürdürülmeli; bitmiş
    /// sayılırsa bağlantı drive seçilmeden kalır ("unable to get drive_id and drive_type").
    public var isJump: Bool { option == nil && !state.isEmpty }

    /// Google'ın paylaşılan istemci kimliği sorusu ya da kendi istemci kimliğinin ve gizli anahtarının soruları.
    public var isClientIDStep: Bool { ["config_shared_client_id", "client_id", "client_secret"].contains(option ?? "") }

    /// Aynı adım, önceki bir adımdan kalan hatayla (hata yoksa kendi hatası korunur).
    public func showing(_ earlier: String?) -> RcloneConfigStep {
        guard let earlier, !earlier.isEmpty else { return self }
        return RcloneConfigStep(state: state, option: option, help: help, type: type, defaultValue: defaultValue, choices: choices,
                                isExclusive: isExclusive, isRequired: isRequired, isPassword: isPassword,
                                error: [earlier, error].compactMap { $0 }.joined(separator: "\n"))
    }

    public init(state: String, option: String?, help: String = "", type: String = "string", defaultValue: String = "",
                choices: [Choice] = [], isExclusive: Bool = false, isRequired: Bool = false, isPassword: Bool = false,
                error: String? = nil) {
        self.state = state
        self.option = option
        self.help = help
        self.type = type
        self.defaultValue = defaultValue
        self.choices = choices
        self.isExclusive = isExclusive
        self.isRequired = isRequired
        self.isPassword = isPassword
        self.error = error
    }

    init(_ json: JSONValue) throws {
        guard json.object != nil else { throw RPCError.invalidResponse }
        let error = json["Error"]?.string
        let option = json["Option"]
        let name = option?["Name"]?.string
        self.init(
            state: json["State"]?.string ?? "",
            option: name?.isEmpty == false ? name : nil,
            help: option?["Help"]?.string ?? "",
            type: option?["Type"]?.string ?? "string",
            defaultValue: option?["DefaultStr"]?.string ?? option?["Default"]?.string ?? "",
            choices: (option?["Examples"]?.array ?? []).compactMap { example in
                guard let value = example["Value"]?.string else { return nil }
                return Choice(value: value, help: example["Help"]?.string ?? value)
            },
            isExclusive: option?["Exclusive"]?.bool ?? false,
            isRequired: option?["Required"]?.bool ?? false,
            isPassword: option?["IsPassword"]?.bool ?? false,
            error: error?.isEmpty == false ? error : nil
        )
    }
}

/// OneDrive'ın "Select drive you want to use" sorusu (`config_driveid`): rclone her drive'ı kimliğiyle ve "Ad (tür)"
/// açıklamasıyla sunar. Bazı hesaplar adsız drive'lar da döndürür; rclone bunları yalnızca kimlikleriyle gösterir. Bu
/// drive'lar "Diğer drive'lar" altına alınır ve hesabın varsayılan drive'ı (ör. "OneDrive (personal)") önceden seçilir.
public struct DriveChoices: Equatable, Sendable {
    /// Adı olan drive'lar (rclone'un sırasıyla).
    public let named: [RcloneConfigStep.Choice]
    /// Yalnızca kimliğiyle bilinen drive'lar.
    public let unnamed: [RcloneConfigStep.Choice]
    /// Önceden seçilecek drive: rclone'un varsayılanı, yoksa kişisel ya da iş OneDrive'ı, yoksa ilk adlı drive.
    public let preferred: String?

    public static let questionOption = "config_driveid"

    public init(_ step: RcloneConfigStep) {
        var named: [RcloneConfigStep.Choice] = []
        var unnamed: [RcloneConfigStep.Choice] = []
        for choice in step.choices {
            if Self.name(of: choice) == nil { unnamed.append(choice) } else { named.append(choice) }
        }
        self.named = named
        self.unnamed = unnamed
        if named.contains(where: { $0.value == step.defaultValue }) {
            preferred = step.defaultValue
        } else {
            preferred = (named.first { ["personal", "business"].contains(Self.type(of: $0)?.lowercased() ?? "") } ?? named.first)?.value
        }
    }

    /// "OneDrive (personal)" → ("OneDrive", "personal"); tür yoksa nil.
    static func parts(_ choice: RcloneConfigStep.Choice) -> (name: String, type: String?) {
        let help = (choice.help.split(separator: "\n").first.map(String.init) ?? "").trimmingCharacters(in: .whitespaces)
        guard help.hasSuffix(")"), let open = help.lastIndex(of: "(") else { return (help, nil) }
        let type = String(help[help.index(after: open)..<help.index(before: help.endIndex)]).trimmingCharacters(in: .whitespaces)
        let name = String(help[..<open]).trimmingCharacters(in: .whitespaces)
        return (name, type.isEmpty ? nil : type)
    }

    /// Drive'ın gösterilecek adı; adsızsa (açıklama boş, yalnızca tür ya da bir kimlik) nil.
    public static func name(of choice: RcloneConfigStep.Choice) -> String? {
        let name = parts(choice).name
        return name.isEmpty || name.caseInsensitiveCompare(choice.value) == .orderedSame || looksLikeIdentifier(name) ? nil : name
    }

    /// Kişisel hesaplarda adsız drive'ların adı, drive kimliğinden farklı bir GUID olarak gelir
    /// ("AEEE102E-… (personal)", değer "b!…"); bunlar da kimlik sayılır.
    static func looksLikeIdentifier(_ name: String) -> Bool {
        let hex = "[0-9A-Fa-f]"
        let patterns = ["^\(hex){8}-\(hex){4}-\(hex){4}-\(hex){4}-\(hex){12}$", "^\(hex){16,}$", "^b![A-Za-z0-9_-]{8,}$"]
        return patterns.contains { name.range(of: $0, options: .regularExpression) != nil }
    }

    public static func type(of choice: RcloneConfigStep.Choice) -> String? { parts(choice).type }
}

/// rclone uzak denetim (rc) istemcisi: `rclone rcd`, http://127.0.0.1:<kapı>/, temel kimlik doğrulama.
public struct RcloneClient: Sendable {
    public let base: URL
    let authorization: String
    let transport: any RPCTransport
    /// FTP sunucularının bağlantı kuyruğu (madde 531); nil: çağrılar sıraya girmez.
    let queue: ServerConnectionQueue?

    public init(port: UInt16, user: String, password: String, transport: any RPCTransport, queue: ServerConnectionQueue? = nil) {
        base = URL(string: "http://127.0.0.1:\(port)/")!
        authorization = BasicAuth.header(user: user, password: password)
        self.transport = transport
        self.queue = queue
    }

    /// Madde 531: FTP sunucusuna giden her çağrı sunucunun bağlantı kuyruğundan geçer (`ServerConnectionQueue`). Arka
    /// planda başlatılan işler (`_async`) burada beklemez: yerlerini başlatan tutar (`queued`, aktarımlarda `tryBegin`).
    @discardableResult
    public func call(_ path: String, _ parameters: JSONValue = [:], timeout: TimeInterval = 15) async throws -> JSONValue {
        guard let queue, let request = ServerRequest(path: path, parameters: parameters),
              let limited = await queue.limited(parameters, for: request) else {
            let result = try await send(path, parameters, timeout: timeout)
            if path == "config/dump" { await queue?.learn(dump: result) }
            return result
        }
        if parameters["_async"]?.bool == true { return try await send(path, limited, timeout: timeout) }
        // Yanıtı beklenen kısa çağrı (listeleme, bilgi) gezinme payını kullanır; ağaç işleri uzun iş sayılır.
        return try await queued(request, interactive: !request.heavy) { try await send(path, limited, timeout: timeout) }
    }

    /// İşi sunucunun bağlantı kuyruğunda sırasını bekletip çalıştırır (madde 531); FTP'ye gitmeyen iş beklemez.
    func queued<T: Sendable>(_ request: ServerRequest?, interactive: Bool = false, _ body: () async throws -> T) async throws -> T {
        guard let queue, let request else { return try await body() }
        let ticket = try await queue.enter(request, interactive: interactive)
        do {
            let result = try await body()
            await queue.leave(ticket)
            return result
        } catch {
            await queue.leave(ticket)
            throw error
        }
    }

    private func send(_ path: String, _ parameters: JSONValue, timeout: TimeInterval) async throws -> JSONValue {
        let response = try await transport.post(
            base.appendingPathComponent(path), headers: ["Authorization": authorization], body: try parameters.data(), timeout: timeout
        )
        if response.status == 401 || response.status == 403 { throw RPCError.unauthorized }
        let json = try? JSONValue.decode(response.body)
        if response.status != 200 {
            if let message = json?["error"]?.string, !message.isEmpty { throw RPCError.engine(message) }
            throw RPCError.http(response.status)
        }
        guard let json else { throw RPCError.invalidResponse }
        return json
    }

    public func version() async throws -> String { try await call("core/version")["version"]?.string ?? "" }

    // MARK: Bağlantılar

    public func remotes() async throws -> [RemoteConnection] { Self.remotes(from: try await call("config/dump")) }

    /// Bağlantılar, yapılandırmanın adını verdiği yerel yollar (kum havuzu için), bölümlerin parmak izleri ve yerel
    /// klasörlere giden bağlantıların kökleri (madde 150, `LocalFolderNameCase.roots`) tek `config/dump` çağrısıyla.
    /// - Parameter workingDirectory: rclone'un çalışma klasörü (`local` bağlantıların kökü).
    public func remotesAndPaths(home: URL, workingDirectory: URL? = nil) async throws
        -> (remotes: [RemoteConnection], paths: RcloneConfigPaths, fingerprints: [String: Int], localRoots: [String: String]) {
        let dump = try await call("config/dump")
        return (Self.remotes(from: dump), RcloneConfigPaths.from(dump: dump, home: home), Self.sectionFingerprints(from: dump),
                LocalFolderNameCase.roots(from: dump, workingDirectory: workingDirectory))
    }

    /// Her bölümün değerlerinden bir parmak izi (madde 136): bir bağlantı eklenince, silinince ya da değerleri değişince
    /// (uygulamada ya da dosyada) sunucunun ad kuralı yeniden okunur. OAuth belirteci (`token`) katılmaz: rclone onu her
    /// yenilemede yeniden yazar. Yalnızca bu süreçte karşılaştırmak içindir (`Hasher` her açılışta başka tohumla başlar);
    /// hiçbir yere yazılmaz.
    static func sectionFingerprints(from dump: JSONValue) -> [String: Int] {
        (dump.object ?? [:]).reduce(into: [:]) { result, section in
            var hasher = Hasher()
            for (key, value) in (section.value.object ?? [:]).sorted(by: { $0.key < $1.key }) where key != "token" {
                hasher.combine(key)
                hasher.combine(value.string ?? String(describing: value))
            }
            result[section.key] = hasher.finalize()
        }
    }

    static func remotes(from dump: JSONValue) -> [RemoteConnection] {
        (dump.object ?? [:]).compactMap { name, section in
            guard let type = section["type"]?.string else { return nil }
            let own = ["client_id", "service_account_file", "service_account_credentials"].contains { section[$0]?.string?.isEmpty == false }
            return RemoteConnection(name: name, type: type, hasOwnClient: own, clientID: section["client_id"]?.string)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Bağlantının yapılandırmadaki değerleri (`config/get`; parolalar rclone'un gizlediği biçimde, oturum belirteci
    /// dahil). Yalnızca bellekte tutulur, hiçbir zaman gösterilmez ya da günlüğe yazılmaz.
    public func section(_ name: String) async throws -> [String: String] {
        let result = try await call("config/get", ["name": .string(name)])
        guard let object = result.object else { throw RPCError.invalidResponse }
        return object.compactMapValues(\.string)
    }

    /// Bölümü bu değerlerle baştan yazar (`config/create` önce eski bölümü siler). Değerler yapılandırmadaki biçimdedir
    /// (`noObscure`: gizlenmiş parolalar yeniden gizlenmez). Tarayıcıda oturum açılan hizmetlerde rclone'un ilk sorusu
    /// ("Already have a token - refresh?") yanıtlanmadan bırakılır; bölüme dokunmaz.
    public func replaceRemote(name: String, values: [String: String]) async throws {
        guard let type = values["type"], !type.isEmpty else { throw RPCError.invalidResponse }
        var parameters = values
        parameters["type"] = nil
        let result = try await call("config/create", [
            "name": .string(name), "type": .string(type),
            "parameters": .object(parameters.mapValues(JSONValue.string)),
            "opt": ["noObscure": true, "nonInteractive": true],
        ], timeout: 60)
        if let error = result["Error"]?.string, !error.isEmpty { throw RPCError.engine(error) }
    }

    /// Düzenlenen bağlantıyı yazar: bölüm `edit.values` ile baştan yazılır, yeni yazılan gizli değerler `obscure` ile
    /// eklenir (rclone yalnızca parola türündeki seçenekleri gizler; ör. S3 gizli anahtarı düz kalır). Ad değiştiyse
    /// bölüm önce yeni adla yazılır ve eksiksiz yazıldığı denetlenir; eski bölüm ancak sonra silinir.
    public func saveRemote(name: String, edit: ConnectionEdit, replacing previous: String? = nil) async throws {
        do {
            try await replaceRemote(name: name, values: edit.values)
        } catch {
            // Oturumu yazarken sunucuya bağlanan arka uçlar (ör. iCloud) hata verse de bölümü yazar; eksiksizse sürer.
            guard previous != nil, try await hasAll(edit.values, in: name) else { throw error }
        }
        if !edit.secrets.isEmpty {
            let result = try await call("config/update", [
                "name": .string(name), "parameters": .object(edit.secrets.mapValues(JSONValue.string)),
                "opt": ["obscure": true, "nonInteractive": true],
            ], timeout: 60)
            if let error = result["Error"]?.string, !error.isEmpty { throw RPCError.engine(error) }
        }
        guard let previous, previous != name else { return }
        guard try await hasAll(edit.values, in: name) else {
            try? await deleteRemote(name)
            throw RPCError.engine("the connection could not be written under its new name")
        }
        try await deleteRemote(previous)
    }

    private func hasAll(_ values: [String: String], in name: String) async throws -> Bool {
        let written = try await section(name)
        return values.allSatisfy { written[$0.key] == $0.value }
    }

    /// Anahtarları bölümden siler (`config/unset`). - Returns: Gerçekten silinen anahtarlar.
    @discardableResult
    public func unset(_ name: String, keys: [String]) async throws -> [String] {
        let result = try await call("config/unset", ["name": .string(name), "keys": .array(keys.map(JSONValue.string))])
        return (result["removed"]?.array ?? []).compactMap(\.string)
    }

    /// Bağlantının rclone önbelleğindeki arka uçlarını bırakır: boştaki FTP, SFTP ve SMB bağlantıları hemen kapanır, sonraki
    /// istek yeniden bağlanır. rclone'da tek bir bağlantı için ayrı bir çağrı yoktur: `fscache/clear` tüm önbelleği boşaltır
    /// ve başka bağlantılarda süren işleri bozabilir (denendi: başka bir FTP bağlantısındaki kopya "object not found" ile
    /// bitti). Bölüme dokunan her yapılandırma çağrısı ise yalnızca o bağlantının girişlerini siler; bölümde olmayan bir
    /// anahtarı silmek (`config/unset`) değerleri değiştirmeden bunu yapar (rclone dosyayı aynı içerikle yeniden yazar).
    public func dropCachedBackend(_ name: String) async throws {
        try await unset(name, keys: [Self.disconnectKey])
    }

    /// Hiçbir bağlantıda bulunmayan, yalnızca önbelleği bırakmak için silinen anahtar.
    static let disconnectKey = "descarcator_disconnect"

    /// Düz metni rclone'un yapılandırma biçiminde gizler (`core/obscure`).
    public func obscure(_ clear: String) async throws -> String {
        guard let obscured = try await call("core/obscure", ["clear": .string(clear)])["obscured"]?.string else {
            throw RPCError.invalidResponse
        }
        return obscured
    }

    /// Bağlantı oluşturur; parola türündeki değerleri rclone gizler (`obscure`). Sorular sorulmaz (etkileşimsiz).
    public func createRemote(name: String, type: String, parameters: [String: String]) async throws {
        let result = try await call("config/create", [
            "name": .string(name), "type": .string(type),
            "parameters": .object(parameters.mapValues(JSONValue.string)),
            "opt": ["obscure": true, "nonInteractive": true],
        ], timeout: 60)
        if let error = result["Error"]?.string, !error.isEmpty { throw RPCError.engine(error) }
    }

    public func deleteRemote(_ name: String) async throws { try await call("config/delete", ["name": .string(name)]) }

    /// S3 sağlayıcıları için rclone'un önerdiği uç noktalar ve bölgeler (`config/providers`, yaklaşık 1 MB).
    public func s3ProviderHints() async throws -> [String: S3ProviderHints] {
        try await connectionHints().s3
    }

    /// S3 sağlayıcılarının ve Google Cloud Storage'ın önerileri tek bir `config/providers` çağrısıyla.
    public func connectionHints() async throws -> (s3: [String: S3ProviderHints], gcs: [String: [RcloneConfigStep.Choice]]) {
        let result = try await call("config/providers", timeout: 60)
        return (S3ProviderHints.parse(result), S3ProviderHints.parseGCS(result))
    }

    // MARK: Adım adım yapılandırma (tarayıcıyla oturum açılan hizmetler)

    /// Yeni bağlantıyı rclone'un etkileşimsiz yapılandırma akışıyla başlatır (`config/create`, `nonInteractive`).
    /// Bölüm hemen yazılır; dönen adım bir soru ya da bitti bilgisidir. Aynı adlı bağlantının üzerine yazılır: çağıran
    /// adın boş olduğunu önce denetler.
    public func beginRemoteSetup(name: String, type: String, parameters: [String: String]) async throws -> RcloneConfigStep {
        let result = try await call("config/create", [
            "name": .string(name), "type": .string(type),
            "parameters": .object(parameters.mapValues(JSONValue.string)),
            "opt": ["obscure": true, "nonInteractive": true],
        ], timeout: 120)
        return try RcloneConfigStep(result)
    }

    /// Var olan bağlantının yapılandırma akışını baştan başlatır (`config/update`, `nonInteractive`, `continue` yok):
    /// tarayıcıda oturum açılan hizmetlerde ilk soru "Already have a token - refresh?" (`config_refresh_token`) olur.
    /// `parameters` (ör. Descarcator'ın `client_id`/`client_secret` değerleri) hemen yazılır; çağıran vazgeçilince
    /// bölümü eski değerleriyle geri yazar (`replaceRemote`).
    public func beginReauthorization(name: String, parameters: [String: String]) async throws -> RcloneConfigStep {
        let result = try await call("config/update", [
            "name": .string(name),
            "parameters": .object(parameters.mapValues(JSONValue.string)),
            "opt": ["obscure": true, "nonInteractive": true],
        ], timeout: 120)
        return try RcloneConfigStep(result)
    }

    /// Soruyu yanıtlayıp akışı sürdürür (`config/update`, `continue`). Tarayıcıyla oturum açma adımında yanıt, oturum
    /// açılınca ya da `stopOAuth` çağrılınca döner.
    /// - Parameter parameters: Bu çağrıya özgü değerler; "config_" ile başlayanlar kaydedilmez
    ///   (ör. `config_auth_no_browser`: tarayıcıyı rclone değil uygulama açar).
    public func continueRemoteSetup(name: String, state: String, result answer: String, parameters: [String: String] = [:],
                                    timeout: TimeInterval = 120) async throws -> RcloneConfigStep {
        let result = try await call("config/update", [
            "name": .string(name),
            "parameters": .object(parameters.mapValues(JSONValue.string)),
            "opt": ["obscure": true, "nonInteractive": true, "continue": true, "state": .string(state), "result": .string(answer)],
        ], timeout: timeout)
        return try RcloneConfigStep(result)
    }

    /// Süren tarayıcı oturumunun yerel adresi (`config/oauthstatus`: http://127.0.0.1:53682/auth?state=…). Yalnızca
    /// 127.0.0.1 üzerindeki http adresleri kabul edilir; oturum açma sürmüyorsa nil.
    public func oauthURL() async throws -> URL? {
        let result = try await call("config/oauthstatus")
        guard result["status"]?.string == "running", let text = result["authUrl"]?.string, let url = URL(string: text),
              url.scheme == "http", url.host == "127.0.0.1" else { return nil }
        return url
    }

    /// Süren tarayıcı oturumunu durdurur (`config/oauthstop`); bekleyen `continueRemoteSetup` hatayla döner ve rclone'un
    /// 53682 kapısı serbest kalır. Süren oturum yoksa rclone hata döndürür.
    public func stopOAuth() async throws { try await call("config/oauthstop") }

    // MARK: Dosyalar

    public func list(_ remote: RemoteConnection, path: String) async throws -> [RemoteEntry] {
        let result = try await call("operations/list", ["fs": .string(remote.fs), "remote": .string(RemotePath.normalized(path))], timeout: 120)
        return (result["list"]?.array ?? []).compactMap(Self.entry)
    }

    static func entry(_ item: JSONValue) -> RemoteEntry? {
        guard let path = item["Path"]?.string, let name = item["Name"]?.string, !name.isEmpty else { return nil }
        let isDirectory = item["IsDir"]?.bool ?? false
        let size = item["Size"]?.int64
        return RemoteEntry(
            path: RemotePath.normalized(path), name: name,
            size: isDirectory ? nil : size.flatMap { $0 >= 0 ? $0 : nil },
            modified: item["ModTime"]?.string.flatMap(parseDate),
            isDirectory: isDirectory, mimeType: item["MimeType"]?.string
        )
    }

    /// Biçimleyiciler bir kez kurulur (iş parçacığı güvenlidirler): her öğe için ikisini yeniden kurmak 200 000 öğelik bir
    /// listelemeye saniyeler eklerdi.
    private nonisolated(unsafe) static let fractionalDates: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private nonisolated(unsafe) static let plainDates = ISO8601DateFormatter()

    static func parseDate(_ text: String) -> Date? {
        let fractional = fractionalDates
        if let date = fractional.date(from: text) { return date }
        // rclone nanosaniye yazar ("…09.030380049+03:00"); ISO 8601 ayrıştırıcısı en çok milisaniye bekler.
        if let dot = text.firstIndex(of: "."),
           let zone = text[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
            let trimmed = String(text[..<dot]) + "." + text[text.index(after: dot)..<zone].prefix(3) + String(text[zone...])
            if let date = fractional.date(from: trimmed) { return date }
        }
        return plainDates.date(from: text)
    }

    public func makeDirectory(_ remote: RemoteConnection, path: String) async throws {
        try await call("operations/mkdir", ["fs": .string(remote.fs), "remote": .string(RemotePath.normalized(path))], timeout: 60)
    }

    /// Uzak dosyayı siler (çoğu arka uçta kalıcıdır; arayüz önce onay ister).
    public func deleteFile(_ remote: RemoteConnection, path: String) async throws {
        try await call("operations/deletefile", ["fs": .string(remote.fs), "remote": .string(RemotePath.normalized(path))], timeout: 120)
    }

    /// Uzak klasörü içindekilerle birlikte siler (kalıcı; arayüz önce onay ister). Kök hiçbir zaman silinmez.
    /// Madde 534: iş olarak yürür (`runJob`): büyük klasör HTTP zaman aşımına takılmaz (eskiden tek istekti, 300 sn sınırıyla)
    /// ve görev iptal edilince durur.
    /// - Parameter deleted: Silinen dosyaların sayısı (işin `core/stats` grubundan; sürerken yaklaşık saniyede bir ve bitince).
    ///   Klasörü tek çağrıyla silen arka uçlar (ör. yerel disk) dosyaları saymaz: 0 kalır.
    public func purge(_ remote: RemoteConnection, path: String, deleted: (@Sendable (Int) async -> Void)? = nil) async throws {
        let normalized = RemotePath.normalized(path)
        guard !normalized.isEmpty else { throw RPCError.engine("refusing to purge the root") }
        var watch: (@Sendable (Int) async -> Void)?
        if let deleted {
            watch = { id in
                if let stats = try? await self.stats(job: id) { await deleted(stats.deletes) }
            }
        }
        try await runJob("operations/purge", ["fs": .string(remote.fs), "remote": .string(normalized)], watch: watch)
    }

    // MARK: Aktarımlar

    /// Tek dosya kopyalar (arka planda). - Parameter config: Yalnızca bu çağrıya uygulanan rclone ayarları (`_config`,
    /// ör. `BackupDir`, `IgnoreTimes`). - Returns: İş kimliği.
    public func copyFile(srcFs: String, srcRemote: String, dstFs: String, dstRemote: String,
                         config: [String: JSONValue] = [:]) async throws -> Int {
        var parameters: [String: JSONValue] = [
            "srcFs": .string(srcFs), "srcRemote": .string(srcRemote), "dstFs": .string(dstFs), "dstRemote": .string(dstRemote),
            "_async": true,
        ]
        if !config.isEmpty { parameters["_config"] = .object(config) }
        let result = try await call("operations/copyfile", .object(parameters))
        guard let id = result["jobid"]?.int else { throw RPCError.invalidResponse }
        return id
    }

    /// Klasörü kopyalar (hedefte fazla dosyaları silmez). - Parameter filter: Atlanacak adlar (`_filter`, madde 40).
    /// - Returns: İş kimliği.
    public func copyDirectory(srcFs: String, dstFs: String, config: [String: JSONValue] = [:], filter: JSONValue? = nil) async throws -> Int {
        var parameters: [String: JSONValue] = ["srcFs": .string(srcFs), "dstFs": .string(dstFs), "createEmptySrcDirs": true, "_async": true]
        if !config.isEmpty { parameters["_config"] = .object(config) }
        if let filter { parameters["_filter"] = filter }
        let result = try await call("sync/copy", .object(parameters))
        guard let id = result["jobid"]?.int else { throw RPCError.invalidResponse }
        return id
    }

    public struct JobStatus: Equatable, Sendable {
        public let finished: Bool
        public let success: Bool
        public let error: String?
        /// İşin sonucu (`output`; ör. `operations/list`'in listesi, `sync/bisync`'in günlük metni). Yoksa nil.
        public let output: JSONValue?

        public init(finished: Bool, success: Bool, error: String?, output: JSONValue? = nil) {
            self.finished = finished
            self.success = success
            self.error = error
            self.output = output
        }
    }

    /// - Parameter timeout: Çıkıştaki son okuma (madde 153) daha kısa bekler.
    public func jobStatus(_ id: Int, timeout: TimeInterval = 15) async throws -> JobStatus {
        let result = try await call("job/status", ["jobid": .number(Double(id))], timeout: timeout)
        let error = result["error"]?.string
        let output = result["output"].flatMap { $0 == .null ? nil : $0 }
        return JobStatus(finished: result["finished"]?.bool ?? false, success: result["success"]?.bool ?? false,
                         error: error?.isEmpty == false ? error : nil, output: output)
    }

    public struct Stats: Equatable, Sendable {
        public let bytes: Int64
        public let totalBytes: Int64?
        public let speed: Int64
        public let eta: Int?
        /// Biten aktarımlar (sunucuda kopyalama ve taşımalar dahil), silmeler ve ad değiştirmeler (yedeğe taşımalar dahil).
        public var transfers: Int = 0
        public var deletes: Int = 0
        public var renames: Int = 0
    }

    public func stats(job id: Int, timeout: TimeInterval = 15) async throws -> Stats {
        let result = try await call("core/stats", ["group": .string("job/\(id)")], timeout: timeout)
        let total = result["totalBytes"]?.int64
        return Stats(
            bytes: result["bytes"]?.int64 ?? 0,
            totalBytes: total.flatMap { $0 > 0 ? $0 : nil },
            // Sınıra çekilen sayı: rclone'un Double hızı Int64'e sığmazsa `Int64(_:)` çökertirdi (madde 135).
            speed: max(0, result["speed"]?.int64 ?? 0),
            eta: result["eta"]?.int,
            transfers: result["transfers"]?.int ?? 0,
            deletes: result["deletes"]?.int ?? 0,
            renames: result["renames"]?.int ?? 0
        )
    }

    public func stopJob(_ id: Int) async throws { try await call("job/stop", ["jobid": .number(Double(id))]) }

    /// Bant genişliği sınırı. rclone biçimi "YÜKLEME:İNDİRME"dir ve soneksiz sayıları KiB sayar; bu yüzden değerler "B"
    /// sonekiyle bayt/sn olarak gönderilir ("off", "off:500000B", "1000B:off").
    public func setBandwidth(download: Int64, upload: Int64) async throws {
        try await call("core/bwlimit", ["rate": .string(Self.bandwidthRate(download: download, upload: upload))])
    }

    public func setBandwidth(_ limits: SpeedLimits) async throws {
        try await setBandwidth(download: limits.download, upload: limits.upload)
    }

    /// rclone'un şu an uyguladığı sınır (`core/bwlimit` değersiz çağrı; bayt/sn, sınırsız -1). rclone'da indirme "Rx",
    /// yükleme "Tx"tir.
    public func bandwidth() async throws -> (download: Int64, upload: Int64) {
        let result = try await call("core/bwlimit")
        return (result["bytesPerSecondRx"]?.int64 ?? -1, result["bytesPerSecondTx"]?.int64 ?? -1)
    }

    static func bandwidthRate(download: Int64, upload: Int64) -> String {
        func rate(_ value: Int64) -> String { value > 0 ? "\(value)B" : "off" }
        return download <= 0 && upload <= 0 ? "off" : "\(rate(upload)):\(rate(download))"
    }

    public func quit() async throws { try await call("core/quit") }
}

/// Uygulamanın yönettiği rclone aktarımının tanımı (kayıtta saklanır; sürdürmede yeniden başlatılır).
public struct RcloneSpec: Codable, Equatable, Sendable {
    public var srcFs: String
    public var srcRemote: String?
    public var dstFs: String
    public var dstRemote: String?
    public var isDirectory: Bool
    /// Çalışan rclone işi (motor yeniden başlayınca geçersizdir).
    public var jobID: Int?
    /// Aynı adlı öğenin üzerine yazılırken (kullanıcı onayladı) eski sürümün saklanacağı yer.
    public var backup: RemoteBackup?
    /// Bilerek üzerine yazılır: aynı boyutlu hedef de aktarılır (rclone `IgnoreTimes`; FTP'de aynı boyutlu dosya yoksa
    /// "aynı" sayılıp atlanırdı).
    public var replaces: Bool?
    /// Sürdürme: hedefte olan dosyalara dokunulmaz, yalnızca eksikler aktarılır (rclone `IgnoreExisting`).
    public var onlyMissing: Bool?
    /// Klasör eşitlemesinin bir çalışması (madde 31): `sync/copy` ya da `sync/bisync`, yedek klasörleriyle.
    public var sync: SyncRun?
    /// Yerel taraftaki iCloud'da bekleyen (dataless) dosyalar soruldu ve yanıtlandı (madde 449): bir daha sorulmaz.
    public var datalessAnswered: Bool?
    /// Son başlatmada dışarıda bırakılan iCloud'da bekleyen öğeler (yerel klasöre göre yollar; madde 449).
    public var leftOutDataless: [String]?
    /// Madde 103: klasör yüklemesinde yerel sembolik bağlar (ilk başlatmada ayardan yazılır; sürdürmede aynı kalır).
    public var symlinks: SymlinkMode?
    /// Madde 103: atlanan sembolik bağların sayısı (yalnızca "Atla" ile yüklenen klasörlerde, sıfırdan büyükse).
    public var skippedLinks: Int?
    /// Madde 390: FAT ya da exFAT'e inen sunucu klasörünün içindeki adlar Windows'a uygun benzerleriyle yazılır
    /// (`PortableEncoding`). İlk başlatmada karar verilir; sürdürmede aynı kalır (yoksa yarım klasörde iki ad yan yana olurdu).
    /// Klasör yüklemesinde yerel kaynak aynı kodlamayla okunur (diskteki `a：b.txt` sunucuya `a:b.txt` gider; madde 410'un
    /// gönderilenler listesi de bu adları tutar, `UploadTree`). Uygulama bugün yüklemelerde açmaz.
    public var portableNames: Bool?
    /// Madde 410: düz tek dosya yüklemesi sürerken rclone öldü (yarım dosyası sunucuda kalır). Yükleme sonra bitince hedef
    /// klasör bir kez listelenir ve bayrak kalkar.
    public var killed: Bool?
    /// Madde 410: o listede bulunan, yüklemenin kendi yarım dosyaları (hedef klasördeki adlar). Silinmez; yalnızca
    /// kullanıcı onaylarsa kaldırılır.
    public var serverPartials: [String]?

    public init(srcFs: String, srcRemote: String?, dstFs: String, dstRemote: String?, isDirectory: Bool, jobID: Int? = nil,
                backup: RemoteBackup? = nil, replaces: Bool? = nil, onlyMissing: Bool? = nil, sync: SyncRun? = nil) {
        self.srcFs = srcFs
        self.srcRemote = srcRemote
        self.dstFs = dstFs
        self.dstRemote = dstRemote
        self.isDirectory = isDirectory
        self.jobID = jobID
        self.backup = backup
        self.replaces = replaces
        self.onlyMissing = onlyMissing
        self.sync = sync
    }

    /// Uzak bir öğeyi yerel bir klasöre indirme. Hedefte aynı adlı öğe varsa yeni bir ad seçilir (üzerine yazılmaz).
    /// - Parameter excluding: Aynı eklemede başka öğelere ayrılmış adlar (henüz diskte değiller).
    /// - Parameter name: İstenen yerel ad (Farklı İndir); verilmezse uzak ad.
    public static func download(_ entry: RemoteEntry, from remote: RemoteConnection, to directory: URL,
                                excluding: Set<String> = [], name: String? = nil) -> (spec: RcloneSpec, target: URL) {
        let target = UniqueName.available(for: name ?? entry.name, in: directory, excluding: excluding)
        return (into(target, entry: entry, from: remote), target)
    }

    /// Uzak öğeyi tam bu yerel yola indirme (çağıran yolun boş olduğunu ya da sürdürüldüğünü bilir).
    public static func into(_ target: URL, entry: RemoteEntry, from remote: RemoteConnection) -> RcloneSpec {
        if entry.isDirectory {
            return RcloneSpec(srcFs: remote.fs + entry.path, srcRemote: nil, dstFs: target.path, dstRemote: nil, isDirectory: true)
        }
        return RcloneSpec(srcFs: remote.fs, srcRemote: entry.path, dstFs: target.deletingLastPathComponent().path,
                          dstRemote: target.lastPathComponent, isDirectory: false)
    }

    /// Yerel bir öğeyi uzak klasöre yükleme. Dosyalarda hedef "fs" klasörün kendisidir (`ad:klasör` + dosya adı): rclone
    /// önceki sürümü yedek klasörüne bu köke göre yoluyla taşır.
    /// - Parameter name: Uzaktaki ad (aynı adlı öğe varken "ikisini de tut"); verilmezse yerel ad.
    public static func upload(_ item: URL, isDirectory: Bool, to remote: RemoteConnection, folder: String,
                              name: String? = nil) -> RcloneSpec {
        let name = name ?? item.lastPathComponent
        if isDirectory {
            return RcloneSpec(srcFs: item.path, srcRemote: nil, dstFs: remote.fs + RemotePath.join(folder, name), dstRemote: nil,
                              isDirectory: true)
        }
        return RcloneSpec(srcFs: item.deletingLastPathComponent().path, srcRemote: item.lastPathComponent,
                          dstFs: remote.fs + RemotePath.normalized(folder), dstRemote: name, isDirectory: false)
    }

    /// Bu aktarımın hız sınırı (madde 112; KB/sn, 1000 bayt): iş başlarken `TransferRecord.speedLimitKB`'den yazılır.
    public var speedLimitKB: Int?

    /// Bu işe özgü rclone ayarları (`_config`).
    /// Hız sınırı (madde 112): rclone'un genel `BwLimit`'i bütün süreçteki tek kovadır, `_config` ile işe özgü verilemez
    /// (ölçüldü: yok sayılır); `BwLimitFile` ise her dosyanın kendi kovasıdır ve `_config` ile o işe uygulanır (127.0.0.1,
    /// 2 MiB, 512 KiB/sn: 4,1 sn; sınırsız 0,1 sn). Klasör işlerinde dosyalar birer birer kopyalanır (`Transfers` 1): işin
    /// toplamı da sınırı aşmaz.
    public var config: [String: JSONValue] {
        var config: [String: JSONValue] = [:]
        if let kilobytes = speedLimitKB, kilobytes > 0 {
            config["BwLimitFile"] = .string("\(kilobytes.multipliedReportingOverflow(by: 1000).partialValue)B")
            if isDirectory { config["Transfers"] = 1 }
        }
        if replaces == true { config["IgnoreTimes"] = true }
        if onlyMissing == true { config["IgnoreExisting"] = true }
        backup?.config.forEach { config[$0.key] = $0.value }
        return config
    }

    /// İşi rclone'da başlatır. - Parameter exclusions: Klasör aktarımlarında atlanan adlar (`TransferExclusions`, madde 40;
    /// tek dosya aktarımları kullanıcının açıkça seçtiği dosyadır, süzülmez).
    /// - Parameter protectedRules: Klasörün içindeki, kum havuzunun okumadığı yerlerin köke bağlı dışlama kuralları (madde
    ///   90–91, `SourceCheck.excludeRules`). - Returns: İş kimliği.
    public func start(with client: RcloneClient, exclusions: [String] = [], protectedRules: [String] = []) async throws -> Int {
        if let sync { return try await sync.start(with: client, exclusions: exclusions, protectedRules: protectedRules) }
        if isDirectory {
            let links = symlinks ?? .skip
            let portable = portableNames == true
            let source = portable && srcFs.hasPrefix("/") ? PortableEncoding.localFs(srcFs, links: links) : links.localFs(srcFs)
            let target = portable && dstFs.hasPrefix("/") ? PortableEncoding.localFs(dstFs) : dstFs
            return try await client.copyDirectory(srcFs: source, dstFs: target, config: config,
                                                  filter: TransferExclusions.filter(exclusions, extraRules: protectedRules))
        }
        return try await client.copyFile(srcFs: srcFs, srcRemote: srcRemote ?? "", dstFs: dstFs, dstRemote: dstRemote ?? "",
                                         config: config)
    }
}

/// Finder'daki gibi boş ad: "rapor.pdf" varsa "rapor 2.pdf", "rapor 3.pdf"…
public enum UniqueName {
    /// - Parameter excluding: Aynı eklemede başka öğelere ayrılmış (henüz diskte olmayan) adlar; büyük küçük harf ayrımı
    ///   yapılmaz (madde 86): macOS diskleri "Rapor.pdf" ile "rapor.pdf"i aynı dosya sayar, ikinci indirme birincinin
    ///   üzerine yazardı.
    public static func available(for name: String, in directory: URL, excluding: Set<String> = [],
                                 fileManager: FileManager = .default) -> URL {
        let safe = sanitized(name)
        let reserved = Set(excluding.map(caseFolded))
        func taken(_ url: URL) -> Bool { reserved.contains(caseFolded(url.lastPathComponent)) || exists(url, fileManager) }
        let first = directory.appendingPathComponent(safe)
        if !taken(first) { return first }
        let ext = (safe as NSString).pathExtension
        let stem = ext.isEmpty || safe.hasPrefix(".") && !safe.dropFirst().contains(".") ? safe : (safe as NSString).deletingPathExtension
        let suffix = stem == safe ? "" : "." + ext
        for number in 2...10_000 {
            let candidate = directory.appendingPathComponent("\(stem) \(number)\(suffix)")
            if !taken(candidate) { return candidate }
        }
        return directory.appendingPathComponent("\(stem) \(UUID().uuidString)\(suffix)")
    }

    /// Uzak ya da torrent adlarından gelen tek bileşenlik yerel ad: "/" ve ":" kullanılmaz, ".." ve boş ad olmaz.
    public static func sanitized(_ name: String) -> String {
        var cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." { cleaned = "download" }
        return String(cleaned.prefix(255))
    }

    private static func exists(_ url: URL, _ fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) { return true }
        // Kırık sembolik bağlantılar fileExists'te görünmez ama adı kullanır.
        return (try? fileManager.destinationOfSymbolicLink(atPath: url.path)) != nil
    }
}

/// rclone yapılandırma dosyasının yeri: Ayarlar'da seçilen, yoksa rclone'un kendi varsayılanı.
public enum RcloneConfigLocation {
    public static func defaultURL(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                  environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["RCLONE_CONFIG"], !custom.isEmpty { return URL(fileURLWithPath: custom) }
        let base = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent(".config", isDirectory: true)
        let modern = base.appendingPathComponent("rclone/rclone.conf")
        let legacy = home.appendingPathComponent(".rclone.conf")
        if !FileManager.default.fileExists(atPath: modern.path), FileManager.default.fileExists(atPath: legacy.path) { return legacy }
        return modern
    }
}

/// rcd'nin ağ ayarları (madde 48, 49).
public struct RcloneNetwork: Equatable, Sendable, CustomStringConvertible {
    /// Parolasız vekil sunucu (`http_proxy`, `https_proxy`, `no_proxy`; Go bunları süreç başına bir kez okur).
    public var environment: [String: String]
    /// Parola gerektiren vekil sunucu (`HTTPProxy`): ortam değişkenine konmaz, rcd açılınca kimlik doğrulamalı rc üzerinden
    /// `options/set` ile, ilk HTTP isteğinden önce verilir (rclone ortak HTTP taşıyıcısını bir kez kurar).
    public var httpProxy: String?
    /// Zaman aşımları ve yeniden denemeler (madde 49; başlatma bayrakları).
    public var timeouts: RcloneTimeouts

    public init(environment: [String: String] = [:], httpProxy: String? = nil, timeouts: RcloneTimeouts = .standard) {
        self.environment = environment
        self.httpProxy = httpProxy
        self.timeouts = timeouts
    }

    public init(proxy: EngineProxy?, timeouts: RcloneTimeouts = .standard) {
        self.init(environment: proxy?.environment ?? [:], httpProxy: proxy?.rcloneHTTPProxy, timeouts: timeouts)
    }

    public var description: String {
        "RcloneNetwork(environment: \(environment), httpProxy: \(httpProxy == nil ? "-" : "<gizli>"), timeouts: \(timeouts))"
    }
}

/// `rclone rcd` sürecini başlatır, yönetir ve kapatır.
public actor RcloneService {
    public nonisolated let stateDirectory: URL
    /// FTP sunucularının bağlantı kuyruğu (madde 531): bu rcd'nin bütün çağrıları ve aktarımları paylaşır.
    public nonisolated let queue = ServerConnectionQueue()
    private let transport: CallCounter
    private var process: EngineProcess?
    public private(set) var client: RcloneClient?
    /// Çalışan motorun kum havuzu (nil: kum havuzu yok).
    public private(set) var sandbox: EngineSandbox?

    public init(stateDirectory: URL, transport: any RPCTransport = LoopbackTransport()) {
        self.stateDirectory = stateDirectory
        self.transport = CallCounter(transport)
    }

    public var isRunning: Bool { process?.isRunning == true }
    /// Çalışan motorun bilinen gizli değerleri (bu açılışın RPC parolası, vekil sunucu parolaları): uygulama günlüğü de
    /// bunları siler (`AppLog.addSecrets`).
    public var logSecrets: [String] { process?.scrubber.secrets ?? [] }
    public var pid: Int32? { process?.pid }

    /// Yanıtı beklenen rc çağrıları (tarayıcı listesi, tarayıcıyla oturum açma, iş durumu…). Kum havuzu yeni bir klasör
    /// için yeniden başlatılırken hiçbiri kesilmesin diye sayılır.
    public nonisolated var callsInFlight: Int { transport.count }

    /// - Parameters:
    ///   - passwordCommand: Şifreli yapılandırmanın parolasını yazan komut (`--password-command`, ör.
    ///     `RcloneKeychain.passwordCommandValue`); parolanın kendisi hiçbir zaman komut satırına konmaz.
    ///   - sandbox: Kum havuzu (madde 1): rclone durum klasörüne, yapılandırma dosyasına (ve rclone'un yanına yazdığı
    ///     geçici ve `.old` dosyalarına) ve verilen klasörlere yazabilir; okuma geniştir (yüklemeler kullanıcının seçtiği
    ///     öğeleri okur) ama kişisel veri klasörleri yasaktır. Parola komutu için yalnızca `/usr/bin/security` çalışabilir.
    ///     nil: kum havuzu yok.
    public func start(executable: URL, configFile: URL, passwordCommand: String? = nil, sandbox setup: SandboxSetup?,
                      network: RcloneNetwork = RcloneNetwork(), logging: EngineLogging = EngineLogging(),
                      backgroundPriority: Bool = false, onExit: @escaping @Sendable (String) -> Void) async throws -> String {
        await stop()
        try PrivateFiles.directory(stateDirectory)
        // Yapılandırma dosyası yoksa oluşturulmaz: rclone ilk bağlantı eklenince dosyayı kendisi yazar. Kum havuzunda
        // klasörünü (ör. ~/.config/rclone) oluşturamaz: klasör önceden açılır.
        if setup != nil, !FileManager.default.fileExists(atPath: configFile.deletingLastPathComponent().path) {
            try FileManager.default.createDirectory(at: configFile.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        let launch = try setup.map {
            try SandboxLaunch.prepare(name: "rclone", executable: executable, helpers: passwordCommand == nil ? [] : [RcloneKeychain.tool],
                                      writableFolders: [stateDirectory], writableFiles: [configFile],
                                      temporaryDirectory: stateDirectory.appendingPathComponent("tmp", isDirectory: true), setup: $0)
        }
        let user = "descarcator"
        let password = Secret.token()
        // rc parolası DEBUG düzeyinde ortam değişkeninden okunurken yazılır; vekil sunucu parolası `logging.secrets`'tadır.
        let scrubber = LogScrubber(secrets: [password] + logging.secrets)
        let stateDirectory = self.stateDirectory
        let transport = self.transport
        let queue = self.queue
        let started = try await EngineLaunch.start(
            makeProcess: { port in
                EngineProcess(
                    executableURL: executable,
                    arguments: Self.arguments(port: port, configFile: configFile, stateDirectory: stateDirectory,
                                              passwordCommand: passwordCommand, timeouts: network.timeouts, verboseLog: logging.verbose),
                    // Parola ortam değişkeniyle verilir: komut satırı her kullanıcıya görünür.
                    environment: EngineProcess.baseEnvironment(extra: network.environment.merging(["RCLONE_RC_USER": user, "RCLONE_RC_PASS": password]) { _, own in own }),
                    workingDirectory: stateDirectory, sandbox: launch, scrubber: scrubber, logBook: logging.book,
                    backgroundPriority: backgroundPriority
                )
            },
            makeClient: { RcloneClient(port: $0, user: user, password: password, transport: transport, queue: queue) },
            isReady: { (try? await $0.version()) != nil }
        )
        // Parola gerektiren vekil sunucu: ilk HTTP isteğinden önce (madde 48). Hata iletisi değeri içerebileceği için
        // gösterilmez.
        if let httpProxy = network.httpProxy {
            do {
                _ = try await started.client.call("options/set", ["main": ["HTTPProxy": .string(httpProxy)]])
            } catch {
                await started.process.terminate(gracePeriod: 2)
                throw EngineError.launchFailed("options/set HTTPProxy")
            }
        }
        // rcd şifreli yapılandırmayı ilk kullanımda açar: parola komutu hemen denenir. Açılamazsa (ör. kum havuzu anahtar
        // zincirini okutmadı: "password command failed: exit status 44") motor başlamış sayılmaz; yoksa bağlantı listesi
        // sessizce boş kalırdı.
        if passwordCommand != nil {
            do {
                _ = try await started.client.call("config/dump", timeout: 60)
            } catch {
                await started.process.terminate(gracePeriod: 2)
                let message: String
                if case RPCError.engine(let text) = error { message = text } else { message = String(describing: error) }
                throw launch != nil ? EngineError.sandboxFailed(message) : EngineError.launchFailed(message)
            }
        }
        // Bu başlatma beklerken başka bir başlatma bitmiş olabilir (aktör yeniden girişi): öncekini durdur, yetim kalmasın.
        await EngineProcess.replace(process, with: started.process)
        process = started.process
        client = started.client
        sandbox = launch?.sandbox
        let watched = started.process
        watched.onExit { [weak watched] _ in onExit(watched?.diagnostic() ?? "") }
        return (try? await started.client.version()) ?? ""
    }

    /// - Parameter verboseLog: Ayrıntılı günlük (madde 51): `--log-level DEBUG` standart hataya. `--log-file` ve `--dump`
    ///   hiçbir zaman verilmez (rclone ham günlük dosyası yazmaz; başlıklar ve gövdeler dökülmez).
    static func arguments(port: UInt16, configFile: URL, stateDirectory: URL, passwordCommand: String?,
                          timeouts: RcloneTimeouts = .standard, verboseLog: Bool = false) -> [String] {
        var arguments = [
            "rcd", "--rc-addr", "127.0.0.1:\(port)", "--config", configFile.path,
            "--rc-job-expire-duration", "24h", "--log-level", verboseLog ? "DEBUG" : "NOTICE",
            "--cache-dir", stateDirectory.appendingPathComponent("cache").path,
            // Yerelden yerele kopyalar klonlanmaz, gerçekten kopyalanır: ilerleme ve hız sınırı doğru olur ve
            // duraklatılıp sürdürülen bir kopya, yarım kalan klon dosyasıyla çakışmaz.
            "--local-no-clone",
            // Madde 531: biten FTP işinin bağlantıları hemen kapanır (varsayılan 1 dakika, sunucunun IP başına sınırını doldururdu).
            "--ftp-idle-timeout", "\(ServerConnectionQueue.idleTimeoutSeconds)s",
        ]
        // Zaman aşımları ve yeniden denemeler (madde 49).
        arguments += timeouts.arguments
        if let passwordCommand { arguments += ["--password-command", passwordCommand] }
        return arguments
    }

    /// SIGTERM'den sonra rclone'un kapanması için beklenen en uzun süre (sonra SIGKILL).
    public static let stopGracePeriod: TimeInterval = 5

    /// rclone rcd'yi SIGTERM ile kapatır; süre dolarsa SIGKILL. rclone SIGTERM'de `core/quit` ile aynı çıkış işlerini
    /// (`atexit`) çalıştırır; `core/quit` ise çıkmadan önce 1,5 sn bekler (paketteki v1.75.2 ile ölçüldü, 2026-10-27:
    /// `core/quit` 1,5 sn, SIGTERM 15 ms). Süren işler bundan önce `job/stop` ile durdurulur (`prepareForTermination`).
    public func stop() async {
        guard let process else { return }
        self.process = nil
        client = nil
        sandbox = nil
        process.onExit { _ in }
        await process.terminate(gracePeriod: Self.stopGracePeriod)
    }

    /// rclone boşta mı: yanıtı beklenen çağrı, bağlantı kuyruğunda bekleyen iş (madde 531) ve süren iş yok. Kum havuzu yeni
    /// bir klasör için yalnızca boştayken yeniden başlatılır.
    public func isIdle() async -> Bool {
        guard let client, callsInFlight == 0, await !queue.hasWaiters else { return false }
        guard let running = try? await client.runningJobs() else { return false }
        return running.isEmpty && callsInFlight == 0
    }
}

extension RcloneClient {
    /// Süren işler (`job/list` → `runningIds`). Her rc çağrısı bir iş kimliği tükettiğinden `job/list`'in kendi işi
    /// (en büyük kimlik) sayılmaz.
    public func runningJobs(timeout: TimeInterval = 5) async throws -> [Int] {
        Self.runningJobs(try await call("job/list", timeout: timeout))
    }

    static func runningJobs(_ result: JSONValue) -> [Int] {
        let own = (result["jobids"]?.array ?? []).compactMap(\.int).max()
        return (result["runningIds"]?.array ?? []).compactMap(\.int).filter { $0 != own }
    }
}

/// Yanıtı beklenen istekleri sayan taşıyıcı (rclone'un yeniden başlatılması süren bir çağrıyı kesmesin).
final class CallCounter: RPCTransport, @unchecked Sendable {
    private let base: any RPCTransport
    private let lock = NSLock()
    private var inFlight = 0

    init(_ base: any RPCTransport) { self.base = base }

    var count: Int { lock.withLock { inFlight } }

    func post(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) async throws -> HTTPResponse {
        lock.withLock { inFlight += 1 }
        defer { lock.withLock { inFlight -= 1 } }
        return try await base.post(url, headers: headers, body: body, timeout: timeout)
    }
}
