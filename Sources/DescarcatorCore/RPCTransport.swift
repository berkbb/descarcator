// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Motorların JSON-RPC yanıtları için esnek JSON değeri. aria2 sayıları metin olarak, Transmission ve rclone sayı olarak
/// gönderir; değerler okunurken her iki biçim de kabul edilir.
public enum JSONValue: Equatable, Sendable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value):
            // Tam sayılar "5.0" değil "5" olarak gider (Transmission kimlikleri ve sınırlar tam sayı ister).
            if value.rounded() == value, abs(value) < 9.0e15 { try container.encode(Int64(value)) } else { try container.encode(value) }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let object) = self { return object[key] }
        return nil
    }

    /// Sayılar metin olarak: Int64'e tam sığan tam sayılar ondalıksız ("5"), öbürleri Double yazımıyla ("1e+19", "1.5").
    /// JSON'daki 10000000000000000000 gibi bir sayı Double olarak 1e19'dur; `Int64(value)` ile çevrilseydi uygulama
    /// çökerdi (madde 135'in bulanıklık testi buldu).
    public var string: String? {
        switch self {
        case .string(let value): value
        case .number(let value): Int64(exactly: value).map { String($0) } ?? String(value)
        case .bool(let value): String(value)
        default: nil
        }
    }

    /// Sayı ya da sayı içeren metin ("5000000"). Int64 sınırını aşan değerler sınıra çekilir.
    public var int64: Int64? {
        switch self {
        case .number(let value):
            guard value.isFinite else { return nil }
            if value >= 9.2e18 { return .max }
            if value <= -9.2e18 { return .min }
            return Int64(value)
        case .string(let value):
            let trimmed = value.trimmingCharacters(in: .whitespaces)
            if let parsed = Int64(trimmed) { return parsed }
            if !trimmed.isEmpty, trimmed.allSatisfy(\.isNumber) { return .max }
            return nil
        default: return nil
        }
    }

    public var int: Int? { int64.map { Int(clamping: $0) } }

    public var double: Double? {
        switch self {
        case .number(let value): value
        case .string(let value): Double(value)
        default: nil
        }
    }

    public var bool: Bool? {
        switch self {
        case .bool(let value): value
        case .string(let value): value == "true" ? true : value == "false" ? false : nil
        case .number(let value): value != 0
        default: nil
        }
    }

    public var array: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var object: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    public func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// Önce hızlı yol (`scan`, JSONFastScan.swift): yalnızca JSONDecoder yolunun aynı değeri vereceği kesin olan belgeler.
    /// Öbür her belge (hatalar dahil) bugünkü gibi JSONDecoder'dan geçer; tek fark: `FastJSONScanner.maxDepth`'ten derin
    /// iç içe belge okunmaz, hata verir. JSONDecoder 512 kaba kadar iner ve `init(from:)` her kapta özyinelenir: eşzamanlılık
    /// iş parçacıklarının küçük yığınında birkaç yüz kap süreci düşürüyordu (hata ayıklama derlemesinin test koşusunda görüldü: yaklaşık 500 kapta
    /// SIGBUS). Motorların yanıtları on kabı geçmez.
    public static func decode(_ data: Data) throws -> JSONValue {
        if let value = scan(data) { return value }
        guard !nestsDeeper(than: FastJSONScanner.maxDepth, data) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "The JSON document is nested too deeply."))
        }
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// Belgede `limit`'ten çok iç içe kap var mı (metinlerin içindeki ayraçlar sayılmaz). Bozuk belgede sayı kaba olabilir:
    /// sınırı aşan bozuk belge de hata verir, JSONDecoder da onu okumazdı.
    static func nestsDeeper(than limit: Int, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var depth = 0
            var inString = false
            var escaped = false
            for byte in raw {
                if inString {
                    if escaped { escaped = false } else if byte == UInt8(ascii: "\\") { escaped = true } else if byte == UInt8(ascii: "\"") { inString = false }
                    continue
                }
                switch byte {
                case UInt8(ascii: "\""): inString = true
                case UInt8(ascii: "["), UInt8(ascii: "{"):
                    depth += 1
                    if depth > limit { return true }
                case UInt8(ascii: "]"), UInt8(ascii: "}"): depth -= 1
                default: break
                }
            }
            return false
        }
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByFloatLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}

/// Bir RPC isteğinin yanıtı.
public struct HTTPResponse: Sendable {
    public let status: Int
    /// Başlık adları küçük harfle.
    public let headers: [String: String]
    public let body: Data

    public init(status: Int, headers: [String: String], body: Data) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

/// Motor RPC'lerinin taşıyıcısı; testlerde sahte bir taşıyıcı verilir.
public protocol RPCTransport: Sendable {
    func post(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) async throws -> HTTPResponse
}

/// Motor RPC hataları.
public enum RPCError: Error, Equatable, Sendable {
    /// Motor yanıt vermiyor (henüz başlamadı ya da kapandı).
    case unreachable(String)
    case unauthorized
    case http(Int)
    case invalidResponse
    /// Motorun kendi hata iletisi (ham metin).
    case engine(String)
}

/// URLSession ile yalnızca 127.0.0.1'e giden taşıyıcı: önbellek, çerez ve vekil sunucu kullanmaz.
public final class LoopbackTransport: RPCTransport {
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    public func post(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) async throws -> HTTPResponse {
        // Kimlik bilgileri yalnızca yerel motorlara gider: başka bir adrese istek atılmaz.
        guard url.scheme == "http", url.host == "127.0.0.1" else { throw RPCError.unreachable(url.absoluteString) }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw RPCError.invalidResponse }
            var lowered: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                if let key = key as? String, let value = value as? String { lowered[key.lowercased()] = value }
            }
            return HTTPResponse(status: http.statusCode, headers: lowered, body: data)
        } catch let error as RPCError {
            throw error
        } catch {
            throw RPCError.unreachable(error.localizedDescription)
        }
    }
}

enum BasicAuth {
    static func header(user: String, password: String) -> String {
        "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()
    }
}
