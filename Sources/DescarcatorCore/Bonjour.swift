// SPDX-License-Identifier: GPL-3.0-or-later
import dnssd
import Foundation
import Network

/// Yerel ağda Bonjour ile duyurulan sunucu türleri. `Support/Info.plist`'teki `NSBonjourServices` bu listeyle birebir
/// aynıdır (testle denetlenir); macOS yerel ağ izni yalnızca orada adı geçen türlere tarama izni verir.
public enum BonjourServiceType: String, CaseIterable, Identifiable, Sendable {
    case sftp = "_sftp-ssh._tcp"
    case smb = "_smb._tcp"
    case webdav = "_webdav._tcp"
    case webdavs = "_webdavs._tcp"
    case ftp = "_ftp._tcp"

    public var id: String { rawValue }

    /// Bağlantı sayfasında seçilecek profil.
    public var profile: ConnectionProfile {
        switch self {
        case .sftp: .sftp
        case .smb: .smb
        case .webdav, .webdavs: .webdav
        case .ftp: .ftp
        }
    }

    /// Kısa ad (protokol adları her dilde aynıdır).
    public var displayName: String {
        switch self {
        case .sftp: "SFTP"
        case .smb: "SMB"
        case .webdav: "WebDAV"
        case .webdavs: "WebDAV (HTTPS)"
        case .ftp: "FTP"
        }
    }

    public var systemImage: String {
        switch self {
        case .webdav, .webdavs: "globe"
        default: "server.rack"
        }
    }
}

/// Yerel ağda bulunan bir sunucu (Bonjour hizmet örneği). Adresi açılırken çözülür (`BonjourResolver`).
public struct NearbyServer: Identifiable, Hashable, Sendable {
    /// Hizmet örneğinin adı ("Berk'in NAS'ı").
    public let name: String
    public let type: BonjourServiceType
    public let domain: String
    /// Bulunduğu ağ arayüzü (çözümleme için; bilinmiyorsa 0, hepsi).
    public let interfaceIndex: UInt32
    /// TXT kaydı (ör. WebDAV'da `path`).
    public let txt: [String: String]

    public var id: String { "\(type.rawValue)|\(domain)|\(name)" }

    public init(name: String, type: BonjourServiceType, domain: String = "local.", interfaceIndex: UInt32 = 0, txt: [String: String] = [:]) {
        self.name = name
        self.type = type
        self.domain = domain
        self.interfaceIndex = interfaceIndex
        self.txt = txt
    }

    /// Çözülen adresle önceden doldurulmuş bağlantı taslağı: profil, sunucu, kapı (WebDAV'da TXT kaydındaki yolla adres)
    /// ve rclone'a uygun, kullanılmayan bir ad. Kullanıcı adı ve parola sayfada girilir.
    public func draft(resolved: ResolvedServer, existingNames: Set<String>) -> ConnectionDraft {
        var draft = ConnectionDraft(name: Self.connectionName(from: name, existing: existingNames), profile: type.profile)
        switch type {
        case .webdav, .webdavs:
            draft.values[.url] = Self.webdavURL(host: resolved.host, port: resolved.port, secure: type == .webdavs, path: txt["path"])
        default:
            draft.values[.host] = resolved.host
            draft.values[.port] = String(resolved.port)
        }
        return draft
    }

    static func webdavURL(host: String, port: Int, secure: Bool, path: String?) -> String {
        var components = URLComponents()
        components.scheme = secure ? "https" : "http"
        components.host = host
        if port != (secure ? 443 : 80) { components.port = port }
        let trimmed = (path ?? "").trimmingCharacters(in: .whitespaces)
        components.path = trimmed.isEmpty ? "/" : trimmed.hasPrefix("/") ? trimmed : "/" + trimmed
        return components.string ?? "\(secure ? "https" : "http")://\(host)/"
    }

    /// Bonjour adından rclone bağlantı adı: izin verilmeyen karakterler atılır ("Berk'in NAS'ı" → "Berkin NASı"), ad
    /// kullanılıyorsa "… 2" eklenir.
    public static func connectionName(from instance: String, existing: Set<String>) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-.+@ "))
        var cleaned = String(String.UnicodeScalarView(instance.unicodeScalars.filter { allowed.contains($0) }))
        while cleaned.contains("  ") { cleaned = cleaned.replacingOccurrences(of: "  ", with: " ") }
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        while cleaned.first == "-" { cleaned.removeFirst() }
        cleaned = String(cleaned.prefix(64)).trimmingCharacters(in: .whitespaces)
        if !ConnectionDraft.isValidName(cleaned) { cleaned = "server" }
        return existing.contains(cleaned) ? ConnectionDraft.copyName(of: cleaned, existing: existing) : cleaned
    }
}

/// Çözülmüş sunucu adresi: Bonjour ana makine adı (ör. "nas.local", IP değişse de geçerli) ve kapı.
public struct ResolvedServer: Equatable, Sendable {
    public let host: String
    public let port: Int

