// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Uzak bir öğenin adresi (Cyberduck'taki "Copy URL"): bağlantının rclone bölümündeki sunucu, kapı ve kullanıcı adıyla
/// `sftp://kullanıcı@sunucu/~/yol`, `ftp://…`, `smb://…`, WebDAV ve HTTP'de `url` + yol, S3'te `https://…`. Parola, anahtar,
/// oturum belirteci ya da adresteki sorgu (ör. imzalar) hiçbir zaman eklenmez.
public enum RemoteAddress {
    /// Adres verilebilen bağlantı türleri.
    public static func hasURL(type: String) -> Bool { ["sftp", "ftp", "smb", "webdav", "http", "s3"].contains(type) }

    /// rclone yolu ("ad:klasör/dosya"); her bağlantı için vardır, Terminal'de rclone ile kullanılabilir.
    public static func rclonePath(of path: String, on remote: RemoteConnection) -> String { remote.fs + RemotePath.normalized(path) }

    /// Öğenin adresi; bağlantı türünün bir adres biçimi yoksa ya da bölümde sunucu yoksa nil.
    /// - Parameter section: Bağlantının rclone bölümü (`config/get`); yalnızca sunucu, kapı, kullanıcı ve adres okunur.
    public static func url(type: String, section: [String: String], path: String) -> URL? {
        let parts = RemotePath.components(path)
        func value(_ key: String) -> String? { section[key].flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }
        func isOn(_ key: String) -> Bool { value(key)?.lowercased() == "true" }
        switch type {
        case "sftp":
            // rclone'da yollar kullanıcının ev klasörüne göredir ("~").
            return server(scheme: "sftp", host: value("host"), port: value("port"), defaultPort: 22, user: value("user"),
                          path: "/~" + parts.map { "/" + $0 }.joined())
        case "ftp":
            let secure = isOn("tls") || isOn("explicit_tls")
            return server(scheme: secure ? "ftps" : "ftp", host: value("host"), port: value("port"),
                          defaultPort: isOn("tls") ? 990 : 21, user: value("user"), path: "/" + parts.joined(separator: "/"))
        case "smb":
            return server(scheme: "smb", host: value("host"), port: value("port"), defaultPort: 445, user: value("user"),
                          path: "/" + parts.joined(separator: "/"))
        case "webdav", "http":
            guard let base = value("url") else { return nil }
            return appending(parts, to: base)
        case "s3":
            return s3(section: section, parts: parts)
        default:
            return nil
        }
    }

    private static func server(scheme: String, host: String?, port: String?, defaultPort: Int, user: String?, path: String) -> URL? {
        guard let host else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.user = user
        if host.contains(":"), !host.hasPrefix("[") { components.percentEncodedHost = "[\(host)]" } else { components.host = host }
        if let port = port.flatMap(Int.init), port != defaultPort { components.port = port }
        components.path = path
        return components.url
    }

    /// Adresin sonuna yol eklenir; adresteki kullanıcı adı, parola, sorgu ve parça atılır.
    private static func appending(_ parts: [String], to base: String) -> URL? {
        guard var components = URLComponents(string: base), let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme), components.host?.isEmpty == false else { return nil }
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        var path = components.path
        if !path.hasSuffix("/") { path += "/" }
        components.path = path + parts.joined(separator: "/")
        return components.url
    }

    /// S3: AWS'de sanal sunucu biçimi (`https://kova.s3.bölge.amazonaws.com/anahtar`), başka uç noktalarda yol biçimi
    /// (`https://uç-nokta/kova/anahtar`).
    private static func s3(section: [String: String], parts: [String]) -> URL? {
        guard let bucket = parts.first else { return nil }
        let key = parts.dropFirst().joined(separator: "/")
        let endpoint = section["endpoint"]?.trimmingCharacters(in: .whitespaces) ?? ""
        let provider = section["provider"] ?? "AWS"
        if endpoint.isEmpty {
            guard provider == "AWS" else { return nil }
            let region = section["region"]?.trimmingCharacters(in: .whitespaces) ?? ""
            let host = region.isEmpty || region == "us-east-1" ? "\(bucket).s3.amazonaws.com" : "\(bucket).s3.\(region).amazonaws.com"
            var components = URLComponents()
            components.scheme = "https"
            components.host = host
            components.path = "/" + key
            return components.url
        }
        return appending(parts, to: endpoint.contains("://") ? endpoint : "https://" + endpoint)
    }
}

extension RcloneClient {
    /// Öğenin adresi (`config/get` ile bağlantının bölümünden; parolalar okunsa da kullanılmaz).
    public func address(of path: String, on remote: RemoteConnection) async throws -> URL? {
        guard RemoteAddress.hasURL(type: remote.type) else { return nil }
        return RemoteAddress.url(type: remote.type, section: try await section(remote.name), path: path)
    }
}
