// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Son kullanılan indirme klasörleri (madde 515): ekleme pencerelerinde Seç… ile seçilen klasörler, en yenisi başta ve her
/// klasör bir kez. Yalnızca yollar saklanır (uygulama ayarlarında, bu Mac'e özgü: dışa aktarılmaz); klasörün hâlâ yerinde
/// olup olmadığına bakılmaz: takılı olmayan bir diskteki klasör seçilirse aktarım diski bekler (madde 67).
public struct RecentFolders: Equatable, Sendable {
    /// Saklanan en çok klasör.
    public static let limit = 8
    public static let maxPathLength = 4_096

    public private(set) var paths: [String]

    /// Saklanan liste: mutlak olmayan, kök olan ya da fazla uzun yollar ve yinelenenler atılır.
    public init(stored: [String]? = nil) {
        var seen = Set<String>()
        paths = Array((stored ?? []).compactMap(Self.normalized).filter { seen.insert($0).inserted }.prefix(Self.limit))
    }

    /// Klasör seçildi: başa alınır (varsa eskisi silinir), sınırı aşan en eskiler düşer.
    public mutating func record(_ folder: URL) {
        guard folder.isFileURL, let path = Self.normalized(folder.path) else { return }
        paths.removeAll { $0 == path }
        paths.insert(path, at: 0)
        if paths.count > Self.limit { paths.removeLast(paths.count - Self.limit) }
    }

    public mutating func clear() { paths = [] }

    /// Şu an seçili olan klasör dışındakiler.
    public func others(than current: URL) -> [String] {
        let currentPath = Self.normalized(current.path)
        return paths.filter { $0 != currentPath }
    }

    static func normalized(_ path: String) -> String? {
        guard path.hasPrefix("/"), path.utf8.count <= maxPathLength, !path.unicodeScalars.contains(where: { $0.value == 0 }) else { return nil }
        let standard = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
        return standard == "/" ? nil : standard
    }
}
