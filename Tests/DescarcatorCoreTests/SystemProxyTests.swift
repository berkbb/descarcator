// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Sistem vekil sunucusu (madde 48): macOS sözlüğünün okunması, istisnaların motor biçimi ve parolanın hiçbir zaman
/// ortam değişkenine, komut satırına ya da kalıcı bir dosyaya girmemesi.
@Suite struct SystemProxyTests {
    static let password = "pr0xy-gizli-Şifre%:@"
    /// Anahtar zincirinden okunabilen parola (`security -w` yalnızca yazdırılabilir ASCII'yi olduğu gibi yazar).
    static let asciiPassword = "pr0xy gizli%:@!"

    /// `SCDynamicStoreCopyProxies` sözlüğü: HTTP ve HTTPS sunucuları, kullanıcı adı, istisnalar; PAC, WPAD ve SOCKS
    /// yalnızca bildirilir; geçersiz sunucu adı yok sayılır.
    @Test func readsTheMacOSDictionary() {
        let dictionary: [String: Any] = [
            "HTTPEnable": 1, "HTTPProxy": "proxy.example.org", "HTTPPort": 3128,
            "HTTPSEnable": 1, "HTTPSProxy": "secure.example.org", "HTTPSPort": 8443, "HTTPSUser": "alice",
            "ExceptionsList": ["*.local", "169.254/16", "intranet.example.org"], "ExcludeSimpleHostnames": 1,
            "ProxyAutoConfigEnable": 1, "ProxyAutoConfigURLString": "http://wpad/proxy.pac", "SOCKSEnable": 0,
        ]
        let system = SystemProxySettings(dictionary: dictionary)
        #expect(system.http == ProxyServer(host: "proxy.example.org", port: 3128))
        #expect(system.https == ProxyServer(host: "secure.example.org", port: 8443, user: "alice"))
        #expect(system.exceptions == ["*.local", "169.254/16", "intranet.example.org"])
        #expect(system.excludesSimpleHostnames && system.usesAutomaticConfiguration && !system.usesSOCKS)
        #expect(system.needsPassword)
        #expect(SystemProxySettings(dictionary: ["HTTPEnable": 0, "HTTPProxy": "p", "HTTPPort": 1]).isEmpty)
        #expect(SystemProxySettings(dictionary: ["HTTPEnable": 1, "HTTPProxy": "bad host\nx", "HTTPPort": 80]).http == nil)
        #expect(SystemProxySettings(dictionary: ["HTTPEnable": 1, "HTTPProxy": "p", "HTTPPort": 0]).http == nil)
        #expect(SystemProxySettings(dictionary: ["ProxyAutoDiscoveryEnable": 1]).usesAutomaticConfiguration)
        #expect(SystemProxySettings(dictionary: [:]) == .none)
    }

