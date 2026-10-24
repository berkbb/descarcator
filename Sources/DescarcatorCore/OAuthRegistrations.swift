// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Tarayıcıda oturum açılan hizmetler: her biri için Descarcator'ın kendi OAuth uygulama kaydı kullanılır (rclone'un
/// paylaşılan kayıtlarına dayanılmaz). Kayıtların nasıl oluşturulacağı `docs/oauth-registrations.md`'dedir.
public enum OAuthService: String, CaseIterable, Identifiable, Sendable {
    case google
    /// Tek bir Microsoft Entra uygulaması: OneDrive (kişisel ve iş) ve SharePoint.
    case microsoft
    case dropbox
    case box
    case pcloud

    public var id: String { rawValue }

    /// Hizmetin adı (ürün adları her dilde aynıdır).
    public var displayName: String {
        switch self {
        case .google: "Google"
        case .microsoft: "Microsoft"
        case .dropbox: "Dropbox"
        case .box: "Box"
        case .pcloud: "pCloud"
        }
    }

    /// Bu kaydı kullanan rclone arka uçları (yapılandırmadaki `type` değerleri).
    public var backends: Set<String> {
        switch self {
        case .google: ["drive", "google cloud storage"]
        case .microsoft: ["onedrive"]
        case .dropbox: ["dropbox"]
        case .box: ["box"]
        case .pcloud: ["pcloud"]
        }
    }

    public static func forBackend(_ backend: String) -> OAuthService? {
        allCases.first { $0.backends.contains(backend) }
    }

    /// Paketteki rclone v1.75.2'nin bu hizmette gönderdiği `redirect_uri` (rclone'un 53682 kapısındaki yerel sunucusu).
    /// Kayıtta birebir bu adres girilmelidir; `LiveEngineTests.oauthRedirectsMatchTheBundledRclone` denetler.
    public var redirectURI: String {
        switch self {
        case .google, .box: "http://127.0.0.1:53682/"
        case .microsoft, .dropbox, .pcloud: "http://localhost:53682/"
        }
    }
}

/// Bir OAuth istemcisi. Masaüstü uygulamaları açık istemcilerdir (RFC 8252): gizli anahtar uygulamanın içinde durur ve
/// gizli sayılmaz. Yine de hiçbir zaman günlüğe, komut satırına ya da kullanıcıya gösterilen bir metne yazılmaz.
public struct OAuthClient: Equatable, Sendable {
    public let id: String
    public let secret: String

    public init(id: String, secret: String) {
        self.id = id
        self.secret = secret
    }

    /// Kayıt oluşturulmuş (istemci kimliği girilmiş).
    public var isConfigured: Bool { !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// Descarcator'ın OAuth kayıtları. **Tek kaynak `builtIn`'dir**: kayıt oluşturulunca kimlik ve gizli anahtar yalnızca
/// buraya yazılır. Boş kalan hizmette bugünkü davranış sürer (kullanıcının kendi istemci kimliği ya da rclone'un
/// paylaşılan istemcisi, Google'da kullanımdan kaldırma uyarısıyla).
public struct OAuthRegistrations: Equatable, Sendable {
    public var clients: [OAuthService: OAuthClient]

    public init(clients: [OAuthService: OAuthClient]) {
        self.clients = clients
    }

    /// Uygulamayla gelen kayıtlar. Henüz hiçbiri oluşturulmadı (bkz. docs/oauth-registrations.md).
    public static let builtIn = OAuthRegistrations(clients: [
        .google: OAuthClient(id: "", secret: ""),
        .microsoft: OAuthClient(id: "", secret: ""),
        .dropbox: OAuthClient(id: "", secret: ""),
        .box: OAuthClient(id: "", secret: ""),
        .pcloud: OAuthClient(id: "", secret: ""),
    ])

    /// Hizmetin oluşturulmuş kaydı (yoksa nil).
    public func client(for service: OAuthService) -> OAuthClient? {
        clients[service].flatMap { $0.isConfigured ? $0 : nil }
    }

    /// rclone arka ucunun oluşturulmuş kaydı (yoksa nil).
    public func client(forBackend backend: String) -> OAuthClient? {
        OAuthService.forBackend(backend).flatMap(client(for:))
    }

    /// rclone'a verilecek değerler (`client_id`, `client_secret`); kayıt yoksa boş.
    public func parameters(forBackend backend: String) -> [String: String] {
        guard let client = client(forBackend: backend) else { return [:] }
        var parameters = ["client_id": client.id]
        if !client.secret.isEmpty { parameters["client_secret"] = client.secret }
        return parameters
    }
}
