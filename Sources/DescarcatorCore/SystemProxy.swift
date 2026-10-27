// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import SystemConfiguration

/// macOS'te ayarlanmış bir vekil sunucu (Sistem Ayarları › Ağ › Ayrıntılar › Vekil Sunucular).
public struct ProxyServer: Hashable, Sendable {
    public var host: String
    public var port: Int
    /// "Vekil sunucu parola gerektirir" seçiliyse kullanıcı adı (`HTTPUser`, `HTTPSUser`); parola anahtar zincirindedir.
    public var user: String?

    public init(host: String, port: Int, user: String? = nil) {
        self.host = host
        self.port = port
        self.user = user.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// "sunucu:kapı" (IPv6 adresi köşeli ayraç içinde).
    public var authority: String { (host.contains(":") ? "[\(host)]" : host) + ":\(port)" }

    /// Vekil sunucunun adresi; kimlik bilgisi yalnızca `credential` verilirse eklenir (yüzde kodlanmış).
    public func url(credential: ProxyCredential? = nil) -> String {
        guard let credential else { return "http://\(authority)" }
        return "http://\(ProxyServer.encoded(credential.user)):\(ProxyServer.encoded(credential.password))@\(authority)"
    }

    static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")) ?? ""
    }

    /// Geçerli bir sunucu adı ve kapı mı (satır sonu, boşluk ya da adres sözdizimi içermez).
    var isValid: Bool {
        (1...65_535).contains(port) && !host.isEmpty && host.count <= 255
            && !host.unicodeScalars.contains { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) || "/@?#\\\"'".unicodeScalars.contains($0) }
    }
}

/// Vekil sunucunun kullanıcı adı ve parolası. Parola hiçbir zaman yazdırılmaz (`description`).
public struct ProxyCredential: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let user: String
    public let password: String

    public init(user: String, password: String) {
        self.user = user
        self.password = password
    }

    public var description: String { "ProxyCredential(\(user), <parola gizli>)" }
    public var debugDescription: String { description }
}

/// macOS'in vekil sunucu ayarları (`SCDynamicStoreCopyProxies`, madde 48). Desteklenen: HTTP ve HTTPS (güvenli web) vekil
/// sunucuları, istisna listesi ve kullanıcı adı. Desteklenmeyen (motorlar doğrudan bağlanır, Ayarlar söyler): otomatik
/// yapılandırma (PAC adresi, WPAD keşfi), SOCKS ve FTP vekil sunucuları, "basit ana bilgisayar adlarını hariç tut".
public struct SystemProxySettings: Equatable, Sendable {
    public var http: ProxyServer?
    public var https: ProxyServer?
    public var exceptions: [String]
    public var excludesSimpleHostnames: Bool
    /// PAC adresi ya da WPAD açık: betik motorlarda çalıştırılamaz.
    public var usesAutomaticConfiguration: Bool
    public var usesSOCKS: Bool

    public init(http: ProxyServer? = nil, https: ProxyServer? = nil, exceptions: [String] = [], excludesSimpleHostnames: Bool = false,
                usesAutomaticConfiguration: Bool = false, usesSOCKS: Bool = false) {
        self.http = http
        self.https = https
        self.exceptions = exceptions
        self.excludesSimpleHostnames = excludesSimpleHostnames
        self.usesAutomaticConfiguration = usesAutomaticConfiguration
        self.usesSOCKS = usesSOCKS
    }

    public static let none = SystemProxySettings()

    public var isEmpty: Bool { http == nil && https == nil }
    /// Parola gerektiren bir vekil sunucu var mı.
    public var needsPassword: Bool { http?.user != nil || https?.user != nil }

    /// `SCDynamicStoreCopyProxies` sözlüğünden (anahtarlar `SCSchemaDefinitions.h`'daki adlardır).
    public init(dictionary: [String: Any]) {
        func flag(_ key: String) -> Bool { (dictionary[key] as? NSNumber)?.intValue == 1 }
        func server(_ prefix: String) -> ProxyServer? {
            guard flag("\(prefix)Enable"), let host = dictionary["\(prefix)Proxy"] as? String,
                  let port = (dictionary["\(prefix)Port"] as? NSNumber)?.intValue else { return nil }
            let server = ProxyServer(host: host.trimmingCharacters(in: .whitespaces), port: port, user: dictionary["\(prefix)User"] as? String)
            return server.isValid ? server : nil
        }
        self.init(http: server("HTTP"), https: server("HTTPS"), exceptions: (dictionary["ExceptionsList"] as? [String]) ?? [],
                  excludesSimpleHostnames: flag("ExcludeSimpleHostnames"),
                  usesAutomaticConfiguration: flag("ProxyAutoConfigEnable") || flag("ProxyAutoDiscoveryEnable"),
                  usesSOCKS: flag("SOCKSEnable"))
    }

