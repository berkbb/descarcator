// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import CryptoKit
import Foundation
import Network
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Paket kökü (Tests/DescarcatorAppTests/… → kök).
let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

func vendoredEngine(_ kind: EngineKind) -> URL? {
    let url = packageRoot.appendingPathComponent("Vendor/\(kind.rawValue)/\(kind.executableName)")
    return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
}

let allEnginesAvailable = EngineKind.allCases.allSatisfy { vendoredEngine($0) != nil }

/// Ayrı ayarlar, ayrı destek ve indirme klasörleri, Vendor altındaki gerçek motorlar.
@MainActor
final class Fixture {
    let root: URL
    /// Ayar alanının adı (`TestDefaults`: geçici klasörde mutlak bir yol); yeniden açılış `Fixture(suite:)` ile aynı alanı okur.
    let suite: String
    let store: TestDefaults
    var defaults: UserDefaults { store.defaults }
    let settings: AppSettings
    let model: AppModel
    /// rclone yapılandırma parolası bu geçici anahtar zincirine yazılır (giriş anahtar zincirine dokunulmaz).
    let keychain: TemporaryKeychain
    var downloads: URL { root.appendingPathComponent("downloads", isDirectory: true) }
    /// Testin başlattığı yardımcı süreçler (rclone serve http, çevrimdışı rclone rcd); `cleanUp` durdurur.
    private var helpers: [EngineProcess] = []

    init(root existing: URL? = nil, suite existingSuite: String? = nil, keychain existingKeychain: TemporaryKeychain? = nil,
         appLog: AppLog = .shared) async throws {
        root = existing ?? DownloadTrash.resolved(FileManager.default.temporaryDirectory
            .appendingPathComponent("DescarcatorApp-\(UUID().uuidString)", isDirectory: true))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("downloads"), withIntermediateDirectories: true)
        store = try existingSuite.map(TestDefaults.init(reopening:)) ?? TestDefaults("DescarcatorTests")
        suite = store.suite
        let defaults = store.defaults
        // Dil tabloları projenin Resources klasöründen okunur (test paketi uygulama paketi değildir).
        settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.downloadDirectory = root.appendingPathComponent("downloads", isDirectory: true)
        settings.rcloneConfigPath = root.appendingPathComponent("rclone/rclone.conf").path
        settings.notifyOnFinish = false
        settings.preventSleep = false
        settings.portForwarding = false
        settings.dht = false
        settings.pex = false
        settings.lpd = false
        settings.peerPort = Int(LoopbackPort.free() ?? 51999)
        for kind in EngineKind.allCases {
            if let url = vendoredEngine(kind) { settings.setCustomEnginePath(url.path, for: kind) }
        }
        if let existingKeychain { keychain = existingKeychain } else { keychain = try await TemporaryKeychain(in: root) }
        model = AppModel(settings: settings, supportDirectory: root.appendingPathComponent("support", isDirectory: true),
                         keychain: RcloneKeychain(keychain: keychain.url), appLog: appLog)
        // Madde 520: rclone yapılandırmasının yerel hedefleri (testlerin `alias` bağlantıları) kullanıcıya sorulur; testin
        // klasörü önceden izinlidir (kullanıcı "İzin Ver" demiş gibi; soru ve yanıt `SandboxGrantTests`'te sınanır).
        model.loadedApprovedFolders = [EngineSandbox.resolved(root).path]
        // Test birimleri Finder'da görünmez (`-o nobrowse`): Finder onlara dokunmaz.
        model.mountsVisibleInFinder = false
        // Verisi bulunamayan torrent (madde 448) kullanıcının `~/.Trash`'ine değil geçici klasördekine bakar.
        model.trashHome = root
        // Testin kendi Çöp Sepeti'ni vermediği her taşıma da testin klasörüne gider: kullanıcının Çöp Sepeti'ne hiçbir zaman
        // dokunulmaz (madde 232'den beri dosyaları bu Mac'te duran bağlantıların eski sürümleri de Çöp Sepeti'ne taşınır).
        let testTrash = root.appendingPathComponent("Trash.test", isDirectory: true)
        model.trashItem = { url in
            try FileManager.default.createDirectory(at: testTrash, withIntermediateDirectories: true)
            let target = testTrash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
    }

    func shutdown() async {
        await model.prepareForTermination()
    }

    /// Her testte `defer { await fixture.cleanUp() }`: test yarıda kalsa da (`try #require` fırlatsa da) motorlar ve
    /// yardımcı süreçler durdurulur, sonra dosyalar silinir. Durdurulmayan rclone rcd ve transmission-daemon test
    /// bittikten sonra üst süreci launchd olarak çalışmayı sürdürürdü. Daha önce `shutdown` çağrıldıysa yeniden
    /// durdurmak zararsızdır.
    func cleanUp() async {
        await shutdown()
        for process in helpers { await process.terminate(gracePeriod: 2) }
        helpers = []
        // Test yarıda kaldıysa klasörde bir birim bağlı kalmış olabilir: silmeden önce (silme bağlı birimin içine inerdi)
        // zorla kaldırılır.
        _ = await MountRecovery.recoverStale(roots: [root], points: [])
        await keychain.delete()
        store.remove()
        try? FileManager.default.removeItem(at: root)
    }

    /// Uygulamanın kendi HTTP sunucusu yerine rclone'un "serve http" komutu (yalnızca 127.0.0.1).
    /// - Parameter extra: Sunucuya verilen ek seçenekler (ör. sonradan yazılan dosyaları hemen görmek için
    ///   `--dir-cache-time 0s`).
    func serve(_ directory: URL, extra: [String] = []) async throws -> (EngineProcess, UInt16) {
        let port = try #require(LoopbackPort.free())
        let process = EngineProcess(executableURL: try #require(vendoredEngine(.rclone)),
                                    arguments: ["serve", "http", directory.path, "--addr", "127.0.0.1:\(port)", "--config", "/dev/null"] + extra,
                                    environment: EngineProcess.baseEnvironment())
        try process.start()
        helpers.append(process)
        let url = URL(string: "http://127.0.0.1:\(port)/")!
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline, (try? await URLSession.shared.data(from: url)) == nil { try? await Task.sleep(for: .milliseconds(100)) }
        return (process, port)
    }

    /// Yerel FTP sunucusu (`rclone serve ftp`, yalnızca 127.0.0.1). Kullanıcı verilmezse rclone'un varsayılanı geçerlidir:
    /// yalnızca "anonymous" kullanıcısı, her parolayla. - Returns: Sunucu süreci ve kapısı.
    /// - Parameter extra: Sunucuya verilen ek seçenekler (ör. yavaş sunucu için `--bwlimit`, yazmayı reddeden sunucu için
    ///   `--read-only`).
    /// - Parameter keepsFolderCache: Sunucuda klasör taşıyan ya da adını değiştiren testler için. Varsayılan sunucu klasör
    ///   önbelleği tutmaz (`--dir-cache-time 0s`): test diskte değiştirdiği dosyaları hemen görür. Ama rclone v1.75.2'nin
    ///   VFS'i bu ayarla her klasör okumasından hemen sonra önbellek temizliğini başlatır (`Dir.cacheCleanup` →
    ///   `ForgetAll`, üst klasörün öğe haritasını dolaşır) ve bir klasörün adı değişirken üst klasörün haritası yalnızca o
    ///   klasörün kilidiyle yazılır (`Dir.rename`): sunucu süreci "concurrent map iteration and map write" ile çöker,
    ///   yeniden adlandırma "EOF" hatası verir ve sonraki her listeleme başarısız olur. `true` ise önbellek bir saat tutulur
    ///   (temizlik test boyunca hiç çalışmaz); test diske kendisi yazdıklarını `forgetFTPFolderCaches()` ile gösterir.
    @discardableResult
    func serveFTP(_ directory: URL, user: String? = nil, password: String? = nil, keepsFolderCache: Bool = false,
                  extra: [String] = []) async throws -> (process: EngineProcess, port: UInt16) {
        let port = try #require(LoopbackPort.free())
        // Kullanıcı ve parola, uygulamadaki gibi komut satırına değil ortam değişkenlerine (rclone'un RCLONE_<SEÇENEK>) yazılır.
        var environment: [String: String] = [:]
        if let user { environment["RCLONE_USER"] = user }
        if let password { environment["RCLONE_PASS"] = password }
        var arguments = ["serve", "ftp", directory.path, "--addr", "127.0.0.1:\(port)", "--config", "/dev/null"]
        var cache: RcloneClient?
        if keepsFolderCache {
            // Önbelleği unutturmak için sunucunun kendi rc'si (yalnızca 127.0.0.1, parolalı; parola ortamda).
            let rcPort = try #require(LoopbackPort.free())
            let rcPassword = Secret.token()
            environment["RCLONE_RC_USER"] = "test"
            environment["RCLONE_RC_PASS"] = rcPassword
            arguments += ["--dir-cache-time", "1h", "--rc", "--rc-addr", "127.0.0.1:\(rcPort)"]
            cache = RcloneClient(port: rcPort, user: "test", password: rcPassword, transport: LoopbackTransport())
        } else {
            // Test diskte değiştirdiği dosyaları hemen görsün (VFS klasör önbelleği yok). Bu sunucuda klasör taşınmaz.
            arguments += ["--dir-cache-time", "0s"]
        }
        let process = EngineProcess(executableURL: try #require(vendoredEngine(.rclone)), arguments: arguments + extra,
                                    environment: EngineProcess.baseEnvironment(extra: environment))
        try process.start()
        helpers.append(process)
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline, !(await isListening(on: port)) { try? await Task.sleep(for: .milliseconds(100)) }
        if let cache { ftpFolderCaches.append(cache) }
        return (process, port)
    }

    /// Klasör önbelleği tutan FTP sunucularının rc'leri (`serveFTP(keepsFolderCache: true)`).
    private var ftpFolderCaches: [RcloneClient] = []

    /// Test diske kendisi yazdıktan sonra: önbellek tutan FTP sunucuları klasörleri yeniden okur (`vfs/forget`). Sunucuda
    /// bir klasör taşınırken çağrılmamalıdır (önbellek temizliğiyle aynı yarış).
    func forgetFTPFolderCaches() async throws {
        for cache in ftpFolderCaches { _ = try await cache.call("vfs/forget") }
    }

    /// Yerel S3 sunucusu (`rclone serve s3`, yalnızca 127.0.0.1); üst düzey klasörler kovadır. Erişim anahtarı çifti
    /// komut satırına değil `RCLONE_AUTH_KEY` ortam değişkenine (CSV, tırnaklı) yazılır. - Returns: Kapı.
    func serveS3(_ directory: URL, accessKey: String, secretKey: String) async throws -> UInt16 {
        let port = try #require(LoopbackPort.free())
        let process = EngineProcess(executableURL: try #require(vendoredEngine(.rclone)),
                                    arguments: ["serve", "s3", directory.path, "--addr", "127.0.0.1:\(port)", "--config", "/dev/null"],
                                    environment: EngineProcess.baseEnvironment(extra: ["RCLONE_AUTH_KEY": "\"\(accessKey),\(secretKey)\""]))
        try process.start()
        helpers.append(process)
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline, !(await isListening(on: port)) { try? await Task.sleep(for: .milliseconds(100)) }
        return port
    }

    /// Yerel WebDAV sunucusu (`rclone serve webdav`, yalnızca 127.0.0.1, kimlik doğrulamasız; madde 148). - Returns: Kapı.
    func serveWebDAV(_ directory: URL) async throws -> UInt16 {
        let port = try #require(LoopbackPort.free())
        let process = EngineProcess(executableURL: try #require(vendoredEngine(.rclone)),
                                    arguments: ["serve", "webdav", directory.path, "--addr", "127.0.0.1:\(port)", "--config", "/dev/null"],
                                    environment: EngineProcess.baseEnvironment())
        try process.start()
        helpers.append(process)
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline, !(await isListening(on: port)) { try? await Task.sleep(for: .milliseconds(100)) }
        return port
    }

    /// Sunucu 127.0.0.1:`port`'ta dinliyor mu? Madde 495: `lsof` burada bütün süreçleri tarar ve tam koşuda bir çağrı
    /// saniyeler sürebilir; bekleme döngüsü onu her 100 ms'de ana aktörde çağırıp süreçteki öbür testleri tutuyordu.
    nonisolated func isListening(on port: UInt16) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: self.ftpConnections(to: port, from: nil) != nil) }
        }
    }

    /// `ftpConnections(to:from:)`, bir GCD iş parçacığında (madde 495: `waitUntil` koşulunda ana aktörü tutmaz).
    nonisolated func connections(to port: UInt16, from pid: Int32?) async -> Int? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: self.ftpConnections(to: port, from: pid)) }
        }
    }

    /// 127.0.0.1:`port` ile kurulmuş TCP bağlantıları (`lsof`). `pid` verilirse yalnızca o sürecin uçları sayılır;
    /// verilmezse sunucu dinliyorsa 0 (dinlemiyorsa nil) döner.
    /// `-b -w` (2026-12-01): `lsof` açılışta bağlı bütün birimlere `stat` ile bakar; yanıt vermeyen bir birim (rclone'u ölmüş
    /// bir NFS bağlaması) varken her çağrı yaklaşık 20 sn sürüyordu (`-b` ile 0,02 sn; ölçüldü). `disconnectClosesOnlyThatRemotesConnections`
    /// böylece "diger" bağlantısını son kullanımından 60 sn'den çok sonra sayıyordu: rclone v1.75.2 boştaki FTP bağlantısını
    /// kendisi kapatmıştı (`--ftp-idle-timeout`, varsayılan 1 dk; rcd günlüğünde "closing 1 unused connections"), bağlantıyı
    /// kesme değil. `-b` çekirdekte bekleyebilen çağrıları (`stat`, `lstat`, `readlink`) atlar; TCP uçları için gerekmezler.
    nonisolated func ftpConnections(to port: UInt16, from pid: Int32?) -> Int? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = pid.map { ["-nP", "-b", "-w", "-a", "-p", String($0), "-iTCP@127.0.0.1:\(port)", "-sTCP:ESTABLISHED"] }
            ?? ["-nP", "-b", "-w", "-iTCP@127.0.0.1:\(port)", "-sTCP:LISTEN"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let lines = output.split(separator: "\n").count
        if pid == nil { return lines > 1 ? 0 : nil }
        return max(0, lines - 1)
    }

    /// İnternete çıkamayan ayrı bir `rclone rcd` (düz metin yapılandırma): HTTP ve HTTPS istekleri kapalı bir yerel
    /// vekil kapısına yönelir; 127.0.0.1 (sahte OAuth sağlayıcısı, rclone'un 53682 sunucusu) vekilden hiç geçmez.
    /// Oturum açma sonrası adımlar ve deneme listelemesi Google ya da Microsoft'a gidilmeden, hızla hata verir.
    func offlineRclone() async throws -> RcloneClient {
        let port = try #require(LoopbackPort.free())
        let closedProxy = "http://127.0.0.1:\(try #require(LoopbackPort.free()))"
        let password = Secret.token()
        let directory = root.appendingPathComponent("offline-rclone", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let process = EngineProcess(
            executableURL: try #require(vendoredEngine(.rclone)),
            arguments: ["rcd", "--rc-addr", "127.0.0.1:\(port)", "--config", directory.appendingPathComponent("rclone.conf").path,
                        "--cache-dir", directory.appendingPathComponent("cache").path, "--low-level-retries", "1", "--retries", "1"],
            environment: EngineProcess.baseEnvironment(extra: ["RCLONE_RC_USER": "test", "RCLONE_RC_PASS": password,
                                                               "HTTPS_PROXY": closedProxy, "HTTP_PROXY": closedProxy])
        )
        try process.start()
        helpers.append(process)
        let client = RcloneClient(port: port, user: "test", password: password, transport: LoopbackTransport())
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline, (try? await client.version()) == nil { try? await Task.sleep(for: .milliseconds(100)) }
        _ = try await client.version()
        return client
    }
}