    public init(host: String, port: Int) {
        self.host = host
        self.port = port
    }

    /// dns_sd'nin verdiği değerlerden: sondaki nokta atılır, kapı ağ bayt sırasından çevrilir.
    public init(hostTarget: String, networkPort: UInt16) {
        var host = hostTarget
        while host.hasSuffix(".") { host.removeLast() }
        self.init(host: host, port: Int(UInt16(bigEndian: networkPort)))
    }
}

/// Bonjour hizmet örneğinin ana makine adını ve kapısını çözer (`DNSServiceResolve`). Yalnızca kullanıcı bir sunucuyu
/// seçince çağrılır.
public enum BonjourResolver {
    public enum Failure: Error, Equatable { case failed(Int32), timedOut }

    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var continuation: CheckedContinuation<ResolvedServer, Error>?
        var reference: DNSServiceRef?

        func finish(_ result: Result<ResolvedServer, Error>) {
            lock.lock()
            let continuation = self.continuation
            self.continuation = nil
            let reference = self.reference
            self.reference = nil
            lock.unlock()
            if let reference { DNSServiceRefDeallocate(reference) }
            continuation?.resume(with: result)
        }
    }

    private static let queue = DispatchQueue(label: "com.babadogantech.descarcator.bonjour-resolve")

    public static func resolve(_ server: NearbyServer, timeout: TimeInterval = 5) async throws -> ResolvedServer {
        let box = Box()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                box.continuation = continuation
                var reference: DNSServiceRef?
                let context = Unmanaged.passRetained(box).toOpaque()
                let status = DNSServiceResolve(&reference, 0, server.interfaceIndex, server.name, server.type.rawValue, server.domain,
                                               { _, _, _, error, _, hostTarget, port, _, _, context in
                    guard let context else { return }
                    let box = Unmanaged<Box>.fromOpaque(context).takeUnretainedValue()
                    if error == kDNSServiceErr_NoError, let hostTarget {
                        box.finish(.success(ResolvedServer(hostTarget: String(cString: hostTarget), networkPort: port)))
                    } else {
                        box.finish(.failure(Failure.failed(error)))
                    }
                }, context)
                guard status == kDNSServiceErr_NoError, let reference else {
                    Unmanaged<Box>.fromOpaque(context).release()
                    box.finish(.failure(Failure.failed(status)))
                    return
                }
                box.reference = reference
                DNSServiceSetDispatchQueue(reference, queue)
                queue.asyncAfter(deadline: .now() + timeout) {
                    box.finish(.failure(Failure.timedOut))
                    // passRetained ile alınan sahiplik bırakılır; ham işaretçi @Sendable kapanışa taşınmaz.
                    Unmanaged.passUnretained(box).release()
                }
            }
        }
    }
}

/// Yerel ağdaki SFTP, SMB, WebDAV ve FTP sunucularını izler (`NWBrowser`, her tür için bir tarayıcı). Kullanıcı açınca
/// başlar: ilk taramada macOS yerel ağ izni ister (`NSLocalNetworkUsageDescription`).
public final class BonjourBrowser: @unchecked Sendable {
    public typealias Handler = @Sendable ([NearbyServer]) -> Void

    private let queue = DispatchQueue(label: "com.babadogantech.descarcator.bonjour-browse")
    private var browsers: [NWBrowser] = []
    private var found: [BonjourServiceType: [NearbyServer]] = [:]

    public init() {}

    public func start(onChange: @escaping Handler) {
        queue.async { [self] in
            guard browsers.isEmpty else { return }
            for type in BonjourServiceType.allCases {
                let browser = NWBrowser(for: .bonjourWithTXTRecord(type: type.rawValue, domain: nil), using: NWParameters())
                browser.browseResultsChangedHandler = { [weak self] results, _ in
                    guard let self else { return }
                    self.found[type] = results.compactMap { Self.server(from: $0, type: type) }
                    onChange(self.found.values.flatMap { $0 }.sorted { ($0.name, $0.type.rawValue) < ($1.name, $1.type.rawValue) })
                }
                browser.start(queue: queue)
                browsers.append(browser)
            }
        }
    }

    public func stop() {
        queue.async { [self] in
            browsers.forEach { $0.cancel() }
            browsers = []
            found = [:]
        }
    }

    static func server(from result: NWBrowser.Result, type: BonjourServiceType) -> NearbyServer? {
        guard case .service(let name, _, let domain, let interface) = result.endpoint else { return nil }
        var txt: [String: String] = [:]
        if case .bonjour(let record) = result.metadata { txt = record.dictionary }
        return NearbyServer(name: name, type: type, domain: domain.isEmpty ? "local." : domain,
                            interfaceIndex: UInt32(interface?.index ?? 0), txt: txt)
    }
}