    /// Bu Mac'in şu anki ayarları (configd'ye tek sorgu; ucuzdur).
    public static func current() -> SystemProxySettings {
        guard let dictionary = SCDynamicStoreCopyProxies(nil) as? [String: Any] else { return .none }
        return SystemProxySettings(dictionary: dictionary)
    }
}

/// Motorlara verilen vekil sunucu (madde 48). Parolalar hiçbir zaman ortam değişkenine, komut satırına, günlüğe ya da kum
/// havuzu profiline girmez:
/// - aria2: sunucu, istisnalar ve (varsa) kullanıcı adı ile parola yapılandırma dosyasındadır; parola dosyaya yalnızca
///   aria2 açılırken yazılır ve aria2 yanıt verir vermez dosyadan silinir. `changeGlobalOption` kullanılmaz: aria2 RPC ile
///   değişen genel seçenekleri her indirmenin kopyasına ve oturum dosyasına (aria2.session) düz metin olarak yazar.
/// - rclone rcd: parola yoksa küçük harfli `http_proxy`/`https_proxy`/`no_proxy` ortam değişkenleri (Go); parola varsa
///   rclone'un `HTTPProxy` (`--http-proxy`) seçeneği, kimlik doğrulamalı rc üzerinden `options/set` ile, ilk HTTP
///   isteğinden önce. rclone'un bu seçeneğinin istisna listesi yoktur.
/// - Transmission ve Finder birimleri: yalnızca parolasız vekil sunucu, ortam değişkenleriyle (libcurl, Go); parola
///   gerekiyorsa doğrudan bağlanırlar.
public struct EngineProxy: Equatable, Sendable, CustomStringConvertible {
    public var http: ProxyServer?
    public var https: ProxyServer?
    public var httpCredential: ProxyCredential?
    public var httpsCredential: ProxyCredential?
    /// Vekil sunucu kullanılmayan adlar ve ağlar (motorların ortak biçimi; yerel adresler her zaman).
    public var noProxy: [String]

    public static let loopback = ["localhost", "127.0.0.1", "::1"]

    public init(http: ProxyServer? = nil, https: ProxyServer? = nil, httpCredential: ProxyCredential? = nil,
                httpsCredential: ProxyCredential? = nil, exceptions: [String] = []) {
        self.http = http
        self.https = https
        self.httpCredential = http == nil ? nil : httpCredential
        self.httpsCredential = https == nil ? nil : httpsCredential
        noProxy = Self.noProxyEntries(exceptions)
    }

    /// - Parameter password: Vekil sunucunun anahtar zincirindeki parolası (bulunamadıysa nil: kullanıcı adı olmadan
    ///   denenir).
    public init(system: SystemProxySettings, password: (ProxyServer, Bool) -> String?) {
        func credential(_ server: ProxyServer?, secure: Bool) -> ProxyCredential? {
            guard let server, let user = server.user, let password = password(server, secure) else { return nil }
            return ProxyCredential(user: user, password: password)
        }
        self.init(http: system.http, https: system.https, httpCredential: credential(system.http, secure: false),
                  httpsCredential: credential(system.https, secure: true), exceptions: system.exceptions)
    }

    public var isEmpty: Bool { http == nil && https == nil }
    /// Motorlara bir parola verilmesi gerekiyor mu.
    public var hasPassword: Bool { httpCredential != nil || httpsCredential != nil }
    /// Parolalar: günlüklerden silinecek bilinen değerler (madde 51).
    public var passwords: [String] { [httpCredential, httpsCredential].compactMap { $0?.password } }