/// Ana tarayıcının durumu ve günlüğün son satırları: bir listeleme ya da yükleme beklenen yere varmadığında başarısız
/// beklentinin iletisi nedeni de söyler (günlük iletileri ad taşımaz).
@MainActor
func browserDiagnosis(_ model: AppModel) -> String {
    let state = model.mainBrowser.browser
    let browser = "tarayıcı: \(state?.remote.name ?? "-") '\(state?.path ?? "-")' öğe \(state?.entries.count ?? -1) "
        + "yükleniyor \(state?.isLoading ?? false) hata \(state?.error ?? "-")"
    let log = model.appLog.entries.suffix(25).map { "\($0.date.formatted(.dateTime.hour().minute().second())) \($0.level) \($0.message) \($0.detail ?? "")" }
    return ([browser] + log).joined(separator: "\n")
}

/// Yerel klasöre bağlantı eklendikten sonra rclone'un kum havuzu o klasörü kapsayana dek bekler (en çok 15 saniye).
/// `refreshRemotes` yeniden başlatmayı yalnızca yeni yolu kendisi fark ederse bekler; süreli yenileme önce fark ettiyse
/// çağrı hemen döner ve testin sonraki adımı yeniden başlayan rclone'u istemcisiz bulurdu.
@MainActor
func waitForRcloneSandbox(_ model: AppModel) async {
    for _ in 0..<150 {
        if !model.sandboxRestarts.contains(.rclone), await model.rclone.client != nil {
            guard let active = model.activeSandboxes[.rclone] else { return }
            if model.missingGrants(.rclone, in: active).isEmpty { return }
        }
        try? await Task.sleep(for: .milliseconds(100))
    }
}

/// Koşul gerçekleşene kadar modeli yeniler (en çok `timeout` saniye).
@MainActor
func waitUntil(_ model: AppModel, timeout: TimeInterval = 30, _ condition: () -> Bool) async -> Bool {
    await waitUntilAwaiting(model, timeout: timeout) { condition() }
}

/// `waitUntil`, beklenebilen bir koşulla (madde 495: `lsof` gibi süreç başlatan okumalar ana aktörü tutmadan beklenir).
@MainActor
func waitUntilAwaiting(_ model: AppModel, timeout: TimeInterval = 30, _ condition: () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        await model.refresh()
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(250))
    }
    if await condition() { return true }
    let states = model.transfers.map { "\($0.id) \($0.name) \($0.status) \($0.completedBytes)/\($0.totalBytes ?? -1) \($0.errorMessage ?? "")" }
    let torrents = await transmissionTimeoutDump(model)
    Issue.record("Zaman aşımı; aktarımlar:\n\(states.joined(separator: "\n"))\(torrents)")
    return false
}

/// Zaman aşımı dökümü için Transmission kayıtlarının daemon'daki durumu, kayıt koşulları ve başlama denetiminin uygulama
/// günlüğü kayıtları (madde 146: durmuş kalan torrenti denetimin neden yeniden başlatmadığı). En iyi çabayla: okuma
/// hatası testi bozmaz, yalnızca dökümde yazılır.
@MainActor
func transmissionTimeoutDump(_ model: AppModel) async -> String {
    let ids = Set(model.records.keys.filter { $0.engine == .transmission })
        .union(model.transfers.map(\.id).filter { $0.engine == .transmission })
    guard !ids.isEmpty else { return "" }
    var lines: [String] = []
    for id in ids.sorted(by: { $0.description < $1.description }) {
        let record = model.records[id]
        lines.append("kayıt \(id.native): status=\(record.map { "\($0.status)" } ?? "-") nameCheck=\(record?.nameCheck != nil) "
                     + "diskWait=\(record?.diskWait != nil) note=\(record?.note.map { "\($0)" } ?? "-") "
                     + "removed=\(model.removedTransfers.contains(id)) startConfirmation=\(model.startConfirmations[id] != nil)")
    }
    let fields = ["hashString", "status", "isFinished", "error", "errorString", "percentDone", "uploadRatio", "seedRatioMode",
                  "seedRatioLimit", "peersConnected"]
    // Madde 507 (reflexion episode 226): eşten inen torrentte hangi aşamada kalındığı (bağlantı, ilgi, boğma, veri).
    let peerFields = ["isUTP", "isEncrypted", "clientIsInterested", "clientIsChoked", "peerIsInterested", "bytes_to_client", "flagStr"]
    if let client = await model.transmission.client {
        do {
            for torrent in try await client.torrents(fields: (fields + ["peers"]).map(JSONValue.string), hashes: ids.map(\.native)) {
                lines.append("daemon " + fields.map { "\($0)=\(torrent[$0]?.string ?? "-")" }.joined(separator: " "))
                for peer in torrent["peers"]?.array ?? [] {
                    lines.append("  eş " + peerFields.map { "\($0)=\(peer[$0]?.string ?? "-")" }.joined(separator: " "))
                }
            }
        } catch {
            lines.append("daemon okunamadı: \(error)")
        }
    } else {
        lines.append("daemon: istemci yok")
    }
    let netEntries = model.appLog.entries.filter { $0.category == .torrent && $0.message.contains("A torrent the app started") }
    lines.append("başlama denetimi günlüğü (\(netEntries.count)):")
    lines += netEntries.map { "  \($0.date.formatted(.iso8601)) \($0.message)" }
    return "\n" + lines.joined(separator: "\n")
}

/// Testlere özel anahtar zinciri: giriş anahtar zincirine dokunulmaz, arama listesine eklenmez, kendiliğinden kilitlenmez.
/// Parolası komut satırına değil `security -i`'nin girdisine yazılır.
final class TemporaryKeychain: @unchecked Sendable {
    let url: URL

    init(in directory: URL) async throws {
        url = directory.appendingPathComponent("test-\(UUID().uuidString).keychain")
        try await Self.security("create-keychain -p \(Secret.token()) \"\(url.path)\"\nset-keychain-settings \"\(url.path)\"\n")
        guard FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileNoSuchFile) }
    }

    func delete() async { try? await Self.security("delete-keychain \"\(url.path)\"\n") }

    /// Madde 495: `security` bir GCD iş parçacığında beklenir; her `Fixture` açılışı ve temizliği ana aktörü tutmaz.
    private static func security(_ input: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try runSecurity(input) }) }
        }
    }

    private static func runSecurity(_ input: String) throws {
        let process = Process()
        process.executableURL = RcloneKeychain.tool
        process.arguments = ["-i"]
        let pipe = Pipe()
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        try pipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try pipe.fileHandleForWriting.close()
        process.waitUntilExit()
    }
}

/// Yerel sahte OAuth sağlayıcısı (yalnızca 127.0.0.1): /authorize kodu hemen `redirect_uri`'ye geri gönderir, /token sabit
/// bir belirteç döndürür. Gerçek Google ya da Microsoft hesabı olmadan rclone'un oturum açma akışını sınar.
final class FakeOAuthProvider: @unchecked Sendable {
    /// /authorize'a gelen istemci kimlikleri; her /token çağrısı yeni bir belirteç verir ("sahte-erisim-1", "-2"…).
    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [String] = []
        private var tokens = 0
        var clientIDs: [String] { lock.withLock { ids } }
        func authorized(_ id: String) { lock.withLock { ids.append(id) } }
        func nextToken() -> Int { lock.withLock { tokens += 1; return tokens } }
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "descarcator.tests.fake-oauth")
    private(set) var port: UInt16 = 0
    let log = Log()

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws {
        let queue = self.queue
        let log = self.log
        listener.newConnectionHandler = { connection in Self.serve(connection, queue: queue, log: log) }
        port = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            let resumed = Counter()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    if resumed.next() == 0 { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if resumed.next() == 0 { continuation.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    func url(_ path: String) -> String { "http://127.0.0.1:\(port)/\(path)" }

    private final class Buffer: @unchecked Sendable { var data = Data() }

    private static func serve(_ connection: NWConnection, queue: DispatchQueue, log: Log) {
        connection.start(queue: queue)
        let buffer = Buffer()
        @Sendable func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
                if let data { buffer.data.append(data) }
                if let response = respond(to: buffer.data, log: log) {
                    connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
                } else if complete || error != nil {
                    connection.cancel()
                } else {
                    receive()
                }
            }
        }
        receive()
    }

    /// İstek tamamsa yanıtı döndürür (tamam değilse nil).
    private static func respond(to request: Data, log: Log) -> Data? {
        guard let headerEnd = request.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: request[..<headerEnd.lowerBound], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        let length = lines.dropFirst().compactMap { line -> Int? in
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, parts[0].lowercased() == "content-length" else { return nil }
            return Int(parts[1].trimmingCharacters(in: .whitespaces))
        }.first ?? 0
        guard request.count - headerEnd.upperBound >= length else { return nil }
        let words = (lines.first ?? "").split(separator: " ")
        let target = words.count > 1 ? String(words[1]) : "/"
        let components = URLComponents(string: "http://127.0.0.1" + target)
        switch (words.first.map(String.init), components?.path) {
        case ("GET", "/authorize"):
            let query = components?.queryItems ?? []
            guard let redirect = query.first(where: { $0.name == "redirect_uri" })?.value,
                  let state = query.first(where: { $0.name == "state" })?.value,
                  var back = URLComponents(string: redirect) else { return reply(400, "text/plain", "bad request") }
            log.authorized(query.first(where: { $0.name == "client_id" })?.value ?? "")
            back.queryItems = [URLQueryItem(name: "code", value: "sahte-kod"), URLQueryItem(name: "state", value: state)]
            return reply(302, "text/plain", "", extra: "Location: \(back.url?.absoluteString ?? redirect)\r\n")
        case ("POST", "/token"):
            let number = log.nextToken()
            return reply(200, "application/json",
                         #"{"access_token":"sahte-erisim-\#(number)","token_type":"Bearer","refresh_token":"sahte-yenileme-\#(number)","expires_in":3600}"#)
        default:
            return reply(404, "text/plain", "not found")
        }
    }

    private static func reply(_ status: Int, _ type: String, _ body: String, extra: String = "") -> Data {
        let reason = [200: "OK", 302: "Found", 400: "Bad Request", 404: "Not Found"][status] ?? "OK"
        let bytes = Data(body.utf8)
        return Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(bytes.count)\r\n\(extra)Connection: close\r\n\r\n".utf8) + bytes
    }
}

/// Yönlendirmeleri izlemeyen istek: 302 yanıtının kendisi döner (sağlayıcıya gidilmez).
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    /// Önceki değeri döndürür ve bir artırır.
    func next() -> Int { lock.withLock { defer { count += 1 }; return count } }
}

/// Koşul gerçekleşene kadar bekler (modeli yenilemeden).
@MainActor
func until(timeout: TimeInterval = 30, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(100))
    }
    return condition()
}

/// `until`, beklenebilen bir koşulla (madde 495: `hdiutil` gibi süreç başlatan denemeler ana aktörü tutmaz).
@MainActor
func untilAwaiting(timeout: TimeInterval = 30, _ condition: () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(100))
    }
    return await condition()
}

/// Terminal'deki gibi: Ayarlar'da gösterilen satırları çalıştırıp rclone komutu verir.
func runInTerminal(_ setup: String, _ command: String, rclone: URL) async throws -> OneShot.Output {
    try await OneShot.run(URL(fileURLWithPath: "/bin/zsh"), arguments: ["-f", "-c", setup + "\n" + command, "zsh", rclone.path], timeout: 60)
}

/// Diskteki verisi bu torrentin olan .torrent dosyasını "var olan veriyi kullan" seçimiyle ekler (ekleme penceresindeki açık
/// seçim; doğrudan eklemeler aynı adı "ikisini de tut" ile yeni bir adla indirir).
@MainActor
func addSeeding(_ model: AppModel, _ torrent: URL, directory: URL) async throws {
    let outcome = try await model.addTorrentChecked(.metainfo(try Data(contentsOf: torrent)), to: directory, starts: true, choice: .useExisting)
    guard case .added(_, .placed(renamed: nil, _, _)) = outcome else {
        Issue.record("eklenmedi: \(outcome)")
        return
    }
}

/// Tek dosyalık bir .torrent üretir (varsayılan olarak izleyicisiz; `announce` verilirse o izleyiciyle).
func makeTorrent(name: String, data: Data, pieceLength: Int = 16 << 10, announce: String? = nil) -> Data {
    func string(_ text: String) -> Data { bytes(Data(text.utf8)) }
    func bytes(_ data: Data) -> Data { Data("\(data.count):".utf8) + data }
    func integer(_ value: Int) -> Data { Data("i\(value)e".utf8) }
    var pieces = Data()
    var offset = 0
    while offset < data.count {
        let end = min(offset + pieceLength, data.count)
        pieces.append(contentsOf: Insecure.SHA1.hash(data: data[offset..<end]))
        offset = end
    }
    var info = Data("d".utf8) + string("length") + integer(data.count) + string("name") + string(name)
    info += string("piece length") + integer(pieceLength) + string("pieces") + bytes(pieces) + Data("e".utf8)
    // Sözlük anahtarları sıralıdır: "announce" "info"dan önce gelir.
    let tracker = announce.map { string("announce") + string($0) } ?? Data()
    return Data("d".utf8) + tracker + string("info") + info + Data("e".utf8)
}

@Suite(.serialized, .enabled(if: allEnginesAvailable))
@MainActor
struct AppModelTests {
    @Test func launchesAllEnginesAndDownloadsALinkWithQuarantine() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        for kind in EngineKind.allCases {
            #expect(model.engineStates[kind]?.isRunning == true, "\(kind): \(String(describing: model.engineStates[kind]))")
        }

        let www = fixture.root.appendingPathComponent("www", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 2_000_000).write(to: www.appendingPathComponent("tool.command"))
        let (server, port) = try await fixture.serve(www)
        let link = try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/tool.command"))
        let failed = await model.add([link], directory: fixture.downloads)
        #expect(failed.isEmpty)
        #expect(model.toast != nil)
        let done = await waitUntil(model) { model.transfers.first?.status == .completed }
        #expect(done)
        let transfer = try #require(model.transfers.first)
        #expect(transfer.engine == .aria2 && transfer.name == "tool.command" && transfer.totalBytes == 2_000_000)
        #expect(transfer.finishedAt != nil)
        let downloaded = fixture.downloads.appendingPathComponent("tool.command")
        // Karantina işareti arka planda yazılır.
        let marked = await waitUntil(model, timeout: 5) { DownloadQuarantine.value(of: downloaded) != nil }
        #expect(marked, "indirilen dosya karantinaya alınmalı")

