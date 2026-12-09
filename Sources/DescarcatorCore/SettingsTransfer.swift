// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Madde 84: etiketleri, indirme klasörü kurallarını, hız takvimini, ağ ve kuyruk ayarlarını başka bir Mac'e taşıma
/// (Copiator'ın `SetupTransfer`'ı ve Curatare'nin `PortableRules`'ı örnek alındı). Dosya sürümlü bir JSON'dur; ev klasörü
/// altındaki yollar `~/` ile yazılır. Gizli bilgiler, kum havuzu, güncelleme ve bu Mac'e özgü seçimler ile sunucu
/// bağlantıları hiçbir zaman yazılmaz (`neverExported`). Okuma hoşgörülüdür: okunamayan her giriş nedeniyle reddedilir,
/// geri kalanı alınır; içe aktarılan kurallar yeni kimlik alır ve motorların yazamayacağı yerlerdeki klasörler
/// (`EngineSandbox.protectedFromWriting`) reddedilir.
public enum SettingsTransfer {
    public static let format = "descarcator-settings"
    public static let version = 1
    /// İçe aktarılan dosyanın en büyük boyutu.
    public static let maxSize = 4_000_000

    /// Hiçbir zaman dışa aktarılmayan (ve dosyada bulunsa da alınmayan) ayarlar. Tanılama raporunun ayar bölümü de bu
    /// listeyi kullanır (madde 118).
    public static let neverExported: Set<String> = [
        // Gizli bilgiler ve onları taşıyabilen değerler (engel listesi ve izleyici adresleri bir belirteç içerebilir)
        "rcloneConfigPath", "rcloneEncryptConfig", "blocklistURL", "extraTrackers", "proxyPassword",
        // Kum havuzu ve motor seçimleri
        "unsandboxedEngines", "customEnginePaths", "managedEngines",
        // Güncellemeler
        "blocklistLastUpdate",
        // Bu Mac'e özgü seçimler
        "mountFolderPath", "mountCachePath", "mountedVolumes", "watchFolderPath", "incompleteDirectoryPath", "keyboardShortcuts",
        "ejectWhenDoneDisks", "recentDownloadFolders",
        // Sunucu bağlantıları
        "lastConnection", "lastConnectionPath", "lastConnectionShown", "connectionHistory", "remoteStartFolders",
        "serverRetentionConsent", "retentionVersionFolders",
    ]

    /// Listede olan ya da adı bir gizli bilgiyi andıran anahtar.
    public static func isNeverExported(_ key: String) -> Bool {
        let lower = key.lowercased()
        return neverExported.contains(key) || ["password", "secret", "token", "passkey", "credential"].contains { lower.contains($0) }
    }