    /// macOS istisnalarını motorların biçimine çevirir: "*.örnek.com" → ".örnek.com" (aria2, libcurl ve Go alt alan
    /// adlarını böyle eşler), "169.254/16" → "169.254.0.0/16"; ortada "*" olan desenler atlanır. Yerel adresler eklenir.
    public static func noProxyEntries(_ exceptions: [String]) -> [String] {
        var result: [String] = []
        for raw in exceptions {
            var entry = raw.trimmingCharacters(in: .whitespaces)
            if entry.hasPrefix("*.") { entry.removeFirst() }
            guard !entry.isEmpty, !entry.contains("*"), entry.count <= 255,
                  !entry.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) || ",\"'".unicodeScalars.contains($0) })
            else { continue }
            if let slash = entry.firstIndex(of: "/") {
                let address = entry[..<slash]
                let parts = address.split(separator: ".", omittingEmptySubsequences: false)
                if !address.contains(":"), (1...4).contains(parts.count), parts.allSatisfy({ UInt8($0) != nil }) {
                    entry = (parts.map(String.init) + Array(repeating: "0", count: 4 - parts.count)).joined(separator: ".") + entry[slash...]
                }
            }
            if !result.contains(entry) { result.append(entry) }
        }
        return result + loopback.filter { !result.contains($0) }
    }

    /// aria2'nin seçenekleri (yapılandırma dosyasına). Parola yalnızca `includeCredentials` ile eklenir.
    public func aria2Options(includeCredentials: Bool) -> [(String, String)] {
        guard !isEmpty else { return [] }
        var options: [(String, String)] = []
        if let http { options.append(("http-proxy", http.url())) }
        if let https { options.append(("https-proxy", https.url())) }
        options.append(("no-proxy", noProxy.joined(separator: ",")))
        if includeCredentials {
            if let httpCredential {
                options += [("http-proxy-user", httpCredential.user), ("http-proxy-passwd", httpCredential.password)]
            }
            if let httpsCredential {
                options += [("https-proxy-user", httpsCredential.user), ("https-proxy-passwd", httpsCredential.password)]
            }
        }
        return options
    }

    /// Transmission (libcurl), rclone (Go) ve Finder birimleri için ortam değişkenleri. Parola gerekiyorsa boştur: parola
    /// ortam değişkenine konmaz (aynı kullanıcının süreçleri `ps -E` ile okuyabilir).
    public var environment: [String: String] {
        guard !isEmpty, !hasPassword else { return [:] }
        var values: [String: String] = ["no_proxy": noProxy.joined(separator: ",")]
        if let http { values["http_proxy"] = http.url() }
        if let https { values["https_proxy"] = https.url() }
        return values
    }

    /// rclone'un `HTTPProxy` değeri (parola gerekiyorsa; HTTPS vekil sunucusu öncelikli, çünkü rclone'un tek bir vekil
    /// sunucu seçeneği vardır ve bulut trafiği HTTPS'tir).
    public var rcloneHTTPProxy: String? {
        guard hasPassword else { return nil }
        if let https { return https.url(credential: httpsCredential) }
        return http.map { $0.url(credential: httpCredential) }
    }

    public var description: String {
        "EngineProxy(http: \(http?.authority ?? "-"), https: \(https?.authority ?? "-"), password: \(hasPassword), noProxy: \(noProxy))"
    }
}

/// Vekil sunucu parolası anahtar zincirinden (macOS onu "internet parolası" olarak saklar: sunucu, kapı, protokol `htpx` ya
/// da `htsx`, hesap = kullanıcı adı). `/usr/bin/security find-internet-password … -w` ile okunur; komut satırında yalnızca
/// sunucu, kapı ve kullanıcı adı vardır, parola standart çıktıdan okunur. Uygulama parolayı hiçbir zaman sormaz ve saklamaz.
public struct ProxyKeychain: Sendable {
    /// nil: arama listesindeki anahtar zincirleri (giriş ve sistem). Testler geçici bir anahtar zinciri verir.
    public let keychain: URL?

    public init(keychain: URL? = nil) { self.keychain = keychain }

    public static func protocolCode(secure: Bool) -> String { secure ? "htsx" : "htpx" }

    public func arguments(for server: ProxyServer, secure: Bool) -> [String] {
        var arguments = ["find-internet-password", "-s", server.host, "-P", String(server.port), "-r", Self.protocolCode(secure: secure)]
        if let user = server.user { arguments += ["-a", user] }
        arguments.append("-w")
        if let keychain { arguments.append(keychain.path) }
        return arguments
    }

    /// Parola (bulunamazsa ya da yazdırılabilir ASCII değilse nil: `security -w` öbürlerini onaltılık yazar).
    public func password(for server: ProxyServer, secure: Bool) async -> String? {
        guard server.user != nil,
              let output = try? await OneShot.run(RcloneKeychain.tool, arguments: arguments(for: server, secure: secure), timeout: 120),
              output.exitCode == 0 else { return nil }
        let password = output.text.hasSuffix("\n") ? String(output.text.dropLast()) : output.text
        return RcloneKeychain.isUsablePassword(password) ? password : nil
    }
}