        // Desteklenmeyen satır eklenmez, geri döner.
        let rejected = await model.add([try #require(LinkClassifier.classify("sftp://host/x"))], directory: fixture.downloads)
        #expect(rejected.count == 1)

        // Uygulama yeniden açılınca bitmiş aria2 indirmesi (aria2 oturumuna yazılmaz) kayıttan gelir.
        await fixture.shutdown()
        await server.terminate(gracePeriod: 2)
        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        await reopened.model.launch()
        // Şifreli rclone yapılandırması yeniden açılışta anahtar zincirindeki parolayla açılır.
        #expect(reopened.model.engineStates[.rclone]?.isRunning == true)
        #expect(reopened.model.rcloneConfigState == .encrypted)
        let restored = await waitUntil(reopened.model, timeout: 10) {
            reopened.model.transfers.contains { $0.id == transfer.id && $0.status == .completed }
        }
        #expect(restored)
    }

    @Test func torrentLifecycleThroughTheModel() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let payload = Data((0..<1_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try payload.write(to: fixture.downloads.appendingPathComponent("seed.bin"))
        let torrentFile = fixture.root.appendingPathComponent("seed.torrent")
        try makeTorrent(name: "seed.bin", data: payload).write(to: torrentFile)

        // Finder'dan açılan .torrent önce ekleme penceresine gelir (madde 23); "Ekle" ile eklenir. Ad klasörde kullanıldığı
        // için pencere bunu gösterir; diskteki veri bu torrentindir: "Var olan veriyi kullan".
        model.open([torrentFile])
        #expect(model.addTorrentRequest?.items.map(\.displayName) == ["seed.bin"])
        #expect(model.currentPendingTorrent?.conflict == TorrentNameConflict(name: "seed.bin", isFile: true, existingFiles: 1, totalFiles: 1))
        model.updateCurrentPendingTorrent { $0.nameChoice = .useExisting }
        await model.addCurrentPendingTorrent()
        #expect(model.addTorrentRequest == nil)
        let seeding = await waitUntil(model) { model.transfers.first?.status == .seeding }
        #expect(seeding)
        let id = try #require(model.transfers.first?.id)
        #expect(id.engine == .transmission)
        #expect(model.count(for: .seeding) == 1 && model.count(for: .completed) == 1)

        // Zaten diskte olan veri bu oturumda indirilmedi: karantinaya alınmaz.
        #expect(DownloadQuarantine.value(of: fixture.downloads.appendingPathComponent("seed.bin")) == nil)

        // Madde 88: menü çubuğu simgesi kapalıyken gerçek Transmission'ın gönderdiği torrent son pencere kapanınca uygulamayı
        // açık tutar; gönderim durunca (duraklatıldı → bitti) son pencere uygulamayı kapatır.
        let delegate = AppDelegate()
        delegate.currentModel = { model }
        delegate.currentSettings = { fixture.settings }
        fixture.settings.showMenuBarIcon = false
        #expect(!delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))

        model.pause([id])
        #expect(await waitUntil(model) { model.transfer(id)?.status == .completed })
        #expect(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
        model.resume([id])
        #expect(await waitUntil(model) { model.transfer(id)?.status == .seeding })
        #expect(!delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
        fixture.settings.showMenuBarIcon = true

        // Aynı torrent ikinci kez eklenmez.
        _ = await model.add([try #require(LinkClassifier.classify(torrentFile.path))], directory: fixture.downloads)
        #expect(model.transfers.count == 1)

        model.requestRemove([id], trashData: false)
        #expect(await waitUntil(model) { model.transfers.isEmpty })
        #expect(FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("seed.bin").path), "veri silinmemeli")
    }

    @Test func remoteBrowserListsDownloadsAndUploads() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let remoteRoot = fixture.root.appendingPathComponent("server", isDirectory: true)
        try FileManager.default.createDirectory(at: remoteRoot.appendingPathComponent("Belgeler"), withIntermediateDirectories: true)
        try Data("merhaba".utf8).write(to: remoteRoot.appendingPathComponent("Belgeler/not.txt"))
        try Data(repeating: 1, count: 300_000).write(to: remoteRoot.appendingPathComponent("foto.jpg"))
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "sunucu", type: "alias", parameters: ["remote": remoteRoot.path])
        await model.refreshRemotes()
        #expect(model.remotes.map(\.name) == ["sunucu"])

        model.sidebarSelection = .remote("sunucu")
        model.selectRemote("sunucu")
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.entries.count == 2 })
        #expect(model.mainBrowser.browser?.entries.first?.name == "Belgeler", "klasörler önce")

        // Klasöre gir, dosyayı indir.
        model.navigate(to: "Belgeler")
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.entries.map(\.name) == ["not.txt"] })
        model.download(try #require(model.mainBrowser.browser?.entries))
        #expect(await waitUntil(model) { model.transfers.contains { $0.engine == .rclone && $0.status == .completed } })
        #expect(try String(contentsOf: fixture.downloads.appendingPathComponent("not.txt"), encoding: .utf8) == "merhaba")

        // Aynı dosya ikinci kez indirilince sorulur; varsayılan "ikisini de tut" üzerine yazmaz.
        model.download(try #require(model.mainBrowser.browser?.entries))
        let sameName = try #require(model.mainBrowser.sameNameRequest)
        #expect(sameName.direction == .download && sameName.conflicts == ["not.txt"] && !sameName.foldersConflict)
        model.resolveSameName(sameName, choice: .keepBoth)
        #expect(await waitUntil(model) { model.transfers.filter { $0.status == .completed }.count == 2 })
        #expect(FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("not 2.txt").path))

        // Yükleme ve klasör oluşturma.
        let local = fixture.root.appendingPathComponent("yeni.md")
        try Data("# yeni".utf8).write(to: local)
        _ = await model.requestUpload([local])?.value
        #expect(await waitUntil(model) { model.transfers.contains { $0.direction == .upload && $0.status == .completed } })
        #expect(try String(contentsOf: remoteRoot.appendingPathComponent("Belgeler/yeni.md"), encoding: .utf8) == "# yeni")
        model.makeFolder(named: "Arşiv")
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.entries.contains { $0.name == "Arşiv" && $0.isDirectory } == true })

        // Aynı adlı öğe yüklenirken önce sorulur.
        _ = await model.requestUpload([local])?.value
        #expect(model.mainBrowser.sameNameRequest?.direction == .upload && model.mainBrowser.sameNameRequest?.conflicts == ["yeni.md"])
        model.mainBrowser.sameNameRequest = nil

        // Silme onay ister; onaylanınca silinir.
        let archive = try #require(model.mainBrowser.browser?.entries.first { $0.name == "Arşiv" })
        model.requestDeleteRemote([archive])
        let action = try #require(model.alert?.action)
        action()
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.entries.contains { $0.name == "Arşiv" } == false })

        // Duraklatılan rclone aktarımı sürdürülmeyi bekler; motor yeniden başlayınca da kesilmiş olarak kalır.
        let big = remoteRoot.appendingPathComponent("buyuk.bin")
        try Data(repeating: 9, count: 20_000_000).write(to: big)
        fixture.settings.downloadLimitKB = 200
        model.applyEngineSettings()
        model.navigate(to: "")
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.entries.contains { $0.name == "buyuk.bin" } == true })
        model.download([try #require(model.mainBrowser.browser?.entries.first { $0.name == "buyuk.bin" })])
        #expect(await waitUntil(model) { model.transfers.contains { $0.name == "buyuk.bin" && $0.status == .downloading } })
        let bigID = try #require(model.transfers.first { $0.name == "buyuk.bin" }?.id)
        model.pause([bigID])
        #expect(await waitUntil(model) { model.transfer(bigID)?.status == .paused })
        #expect(model.transfer(bigID)?.noteKey == .restartsCurrentFile)
        fixture.settings.downloadLimitKB = 0
        model.applyEngineSettings()
        model.resume([bigID])
        #expect(await waitUntil(model, timeout: 60) { model.transfer(bigID)?.status == .completed })
    }

    /// Yeni eklenen yerel klasör bağlantısı için rclone yeniden başlatılırken (kum havuzu) açılan klasör, başlatma bitince
    /// listelenir: o sırada istemci olmadığından klasör "motora ulaşılamıyor" hatasıyla boş kalıyordu.
    @Test func aFolderOpenedWhileRcloneRestartsForItsSandboxIsListed() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        _ = try await Self.localServer(fixture, files: ["Belgeler/not.txt": "merhaba"], name: "sunucu")
        let restart = Task { await model.restartForSandbox(.rclone, reason: "test") }
        for _ in 0..<1000 where !model.sandboxRestarts.contains(.rclone) { await Task.yield() }
        #expect(model.sandboxRestarts.contains(.rclone))

        let listing = try #require(model.selectRemote("sunucu", path: "Belgeler", in: model.mainBrowser))
        await listing.value
        await restart.value
        #expect(model.mainBrowser.browser?.error == nil, "\(browserDiagnosis(model))")
        #expect(model.mainBrowser.browser?.entries.map(\.name) == ["not.txt"])
    }

    /// Bağlantı içeren düz metin yapılandırma yalnızca onayla şifrelenir; yedek kalır, Terminal satırları çalışır,
    /// Terminal'de eklenen bağlantı yeniden başlatmadan görünür, şifreleme geri alınabilir.
    @Test func plainConfigIsEncryptedOnlyAfterConsent() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let rclone = try #require(vendoredEngine(.rclone))
        let config = fixture.settings.rcloneConfigURL
        let server = fixture.root.appendingPathComponent("server", isDirectory: true)
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[sunucu]\ntype = alias\nremote = \(server.path)\n".utf8).write(to: config)

        let model = fixture.model
        await model.launch()
        #expect(RcloneConfigFile.state(of: config) == .plain, "sormadan şifrelenmemeli")
        #expect(model.remotes.map(\.name) == ["sunucu"])
        let offer = try #require(model.alert)
        #expect(offer.title == fixture.settings.t(.encryptTitle))
        let encrypt = try #require(offer.action)
        // SwiftUI'nin sırası: düğmenin işi, sonra kapanış; bildiri sıradaki uyarıdır (madde 479).
        encrypt()
        model.alert = nil
        #expect(await until { model.alert?.title == fixture.settings.t(.encryptedTitle) })
        #expect(RcloneConfigFile.state(of: config) == .encrypted)
        #expect(model.rcloneConfigState == .encrypted && fixture.settings.rcloneEncryptConfig == true)
        #expect(model.engineStates[.rclone]?.isRunning == true)
        #expect(model.remotes.map(\.name) == ["sunucu"])
        let backup = try #require(model.rcloneConfigBackup)
        #expect(try String(contentsOf: backup, encoding: .utf8).contains("[sunucu]"))
        model.alert = nil

        // Terminal'de eklenen bağlantı dosya izlenerek görünür (yeniden başlatma ya da yenileme düğmesi yok).
        let added = try await runInTerminal(model.rcloneTerminalSetup, "\"$1\" config create terminal alias remote /tmp >/dev/null",
                                            rclone: rclone)
        #expect(added.exitCode == 0, "\(added.text)")
        #expect(await until(timeout: 10) { model.remotes.map(\.name) == ["sunucu", "terminal"] })
        #expect(RcloneConfigFile.state(of: config) == .encrypted)

        // Şifreleme kapatılınca dosya düz metne döner, bağlantılar yerinde kalır.
        #expect(await model.applyRcloneEncryption(false) == nil)
        #expect(RcloneConfigFile.state(of: config) == .plain)
        #expect(model.rcloneConfigState == .plain && fixture.settings.rcloneEncryptConfig == false)
        #expect(model.remotes.map(\.name) == ["sunucu", "terminal"])
    }

    @Test func declinedEncryptionIsNotOfferedAgain() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let config = fixture.settings.rcloneConfigURL
        try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[yerel]\ntype = local\n".utf8).write(to: config)
        await fixture.model.launch()
        let offer = try #require(fixture.model.alert)
        #expect(offer.cancelTitle == fixture.settings.t(.encryptDecline))
        offer.cancelAction?()
        #expect(fixture.settings.rcloneEncryptConfig == false)
        await fixture.shutdown()

        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        await reopened.model.launch()
        #expect(reopened.model.alert == nil)
        #expect(RcloneConfigFile.state(of: config) == .plain)
        #expect(reopened.model.remotes.map(\.name) == ["yerel"])
    }

    /// Tarayıcıyla oturum açma, yerel sahte bir OAuth sağlayıcısıyla uçtan uca (rclone'un gerçek 53682 sunucusu):
    /// başarılı oturum ve sonraki soru, vazgeçme ve zaman aşımı. Bitmiş bağlantının denenmesi (kökün listelenmesi)
    /// Google'a gitmemesi için burada değiştirilir; gerçek denemeyi `unfinishedSignInsLeaveNoRemote` sınar.
    @Test func browserSignInCompletesCancelsAndTimesOut() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        // Yeni (boş) yapılandırma sormadan şifrelenir: belirteç hiçbir zaman düz metne yazılmaz.
        #expect(model.rcloneConfigState == .encrypted)
        #expect(model.alert == nil)
        let client = try #require(await model.rclone.client)
        let provider = try FakeOAuthProvider()
        try await provider.start()
        defer { provider.stop() }
        let fake = ["auth_url": provider.url("authorize"), "token_url": provider.url("token")]

        // Tarayıcı: rclone'un adresini açar, yönlendirmeleri izler (sağlayıcı kodu hemen geri gönderir).
        var opened: [URL] = []
        let drive = RemoteSetup(name: "İş Drive", profile: .googleDrive, client: client, settings: fixture.settings) { url in
            opened.append(url)
            Task { _ = try? await URLSession.shared.data(from: url) }
        }
        var finished = false
        var verified: [RemoteConnection] = []
        drive.onFinish = { finished = true }
        drive.verify = { verified.append($0) }
        drive.start(parameters: ["client_id": "test-kimlik", "client_secret": "test-gizli"].merging(fake) { $1 })
        #expect(await until { if case .question(let step) = drive.phase { step.option == "config_change_team_drive" } else { false } })
        #expect(opened.count == 1 && opened.first?.host == "127.0.0.1" && opened.first?.port == 53682)
        drive.answer("false")
        #expect(await until { finished })
        #expect(verified.map(\.fs) == ["İş Drive:"], "bağlantı kaydedilmeden önce bir kez denenir")
        // Kendi istemci kimliğiyle kurulan Drive bağlantısı paylaşılan kimlik uyarısı göstermez.
        #expect(try await client.remotes().first { $0.name == "İş Drive" }?.usesSharedGoogleClient == false)
        let section = try await client.call("config/get", ["name": "İş Drive"])
        #expect(section["token"]?.string?.contains("sahte-erisim") == true)
        #expect(section["client_id"]?.string == "test-kimlik")
        let file = try String(contentsOf: fixture.settings.rcloneConfigURL, encoding: .utf8)
        #expect(!file.contains("sahte-erisim") && !file.contains("test-gizli"), "belirteç düz metin olmamalı")

        // Vazgeçme: oturum açma durdurulur, yarım bağlantı silinir, 53682 serbest kalır.
        var cancelledURL: URL?
        let onedrive = RemoteSetup(name: "OneDrive", profile: .oneDrive, client: client, settings: fixture.settings) { cancelledURL = $0 }
        onedrive.start(parameters: ["client_id": "x", "client_secret": "y"].merging(fake) { $1 })
        #expect(await until { if case .browser(let url?) = onedrive.phase { url.port == 53682 } else { false } })
        #expect(cancelledURL != nil)
        #expect(try await client.remotes().map(\.name).contains("OneDrive"))
        await onedrive.cancel()
        #expect(try await client.remotes().map(\.name) == ["İş Drive"])
        #expect(try await client.oauthURL() == nil)

        // Zaman aşımı: rclone kendisi beklemeyi bitirmez; uygulama durdurur ve açıklar.
        let box = RemoteSetup(name: "Box", profile: .box, client: client, settings: fixture.settings, signInTimeout: .seconds(2)) { _ in }
        box.start(parameters: fake)
        #expect(await until(timeout: 20) { if case .failed(let message) = box.phase { message == fixture.settings.t(.setupTimedOut) } else { false } })
        #expect(try await client.remotes().map(\.name) == ["İş Drive"])
        #expect(try await client.oauthURL() == nil)

        // Aynı ad yeniden kullanılmaz (rclone'un config/create'i üzerine yazardı).
        let duplicate = RemoteSetup(name: "İş Drive", profile: .googleDrive, client: client, settings: fixture.settings) { _ in }
        duplicate.start(parameters: fake)
        #expect(await until { duplicate.phase == .failed(fixture.settings.t(.connectionProblemNameInUse)) })
        #expect(try await client.call("config/get", ["name": "İş Drive"])["token"] != nil)
    }

    /// rclone bağlantıyı (oturum belirteciyle) OneDrive'ın drive türü ve drive'ı seçilmeden önce kaydeder. Yarım kalan
    /// bağlantı kalmamalı: rclone hatayı gösterip başka bir soruya geçtiğinde akış bitmiş sayılmaz, sonraki soruda
    /// vazgeçilince bağlantı silinir, rclone akışı bitse de kökü listelenemeyen bağlantı kaydedilmez. Ayrı, internete
    /// çıkamayan bir rclone kullanılır: Google ve Microsoft'a hiç gidilmez, oradaki her istek hemen hata verir.
    @Test func unfinishedSignInsLeaveNoRemote() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let client = try await fixture.offlineRclone()
        let provider = try FakeOAuthProvider()
        try await provider.start()
        defer { provider.stop() }
        let fake = ["auth_url": provider.url("authorize"), "token_url": provider.url("token")]
        let browser: (URL) -> Void = { url in Task { _ = try? await URLSession.shared.data(from: url) } }
        func question(_ setup: RemoteSetup) -> RcloneConfigStep? {
            if case .question(let step) = setup.phase { step } else { nil }
        }
        var finished: [String] = []

        // Paylaşılan Google istemci kimliği: rclone uyarır, varsayılan yanıt Hayır; Hayır'dan sonra kendi kimliği sorulur.
        let shared = RemoteSetup(name: "Paylaşılan", profile: .googleDrive, client: client, settings: fixture.settings, openURL: browser)
        shared.start(parameters: fake)
        #expect(await until { question(shared)?.option == "config_shared_client_id" })
        let warning = try #require(question(shared))
        #expect(warning.defaultValue == "false" && warning.isClientIDStep)
        #expect(warning.help.contains("being retired"))
        #expect(fixture.settings.setupQuestion(warning).detail == fixture.settings.t(.setupSharedClientIDDetail))
        shared.answer("false")
        #expect(await until { question(shared)?.option == "client_id" })
        await shared.cancel()
        #expect(try await client.remotes().isEmpty)

        // OneDrive: drive'lar listelenemez → rclone hatayı gösterip drive kimliği sorusuna geçer (bitmiş sayılmaz).
        let onedrive = RemoteSetup(name: "OneDrive", profile: .oneDrive, client: client, settings: fixture.settings, openURL: browser)
        onedrive.onFinish = { finished.append("OneDrive") }
        onedrive.start(parameters: ["client_id": "x", "client_secret": "y"].merging(fake) { $1 })
        #expect(await until { question(onedrive)?.option == "config_type" })
        #expect(question(onedrive)?.isClientIDStep == false)
        #expect(try await client.call("config/get", ["name": "OneDrive"])["token"] != nil, "belirteç drive seçilmeden yazılır")
        onedrive.answer("onedrive")
        #expect(await until { question(onedrive)?.option == "config_driveid_fixed" })
        #expect(question(onedrive)?.error?.contains("Failed to query available drives") == true)
        // Vazgeçme: oturum açılmış ama drive seçilmemiş bağlantı silinir.
        await onedrive.cancel()
        #expect(try await client.remotes().isEmpty)

        // Google Drive: rclone akışı biter ama kök listelenemez → bağlantı silinir, neden gösterilir.
        let drive = RemoteSetup(name: "Drive", profile: .googleDrive, client: client, settings: fixture.settings, openURL: browser)
        drive.onFinish = { finished.append("Drive") }
        drive.start(parameters: ["client_id": "x", "client_secret": "y"].merging(fake) { $1 })
        #expect(await until { question(drive)?.option == "config_change_team_drive" })
        drive.answer("false")
        #expect(await until { if case .failed = drive.phase { true } else { false } })
        guard case .failed(let message) = drive.phase else { return }
        let prefix = try #require(fixture.settings.t(.setupVerifyFailed, "").split(separator: ":").first)
        #expect(message.hasPrefix(prefix) && message.contains("root directory"), "\(message)")
        #expect(try await client.remotes().isEmpty)
        #expect(finished.isEmpty)
    }

    /// Kayıtlarda girilecek yönlendirme adresleri paketteki rclone'un gönderdikleriyle aynıdır ve verilen istemci kimliği
    /// sağlayıcıya iletilir. rclone'un 127.0.0.1:53682 adresi bir kez açılır, yönlendirme izlenmez (sağlayıcıya gidilmez).
    @Test func oauthRedirectsMatchTheBundledRclone() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let client = try await fixture.offlineRclone()
        for service in OAuthService.allCases {
            for backend in service.backends.sorted() {
                let name = "yonlendirme-\(service.rawValue)"
                let first = try await client.beginRemoteSetup(name: name, type: backend, parameters: [
                    "client_id": "kayit-\(service.rawValue)", "client_secret": "gizli", "project_number": "1",
                ])
                // Kendi istemci kimliği verilince ilk adım doğrudan tarayıcıdır (paylaşılan istemci sorusu yok).
                #expect(first.option == "config_is_local", "\(backend): \(first.option ?? "-")")
                let signIn = Task {
                    try await client.continueRemoteSetup(name: name, state: first.state, result: "true",
                                                         parameters: ["config_auth_no_browser": "true"], timeout: 60)
                }
                var local: URL?
                for _ in 0..<100 where local == nil {
                    local = try? await client.oauthURL()
                    if local == nil { try? await Task.sleep(for: .milliseconds(100)) }
                }
                let authURL = try #require(local, "\(backend)")
                let (_, response) = try await URLSession.shared.data(from: authURL, delegate: NoRedirects())
                let location = try #require((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location"))
                let query = URLComponents(string: location)?.queryItems ?? []
                #expect(query.first { $0.name == "redirect_uri" }?.value == service.redirectURI, "\(backend): \(location)")
                #expect(query.first { $0.name == "client_id" }?.value == "kayit-\(service.rawValue)")
                try await client.stopOAuth()
                _ = try? await signIn.value
                try await client.deleteRemote(name)
            }
        }
        #expect(try await client.remotes().isEmpty)
    }

    /// Hizmetin Descarcator kaydı varken yeni bağlantı o kayıtla açılır: rclone paylaşılan Google istemcisi sorusunu
    /// sormaz, sağlayıcı Descarcator'ın istemci kimliğini görür.
    @Test func newRemotesUseDescarcatorsClientWithoutTheSharedClientQuestion() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let client = try await fixture.offlineRclone()
        let provider = try FakeOAuthProvider()
        try await provider.start()
        defer { provider.stop() }
        let fake = ["auth_url": provider.url("authorize"), "token_url": provider.url("token")]
        let registrations = OAuthRegistrations(clients: [.google: OAuthClient(id: "descarcator-test", secret: "descarcator-gizli")])
        let draft = ConnectionDraft(name: "Drive", profile: .googleDrive)
        #expect(draft.usesDescarcatorClient(registrations))
        var options: [String] = []
        let setup = RemoteSetup(name: "Drive", profile: .googleDrive, usesDescarcatorClient: true, client: client,
                                settings: fixture.settings) { url in Task { _ = try? await URLSession.shared.data(from: url) } }
        var finished = false
        setup.onFinish = { finished = true }
        setup.verify = { _ in }
        setup.start(parameters: draft.parameters(using: registrations).merging(fake) { $1 })
        #expect(await until {
            if case .question(let step) = setup.phase, let option = step.option, options.last != option { options.append(option) }
            if case .question(let step) = setup.phase { return step.option == "config_change_team_drive" }
            return false
        })
        #expect(!options.contains("config_shared_client_id") && !options.contains("client_id"))
        setup.answer("false")
        #expect(await until { finished })
        #expect(provider.log.clientIDs == ["descarcator-test"])
        let section = try await client.section("Drive")
        #expect(section["client_id"] == "descarcator-test" && section["client_secret"] == "descarcator-gizli")
        #expect(try await client.remotes().first?.usesDescarcatorClient(registrations) == true)
    }

    /// rclone'un paylaşılan istemcisini kullanan bağlantı tek tıkla Descarcator'ın istemcisine geçer; vazgeçilir ya da
    /// yeni oturum denenemezse bağlantı tıpatıp önceki hâline döner (silinmez), Yeniden Dene baştan başlar.
    @Test func existingRemotesSignInAgainWithDescarcatorsClient() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let client = try #require(await model.rclone.client)
        let provider = try FakeOAuthProvider()
        try await provider.start()
        defer { provider.stop() }
        let fake = ["auth_url": provider.url("authorize"), "token_url": provider.url("token")]
        let oldToken = #"{"access_token":"eski","token_type":"Bearer","refresh_token":"eski-yenileme","expiry":"2026-01-01T00:00:00Z"}"#
        try await client.createRemote(name: "Paylaşılan", type: "drive", parameters: fake.merging(["token": oldToken]) { $1 })
        await model.refreshRemotes()
        let shared = try #require(model.remotes.first)
        #expect(shared.usesRcloneSharedClient && model.canReauthorize(shared))
        #expect(!model.offersDescarcatorClient(shared), "kayıt yokken geçiş önerilmez")
        model.oauthRegistrations = OAuthRegistrations(clients: [.google: OAuthClient(id: "descarcator-test", secret: "descarcator-gizli")])
        #expect(model.offersDescarcatorClient(shared))

        var verifications = 0
        var failsVerification = false
        model.configureSetup = { setup in
            setup.verify = { _ in
                verifications += 1
                if failsVerification { throw RPCError.engine("directory not found") }
            }
        }
        let browser: (URL) -> Void = { url in Task { _ = try? await URLSession.shared.data(from: url) } }
        func teamDriveQuestion() -> Bool {
            if case .question(let step) = model.remoteSetup?.phase { step.option == "config_change_team_drive" } else { false }
        }
        func section() async -> [String: String] { (try? await client.section("Paylaşılan")) ?? [:] }

        let original = await section()

        // Vazgeçme: Descarcator'ın istemci kimliği hemen yazılır; oturum beklerken vazgeçilince bölüm tıpatıp eski hâli.
        model.openURL = { _ in }
        await model.beginReauthorization("Paylaşılan")
        #expect(model.newConnectionRequest != nil && model.remoteSetup?.mode.isReauthorization == true)
        #expect(model.remoteSetup?.usesDescarcatorClient == true)
        #expect(await until { if case .browser(_?) = model.remoteSetup?.phase { true } else { false } })
        #expect(await section()["client_id"] == "descarcator-test")
        await model.refreshRemotes()
        #expect(model.remotes.map(\.name) == ["Paylaşılan"], "yeniden oturum açılan bağlantı listede kalır")
        model.cancelRemoteSetup()
        await model.awaitSetupCleanup("Paylaşılan")
        #expect(await section() == original, "vazgeçilince bağlantı önceki hâline dönmeli")
        #expect(try await client.oauthURL() == nil)
        model.newConnectionRequest = nil

        // Tek tık: "Already have a token - refresh?" kendiliğinden yanıtlanır; yeni belirteç Descarcator'ın istemcisiyle.
        model.openURL = browser
        await model.beginReauthorization("Paylaşılan")
        #expect(await until(teamDriveQuestion))
        model.remoteSetup?.answer("false")
        #expect(await until { model.remoteSetup == nil && model.newConnectionRequest == nil })
        #expect(verifications == 1)
        #expect(provider.log.clientIDs == ["descarcator-test"])
        let reauthorized = await section()
        #expect(reauthorized["client_id"] == "descarcator-test" && reauthorized["client_secret"] == "descarcator-gizli")
        #expect(reauthorized["token"]?.contains("sahte-erisim-1") == true)
        #expect(reauthorized["auth_url"] == fake["auth_url"] && reauthorized["type"] == "drive")
        #expect(model.remotes.first?.usesDescarcatorClient(model.oauthRegistrations) == true)
        #expect(!model.offersDescarcatorClient(try #require(model.remotes.first)))
        #expect(model.shownToasts.last == fixture.settings.t(.toastReauthorized, "Paylaşılan"))

        // Yeni oturum denenemez (kök listelenemez) → önceki belirteç geri yazılır, neden gösterilir; Yeniden Dene baştan başlar.
        failsVerification = true
        await model.beginReauthorization("Paylaşılan")
        #expect(await until(teamDriveQuestion))
        model.remoteSetup?.answer("false")
        let prefix = try #require(fixture.settings.t(.setupReauthVerifyFailed, "").split(separator: ":").first)
        #expect(await until { if case .failed(let message) = model.remoteSetup?.phase { message.hasPrefix(prefix) } else { false } })
        #expect(await section() == reauthorized)
        failsVerification = false
        model.retryRemoteSetup()
        #expect(await until(teamDriveQuestion))
        model.remoteSetup?.answer("false")
        #expect(await until { model.remoteSetup == nil })
        #expect(await section()["token"]?.contains("sahte-erisim-3") == true)
        #expect(provider.log.clientIDs == Array(repeating: "descarcator-test", count: 3))
        #expect(try await client.remotes().map(\.name) == ["Paylaşılan"])
    }

    /// Bağlantı düzenleme (⌘E), ad değiştirme, çoğaltma, başlangıç klasörü ve anonim FTP; testin başlattığı yerel FTP
    /// sunucularıyla (`rclone serve ftp`, yalnızca 127.0.0.1).
    @Test func connectionsAreEditedRenamedAndDuplicated() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let client = try #require(await model.rclone.client)
        let served = fixture.root.appendingPathComponent("ftp", isDirectory: true)
        try FileManager.default.createDirectory(at: served.appendingPathComponent("Belgeler"), withIntermediateDirectories: true)
        try Data("merhaba".utf8).write(to: served.appendingPathComponent("Belgeler/not.txt"))
        let port = try await fixture.serveFTP(served, user: "berk", password: "test-parolasi").port
        let anonymousPort = try await fixture.serveFTP(served).port
        func lists(_ name: String, _ path: String = "Belgeler") async -> Bool {
            (try? await client.list(RemoteConnection(name: name, type: "ftp"), path: path).contains { $0.name == "not.txt" }) == true
        }

        // Yeni bağlantı başlangıç klasöründe açılır; parola gizlenerek yazılır.
        let draft = ConnectionDraft(name: "ftp-sunucu", profile: .ftp,
                                    values: [.host: "127.0.0.1", .port: String(port), .user: "berk", .password: "test-parolasi"],
                                    startFolder: "/Belgeler/")
        try await model.saveConnection(draft, mode: .new)
        #expect(model.mainBrowser.browser?.path == "Belgeler" && fixture.settings.startFolder(for: "ftp-sunucu") == "Belgeler")
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.entries.map(\.name) == ["not.txt"] })
        let stored = try await client.section("ftp-sunucu")
        #expect(stored["pass"]?.isEmpty == false && stored["pass"] != "test-parolasi")

        // Düzenleme: değerler okunur, parola gösterilmez; ad değişir, parola boş bırakılır (değişmez).
        await model.beginEditConnection("ftp-sunucu")
        let request = try #require(model.newConnectionRequest)
        guard case .edit(let previous, let section) = request.mode else {
            Issue.record("düzenleme sayfası açılmadı")
            return
        }
        #expect(previous == "ftp-sunucu" && request.draft.values[.host] == "127.0.0.1" && request.draft.values[.password] == nil)
        #expect(request.draft.startFolder == "Belgeler" && request.draft.profile == .ftp)
        var edited = request.draft
        edited.name = "ftp-yeni"
        #expect(edited.problems(existingNames: [], keeping: section).isEmpty)
        try await model.saveConnection(edited, mode: request.mode)
        model.newConnectionRequest = nil
        #expect(model.remotes.map(\.name) == ["ftp-yeni"])
        #expect(try await client.section("ftp-yeni")["pass"] == stored["pass"])
        #expect(fixture.settings.startFolder(for: "ftp-yeni") == "Belgeler" && fixture.settings.remoteStartFolders["ftp-sunucu"] == nil)
        #expect(model.sidebarSelection == .remote("ftp-yeni"))
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.remote.name == "ftp-yeni" && model.mainBrowser.browser?.entries.map(\.name) == ["not.txt"] })

        // Yazılan parola rclone'da gizlenir: yanlış parolayla listelenemez, doğrusuyla listelenir.
        var password = try #require(ConnectionDraft.editing(name: "ftp-yeni", section: try await client.section("ftp-yeni"),
                                                            startFolder: "Belgeler"))
        password.values[.password] = "yanlis"
        try await model.saveConnection(password, mode: .edit(name: "ftp-yeni", section: try await client.section("ftp-yeni")))
        #expect(!(await lists("ftp-yeni")))
        password.values[.password] = "test-parolasi"
        try await model.saveConnection(password, mode: .edit(name: "ftp-yeni", section: try await client.section("ftp-yeni")))
        #expect(await lists("ftp-yeni"))
        #expect(try await client.section("ftp-yeni")["pass"] != "test-parolasi")

        // Süren aktarım varken ad değişmez; duraklatılınca değişir, aktarım yeni adla sürer.
        try Data(repeating: 3, count: 6_000_000).write(to: served.appendingPathComponent("Belgeler/buyuk.bin"))
        fixture.settings.downloadLimitKB = 300
        fixture.settings.uploadLimitKB = 300
        model.applyEngineSettings()
        await model.reloadBrowser()
        model.download([try #require(model.mainBrowser.browser?.entries.first { $0.name == "buyuk.bin" })])
        #expect(await waitUntil(model) { model.transfers.contains { $0.name == "buyuk.bin" && $0.status == .downloading } })
        let id = try #require(model.transfers.first { $0.name == "buyuk.bin" }?.id)
        #expect(model.hasActiveTransfers(on: "ftp-yeni"))
        var renamed = try #require(ConnectionDraft.editing(name: "ftp-son", section: try await client.section("ftp-yeni")))
        await #expect(throws: ConnectionChangeError.transfersActive) {
            try await model.saveConnection(renamed, mode: .edit(name: "ftp-yeni", section: try await client.section("ftp-yeni")))
        }
        model.pause([id])
        #expect(await waitUntil(model) { model.transfer(id)?.status == .paused })
        renamed.startFolder = ""
        try await model.saveConnection(renamed, mode: .edit(name: "ftp-yeni", section: try await client.section("ftp-yeni")))
        #expect(model.remotes.map(\.name) == ["ftp-son"] && model.mainBrowser.browser?.path == "")
        #expect(model.transfer(id)?.source?.hasPrefix("ftp-son:") == true)
        fixture.settings.downloadLimitKB = 0
        fixture.settings.uploadLimitKB = 0
        model.applyEngineSettings()
        model.resume([id])
        #expect(await waitUntil(model, timeout: 60) { model.transfer(id)?.status == .completed })

        // Çoğaltma: ayarlar ve gizlenmiş parola yeni adla kopyalanır.
        await model.beginDuplicateConnection("ftp-son")
        let copy = try #require(model.newConnectionRequest)
        guard case .duplicate = copy.mode else {
            Issue.record("çoğaltma sayfası açılmadı")
            return
        }
        #expect(copy.draft.name == "ftp-son 2")
        try await model.saveConnection(copy.draft, mode: copy.mode)
        model.newConnectionRequest = nil
        #expect(try await client.section("ftp-son 2")["pass"] == client.section("ftp-son")["pass"])
        #expect(await lists("ftp-son 2"))
        #expect(model.sidebarSelection == .remote("ftp-son 2"))

        // Anonim FTP: sunucu yalnızca "anonymous" kullanıcısını kabul eder.
        let anonymous = ConnectionDraft(name: "anonim", profile: .ftp, values: [.host: "127.0.0.1", .port: String(anonymousPort)],
                                        isAnonymous: true)
        try await model.saveConnection(anonymous, mode: .new)
        #expect(try await client.section("anonim")["user"] == "anonymous")
        #expect(await lists("anonim"))
        var named = try #require(ConnectionDraft.editing(name: "anonim", section: try await client.section("anonim")))
        #expect(named.isAnonymous)
        named.isAnonymous = false
        named.values[.user] = "berk"
        named.values[.password] = "test-parolasi"
        try await model.saveConnection(named, mode: .edit(name: "anonim", section: try await client.section("anonim")))
        #expect(!(await lists("anonim")), "adı olan kullanıcı bu sunucuda reddedilir")

        // Tarayıcıda oturum açılan bağlantı çoğaltılınca belirteç kopyalanmaz: aynı istemciyle yeni oturum açılır.
        try await client.createRemote(name: "drive-kendi", type: "drive", parameters: [
            "client_id": "kendi-kimlik", "client_secret": "kendi-gizli", "token": #"{"access_token":"x","token_type":"Bearer"}"#,
        ])
        await model.refreshRemotes()
        await model.beginDuplicateConnection("drive-kendi")
        let signIn = try #require(model.newConnectionRequest)
        #expect(signIn.mode == .new && signIn.draft.profile == .googleDrive && signIn.draft.name == "drive-kendi 2")
        #expect(signIn.draft.values[.clientID] == "kendi-kimlik" && signIn.draft.values[.clientSecret] == "kendi-gizli")
        model.newConnectionRequest = nil

        // Kaldırılan bağlantının başlangıç klasörü ayarlardan silinir.
        fixture.settings.setStartFolder("Belgeler", for: "ftp-son 2")
        model.requestRemoveConnection("ftp-son 2")
        let remove = try #require(model.alert?.action)
        remove()
        #expect(await until { !model.remotes.contains { $0.name == "ftp-son 2" } })
        #expect(fixture.settings.remoteStartFolders["ftp-son 2"] == nil)
    }

    /// Bağlantıyı kesme (⌘Y): tarayıcı oturumu biter ve rclone yalnızca bu bağlantının arka ucunu bırakır; sunucu tarafındaki
    /// FTP bağlantıları kapanır (sunucu sürecinin uçları `lsof` ile sayılır), başka bir bağlantının oturumu ve arka ucu
    /// kalır. Boştaki FTP bağlantılarını rclone 2 sn'de kendisi kapattığı için (madde 531, `--ftp-idle-timeout`) öteki
    /// bağlantının arka ucunun bırakılmadığı uç sayısından değil rclone'un arka uç önbelleğinden okunur (`fscache/entries`;
    /// `fscache/clear` onu da boşaltırdı). Süren aktarımlar sorulmadan kesilmez: sürerlerse bağlantı onlar bitince kapanır,
    /// duraklatılırlarsa hemen.
    @Test func disconnectClosesOnlyThatRemotesConnections() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let served = fixture.root.appendingPathComponent("ftp", isDirectory: true)
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: true)
        try Data("merhaba".utf8).write(to: served.appendingPathComponent("not.txt"))
        try Data(repeating: 5, count: 4_000_000).write(to: served.appendingPathComponent("buyuk.bin"))
        let (server, port) = try await fixture.serveFTP(served, user: "berk", password: "test-parolasi")
        let (otherServer, otherPort) = try await fixture.serveFTP(served)
        func open(_ process: EngineProcess, _ port: UInt16) async -> Int { await fixture.connections(to: port, from: process.pid) ?? -1 }
        func throttle(_ limit: Int) async {
            fixture.settings.downloadLimitKB = limit
            fixture.settings.uploadLimitKB = limit
            model.applyEngineSettings()
            // Sınır rclone'a arka planda ulaşır: indirme ondan önce başlarsa tam takımın yükünde sınırsız bitiyor ve "Sürsünler"
            // adımı onu bitmiş buluyordu (roadmap 74). rclone sınırı bildirene kadar beklenir.
            let expected: Int64 = limit > 0 ? Int64(limit) * 1_000 : -1
            let deadline = Date().addingTimeInterval(15)
            while Date() < deadline, (try? await model.rclone.client?.bandwidth().download) != expected {
                try? await Task.sleep(for: .milliseconds(50))
            }
            #expect((try? await model.rclone.client?.bandwidth().download) == expected, "rclone sınırı \(limit) KB/sn almadı")
        }
        func browse(_ name: String) async -> Bool {
            model.sidebarSelection = .remote(name)
            model.reconnect(name)
            return await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.remote.name == name && model.mainBrowser.browser?.entries.count == 2 }
        }

        try await model.saveConnection(ConnectionDraft(name: "ftp", profile: .ftp, values: [
            .host: "127.0.0.1", .port: String(port), .user: "berk", .password: "test-parolasi",
        ]), mode: .new)
        try await model.saveConnection(ConnectionDraft(name: "diger", profile: .ftp, values: [.host: "127.0.0.1", .port: String(otherPort)],
                                                       isAnonymous: true), mode: .new)
        #expect(await browse("diger"))
        #expect(await browse("ftp"))
        #expect(await waitUntilAwaiting(model, timeout: 10) {
            let mine = await open(server, port), other = await open(otherServer, otherPort)
            return mine >= 1 && other >= 1
        })
        #expect(model.openSessions == ["ftp", "diger"] && model.disconnectTarget() == "ftp")

        // Aktarım yok, onay kapalı: hemen kesilir; yalnızca bu sunucunun bağlantıları kapanır.
        model.requestDisconnect()
        #expect(await waitUntilAwaiting(model, timeout: 10) { await open(server, port) == 0 })
        #expect(model.mainBrowser.browser == nil && model.mainBrowser.disconnectedRemote == "ftp" && model.alert == nil)
        #expect(!model.openSessions.contains("ftp") && model.disconnectTarget() == nil)
        let otherBackends = try await model.rclone.client?.call("fscache/entries")["entries"]?.int ?? 0
        #expect(otherBackends >= 1 && model.openSessions.contains("diger"), "başka bağlantının oturumu ve arka ucu kalır")

        // Bağlan: oturum yeniden açılır. "Bağlantıyı kesmeden önce sor" açıkken önce onay istenir.
        #expect(await browse("ftp"))
        #expect(await waitUntilAwaiting(model, timeout: 10) {
            let count = await open(server, port)
            return count >= 1 && model.openSessions.contains("ftp")
        })
        fixture.settings.confirmDisconnect = true
        model.requestDisconnect("ftp")
        let confirmation = try #require(model.alert)
        #expect(confirmation.secondaryAction == nil && model.mainBrowser.browser != nil)
        let confirm = try #require(confirmation.action)
        model.alert = nil
        confirm()
        #expect(await waitUntilAwaiting(model, timeout: 10) {
            let count = await open(server, port)
            return count == 0 && model.mainBrowser.browser == nil
        })
        fixture.settings.confirmDisconnect = false

        // Süren aktarım, "Sürsünler": aktarım biter, bağlantı ancak sonra kapanır.
        #expect(await browse("ftp"))
        await throttle(400)
        model.download([try #require(model.mainBrowser.browser?.entries.first { $0.name == "buyuk.bin" })])
        #expect(await waitUntil(model) { model.transfers.contains { $0.name == "buyuk.bin" && $0.status == .downloading } })
        let kept = try #require(model.transfers.first { $0.name == "buyuk.bin" }?.id)
        model.requestDisconnect("ftp")
        let question = try #require(model.alert)
        #expect(question.secondaryAction != nil)
        let keepRunning = try #require(question.action)
        model.alert = nil
        keepRunning()
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser == nil && model.pendingDisconnects.contains("ftp") })
        let keptDownloading = model.transfer(kept)?.status == .downloading
        let keptOpen = await open(server, port)
        #expect(keptDownloading && keptOpen >= 1, "aktarım sürerken bağlantı açık kalır")
        #expect(model.openSessions.contains("ftp"))
        await throttle(0)
        #expect(await waitUntil(model, timeout: 60) { model.transfer(kept)?.status == .completed })
        #expect(await waitUntilAwaiting(model, timeout: 10) {
            let count = await open(server, port)
            return count == 0 && !model.pendingDisconnects.contains("ftp")
        })
        #expect(!model.openSessions.contains("ftp"))

        // "Duraklat ve Bağlantıyı Kes": aktarım duraklatılır (sonra sürdürülebilir), bağlantı hemen kapanır.
        #expect(await browse("ftp"))
        await throttle(400)
        model.download([try #require(model.mainBrowser.browser?.entries.first { $0.name == "buyuk.bin" })])
        // İlk indirme bitti: aynı ad sorulur, ikisi de tutulur.
        model.resolveSameName(try #require(model.mainBrowser.sameNameRequest), choice: .keepBoth)
        #expect(await waitUntil(model) { model.transfers.contains { $0.name == "buyuk.bin" && $0.id != kept && $0.status == .downloading } })
        let stopped = try #require(model.transfers.first { $0.name == "buyuk.bin" && $0.id != kept }?.id)
        #expect(model.openSessions.contains("diger"), "başka bağlantının oturumu açık kalır")
        model.requestDisconnect("ftp")
        let stop = try #require(model.alert?.secondaryAction)
        model.alert = nil
        stop()
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser == nil && model.transfer(stopped)?.status == .paused })
        // rclone işi durunca (en çok 30 sn beklenir) arka uç bırakılır ve oturum kapanır.
        #expect(await waitUntil(model, timeout: 60) { !model.openSessions.contains("ftp") && model.pendingDisconnects.isEmpty })
        #expect(model.transfer(stopped).map(AppModel.canResume) == true)
        // Bağlantı çoğu zaman hemen kapanır. Aktarım rclone dosyayı açarken duraklatıldıysa rclone o bağlantıyı bırakılmış
        // arka uca sonradan geri koyabilir; o zaman rclone'un boşta kalma süresiyle (1 dk) kapanır.
        #expect(await waitUntilAwaiting(model, timeout: 90) { await open(server, port) == 0 })
        await throttle(0)
    }

    /// Yeni bağlantı türleri yapılandırmaya rclone'un seçenek adlarıyla yazılır (parolalar gizlenir) ve yazılan bölümden
    /// yeniden tanınır; iCloud Drive ve Proton Drive adım adım kurulur, sunucuya ulaşılamazsa bağlantı kalmaz. İnternete
    /// çıkamayan bir rclone kullanılır: her istek kapalı bir yerel vekil kapısında hemen hata verir.
    @Test func moreConnectionTypesAreCreatedOffline() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let client = try await fixture.offlineRclone()
        let key = fixture.root.appendingPathComponent("hizmet-hesabi.json").path
        let drafts = [
            ConnectionDraft(name: "b2", profile: .backblazeB2, values: [.account: "0012ab", .key: "K001xyz"]),
            ConnectionDraft(name: "azure", profile: .azureBlob, values: [.account: "hesap", .key: "YW5haHRhcg=="]),
            ConnectionDraft(name: "azure-sas", profile: .azureBlobSAS, values: [.sasURL: "https://hesap.blob.core.windows.net/k?sv=1&sig=x"]),
            ConnectionDraft(name: "keystone2", profile: .swiftKeystone2, values: [.authURL: "https://ks.example/v2.0", .user: "u", .key: "k"]),
            ConnectionDraft(name: "keystone3", profile: .swiftKeystone3, values: [.authURL: "https://ks.example/v3", .user: "u", .key: "k",
                                                                                 .domain: "Default", .tenantDomain: "Default"]),
            ConnectionDraft(name: "rackspace", profile: .rackspaceUS, values: [.user: "u", .key: "k"]),
            ConnectionDraft(name: "files", profile: .filesCom, values: [.site: "ornek", .user: "u", .password: "test-parolasi"]),
            ConnectionDraft(name: "gcs", profile: .googleCloudStorageServiceAccount, values: [.serviceAccountFile: key, .projectNumber: "1"]),
        ]
        for draft in drafts {
            try await client.createRemote(name: draft.name, type: draft.kind.backend, parameters: draft.parameters)
            let section = try await client.section(draft.name)
            #expect(section["type"] == draft.kind.backend, "\(draft.name)")
            for (name, value) in draft.parameters where name != "password" { #expect(section[name] == value, "\(draft.name): \(name)") }
            #expect(ConnectionProfile.matching(type: draft.kind.backend, values: section) == draft.profile, "\(draft.name)")
        }
        let files = try await client.section("files")
        #expect(files["password"]?.isEmpty == false && files["password"] != "test-parolasi", "Files.com parolası gizlenmeli")

        // iCloud Drive: rclone bağlantıyı oluştururken Apple'da oturum açar; ulaşılamayınca hata gösterilir, bağlantı kalmaz.
        let icloudDraft = ConnectionDraft(name: "iCloud", profile: .iCloudDrive, values: [.appleID: "a@example.com", .password: "x"])
        let icloud = RemoteSetup(name: "iCloud", profile: .iCloudDrive, client: client, settings: fixture.settings) { _ in }
        icloud.start(parameters: icloudDraft.parameters)
        #expect(await until { if case .failed = icloud.phase { true } else { false } })
        #expect(try await client.remotes().contains { $0.name == "iCloud" } == false)

        // Proton Drive: bölüm yazılır, oturum ilk listelemede açılır; kök listelenemezse bağlantı silinir.
        let protonDraft = ConnectionDraft(name: "Proton", profile: .protonDrive, values: [.user: "berk", .password: "x", .twoFactor: "123456"])
        let proton = RemoteSetup(name: "Proton", profile: .protonDrive, client: client, settings: fixture.settings) { _ in }
        proton.start(parameters: protonDraft.parameters)
        let prefix = try #require(fixture.settings.t(.setupVerifyFailed, "").split(separator: ":").first)
        #expect(await until { if case .failed(let message) = proton.phase { message.hasPrefix(prefix) } else { false } })
        #expect(try await client.remotes().contains { $0.name == "Proton" } == false)
        #expect(fixture.settings.setupQuestion(RcloneConfigStep(state: "2fa", option: "config_2fa")).title == fixture.settings.t(.fieldTwoFactor))
    }

    /// S3 ve Google Cloud Storage'ın yeni yüklemeler için varsayılanları yapılandırmaya rclone'un seçenek adlarıyla yazılır ve
    /// düzenlemede okunur; Yeni Bağlantı sayfasının önerileri tek bir `config/providers` çağrısıyla gelir.
    @Test func uploadDefaultsAreWrittenAndSuggested() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let client = try await fixture.offlineRclone()
        let aws = ConnectionDraft(name: "aws", profile: .amazonS3, values: [
            .accessKey: "AK", .secretKey: "SK", .region: "eu-west-1", .bucketLocation: "eu-west-1", .storageClass: "GLACIER_IR",
            .serverSideEncryption: "AES256", .acl: "private", .bucketACL: "private",
        ])
        let gcs = ConnectionDraft(name: "gcs", profile: .googleCloudStorageServiceAccount, values: [
            .serviceAccountFile: fixture.root.appendingPathComponent("anahtar.json").path, .bucketLocation: "europe-west1",
            .storageClass: "NEARLINE", .acl: "projectPrivate", .bucketACL: "private",
        ])
        for draft in [aws, gcs] {
            try await client.createRemote(name: draft.name, type: draft.kind.backend, parameters: draft.parameters)
            let section = try await client.section(draft.name)
            for (name, value) in draft.parameters where name != "secret_access_key" { #expect(section[name] == value, "\(draft.name): \(name)") }
            let edited = try #require(ConnectionDraft.editing(name: draft.name, section: section))
            for field in draft.profile.fields where field.isUploadDefault { #expect(edited.values[field] == draft.values[field], "\(field)") }
        }
        let gcsSection = try await client.section("gcs")
        #expect(gcsSection["object_acl"] == "projectPrivate" && gcsSection["location"] == "europe-west1")

        let model = fixture.model
        await model.launch()
        await model.loadS3Hints()
        #expect(model.s3Hints["AWS"]?.suggestions["storage_class"]?.isEmpty == false)
        #expect(model.s3Hints["Wasabi"]?.options.contains("server_side_encryption") == false)
        #expect(model.gcsHints["location"]?.contains { $0.value == "europe-west1" } == true)
    }

    /// Bu ağda: sunucu çıkmazsa "Aranıyor…" bir süre sonra "Sunucu bulunamadı" olur; durdurunca ya da yeniden başlayınca
    /// sıfırlanır. Gerçek tarayıcı açılmaz (yerel ağ izni istenmez): yalnızca zamanlayıcı denenir.
    @Test func nearbySearchSaysNothingWasFoundAfterAWhile() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let interval = AppModel.nearbyQuietInterval
        AppModel.nearbyQuietInterval = .milliseconds(100)
        defer { AppModel.nearbyQuietInterval = interval }

        model.scheduleNearbyQuietNotice()
        #expect(!model.nearbySearchIsQuiet, "önce Aranıyor… gösterilir")
        try await Task.sleep(for: .milliseconds(400))
        #expect(model.nearbySearchIsQuiet, "sunucu çıkmadı: Sunucu bulunamadı")

        // Yeniden başlayınca yeniden "Aranıyor…"; durdurunca sıfırlanır ve bekleyen zamanlayıcı bir şey değiştirmez.
        model.scheduleNearbyQuietNotice()
        #expect(!model.nearbySearchIsQuiet)
        model.stopNearbyDiscovery()
        try await Task.sleep(for: .milliseconds(400))
        #expect(!model.nearbySearchIsQuiet)
        #expect(fixture.settings.t(.nearbyNoneFound) != fixture.settings.t(.nearbySearching))
    }

    /// Bu ağda (Bonjour): seçilen sunucunun adresi çözülür ve bağlantı sayfası sunucu, kapı ve boş bir adla dolu açılır;
    /// çözülemezse neden gösterilir. Yerel ağ taranmaz: çözümleme testte değiştirilir.
    @Test func nearbyServersOpenAPrefilledConnectionSheet() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        #expect(!fixture.settings.discoverNearbyServers, "tarama kullanıcı açınca başlar")
        model.remotesForPreview([RemoteConnection(name: "Ev NAS", type: "sftp")])
        var asked: [String] = []
        model.resolveNearby = { server in
            asked.append(server.name)
            return ResolvedServer(host: "nas.local", port: 2222)
        }
        await model.openNearby(NearbyServer(name: "Ev NAS", type: .sftp))
        #expect(asked == ["Ev NAS"])
        let request = try #require(model.newConnectionRequest)
        #expect(request.mode == .new && request.draft.profile == .sftp && request.draft.name == "Ev NAS 2")
        #expect(request.draft.values[.host] == "nas.local" && request.draft.values[.port] == "2222")
        model.newConnectionRequest = nil

        model.resolveNearby = { _ in throw BonjourResolver.Failure.timedOut }
        await model.openNearby(NearbyServer(name: "Kayıp", type: .smb))
        #expect(model.newConnectionRequest == nil)
        #expect(model.alert?.message == fixture.settings.t(.nearbyResolveFailed, "Kayıp"))
        model.nearbyForPreview([NearbyServer(name: "x", type: .ftp)])
        model.stopNearbyDiscovery()
        #expect(model.nearbyServers.isEmpty)
    }

    /// Paylaşım bağlantısı: yalnızca `PublicLink` destekleyen arka uçlarda sunulur (yerel bir S3 sunucusunda evet, takma ad
    /// bağlantısında hayır; imzalı bağlantılar klasörlere verilmez). Ön imzalı adres istenen süreyi taşır, panoya kopyalanır
    /// ve dosyayı gerçekten indirir. Her şey 127.0.0.1'de kalır (`rclone serve s3`).
    @Test func shareLinksAreCreatedForBackendsThatSupportThem() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let client = try #require(await model.rclone.client)
        let served = fixture.root.appendingPathComponent("s3", isDirectory: true)
        try FileManager.default.createDirectory(at: served.appendingPathComponent("kova"), withIntermediateDirectories: true)
        try Data("merhaba".utf8).write(to: served.appendingPathComponent("kova/rapor.txt"))
        // rclone serve s3 kısa anahtarları kabul etmez; bunlar yalnızca bu test sunucusunun anahtarlarıdır.
        let (accessKey, secretKey) = ("DESCARCATORTEST0001", "descarcator-test-secret-key-0001")
        let port = try await fixture.serveS3(served, accessKey: accessKey, secretKey: secretKey)
        let s3 = ConnectionDraft(name: "yerel-s3", profile: try #require(ConnectionProfile.s3Providers.first { $0.s3Provider == "Rclone" }),
                                 values: [.accessKey: accessKey, .secretKey: secretKey, .endpoint: "http://127.0.0.1:\(port)"])
        try await client.createRemote(name: s3.name, type: s3.kind.backend, parameters: s3.parameters)
        let local = fixture.root.appendingPathComponent("yerel", isDirectory: true)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: local.appendingPathComponent("not.txt"))
        try await client.createRemote(name: "yerel", type: "alias", parameters: ["remote": local.path])
        await model.refreshRemotes()
        var copied: [String] = []
        model.copyText = { copied.append($0) }

        // Takma ad (yerel klasör) bağlantısı paylaşım bağlantısı vermez.
        model.sidebarSelection = .remote("yerel")
        model.selectRemote("yerel")
        #expect(await waitUntil(model, timeout: 15) { model.remoteFeatures["yerel"] != nil && model.mainBrowser.browser?.entries.count == 1 })
        #expect(!model.canShareLink(try #require(model.mainBrowser.browser?.entries.first)))

        model.sidebarSelection = .remote("yerel-s3")
        model.selectRemote("yerel-s3")
        #expect(await waitUntil(model, timeout: 15) { model.remoteFeatures["yerel-s3"]?.contains("PublicLink") == true })
        let bucket = try #require(model.mainBrowser.browser?.entries.first { $0.name == "kova" })
        #expect(!model.canShareLink(bucket), "ön imzalı bağlantı klasöre verilmez")
        model.navigate(to: "kova")
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.entries.map(\.name) == ["rapor.txt"] })
        let file = try #require(model.mainBrowser.browser?.entries.first)
        #expect(model.canShareLink(file))
        model.requestShareLink(file)
        let request = try #require(model.mainBrowser.shareLinkRequest)
        let before = Date()
        let link = try await model.createShareLink(request, expiry: .hour)
        #expect(link.url.host == "127.0.0.1" && link.url.path == "/kova/rapor.txt")
        #expect(URLComponents(url: link.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "X-Amz-Expires" }?.value == "3600")
        let expires = try #require(link.expires)
        #expect(abs(expires.timeIntervalSince(before.addingTimeInterval(3600))) < 120)
        #expect(copied == [link.url.absoluteString])
        let (data, response) = try await URLSession.shared.data(from: link.url)
        #expect((response as? HTTPURLResponse)?.statusCode == 200 && String(decoding: data, as: UTF8.self) == "merhaba")
        // Süresi seçilmeyen imzalı bağlantıyı rclone en çok 7 günle verir; gerçek süre adresten okunur.
        let longest = try await model.createShareLink(request, expiry: nil)
        #expect(longest.expires.map { abs($0.timeIntervalSinceNow - 604_800) < 120 } == true)
    }

    /// rclone yarım dosya adını kaynaktan ve hedeften türetir: durdurulan iş bitmeden yeni iş başlarsa eski işin
    /// temizliği yeni işin `.partial` dosyasını siler ("chtimes … .partial: no such file or directory"). Duraklatıp
    /// hemen sürdürmek, eski iş bitene kadar yeni işi bekletmelidir.
    @Test func rclonePauseAndImmediateResumeKeepThePartialFile() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let server = fixture.root.appendingPathComponent("server", isDirectory: true)
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        let payload = Data((0..<12_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try payload.write(to: server.appendingPathComponent("parca.bin"))
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "sunucu", type: "alias", parameters: ["remote": server.path])
        await model.refreshRemotes()
        // Yerelden yerele kopyada rclone indirme sınırını tek başına uygulamaz: iki yön de sınırlanır (≈8 sn/iş).
        fixture.settings.downloadLimitKB = 1500
        fixture.settings.uploadLimitKB = 1500
        model.applyEngineSettings()
        model.sidebarSelection = .remote("sunucu")
        model.selectRemote("sunucu")
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.entries.count == 1 })
        model.download(try #require(model.mainBrowser.browser?.entries))
        #expect(await waitUntil(model) { model.transfers.contains { $0.name == "parca.bin" && $0.status == .downloading } })
        let id = try #require(model.transfers.first { $0.name == "parca.bin" }?.id)

        for _ in 0..<4 {
            #expect(await waitUntil(model, timeout: 20) { (model.transfer(id)?.completedBytes ?? 0) > 0 })
            model.pause([id])
            #expect(await waitUntil(model) { model.transfer(id)?.status == .paused })
            // Durdurma sürerken sürdürülür (aradaki bekleme yok).
            model.resume([id])
            #expect(await waitUntil(model) { model.transfer(id)?.status == .downloading })
        }
        fixture.settings.downloadLimitKB = 0
        fixture.settings.uploadLimitKB = 0
        model.applyEngineSettings()
        #expect(await waitUntil(model, timeout: 60) { model.transfer(id)?.status == .completed })
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("parca.bin")) == payload)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: fixture.downloads.path).filter { $0.hasSuffix(".partial") }
        #expect(leftovers.isEmpty)
    }

    @Test func engineFailureIsReportedAndRestartable() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        fixture.settings.setCustomEnginePath("/nonexistent/aria2c", for: .aria2)
        let model = fixture.model
        await model.launch()
        guard case .failed(let message) = model.engineStates[.aria2] else {
            Issue.record("aria2 başlamamalıydı")
            return
        }
        #expect(message.contains("aria2"))
        #expect(model.engineStates[.transmission]?.isRunning == true)
        // Bağlantı eklenemez ama uygulama çökmez; hata gösterilir.
        let failed = await model.add([try #require(LinkClassifier.classify("https://example.invalid/a"))], directory: fixture.downloads)
        #expect(failed.count == 1 && model.alert != nil)
        fixture.settings.setCustomEnginePath(vendoredEngine(.aria2)?.path, for: .aria2)
        await model.startEngine(.aria2)
        #expect(model.engineStates[.aria2]?.isRunning == true)
        await fixture.shutdown()
        for kind in EngineKind.allCases { #expect(model.engineStates[kind] != nil) }
    }
}

/// Ana pencere görünümleri ekran dışı bir pencerede çizilir: ortam nesnesi eksikliği ya da düzen çökmesi yakalanır.
/// DESCARCATOR_SNAPSHOT_DIR verilirse her çizim o klasöre PNG olarak da yazılır.
/// Madde 495: her dil kendi alt sürecinde (exit test) çizilir. Test sürecinde dil başına ~70 pencere çizmek tam koşuda ana
/// aktörü tutuyordu; vekil sunucu, kısayollar ve listeyi temizle gibi uygulama testleri bu sırada süre aşımına uğruyordu.
/// Diller sırayla (`.serialized`) çalışır: bu testin aynı anda en çok bir alt süreci çizer. `LayoutProcessSlots` yuvası
/// alınmaz: bu çizim önceden de düzen alt süreçleriyle aynı anda test sürecinde yapılıyordu (yük aynıdır); yuva alan her dil
/// düzen kuyruğunun sonuna düşüyor, son dil düzen testlerinden sonra başlıyor ve koşuyu ~80 sn uzatıyordu. Çizim çökerse
/// yalnızca alt süreç düşer; bekçi (`ChildWatchdog`) her pencereden sonra baştan sayar. Alt süreçte kaydedilen `#expect`
/// sorunları ve fırlatılan hatalar ana sürece iletilir.
@Suite(.serialized)
struct ViewRenderTests {
    private static let snapshotDirectory = ProcessInfo.processInfo.environment["DESCARCATOR_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }

    @Test(arguments: ["tr", "en", "ro"])
    func everyScreenRendersInEveryLanguage(code: String) async {
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [code = code as String] in
            // Takılan bir çizim testi bekletmez: süreç 97 koduyla biter (süre bir pencerenindir, `render` bekçiyi yeniden kurar).
            ChildWatchdog.arm(60)
            try await ViewRenderTests.renderEveryScreen(code: code)
            LayoutChild.finish(0)
        }
        LayoutChild.report(result)
    }

    @MainActor
    private static func render<V: View>(_ view: V, model: AppModel, settings: AppSettings, size: NSSize = NSSize(width: 1120, height: 700),
                                        name: String, appearance: NSAppearance.Name = .aqua) async {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: view.environment(model).environment(settings).background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = host
        // Madde 495: bekleme ana aktörü bırakır (iç içe `RunLoop.main.run(until:)` ana kuyruğu boşaltmaz). Çizim ve düzen
        // aynıdır, SwiftUI'nin ertelenen işleri beklemeler arasında çalışır.
        for _ in 0..<4 {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(100))
        }
        if let directory = Self.snapshotDirectory, let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("\(name).png"))
        }
        window.close()
        ChildWatchdog.progress()
    }

    /// Alt süreçte: `code` dilinde her ekranı sırayla çizer (sonraki çizimler öncekilerin model durumunu sürdürür).
    @MainActor
    static func renderEveryScreen(code: String) async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let settings = fixture.settings
        settings.language = AppLanguage(rawValue: code) ?? .tr
        let model = fixture.model
        model.engineStates = [.aria2: .running(version: "1.37.0"), .transmission: .running(version: "4.1.4"),
                              .rclone: .failed(message: settings.t(.engineStoppedUnexpectedly))]
        await render(ContentView(), model: model, settings: settings, name: "\(code)-welcome")
        // Hiç aktarım yokken başka bir süzgeç kendi boş hâlini gösterir (karşılama ekranı yalnızca "Tümü"nde).
        model.sidebarSelection = .filter(.paused)
        await render(ContentView(), model: model, settings: settings, name: "\(code)-empty-paused")
        model.sidebarSelection = .filter(.all)
        // "Bu ağda": tarama açık, bulunan sunucular (bundan sonraki ana pencere çizimlerinde de görünür).
        settings.discoverNearbyServers = true
        model.nearbyForPreview([NearbyServer(name: "Ev NAS", type: .smb), NearbyServer(name: "Yazıcı (FTP)", type: .ftp),
                                NearbyServer(name: "Ofis WebDAV diski uzun bir adla", type: .webdavs)])

        model.injectForPreview(Self.sampleTransfers(downloads: fixture.downloads))
        model.remotesForPreview([RemoteConnection(name: "ev-nas", type: "sftp"), RemoteConnection(name: "Drive", type: "drive")])
        model.selection = [TransferID(engine: .transmission, native: "abc")]
        model.isInspectorVisible = true
        await render(ContentView(), model: model, settings: settings, name: "\(code)-transfers")
        await render(ContentView(), model: model, settings: settings, name: "\(code)-transfers-dark", appearance: .darkAqua)
        // Eşleşmeyen arama: "… için sonuç yok" ve Aramayı Temizle.
        model.searchText = "fedora 45 beta"
        await render(ContentView(), model: model, settings: settings, name: "\(code)-empty-search")
        model.searchText = ""
        // Grup 11: etiketler kenar çubuğunda, ada göre sıralı liste, sık satırlar ve parça çubuklu satırlar, etiket seçimi,
        // Ayarlar › Aktarımlar'daki gruplar.
        let labelled = WindowLayoutHarness.labelledTransfers()
        model.injectForPreview(labelled)
        settings.labelGroups = [LabelGroup(name: "Filmler", downloadFolder: fixture.downloads.path)]
        settings.transferSort = TransferSort(key: .name)
        await render(ContentView(), model: model, settings: settings, name: "\(code)-group11-labels")
        settings.compactRows = true
        await render(ContentView(), model: model, settings: settings, name: "\(code)-group11-compact")
        await render(ContentView(), model: model, settings: settings, name: "\(code)-group11-compact-dark", appearance: .darkAqua)
        settings.compactRows = false
        model.sidebarSelection = .label(WindowLayoutHarness.longLabel)
        await render(ContentView(), model: model, settings: settings, name: "\(code)-group11-label-selected")
        model.sidebarSelection = .label("Filmler")
        await render(ContentView(), model: model, settings: settings, name: "\(code)-group11-label-empty")
        await render(TransferSettings(), model: model, settings: settings, size: NSSize(width: 600, height: 900), name: "\(code)-group11-settings-transfers")
        settings.watchFolderPath = fixture.root.appendingPathComponent("a long watch folder name/Torrent files").path
        settings.trashAddedTorrentFiles = true
        model.watchFolderUnavailable = true
        await render(TorrentSettings(), model: model, settings: settings, size: NSSize(width: 600, height: 900), name: "\(code)-group11-settings-torrents")
        model.watchFolderUnavailable = false
        settings.watchFolderPath = nil
        settings.trashAddedTorrentFiles = false
        model.sidebarSelection = .filter(.all)
        settings.transferSort = TransferSort()
        settings.labelGroups = []
        model.injectForPreview(Self.sampleTransfers(downloads: fixture.downloads))

        model.mainBrowser.browser = RemoteBrowserState(remote: RemoteConnection(name: "ev-nas", type: "sftp"), path: "Belgeler/2026", entries: [
            RemoteEntry(path: "Belgeler/2026/Faturalar", name: "Faturalar", size: nil, modified: Date(timeIntervalSince1970: 1_790_000_000), isDirectory: true),
            RemoteEntry(path: "Belgeler/2026/rapor.pdf", name: "rapor.pdf", size: 1_234_567, modified: Date(timeIntervalSince1970: 1_791_000_000), isDirectory: false),
        ])
        model.sidebarSelection = .remote("ev-nas")
        // Kenar çubuğunda açık oturum işareti; araç çubuğunda Bağlantıyı Kes.
        model.sessionsForPreview(["ev-nas"])
        await render(ContentView(), model: model, settings: settings, name: "\(code)-browser")
        // Kenar çubuğunda düzenleme oturumları (her durum).
        model.editingSessions = WindowLayoutHarness.sampleEditingSessions(remote: RemoteConnection(name: "ev-nas", type: "sftp"))
        await render(ContentView(), model: model, settings: settings, name: "\(code)-browser-editing")
        model.editingSessions = []
        // Paylaşım bağlantısı sayfası: imzalı (süre seçimi) ve oluşturulmuş bağlantı; herkese açık paylaşım notu.
        let shareFile = RemoteEntry(path: "Belgeler/2026/rapor.pdf", name: "rapor.pdf", size: 1_234_567, modified: nil, isDirectory: false)
        await render(ShareLinkSheet(request: ShareLinkRequest(remote: RemoteConnection(name: "s3", type: "s3"), entry: shareFile)),
               model: model, settings: settings, size: NSSize(width: 520, height: 360), name: "\(code)-sharelink-signed")
        let sampleLink = RemoteShareLink(url: URL(string: "https://kova.s3.eu-west-1.amazonaws.com/Belgeler/2026/rapor.pdf?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Date=20261024T182457Z&X-Amz-Expires=86400&X-Amz-Signature=abcdef0123456789")!,
                                         expires: Date(timeIntervalSince1970: 1_792_900_000))
        await render(ShareLinkSheet(request: ShareLinkRequest(remote: RemoteConnection(name: "s3", type: "s3"), entry: shareFile, preview: sampleLink)),
               model: model, settings: settings, size: NSSize(width: 520, height: 420), name: "\(code)-sharelink-created")
        await render(ShareLinkSheet(request: ShareLinkRequest(remote: RemoteConnection(name: "Drive", type: "drive"), entry: shareFile)),
               model: model, settings: settings, size: NSSize(width: 520, height: 300), name: "\(code)-sharelink-public")
        // Önceki sürümler: Descarcator'ın sakladıkları ve sunucunun tuttukları; boş liste.
        let versionDate = Date(timeIntervalSince1970: 1_792_900_000)
        let sampleVersions = [
            RemoteVersion(fs: "ev-nas:", path: "Belgeler/2026/.descarcator-versions/rapor-v2026-10-25-091007-000.pdf", size: 1_200_000,
                          date: versionDate, source: .descarcator),
            RemoteVersion(fs: "ev-nas,versions=true:", path: "Belgeler/2026/rapor-v2026-10-24-101500-000.pdf", size: 1_100_000,
                          date: versionDate.addingTimeInterval(-80_000), source: .server),
        ]
        await render(PreviousVersionsSheet(request: VersionsRequest(remote: RemoteConnection(name: "ev-nas", type: "sftp"), entry: shareFile,
                                                              preview: sampleVersions)),
               model: model, settings: settings, size: NSSize(width: 520, height: 360), name: "\(code)-versions")
        await render(PreviousVersionsSheet(request: VersionsRequest(remote: RemoteConnection(name: "ev-nas", type: "sftp"), entry: shareFile, preview: [])),
               model: model, settings: settings, size: NSSize(width: 520, height: 260), name: "\(code)-versions-empty")
        // Taşı…: klasör listesi ve yol.
        let moveFolders = ["Arşiv", "Faturalar", "Görseller"].map { RemoteEntry(path: "Belgeler/\($0)", name: $0, size: nil, modified: nil, isDirectory: true) }
        await render(MoveToSheet(request: MoveRequest(remote: RemoteConnection(name: "ev-nas", type: "sftp"), entries: [shareFile],
                                                startPath: "Belgeler", preview: moveFolders)),
               model: model, settings: settings, size: NSSize(width: 520, height: 460), name: "\(code)-move")
        // Aynı adlı öğeler: indirme (klasör çakışması yok, üç seçenek) ve yükleme (dört seçenek).
        await render(SameNameSheet(request: SameNameRequest(direction: .download, remote: RemoteConnection(name: "ev-nas", type: "sftp"),
                                                      conflicts: ["rapor.pdf"], foldersConflict: false)),
               model: model, settings: settings, size: NSSize(width: 520, height: 360), name: "\(code)-samename-download")
        await render(SameNameSheet(request: SameNameRequest(direction: .upload, remote: RemoteConnection(name: "ev-nas", type: "sftp"),
                                                      conflicts: (1...8).map { "dosya \($0).txt" }, foldersConflict: true,
                                                      serverNames: ["dosya 1.txt": "Dosya 1.txt"])),
               model: model, settings: settings, size: NSSize(width: 520, height: 520), name: "\(code)-samename-upload")
        // Madde 110: öğe başına seçim (her satırda kısa seçim adları, klasörde Sürdür de).
        await render(SameNameSheet(request: SameNameRequest(direction: .upload, remote: RemoteConnection(name: "ev-nas", type: "sftp"),
                                                      conflicts: ["Klasör", "rapor.pdf", "a rather long theme template file name.php"],
                                                      foldersConflict: true, folderConflicts: ["Klasör"]), startsPerItem: true),
               model: model, settings: settings, size: NSSize(width: 520, height: 460), name: "\(code)-samename-peritem")
        // Bağlantısı kesilen bağlantı: "Bağlantı kesildi" ve Bağlan düğmesi.
        let browsing = model.mainBrowser.browser
        model.mainBrowser.browser = nil
        model.sessionsForPreview([], disconnected: "ev-nas")
        await render(ContentView(), model: model, settings: settings, name: "\(code)-browser-disconnected")
        model.mainBrowser.browser = browsing
        model.sessionsForPreview(["ev-nas"])
        // rclone'un paylaşılan Google istemci kimliğini kullanan Drive bağlantısı uyarı şeridi gösterir.
        let sharedDrive = RemoteConnection(name: "Drive", type: "drive")
        #expect(sharedDrive.usesSharedGoogleClient)
        model.mainBrowser.browser = RemoteBrowserState(remote: sharedDrive, path: "", entries: [])
        model.sidebarSelection = .remote("Drive")
        await render(ContentView(), model: model, settings: settings, name: "\(code)-browser-shared-google")
        // Hizmetin Descarcator kaydı varken aynı bağlantı tek tıkla yeniden oturum açmayı önerir.
        model.oauthRegistrations = OAuthRegistrations(clients: [.google: OAuthClient(id: "descarcator-onizleme", secret: "")])
        await render(ContentView(), model: model, settings: settings, name: "\(code)-browser-switch-client")

        await render(AddLinksSheet(request: AddLinksRequest(text: "https://example.com/ubuntu.iso\nmagnet:?xt=urn:btih:3a7a40a4c2e1a333d73862cfeec14dbc805e8f10\nsftp://x/y", directory: fixture.downloads)),
               model: model, settings: settings, size: NSSize(width: 600, height: 460), name: "\(code)-addlinks")
        await render(NewConnectionSheet(), model: model, settings: settings, size: NSSize(width: 560, height: 640), name: "\(code)-connection")
        // Descarcator'ın kaydıyla Google Drive: istemci kimliği alanları "kendi istemci kimliğim" anahtarının arkasında.
        let googleDrive = NewConnectionRequest(draft: ConnectionDraft(name: "Drive", profile: .googleDrive))
        await render(NewConnectionSheet(request: googleDrive), model: model, settings: settings, size: NSSize(width: 560, height: 640),
               name: "\(code)-connection-google-descarcator")
        model.oauthRegistrations = .builtIn
        await render(NewConnectionSheet(request: googleDrive), model: model, settings: settings, size: NSSize(width: 560, height: 640),
               name: "\(code)-connection-google-shared")
        // En uzun ilk sayfa bağlantısı ("… Microsoft SharePoint").
        await render(NewConnectionSheet(request: NewConnectionRequest(draft: ConnectionDraft(name: "SP", profile: .sharePoint))), model: model,
               settings: settings, size: NSSize(width: 560, height: 640), name: "\(code)-connection-sharepoint")
        // Yeni yüklemeler için varsayılanlar (değeri olduğu için bölüm açık).
        await render(NewConnectionSheet(request: NewConnectionRequest(draft: ConnectionDraft(name: "aws", profile: .amazonS3,
                                                                                       values: [.storageClass: "GLACIER_IR", .acl: "private"]))),
               model: model, settings: settings, size: NSSize(width: 560, height: 820), name: "\(code)-connection-s3-upload-defaults")
        // Yeni bağlantı türleri (alan adları profile göre; en uzun form OpenStack Swift Keystone 3).
        for profile in [ConnectionProfile.backblazeB2, .swiftKeystone3, .iCloudDrive, .protonDrive, .googleCloudStorageServiceAccount, .azureBlob] {
            await render(NewConnectionSheet(request: NewConnectionRequest(draft: ConnectionDraft(name: "yeni", profile: profile))), model: model,
                   settings: settings, size: NSSize(width: 560, height: 760), name: "\(code)-connection-\(profile.id)")
        }
        // Düzenleme (saklı parola "değişmedi"), anonim FTP ve oturum açılan bağlantının düzenlenmesi (yalnızca ad ve klasör).
        await render(NewConnectionSheet(request: NewConnectionRequest(
            draft: ConnectionDraft(name: "ev-nas", profile: .sftp, values: [.host: "nas.local", .port: "22", .user: "berk"], startFolder: "Belgeler"),
            mode: .edit(name: "ev-nas", section: ["type": "sftp", "host": "nas.local", "user": "berk", "pass": "gizli"]))),
               model: model, settings: settings, size: NSSize(width: 560, height: 700), name: "\(code)-connection-edit")
        await render(NewConnectionSheet(request: NewConnectionRequest(
            draft: ConnectionDraft(name: "ayna", profile: .ftp, values: [.host: "ftp.example.org"], isAnonymous: true))),
               model: model, settings: settings, size: NSSize(width: 560, height: 640), name: "\(code)-connection-ftp-anonymous")
        await render(NewConnectionSheet(request: NewConnectionRequest(
            draft: ConnectionDraft(name: "Drive", profile: .googleDrive), mode: .edit(name: "Drive", section: ["type": "drive", "token": "{}"]))),
               model: model, settings: settings, size: NSSize(width: 560, height: 420), name: "\(code)-connection-edit-signin")

        // Tarayıcıyla oturum açma adımları (sayfa kapanınca kurulum bırakılır; her çizimde yenisi verilir).
        let phases: [(String, RemoteSetup.Phase)] = [
            ("browser", .browser(URL(string: "http://127.0.0.1:53682/auth?state=onizleme"))),
            ("question", .question(RcloneConfigStep(state: "choose_type_done", option: "config_type", help: "Type of connection",
                                                    choices: [.init(value: "onedrive", help: "OneDrive Personal or Business"),
                                                              .init(value: "sharepoint", help: "Root Sharepoint site"),
                                                              .init(value: "url", help: "Sharepoint site name or URL")],
                                                    isExclusive: true))),
            ("teamdrive", .question(RcloneConfigStep(state: "teamdrive_ok", option: "config_change_team_drive", type: "bool",
                                                     defaultValue: "false", choices: [.init(value: "true", help: "Yes"), .init(value: "false", help: "No")],
                                                     isExclusive: true))),
            // İstemci kimliği adımı: kullanımdan kaldırma uyarısı, Google Cloud Console kılavuzu ve yardım bağlantısı.
            ("sharedclient", .question(RcloneConfigStep(state: "client_id_warning", option: "config_shared_client_id", type: "bool",
                                                        defaultValue: "false", choices: [.init(value: "true", help: "Yes"), .init(value: "false", help: "No")],
                                                        isExclusive: true))),
            // OneDrive drive sorusu: hesabın OneDrive'ı seçili, adsız drive'lar "Diğer…" arkasında.
            ("drives", .question(RcloneConfigStep(state: "driveid_final", option: "config_driveid", help: "Select drive you want to use",
                                                  choices: [.init(value: "b!AAA", help: "OneDrive (personal)"),
                                                            .init(value: "b!BBB", help: " (personal)"), .init(value: "b!CCC", help: "")]))),
            // Yalnızca adsız drive'lar: "Diğer…" seçili, açıklama ve kimlik alanı gösterilir.
            ("otherdrives", .question(RcloneConfigStep(state: "driveid_final", option: "config_driveid", help: "Select drive you want to use",
                                                       choices: [.init(value: "b!BBB", help: " (personal)"), .init(value: "b!CCC", help: "")]))),
            ("verifying", .verifying),
            ("failed", .failed("Auth Error: access_denied")),
        ]
        for (name, phase) in phases {
            let setup = RemoteSetup(name: "Drive", profile: ["teamdrive", "sharedclient"].contains(name) ? .googleDrive : .sharePoint,
                                    client: RcloneClient(port: 1, user: "", password: "", transport: LoopbackTransport()), settings: settings) { _ in }
            setup.showForPreview(phase)
            model.connectionSetupForPreview(setup, configState: .encrypted)
            await render(NewConnectionSheet(), model: model, settings: settings, size: NSSize(width: 560, height: 520), name: "\(code)-signin-\(name)")
        }
        // Var olan bağlantıda Descarcator'ın istemcisiyle yeniden oturum açma (başlık ve tarayıcı adımı).
        let reauthorization = RemoteSetup(name: "İş Drive", profile: .googleDrive, mode: .reauthorize(original: ["type": "drive"]),
                                          usesDescarcatorClient: true,
                                          client: RcloneClient(port: 1, user: "", password: "", transport: LoopbackTransport()),
                                          settings: settings) { _ in }
        reauthorization.showForPreview(.browser(URL(string: "http://127.0.0.1:53682/auth?state=onizleme")))
        model.connectionSetupForPreview(reauthorization, configState: .encrypted)
        await render(NewConnectionSheet(), model: model, settings: settings, size: NSSize(width: 560, height: 520), name: "\(code)-reauth-browser")
        model.connectionSetupForPreview(nil, configState: .plain)
        // Oturum açınca başlatma macOS onayını bekliyor: Giriş Öğeleri düğmesi gösterilir.
        model.loginItemStatus = .requiresApproval
        await render(SettingsView(), model: model, settings: settings, size: NSSize(width: 640, height: 720), name: "\(code)-settings")
        await render(VolumeSettings(), model: model, settings: settings, size: NSSize(width: 600, height: 1000), name: "\(code)-settings-volumes")
        // "." ile başlayan adları engelleme açık: .htaccess uyarısı.
        settings.mountSkipDotFiles = true
        await render(VolumeSettings(), model: model, settings: settings, size: NSSize(width: 600, height: 1000), name: "\(code)-settings-volumes-dotfiles")
        settings.mountSkipDotFiles = false
        // Finder birimleri ve son açılanlar: kenar çubuğu, araç çubuğunda Bağlamayı Kaldır, menü çubuğu ve çıkış penceresi.
        model.volumesForPreview(WindowLayoutHarness.sampleVolumes(mountedName: "ev-nas", root: fixture.root))
        var history = ConnectionHistory()
        history.record(remote: "Drive", path: "Belgeler/Projeler/2026")
        history.record(remote: "ev-nas", path: "")
        settings.connectionHistory = history
        model.mainBrowser.browser = RemoteBrowserState(remote: RemoteConnection(name: "ev-nas", type: "sftp"), path: "", entries: [])
        model.sidebarSelection = .remote("ev-nas")
        await render(ContentView(), model: model, settings: settings, name: "\(code)-browser-volumes")
        await render(MenuBarContent(), model: model, settings: settings, size: NSSize(width: 320, height: 620), name: "\(code)-menubar-volumes")
        model.quitPendingUploads = 12
        model.quitUploadProblem = "553 Could not create file"
        await render(QuitUploadsView(model: model, settings: settings, quitNow: {}, cancel: {}), model: model, settings: settings,
               size: NSSize(width: QuitUploadsView.width, height: 300), name: "\(code)-quit-uploads")
        model.volumesForPreview([])
        settings.connectionHistory = ConnectionHistory()
        await render(AboutView(), model: model, settings: settings, size: NSSize(width: 600, height: 560), name: "\(code)-about")
        // Ayarlar › Motorlar (Günlükler bölümü), İstatistikler ve İleti Günlüğü (grup 10).
        await render(EngineSettings(), model: model, settings: settings, size: NSSize(width: 600, height: 1_400), name: "\(code)-settings-engines")
        model.engineStatistics = EngineStatisticsSnapshot(
            transmission: TransmissionSessionStats(current: .init(downloadedBytes: 734_003_200, uploadedBytes: 104_857_600, filesAdded: 2, sessionCount: 1,
                                                                   secondsActive: 5_400),
                                                   cumulative: .init(downloadedBytes: 98_765_432_100, uploadedBytes: 45_678_901_234, filesAdded: 87,
                                                                     sessionCount: 42, secondsActive: 2_000_000),
                                                   torrentCount: 3, activeTorrentCount: 1, pausedTorrentCount: 2, downloadSpeed: 2_400_000, uploadSpeed: 310_000),
            aria2: Aria2GlobalStat(downloadSpeed: 18_400_000, numActive: 1, numWaiting: 2, numStopped: 4, numStoppedTotal: 4),
            rclone: RcloneCoreStats(bytes: 52_428_800, transfers: 14, checks: 120, errors: 1, deletes: 2, elapsedTime: 3_725),
            updatedAt: Date())
        model.sessionStatistics = [.aria2: ByteTotals(downloaded: 2_450_000_000), .rclone: ByteTotals(downloaded: 40_000_000, uploaded: 12_428_800)]
        model.appStatistics = AppStatistics(since: Date(timeIntervalSince1970: 1_792_000_000),
                                            totals: [.aria2: ByteTotals(downloaded: 31_000_000_000), .rclone: ByteTotals(downloaded: 900_000_000, uploaded: 450_000_000)])
        await render(StatisticsView(), model: model, settings: settings, size: StatisticsView.defaultSize, name: "\(code)-statistics")
        model.engineLogs[.aria2]?.append(["2026-10-27 08:38:30.684235 [INFO] [HttpConnection.cc:129] CUID#10 - Requesting:",
                                          "GET /f.bin?passkey=<redacted> HTTP/1.1", "Authorization: <redacted>"])
        model.engineLogs[.rclone]?.append(["2026/10/27 08:40:03 DEBUG : rc: \"config/create\": with parameters <redacted>"])
        model.engineLogs[.transmission]?.append(["[2026-10-27T08:39:19.444+0300] inf rpc-server.cc:1023 Password required (rpc-server.cc:1023)"])
        await render(MessageLogContent(model: model, settings: settings), model: model, settings: settings, size: MessageLogView.defaultSize,
               name: "\(code)-message-log")
        // Uygulama Günlüğü: her düzey ve kategori, uzun bir ayrıntı seçili.
        let appLog = AppLog(directory: nil)
        for (index, category) in AppLog.Category.allCases.enumerated() {
            appLog.log(AppLog.Level.allCases[index % 3], category, "\(category.rawValue) event \(index)", detail: index == 2 ? "detail line\n" + String(repeating: "x ", count: 400) : nil)
        }
        await render(AppLogView(store: AppLogStore(log: appLog), initialSelection: [2]), model: model, settings: settings, size: AppLogView.defaultSize,
               name: "\(code)-app-log")
        await render(AppLogView(store: AppLogStore(log: AppLog(directory: nil))), model: model, settings: settings,
               size: NSSize(width: AppLogView.minWidth, height: AppLogView.minHeight), name: "\(code)-app-log-empty")
        // Çıkmak için ⌘Q'yu basılı tutma göstergesi (etkin aktarımla).
        let hold = QuitHoldDisplay()
        hold.progress = 0.6
        hold.activeTransfers = 3
        await render(QuitHoldHUD(display: hold, settings: settings), model: model, settings: settings, size: NSSize(width: 420, height: 320),
               name: "\(code)-quit-hold")
        await render(MenuBarContent(), model: model, settings: settings, size: NSSize(width: 320, height: 360), name: "\(code)-menubar")
        for document in LicenseDocument.allCases {
            await render(LicenseViewerSheet(item: LicenseViewerItem(document: document, text: "GNU GENERAL PUBLIC LICENSE\n")),
                   model: model, settings: settings, size: NSSize(width: 640, height: 540), name: "\(code)-license-\(document.rawValue)")
        }
    }

    @MainActor
    static func sampleTransfers(downloads: URL) -> [Transfer] {
        let now = Date(timeIntervalSince1970: 1_792_800_000)
        return [
            Transfer(id: TransferID(engine: .aria2, native: "g1"), name: "ubuntu-26.04-desktop-arm64.iso", status: .downloading,
                     totalBytes: 6_100_000_000, completedBytes: 2_450_000_000, downloadSpeed: 18_400_000, etaSeconds: 198, connections: 8,
                     directory: downloads, source: "https://releases.ubuntu.com/26.04/ubuntu-26.04-desktop-arm64.iso", addedAt: now),
            Transfer(id: TransferID(engine: .transmission, native: "abc"), name: "Big Buck Bunny", status: .seeding,
                     totalBytes: 276_000_000, completedBytes: 276_000_000, uploadedBytes: 410_000_000, uploadSpeed: 820_000,
                     connections: 12, seeders: 0, leechers: 5, ratio: 1.49, directory: downloads,
                     source: "magnet:?xt=urn:btih:dd8255ecdc7ca55fb0bbf81323d87062db1f6d1c", addedAt: now.addingTimeInterval(60),
                     files: [TransferFile(path: "Big Buck Bunny/Big Buck Bunny.mp4", length: 276_000_000, completed: 276_000_000)]),
            Transfer(id: TransferID(engine: .transmission, native: "def"), name: "debian-13.iso", status: .fetchingMetadata,
                     directory: downloads, addedAt: now.addingTimeInterval(90)),
            Transfer(id: TransferID(engine: .rclone, native: "r1"), name: "Fotoğraflar 2026", status: .uploading, direction: .upload,
                     totalBytes: 900_000_000, completedBytes: 120_000_000, uploadSpeed: 4_100_000, etaSeconds: 190,
                     directory: downloads, source: "/Users/me/Pictures/Fotoğraflar 2026", addedAt: now.addingTimeInterval(120)),
            Transfer(id: TransferID(engine: .rclone, native: "r2"), name: "rapor.pdf", status: .paused, totalBytes: 1_234_567,
                     completedBytes: 400_000, directory: downloads, source: "ev-nas:Belgeler/2026/rapor.pdf",
                     noteKey: .restartsCurrentFile, addedAt: now.addingTimeInterval(150)),
            Transfer(id: TransferID(engine: .aria2, native: "g2"), name: "missing-file.zip", status: .failed, directory: downloads,
                     source: "https://example.com/missing-file.zip", errorMessage: "Resource not found", addedAt: now.addingTimeInterval(180)),
            Transfer(id: TransferID(engine: .aria2, native: "g3"), name: "setup.pkg", status: .completed, totalBytes: 48_000_000,
                     completedBytes: 48_000_000, directory: downloads, addedAt: now.addingTimeInterval(200), finishedAt: now.addingTimeInterval(260)),
            Transfer(id: TransferID(engine: .transmission, native: "ghi"), name: "fedora-44.iso", status: .stopped, totalBytes: 2_300_000_000,
                     completedBytes: 310_000_000, directory: downloads, addedAt: now.addingTimeInterval(230)),
        ]
    }
}