    /// Bir ayarın değeri.
    public enum Value: Codable, Equatable, Sendable {
        case bool(Bool)
        case number(Double)
        case text(String)

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let value = try? container.decode(Bool.self) {
                self = .bool(value)
            } else if let value = try? container.decode(Double.self) {
                self = .number(value)
            } else {
                self = .text(try container.decode(String.self))
            }
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .bool(let value): try container.encode(value)
            case .number(let value):
                if value.rounded() == value, abs(value) < 1e15 { try container.encode(Int(value)) } else { try container.encode(value) }
            case .text(let value): try container.encode(value)
            }
        }
    }

    /// Bir ayarın kabul edilen biçimi (uygulama verir; aralık dışı değer reddedilir).
    public enum Kind: Sendable {
        case bool
        case integer(ClosedRange<Int>)
        case decimal(ClosedRange<Double>)
        /// Mutlak bir klasör yolu.
        case folder
    }

    /// Okunan dosyadaki bir girişin neden alınmadığı.
    public struct Rejection: Equatable, Sendable, Identifiable {
        public enum Reason: Equatable, Sendable {
            case unknownSetting
            case neverImported
            case invalidValue
            case invalidEntry
            case notAbsolute
            case protectedFolder
        }

        public var id: Int
        /// Dosyada yazıldığı biçimiyle ayar adı, etiket adı ya da klasör.
        public var entry: String
        public var reason: Reason
    }

    public enum Failure: Error, Equatable, Sendable {
        /// Descarcator ayar dosyası değil ya da bozuk.
        case notSettings
        /// Bu sürümün okumadığı (eski ya da daha yeni) bir biçim.
        case unsupportedVersion(Int)
        case tooLarge
    }

    /// İçe aktarılacak klasör: bu Mac'te yoksa önizlemede yeniden seçilebilir.
    public enum Place: Hashable, Sendable {
        case setting(String)
        case label(String)
        case rule(UUID)
    }

    /// Dosyadan okunan, içe aktarmaya hazır ayarlar (yollar bu Mac'in ev klasörüne açılmış).
    public struct Contents: Equatable, Sendable {
        public var sourceVersion: Int
        public var values: [String: Value]
        public var labels: [LabelGroup]
        public var folderRules: [DownloadFolderRule]
        public var hasLabels: Bool
        public var hasFolderRules: Bool
        public var rejected: [Rejection]

        /// Bir yerin klasörü.
        public func folder(at place: Place) -> String? {
            switch place {
            case .setting(let key): if case .text(let path) = values[key] { path } else { nil }
            case .label(let name): labels.first { $0.name == name }?.downloadFolder
            case .rule(let id): folderRules.first { $0.id == id }?.folder
            }
        }

        /// Bütün klasörler, dosyadaki sırayla.
        public var places: [Place] {
            values.keys.sorted().filter { if case .text = values[$0] { true } else { false } }.map(Place.setting)
                + labels.filter { $0.downloadFolder != nil }.map { .label($0.name) } + folderRules.map { .rule($0.id) }
        }

        /// Bu Mac'te bulunmayan klasörler.
        public func missingFolders(fileManager: FileManager = .default) -> [Place] {
            places.filter { place in folder(at: place).map { !fileManager.fileExists(atPath: $0) } ?? false }
        }

        /// Bir klasörü yeniden seçer; motorların yazamayacağı bir yer seçildiyse değişmez (`false`).
        @discardableResult
        public mutating func remap(_ place: Place, to url: URL, home: URL) -> Bool {
            let path = url.standardizedFileURL.path
            guard path.hasPrefix("/"), !SettingsTransfer.isProtected(path, home: home) else { return false }
            switch place {
            case .setting(let key): values[key] = .text(path)
            case .label(let name):
                guard let index = labels.firstIndex(where: { $0.name == name }) else { return false }
                labels[index].downloadFolder = path
            case .rule(let id):
                guard let index = folderRules.firstIndex(where: { $0.id == id }) else { return false }
                folderRules[index].folder = path
            }
            return true
        }
    }

    // MARK: Dışa aktarma

    private struct PortableRule: Codable {
        var enabled: Bool?
        var kind: String?
        var extensions: [String]?
        var folder: String?
    }

    private struct Archive: Encodable {
        var format: String
        var version: Int
        var exportedAt: Date
        var settings: [String: Value]
        var labels: [LabelGroup]
        var folderRules: [PortableRule]
    }

    /// Dosyanın içeriği. Listedeki ayarlar ve adı gizli bilgi andıranlar yazılmaz; ev klasörü altındaki yollar `~/` olur.
    public static func export(values: [String: Value], labels: [LabelGroup], folderRules: [DownloadFolderRule], home: URL,
                              now: Date = Date()) throws -> Data {
        let homePath = Self.homePath(home)
        var settings: [String: Value] = [:]
        for (key, value) in values where !isNeverExported(key) {
            if case .text(let text) = value { settings[key] = .text(portable(text, home: homePath)) } else { settings[key] = value }
        }
        let archive = Archive(
            format: format, version: version, exportedAt: now, settings: settings,
            labels: LabelGroup.cleaned(labels).map { $0.with(folder: $0.downloadFolder.map { portable($0, home: homePath) }) },
            folderRules: DownloadFolderRules.cleaned(folderRules).map {
                PortableRule(enabled: $0.isEnabled, kind: $0.kindName, extensions: $0.extensions, folder: portable($0.folder, home: homePath))
            })
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(archive)
    }

    // MARK: İçe aktarma

    private struct Head: Decodable {
        var format: String
        var version: Int
    }

    private struct Body: Decodable {
        var settings: [String: Value?]?
        var labels: [Entry<PortableLabel>]?
        var folderRules: [Entry<PortableRule>]?
        var hasLabels = false
        var hasFolderRules = false

        private enum CodingKeys: String, CodingKey { case settings, labels, folderRules }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            settings = try? container.decodeIfPresent([String: Lenient<Value>].self, forKey: .settings)?.mapValues(\.value)
            labels = try? container.decodeIfPresent([Entry<PortableLabel>].self, forKey: .labels)
            folderRules = try? container.decodeIfPresent([Entry<PortableRule>].self, forKey: .folderRules)
            hasLabels = labels != nil
            hasFolderRules = folderRules != nil
        }
    }

    private struct PortableLabel: Decodable {
        var name: String?
        var downloadFolder: String?
    }

    private struct Lenient<T: Decodable>: Decodable {
        var value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    /// Okunamayan bir dizi girişi yalnızca kendisi reddedilir.
    private struct Entry<T: Decodable>: Decodable {
        var value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    /// Dosyayı okur ve denetler; hiçbir ayarı değiştirmez.
    /// - Parameter schema: Uygulamanın taşınabilir ayarları ve kabul ettiği değerler.
    public static func read(_ data: Data, schema: [String: Kind], home: URL) throws -> Contents {
        guard data.count <= maxSize else { throw Failure.tooLarge }
        let decoder = JSONDecoder()
        guard let head = try? decoder.decode(Head.self, from: data), head.format == format else { throw Failure.notSettings }
        guard head.version == version else { throw Failure.unsupportedVersion(head.version) }
        guard let body = try? decoder.decode(Body.self, from: data) else { throw Failure.notSettings }
        let homePath = Self.homePath(home)
        var rejected: [Rejection] = []
        func reject(_ entry: String, _ reason: Rejection.Reason) {
            rejected.append(Rejection(id: rejected.count, entry: entry, reason: reason))
        }
        /// Klasör: `~/` açılır; mutlak olmayan ve korunan yerler reddedilir.
        func folder(_ raw: String, entry: String) -> String? {
            guard let path = expanded(raw, home: homePath) else {
                reject(entry, .notAbsolute)
                return nil
            }
            if isProtected(path, home: home) {
                reject(entry, .protectedFolder)
                return nil
            }
            return path
        }

        var values: [String: Value] = [:]
        for key in (body.settings ?? [:]).keys.sorted() {
            if isNeverExported(key) {
                reject(key, .neverImported)
                continue
            }
            guard let kind = schema[key] else {
                reject(key, .unknownSetting)
                continue
            }
            switch (kind, body.settings?[key] ?? nil) {
            case (.bool, .bool(let value)?): values[key] = .bool(value)
            case (.integer(let range), .number(let value)?) where value.rounded() == value && range.contains(Int(exactly: value) ?? Int.min):
                values[key] = .number(value)
            case (.decimal(let range), .number(let value)?) where range.contains(value): values[key] = .number(value)
            case (.folder, .text(let raw)?):
                if let path = folder(raw, entry: key) { values[key] = .text(path) }
            default: reject(key, .invalidValue)
            }
        }

        var labels: [LabelGroup] = []
        for entry in body.labels ?? [] {
            guard let item = entry.value, case .success(let name)? = item.name.map(TransferLabels.validate) else {
                reject(entry.value?.name ?? "", .invalidEntry)
                continue
            }
            guard !labels.contains(where: { $0.name == name }) else { continue }
            if let raw = item.downloadFolder {
                guard let path = folder(raw, entry: name) else { continue }
                labels.append(LabelGroup(name: name, downloadFolder: path))
            } else {
                labels.append(LabelGroup(name: name))
            }
        }

        var rules: [DownloadFolderRule] = []
        for entry in body.folderRules ?? [] {
            guard let item = entry.value, let raw = item.folder else {
                reject(entry.value?.folder ?? "", .invalidEntry)
                continue
            }
            let kind = item.kind.flatMap { $0.isEmpty ? nil : $0 }
            var rule = DownloadFolderRule(isEnabled: item.enabled ?? true, kind: nil, extensions: item.extensions ?? [], folder: "")
            rule.kindName = kind
            guard rule.kindName != nil || !rule.extensions.isEmpty else {
                reject(raw, .invalidEntry)
                continue
            }
            guard let path = folder(raw, entry: raw) else { continue }
            rule.folder = path
            rules.append(rule)
        }

        return Contents(sourceVersion: head.version, values: values, labels: Array(labels.prefix(TransferLabels.maxLabels)),
                        folderRules: Array(rules.prefix(DownloadFolderRules.maxRules)), hasLabels: body.hasLabels,
                        hasFolderRules: body.hasFolderRules, rejected: rejected)
    }

    // MARK: Birleştirme

    public enum Mode: String, CaseIterable, Identifiable, Sendable {
        /// Var olan etiketler ve kurallar kalır, yalnızca yenileri eklenir (varsayılan).
        case merge
        /// Dosyadaki etiket ve kural listeleri var olanların yerini alır.
        case replace

        public var id: String { rawValue }
    }

    /// Onaylanınca uygulanacak sonuç.
    public struct Plan: Equatable, Sendable {
        public var changedSettings: [String]
        public var labels: [LabelGroup]
        public var folderRules: [DownloadFolderRule]
        public var addedLabels: Int
        public var removedLabels: Int
        public var addedRules: Int
        public var removedRules: Int
    }

    public static func plan(_ contents: Contents, mode: Mode, values current: [String: Value], labels: [LabelGroup],
                            folderRules: [DownloadFolderRule]) -> Plan {
        let changed = contents.values.keys.sorted().filter { current[$0] != contents.values[$0] }
        let replacesLabels = mode == .replace && contents.hasLabels
        let keptLabels = replacesLabels ? [] : labels
        let newLabels = contents.labels.filter { label in !keptLabels.contains { $0.name == label.name } }
        let resultLabels = Array((keptLabels + newLabels).prefix(TransferLabels.maxLabels))
        let replacesRules = mode == .replace && contents.hasFolderRules
        let keptRules = replacesRules ? [] : folderRules
        func same(_ a: DownloadFolderRule, _ b: DownloadFolderRule) -> Bool {
            a.kindName == b.kindName && a.extensions == b.extensions && a.folder == b.folder
        }
        let newRules = contents.folderRules.filter { rule in !keptRules.contains { same($0, rule) } }
        let resultRules = Array((keptRules + newRules).prefix(DownloadFolderRules.maxRules))
        return Plan(changedSettings: changed, labels: resultLabels, folderRules: resultRules,
                    addedLabels: resultLabels.count - keptLabels.count, removedLabels: replacesLabels ? labels.count : 0,
                    addedRules: resultRules.count - keptRules.count, removedRules: replacesRules ? folderRules.count : 0)
    }

    // MARK: Yollar

    /// Motorların hiçbir zaman yazamayacağı bir yer mi (`EngineSandbox.protectedFromWriting`).
    public static func isProtected(_ path: String, home: URL) -> Bool {
        let resolved = EngineSandbox.key(EngineSandbox.resolved(URL(fileURLWithPath: path)).path)
        return EngineSandbox.protectedFromWriting(home: home).contains {
            $0.matches(resolved) || $0.matches(resolved + "/descarcator-folder-probe")
        }
    }

    static func homePath(_ home: URL) -> String { (home.path as NSString).standardizingPath }

    static func portable(_ path: String, home: String) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// `~` ve `~/` verilen ev klasörüne açılır; mutlak olmayan yol (`~kullanıcı` dahil) için nil.
    static func expanded(_ raw: String, home: String) -> String? {
        let path: String
        if raw == "~" {
            path = home
        } else if raw.hasPrefix("~/") {
            path = home + raw.dropFirst()
        } else if raw.hasPrefix("/") {
            path = raw
        } else {
            return nil
        }
        guard !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        return (path as NSString).standardizingPath
    }
}

private extension LabelGroup {
    func with(folder: String?) -> LabelGroup {
        var copy = self
        copy.downloadFolder = folder
        return copy
    }
}