    /// İstisnalar: "*.örnek" → ".örnek", kısaltılmış IPv4 ağı tamamlanır, ortada "*" ve virgüllü girdiler atlanır, yerel
    /// adresler her zaman eklenir.
    @Test func exceptionsBecomeNoProxyEntries() {
        #expect(EngineProxy.noProxyEntries(["*.local", "169.254/16", "10/8", "intranet.example.org", "a*b.org", "x,y", " ", "fe80::/10",
                                            "*.local"])
                == [".local", "169.254.0.0/16", "10.0.0.0/8", "intranet.example.org", "fe80::/10", "localhost", "127.0.0.1", "::1"])
        #expect(EngineProxy.noProxyEntries(["localhost"]) == ["localhost", "127.0.0.1", "::1"])
    }

    /// Parolasız vekil sunucu ortam değişkenleriyle (küçük harf) verilir; parola varsa ortam boştur, rclone'a parolalı
    /// adres (HTTPS öncelikli, yüzde kodlu) gider, aria2'ye parola yalnızca istenince.
    @Test func passwordsStayOutOfTheEnvironment() {
        let http = ProxyServer(host: "proxy.example.org", port: 3128)
        let plain = EngineProxy(http: http, https: http, exceptions: ["*.local"])
        #expect(plain.environment == ["http_proxy": "http://proxy.example.org:3128", "https_proxy": "http://proxy.example.org:3128",
                                      "no_proxy": ".local,localhost,127.0.0.1,::1"])
        #expect(plain.rcloneHTTPProxy == nil && !plain.hasPassword)
        #expect(plain.aria2Options(includeCredentials: true).map(\.0) == ["http-proxy", "https-proxy", "no-proxy"])

        let secure = ProxyServer(host: "::1", port: 8443, user: "alice")
        let credential = ProxyCredential(user: "alice", password: Self.password)
        let withPassword = EngineProxy(http: http, https: secure, httpsCredential: credential)
        #expect(withPassword.environment.isEmpty, "parola ortam değişkenine konmaz")
        #expect(withPassword.rcloneHTTPProxy == "http://alice:pr0xy-gizli-%C5%9Eifre%25%3A%40@[::1]:8443")
        let hidden = withPassword.aria2Options(includeCredentials: false)
        #expect(!hidden.contains { $0.1.contains(Self.password) || $0.0.contains("passwd") })
        #expect(hidden.contains { $0 == ("https-proxy", "http://[::1]:8443") })
        let shown = Dictionary(uniqueKeysWithValues: withPassword.aria2Options(includeCredentials: true))
        #expect(shown["https-proxy-user"] == "alice" && shown["https-proxy-passwd"] == Self.password && shown["http-proxy-passwd"] == nil)
        // Açıklamalar parolayı göstermez.
        for text in [String(describing: withPassword), String(describing: credential), String(reflecting: credential),
                     String(describing: RcloneNetwork(proxy: withPassword))] {
            #expect(!text.contains(Self.password), "\(text)")
        }
        // Parolası anahtar zincirinde bulunamayan vekil sunucu parolasız sayılır (ortam değişkenleriyle, kullanıcı adı olmadan).
        let missing = EngineProxy(system: SystemProxySettings(https: secure)) { _, _ in nil }
        #expect(!missing.hasPassword && missing.environment["https_proxy"] == "http://[::1]:8443")
        let found = EngineProxy(system: SystemProxySettings(http: http, https: secure)) { server, isSecure in
            isSecure && server == secure ? Self.password : nil
        }
        #expect(found.httpsCredential == credential && found.httpCredential == nil)
    }

    /// aria2.conf: parola yalnızca başlatma metninde; `scrubCredentials` onu dosyadan siler ve başka satıra dokunmaz.
    @Test func aria2ConfigurationCarriesThePasswordOnlyWhileStarting() throws {
        let workspace = try Workspace("proxy-conf")
        let proxy = EngineProxy(http: ProxyServer(host: "proxy.example.org", port: 3128, user: "alice"),
                                httpCredential: ProxyCredential(user: "alice", password: Self.password))
        let settings = Aria2Configuration.Settings(proxy: proxy)
        func text(_ credentials: Bool) throws -> String {
            try Aria2Configuration.text(port: 6800, secret: "abc", downloadDirectory: URL(fileURLWithPath: "/tmp"),
                                        session: URL(fileURLWithPath: "/tmp/s"), sessionExists: false, parentPID: 1, settings: settings,
                                        includeProxyCredentials: credentials)
        }
        #expect(!(try text(false)).contains(Self.password))
        let full = try text(true)
        #expect(full.contains("http-proxy-passwd=\(Self.password)") && full.contains("http-proxy=http://proxy.example.org:3128"))
        #expect(full.contains("no-proxy=localhost,127.0.0.1,::1"))
        let conf = workspace.url("aria2.conf")
        try PrivateFiles.write(Data(full.utf8), to: conf)
        Aria2Configuration.scrubCredentials(at: conf)
        let scrubbed = try String(contentsOf: conf, encoding: .utf8)
        #expect(!scrubbed.contains(Self.password) && !scrubbed.contains("http-proxy-user"))
        #expect(scrubbed.contains("rpc-secret=abc") && scrubbed.contains("http-proxy=http://proxy.example.org:3128"))
        #expect(posixPermissions(conf) == 0o600)
        // Satır sonu içeren parola yeni bir seçenek ekleyemez.
        var injected = settings
        injected.proxy?.httpCredential = ProxyCredential(user: "alice", password: "x\nrpc-listen-all=true")
        #expect(throws: EngineError.self) {
            try Aria2Configuration.text(port: 1, secret: "x", downloadDirectory: URL(fileURLWithPath: "/tmp"), session: URL(fileURLWithPath: "/tmp/s"),
                                        sessionExists: false, parentPID: 1, settings: injected, includeProxyCredentials: true)
        }
    }

    /// Transmission'ın `proxy_url` ayarı settings.json'dan silinir (daemon onu kapanırken diske yazardı).
    @Test func transmissionNeverKeepsAProxyURLInItsSettings() {
        let file = TransmissionConfiguration.settings(existing: ["proxy_url": "http://alice:gizli@p:1", "cache-size-mb": 4], port: 1, user: "u",
                                                      password: "p", downloadDirectory: URL(fileURLWithPath: "/tmp"),
                                                      settings: TransmissionConfiguration.Settings())
        #expect(file["proxy_url"] == nil && file["cache-size-mb"]?.int == 4)
    }

    /// Anahtar zincirinden okuma: komut satırında sunucu, kapı, protokol ve kullanıcı adı var, parola yok.
    @Test func keychainLookupReadsTheInternetPassword() async throws {
        let workspace = try Workspace("proxy-keychain")
        let keychain = try TemporaryKeychain(in: workspace.root)
        defer { keychain.delete() }
        let server = ProxyServer(host: "secure.example.org", port: 8443, user: "alice")
        try await Self.storeInternetPassword(Self.asciiPassword, for: server, secure: true, keychain: keychain.url)
        let store = ProxyKeychain(keychain: keychain.url)
        let arguments = store.arguments(for: server, secure: true)
        #expect(arguments.contains("htsx") && arguments.contains("alice") && !arguments.joined().contains(Self.asciiPassword))
        #expect(await store.password(for: server, secure: true) == Self.asciiPassword)
        #expect(await store.password(for: server, secure: false) == nil, "HTTP vekil sunucusunun kaydı yok")
        #expect(await store.password(for: ProxyServer(host: "secure.example.org", port: 8443), secure: true) == nil, "kullanıcı adı yok")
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
