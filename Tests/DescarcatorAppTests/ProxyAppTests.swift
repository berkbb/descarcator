// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Network
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Sistem vekil sunucusu (madde 48) gerçek motorlarla. Kullanıcının vekil sunucusu hiç okunmaz: model test vekil
/// sunucusunu `readSystemProxy` ile görür, parola geçici anahtar zincirindedir. Vekil sunucu 127.0.0.1'de çalışan küçük bir
/// HTTP vekil sunucusudur; istenen adresler `.invalid` alanındadır (hiçbir zaman çözülmez): motor dosyayı aldıysa vekil
/// sunucudan geçmiştir. Testler ağa çıkmaz.
@MainActor @Suite(.serialized) struct ProxyAppTests {
    static let host = "descarcator-proxy.invalid"
    static let password = "pr0xy gizli%:@!"
    static let payload = Data(repeating: 0x5A, count: 300_000)

    /// Parola isteyen vekil sunucu: aria2 onu yapılandırma dosyasından (açılınca silinir), rclone kimlik doğrulamalı rc'den
    /// alır; Transmission doğrudan bağlanır. Parola hiçbir motorun komut satırında, ortamında, aria2.conf'ta, aria2.session'da
    /// ya da kum havuzu profillerinde yoktur.
    @Test(.enabled(if: allEnginesAvailable))
    func enginesUseAPasswordProtectedProxyWithoutExposingThePassword() async throws {
        let proxy = try LocalProxy(content: ["/data.bin": Self.payload], credential: ("alice", Self.password))
        try await proxy.start()
        defer { proxy.stop() }
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let server = ProxyServer(host: "127.0.0.1", port: Int(proxy.port), user: "alice")
        try await Self.storeInternetPassword(Self.password, for: server, secure: false, keychain: fixture.keychain.url)
        model.proxyKeychain = ProxyKeychain(keychain: fixture.keychain.url)
        model.readSystemProxy = { SystemProxySettings(http: server, exceptions: ["*.local"]) }
        // Varsayılan olarak kapalıdır: güncellemeden sonra motorlar kendiliğinden vekil sunucuya geçmez.
        #expect(!fixture.settings.useSystemProxy)
        fixture.settings.useSystemProxy = true
        await model.launch()
        #expect(EngineKind.allCases.allSatisfy { model.engineStates[$0]?.isRunning == true })
        #expect(model.proxyPassword == .found && model.engineProxy?.hasPassword == true)

        // aria2: dosya vekil sunucudan, parolayla.
        let link = try #require(LinkClassifier.classify("http://\(Self.host)/data.bin"))
        #expect(await model.add([link], directory: fixture.downloads).isEmpty)
        #expect(await waitUntil(model) { model.transfers.contains { $0.name == "data.bin" && $0.status == .completed } })
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("data.bin")) == Self.payload)
        #expect(proxy.requests.contains { $0.target == "http://\(Self.host)/data.bin" && $0.authorized })

        // rclone: `HTTPProxy` rc üzerinden; HTTP bağlantısının listesi vekil sunucudan, parolayla.
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "web", type: "http", parameters: ["url": "http://\(Self.host)/"])
        let entries = try await client.list(RemoteConnection(name: "web", type: "http"), path: "")
        #expect(entries.map(\.name) == ["data.bin"])
        #expect(proxy.requests.contains { $0.target == "http://\(Self.host)/" && $0.authorized })

        // Parola hiçbir yerde görünmez.
        try await model.aria2.client?.saveSession()
        for kind in EngineKind.allCases {
            let pid = try #require(await Self.pid(model, kind))
            let process = try #require(ProcessArguments.read(pid))
            #expect(!process.arguments.joined(separator: " ").contains(Self.password), "\(kind) komut satırı")
            #expect(!process.environment.joined(separator: "\n").contains(Self.password), "\(kind) ortamı")
            #expect(!process.environment.contains { $0.hasPrefix("http_proxy=") || $0.hasPrefix("https_proxy=") },
                    "\(kind): parolalı vekil sunucu ortam değişkeniyle verilmez")
        }
        let support = fixture.root.appendingPathComponent("support", isDirectory: true)
        let conf = try String(contentsOf: support.appendingPathComponent("aria2/aria2.conf"), encoding: .utf8)
        #expect(conf.contains("http-proxy=http://127.0.0.1:\(proxy.port)") && !conf.contains(Self.password) && !conf.contains("passwd"))
        let session = (try? String(contentsOf: support.appendingPathComponent("aria2/aria2.session"), encoding: .utf8)) ?? ""
        #expect(!session.contains(Self.password))
        for profile in (try? FileManager.default.contentsOfDirectory(at: support.appendingPathComponent("sandbox"), includingPropertiesForKeys: nil)) ?? [] {
            #expect(!((try? String(contentsOf: profile, encoding: .utf8)) ?? "").contains(Self.password), "\(profile.lastPathComponent)")
        }
        let settingsJSON = try String(contentsOf: support.appendingPathComponent("transmission/settings.json"), encoding: .utf8)
        #expect(!settingsJSON.contains(Self.password))
        // Daemon kendi varsayılanını (`null`: ortam değişkenlerine uy) yazabilir; bir adres hiçbir zaman.
        let proxyURL = try JSONValue.decode(Data(settingsJSON.utf8))["proxy_url"]
        #expect(proxyURL == nil || proxyURL == .null, "\(String(describing: proxyURL))")
    }

    /// Parolasız vekil sunucu: Transmission (libcurl) ve rclone (Go) küçük harfli ortam değişkenleriyle, aria2 yapılandırma
    /// dosyasıyla; 127.0.0.1 istisnadır (doğrudan). Sistem ayarı değişince boştaki motorlar hemen, indiren aria2 indirme
    /// bitince yeniden başlatılır; anahtar kapatılınca motorlar doğrudan bağlanır.
    @Test(.enabled(if: allEnginesAvailable))
    func enginesFollowThePlainProxyAndRestartOnlyWhenIdle() async throws {
        let torrent = makeTorrent(name: "vekil.bin", data: Data(repeating: 7, count: 40_000))
        let first = try LocalProxy(content: ["/data.bin": Self.payload, "/slow.bin": Data(repeating: 1, count: 600_000), "/sample.torrent": torrent])
        let second = try LocalProxy(content: ["/data.bin": Self.payload])
        try await first.start()
        try await second.start()
        defer {
            first.stop()
            second.stop()
        }
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        final class Box: @unchecked Sendable { var value: SystemProxySettings = .none }
        let current = Box()
        current.value = SystemProxySettings(http: ProxyServer(host: "127.0.0.1", port: Int(first.port)))
        model.readSystemProxy = { current.value }
        fixture.settings.useSystemProxy = true
        await model.launch()
        #expect(model.proxyPassword == .notNeeded && model.engineProxy?.hasPassword == false)

        // Transmission: torrent dosyası vekil sunucudan (libcurl `http_proxy`).
        let added = try #require(try await model.transmission.client?.add(link: "http://\(Self.host)/sample.torrent", directory: fixture.downloads,
                                                                         paused: true))
        #expect(added.name == "vekil.bin")
        #expect(first.requests.contains { $0.target == "http://\(Self.host)/sample.torrent" })
        // rclone: Go `http_proxy`.
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "web", type: "http", parameters: ["url": "http://\(Self.host)/"])
        #expect(try await client.list(RemoteConnection(name: "web", type: "http"), path: "").map(\.name).sorted() == ["data.bin", "sample.torrent", "slow.bin"])
        // aria2: vekil sunucudan; 127.0.0.1 doğrudan (istek vekil sunucuya değil sunucunun kendisine gelir).
        #expect(await model.add([try #require(LinkClassifier.classify("http://\(Self.host)/data.bin"))], directory: fixture.downloads).isEmpty)
        #expect(await model.add([try #require(LinkClassifier.classify("http://127.0.0.1:\(first.port)/data.bin"))],
                                directory: fixture.root.appendingPathComponent("direct", isDirectory: true)).isEmpty)
        // İkinci indirme yeni klasör için aria2'nin yeniden başlamasını bekler (madde 503): tek başına ~29 s, yük altında daha uzun.
        #expect(await waitUntil(model, timeout: 90) { model.transfers.filter { $0.name == "data.bin" && $0.status == .completed }.count == 2 })
        #expect(first.requests.contains { $0.target == "http://\(Self.host)/data.bin" })
        #expect(first.requests.contains { $0.target == "/data.bin" }, "127.0.0.1 vekil sunucuya gitmez")
        for kind in [EngineKind.transmission, .rclone] {
            let pid = await Self.pid(model, kind) ?? 0
            let environment = try #require(ProcessArguments.read(pid)).environment
            #expect(environment.contains("http_proxy=http://127.0.0.1:\(first.port)"), "\(kind)")
            #expect(environment.contains("no_proxy=localhost,127.0.0.1,::1"), "\(kind)")
        }

        // Yavaş bir indirme sürerken (alternatif hız 40 KB/sn) sistem ayarı değişir.
        model.setAlternativeSpeed(true)
        fixture.settings.altDownloadLimitKB = 40
        model.applySpeedLimits()
        // Madde 495: sınır aria2'ye arka planda ulaşır; indirme ondan önce başlarsa 600 KB yerel dosya sınırsız iner ve hiç
        // "indiriliyor" görünmez (tam koşuda: `slow.bin completed 600000/600000`). aria2 sınırı bildirene kadar beklenir.
        let limitDeadline = Date().addingTimeInterval(15)
        while Date() < limitDeadline,
              (Int((try? await model.aria2.client?.globalOptions())?["max-overall-download-limit"] ?? "0") ?? 0) == 0 {
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(await model.add([try #require(LinkClassifier.classify("http://\(Self.host)/slow.bin"))], directory: fixture.downloads).isEmpty)
        #expect(await waitUntil(model) { model.transfers.contains { $0.name == "slow.bin" && $0.status == .downloading } })
        let pids = (aria2: await model.aria2.pid, transmission: await model.transmission.pid, rclone: await model.rclone.pid)
        current.value = SystemProxySettings(http: ProxyServer(host: "127.0.0.1", port: Int(second.port)), exceptions: ["*.local"])
        model.proxyCheckedAt = .distantPast
        #expect(await waitUntil(model, timeout: 30) { model.networkRestartsPending == [.aria2] })
        #expect(await model.aria2.pid == pids.aria2, "indiren aria2 yeniden başlatılmaz")
        let transmissionPID = await model.transmission.pid
        let rclonePID = await model.rclone.pid ?? 0
        #expect(transmissionPID != pids.transmission && rclonePID != pids.rclone, "boştaki motorlar hemen yeniden başlatıldı")
        let rcloneEnvironment = try #require(ProcessArguments.read(rclonePID)).environment
        #expect(rcloneEnvironment.contains("http_proxy=http://127.0.0.1:\(second.port)"))
        #expect(rcloneEnvironment.contains("no_proxy=.local,localhost,127.0.0.1,::1"))
        #expect(await waitUntil(model, timeout: 90) { model.transfers.contains { $0.name == "slow.bin" && $0.status == .completed } })
        #expect(await waitUntil(model, timeout: 30) { model.networkRestartsPending.isEmpty })
        #expect(await model.aria2.pid != pids.aria2)
        let conf = { try String(contentsOf: fixture.root.appendingPathComponent("support/aria2/aria2.conf"), encoding: .utf8) }
        #expect(try conf().contains("http-proxy=http://127.0.0.1:\(second.port)"))

        // Anahtar kapatılınca motorlar doğrudan bağlanır.
        fixture.settings.useSystemProxy = false
        model.systemProxySettingChanged()
        #expect(await waitUntil(model, timeout: 30) { model.engineProxy == nil && !((try? conf()) ?? "http-proxy").contains("http-proxy") })
        var direct = false
        for _ in 0..<150 where !direct {
            await model.refresh()
            if let pid = await model.rclone.pid, let environment = ProcessArguments.read(pid)?.environment {
                direct = !environment.contains { $0.hasPrefix("http_proxy") || $0.hasPrefix("no_proxy") }
            }
            if !direct { try? await Task.sleep(for: .milliseconds(200)) }
        }
        #expect(direct, "rclone vekil sunucusuz yeniden başlatıldı")
    }

    /// Zaman aşımları (madde 49): eski ayarlarla varsayılanlar önceki değerlerdir, bozuk değerler sınırlara oturur;
    /// değişiklik boştaki aria2 ve rclone'a yeniden başlatılarak verilir, motorlar yeni değerleri bildirir.
    @Test(.enabled(if: allEnginesAvailable))
    func timeoutChangesRestartIdleEnginesWithTheNewValues() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let settings = fixture.settings
        #expect(settings.aria2Timeouts == .standard && settings.rcloneTimeouts == .standard)
        fixture.defaults.set(0, forKey: "aria2ConnectTimeout")
        fixture.defaults.set(100_000, forKey: "rcloneTimeout")
        let reread = AppSettings(defaults: fixture.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        #expect(reread.aria2ConnectTimeout == 1 && reread.rcloneTimeout == 3_600)
        reread.resetTimeouts()
        #expect(reread.aria2Timeouts == .standard && reread.rcloneTimeouts == .standard)

        let model = fixture.model
        await model.launch()
        let before = (aria2: await model.aria2.pid, transmission: await model.transmission.pid)
        settings.aria2MaxTries = 9
        settings.aria2ConnectTimeout = 12
        settings.rcloneLowLevelRetries = 4
        settings.rcloneConnectTimeout = 15
        model.timeoutsChanged()
        var reported = (aria2: [String: String](), rclone: JSONValue.null)
        for _ in 0..<100 {
            await model.refresh()
            reported.aria2 = (try? await model.aria2.client?.globalOptions()) ?? [:]
            reported.rclone = (try? await model.rclone.client?.call("options/get"))?["main"] ?? .null
            if reported.aria2["max-tries"] == "9", reported.rclone["LowLevelRetries"]?.int == 4 { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        #expect(reported.aria2["max-tries"] == "9" && reported.aria2["connect-timeout"] == "12")
        #expect(reported.rclone["LowLevelRetries"]?.int == 4 && reported.rclone["ConnectTimeout"]?.int64 == 15_000_000_000)
        #expect(await model.aria2.pid != before.aria2)
        #expect(await model.transmission.pid == before.transmission, "Transmission'ın zaman aşımı ayarı yok")
        #expect(model.networkRestartsPending.isEmpty)
    }

    static func pid(_ model: AppModel, _ kind: EngineKind) async -> Int32? {
        switch kind {
        case .aria2: await model.aria2.pid
        case .transmission: await model.transmission.pid
        case .rclone: await model.rclone.pid
        }
    }

    /// İnternet parolasını `security -i`'nin standart girdisiyle yazar (komut satırında parola yok).
    static func storeInternetPassword(_ password: String, for server: ProxyServer, secure: Bool, keychain: URL) async throws {
        let words = ["add-internet-password", "-s", server.host, "-P", String(server.port), "-r", ProxyKeychain.protocolCode(secure: secure),
                     "-a", server.user ?? "", "-w", password, keychain.path]
        let line = words.map(RcloneKeychain.interactiveQuoted).joined(separator: " ") + "\n"
        let output = try await OneShot.run(RcloneKeychain.tool, arguments: ["-i"], timeout: 60, input: Data(line.utf8))
        #expect(output.exitCode == 0, "\(output.text)")
    }
}

/// Bir sürecin komut satırı ve ortamı (`KERN_PROCARGS2`; aynı kullanıcının süreçleri için okunabilir, `ps -E` gibi).
enum ProcessArguments {
    static func read(_ pid: Int32) -> (arguments: [String], environment: [String])? {
        guard pid > 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        let count = Int(buffer.withUnsafeBytes { $0.load(as: Int32.self) })
        var index = 4
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var strings: [String] = []
        var start = index
        while index < size {
            if buffer[index] == 0 {
                if index > start { strings.append(String(decoding: buffer[start..<index], as: UTF8.self)) }
                start = index + 1
            }
            index += 1
        }
        return (Array(strings.prefix(count)), Array(strings.dropFirst(count)))
    }
}

/// 127.0.0.1'de küçük bir HTTP vekil sunucusu: mutlak adresli GET ve HEAD isteklerini kendi içeriğinden yanıtlar (adres
/// sunucusu hiç çözülmez), `Range` destekler, isteğe bağlı olarak Basic parola ister (407). Kendisine doğrudan gelen
/// istekleri ("/yol") de yanıtlar; böylece doğrudan bağlantı vekil sunucudan ayırt edilir. CONNECT desteklenmez (502).
final class LocalProxy: @unchecked Sendable {
    struct Request: Sendable {
        let method: String
        let target: String
        let authorized: Bool
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "descarcator.tests.proxy")
    private let lock = NSLock()
    private var log: [Request] = []
    private var rejected: Set<String> = []
    private let content: [String: Data]
    private let expected: String?
    private(set) var port: UInt16 = 0

    init(content: [String: Data], credential: (user: String, password: String)? = nil) throws {
        self.content = content
        expected = credential.map { "Basic " + Data("\($0.user):\($0.password)".utf8).base64EncodedString() }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    var requests: [Request] { lock.withLock { log } }
    /// 407 ile yanıtlanan hedefler (istemci parolayla yineler).
    var answered407: Set<String> { lock.withLock { rejected } }

    func start() async throws {
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        port = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            let resumed = Counter()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: if resumed.next() == 0 { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error): if resumed.next() == 0 { continuation.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    private final class Buffer: @unchecked Sendable { var data = Data() }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        let buffer = Buffer()
        @Sendable func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
                guard let self else { return connection.cancel() }
                if let data { buffer.data.append(data) }
                if let range = buffer.data.range(of: Data("\r\n\r\n".utf8)) {
                    let response = self.respond(to: String(decoding: buffer.data[..<range.lowerBound], as: UTF8.self))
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

    private func respond(to head: String) -> Data {
        let lines = head.components(separatedBy: "\r\n")
        let words = (lines.first ?? "").split(separator: " ").map(String.init)
        guard words.count >= 2 else { return Self.reply(400, body: Data()) }
        let (method, target) = (words[0], words[1])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2 { headers[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces) }
        }
        let proxied = target.hasPrefix("http://") || method == "CONNECT"
        let authorized = expected == nil || !proxied || headers["proxy-authorization"] == expected
        lock.withLock { log.append(Request(method: method, target: target, authorized: authorized)) }
        guard authorized else {
            lock.withLock { _ = rejected.insert(target) }
            return Self.reply(407, body: Data(), extra: "Proxy-Authenticate: Basic realm=\"descarcator-test\"\r\n")
        }
        if method == "CONNECT" { return Self.reply(502, body: Data()) }
        let path = proxied ? (URLComponents(string: target)?.path ?? "/") : (target.split(separator: "?").first.map(String.init) ?? "/")
        let body: Data
        var type = "application/octet-stream"
        if path == "/" || path.isEmpty {
            type = "text/html; charset=utf-8"
            let links = content.keys.sorted().map { "<a href=\"\($0.dropFirst())\">\($0.dropFirst())</a><br>" }.joined()
            body = Data("<html><body>\(links)</body></html>".utf8)
        } else if let data = content[path] {
            body = data
        } else {
            return Self.reply(404, body: Data())
        }
        // Range: bytes=a-b (aria2 dosyayı parçalara bölebilir).
        if let range = headers["range"], range.hasPrefix("bytes="), method == "GET" {
            let bounds = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            if let lower = Int(bounds.first ?? ""), lower < body.count {
                let upper = min(Int(bounds.count > 1 ? bounds[1] : "") ?? (body.count - 1), body.count - 1)
                let slice = body.subdata(in: lower..<(upper + 1))
                return Self.reply(206, body: slice, type: type, extra: "Content-Range: bytes \(lower)-\(upper)/\(body.count)\r\n")
            }
        }
        return Self.reply(200, body: method == "HEAD" ? Data() : body, type: type, length: body.count)
    }

    private static func reply(_ status: Int, body: Data, type: String = "text/plain", length: Int? = nil, extra: String = "") -> Data {
        let reason = [200: "OK", 206: "Partial Content", 400: "Bad Request", 404: "Not Found", 407: "Proxy Authentication Required",
                      502: "Bad Gateway"][status] ?? "OK"
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(length ?? body.count)\r\n"
            + "Accept-Ranges: bytes\r\nLast-Modified: Mon, 19 Oct 2026 10:00:00 GMT\r\n\(extra)Connection: close\r\n\r\n"
        return Data(head.utf8) + body
    }
}
