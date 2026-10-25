// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Son açılan bağlantılar ve klasörler (madde 52; Cyberduck'taki Geçmiş gibi). Uygulama ayarlarında saklanır; en yenisi
/// başta, aynı bağlantı ve klasör bir kez.
public struct ConnectionHistory: Equatable, Sendable {
    public struct Entry: Identifiable, Equatable, Sendable {
        /// rclone bağlantısının adı.
        public let remote: String
        /// Bağlantının kökünden göreli klasör ("" kök).
        public let path: String
        public let opened: Date

        public var id: String { remote + "\u{0}" + path }

        public init(remote: String, path: String, opened: Date) {
            self.remote = remote
            self.path = RemotePath.normalized(path)
            self.opened = opened
        }
    }

    /// Saklanan en çok giriş.
    public static let limit = 12

    public private(set) var entries: [Entry]

    public init(entries: [Entry] = []) {
        self.entries = Array(entries.prefix(Self.limit))
    }

    /// Klasör açıldı: girişi başa alır (varsa eskisini siler), sınırı aşan en eski girişler düşer.
    public mutating func record(remote: String, path: String, at date: Date = Date()) {
        let entry = Entry(remote: remote, path: path, opened: date)
        entries.removeAll { $0.id == entry.id }
        entries.insert(entry, at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
    }

    public mutating func remove(_ id: Entry.ID) { entries.removeAll { $0.id == id } }

    /// Silinen bağlantının girişleri.
    public mutating func removeRemote(_ remote: String) { entries.removeAll { $0.remote == remote } }

    /// Adı değişen bağlantının girişleri yeni adı kullanır (yinelenenler birleşir).
    public mutating func rename(_ old: String, to new: String) {
        var renamed: [Entry] = []
        for entry in entries {
            let moved = entry.remote == old ? Entry(remote: new, path: entry.path, opened: entry.opened) : entry
            if !renamed.contains(where: { $0.id == moved.id }) { renamed.append(moved) }
        }
        entries = renamed
    }

    // MARK: Saklama (UserDefaults)

    /// Ayarlarda saklanan biçim: her giriş bir sözlük ("remote", "path", "opened": 1970'ten beri saniye).
    public var propertyList: [[String: String]] {
        entries.map { ["remote": $0.remote, "path": $0.path, "opened": String($0.opened.timeIntervalSince1970)] }
    }

    /// Eksik ya da bozuk girişler atlanır (eski ve yeni sürümlerin ayarları okunabilir).
    public init(propertyList: Any?) {
        let items = propertyList as? [Any] ?? []
        let entries = items.compactMap { item -> Entry? in
            guard let item = item as? [String: Any], let remote = item["remote"] as? String, !remote.isEmpty else { return nil }
            let path = item["path"] as? String ?? ""
            let opened = (item["opened"] as? String).flatMap(Double.init) ?? (item["opened"] as? Double) ?? 0
            return Entry(remote: remote, path: path, opened: Date(timeIntervalSince1970: opened))
        }
        var unique: [Entry] = []
        for entry in entries where !unique.contains(where: { $0.id == entry.id }) { unique.append(entry) }
        self.init(entries: unique)
    }
}
