// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Yeni Bağlantı sayfasında desteklenen sunucu türleri (rclone arka uçları). OAuth ile oturum açılan hizmetler
/// (Google Drive, Dropbox, OneDrive…) `rclone config` ile eklenir ve listede kendiliğinden görünür.
public enum ConnectionKind: String, CaseIterable, Identifiable, Sendable {
    case sftp
    case ftp
    case webdav
    case s3
    case smb
    case http

    public var id: String { rawValue }

    /// rclone arka uç adı.
    public var backend: String { rawValue }

    /// Gösterilen ad (protokol adları her dilde aynıdır).
    public var displayName: String {
        switch self {
        case .sftp: "SFTP"
        case .ftp: "FTP"
        case .webdav: "WebDAV"
        case .s3: "Amazon S3"
        case .smb: "SMB"
        case .http: "HTTP"
        }
    }

    public var systemImage: String {
        switch self {
        case .sftp, .ftp, .smb: "server.rack"
        case .webdav, .http: "globe"
        case .s3: "cloud"
        }
    }

    public var fields: [ConnectionField] {
        switch self {
        case .sftp: [.host, .port, .user, .password, .keyFile]
        case .ftp: [.host, .port, .user, .password, .explicitTLS]
        case .webdav: [.url, .vendor, .user, .password]
        case .s3: [.provider, .accessKey, .secretKey, .region, .endpoint]
        case .smb: [.host, .user, .password, .domain]
        case .http: [.url]
        }
    }

    public var defaultPort: String? {
        switch self {
        case .sftp: "22"
        case .ftp: "21"
        default: nil
        }
    }
}

/// Bağlantı alanları; `parameter` rclone'daki adıdır.
public enum ConnectionField: String, CaseIterable, Identifiable, Sendable {
    case host, port, user, password, keyFile, explicitTLS, url, vendor, provider, accessKey, secretKey, region, endpoint, domain

    public var id: String { rawValue }

    public var parameter: String {
        switch self {
        case .host: "host"
        case .port: "port"
        case .user: "user"
        case .password: "pass"
        case .keyFile: "key_file"
        case .explicitTLS: "explicit_tls"
        case .url: "url"
        case .vendor: "vendor"
        case .provider: "provider"
        case .accessKey: "access_key_id"
        case .secretKey: "secret_access_key"
        case .region: "region"
        case .endpoint: "endpoint"
        case .domain: "domain"
        }
    }

    public var isSecret: Bool { self == .password || self == .secretKey }
    public var isToggle: Bool { self == .explicitTLS }
    public var isRequired: Bool { [.host, .url, .accessKey, .secretKey].contains(self) }

    /// Seçenekli alanların değerleri (rclone adları).
    public var choices: [String]? {
        switch self {
        case .vendor: ["other", "nextcloud", "owncloud", "sharepoint", "fastmail", "rclone"]
        case .provider: ["AWS", "Cloudflare", "DigitalOcean", "GCS", "Minio", "Wasabi", "Other"]
        default: nil
        }
    }
}

/// Yeni bağlantı taslağı ve doğrulaması.
public struct ConnectionDraft: Equatable, Sendable {
    public var name: String
    public var kind: ConnectionKind
    public var values: [ConnectionField: String]

    public init(name: String = "", kind: ConnectionKind = .sftp, values: [ConnectionField: String] = [:]) {
        self.name = name
        self.kind = kind
        self.values = values
    }

    public enum Problem: Equatable, Sendable {
        case invalidName
        case nameInUse
        case missing(ConnectionField)
        case invalidPort
        case invalidURL
    }

    /// rclone bağlantı adları: harf, rakam, "_", "-", ".", "+", "@" ve boşluk; boşluk ya da "-" ile başlamaz, boşlukla bitmez.
    public static func isValidName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 64, name.first != " ", name.first != "-", name.last != " " else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar) || "_-.+@ ".unicodeScalars.contains(scalar)
        }
    }

    public func problems(existingNames: Set<String>) -> [Problem] {
        var problems: [Problem] = []
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !Self.isValidName(trimmed) { problems.append(.invalidName) }
        if existingNames.contains(trimmed) { problems.append(.nameInUse) }
        for field in kind.fields where field.isRequired {
            if (values[field] ?? "").trimmingCharacters(in: .whitespaces).isEmpty { problems.append(.missing(field)) }
        }
        if kind.fields.contains(.port), let port = values[.port], !port.isEmpty {
            if Int(port).map({ !(1...65535).contains($0) }) ?? true { problems.append(.invalidPort) }
        }
        if kind.fields.contains(.url), let text = values[.url], !text.isEmpty {
            let scheme = URL(string: text)?.scheme?.lowercased()
            if scheme != "http" && scheme != "https" || URL(string: text)?.host?.isEmpty != false { problems.append(.invalidURL) }
        }
        if kind.fields.contains(.endpoint), let text = values[.endpoint], !text.isEmpty, URL(string: text)?.scheme == nil {
            problems.append(.invalidURL)
        }
        return problems
    }

    /// rclone `config/create` parametreleri (boş değerler gönderilmez).
    public var parameters: [String: String] {
        var parameters: [String: String] = [:]
        for field in kind.fields {
            let value = (values[field] ?? "").trimmingCharacters(in: field.isSecret ? [] : .whitespaces)
            if field.isToggle {
                parameters[field.parameter] = value == "true" ? "true" : "false"
            } else if !value.isEmpty {
                parameters[field.parameter] = value
            }
        }
        if kind == .s3 { parameters["provider"] = parameters["provider"] ?? "AWS" }
        if kind == .webdav { parameters["vendor"] = parameters["vendor"] ?? "other" }
        if kind == .s3, parameters["access_key_id"] != nil { parameters["env_auth"] = "false" }
        return parameters
    }
}
