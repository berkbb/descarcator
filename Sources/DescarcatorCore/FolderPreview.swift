// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// MARK: - Klasör yüklemesinin ya da indirmesinin önizlemesi (madde 115)

/// Başlamadan önce bir klasör aktarımının özeti: aktarılacak dosyalar ve boyutları, Atlanan Dosyalar listesinin dışarıda
/// bıraktıkları, atlanan sembolik bağlar ve FAT32'ye sığmayan dosyalar. Ana iş parçacığının dışında okunur ve sınırlıdır:
/// en çok `maxEntries` öğe (sunucuda en çok `maxFolders` klasör listelenir); sınıra varınca `isCapped`.
///
/// Atlanan Dosyalar desenleri rclone'daki gibi her derinlikte bir ada uyar (`TransferExclusions.rules`); "/" ile biten
/// desen yalnızca klasöre uyar, "/" içeren desenler önizlemede değerlendirilmez (rclone onları da uygular), `{a,b}`
/// yaklaşık değerlendirilir (`fnmatch`).
public struct FolderPreview: Equatable, Sendable {
    public var files = 0
    public var bytes: Int64 = 0
    public var skippedFiles = 0
    public var skippedBytes: Int64 = 0
    /// Dışarıda kalan ilk öğeler (köke göre yollar, en çok `shownSkipped`).
    public var skippedNames: [String] = []
    /// Atlanan sembolik bağlar (yalnızca yüklemede, bağlar "Atla" ile).
    public var skippedLinks = 0
    /// Diske sığmayan dosyalar (FAT32, 4 GiB − 1 bayt).
    public var tooLarge = 0
    public var isCapped = false

    public static let maxEntries = 50_000
    public static let maxFolders = 2_000
    public static let shownSkipped = 5

    public init() {}

    /// Atlanan Dosyalar desenlerinden biri bu ada uyar.
    public static func isExcluded(_ name: String, isDirectory: Bool, patterns: [String]) -> Bool {
        patterns.contains { pattern in
            guard TransferExclusions.isValid(pattern) else { return false }
            var trimmed = pattern
            if trimmed.hasSuffix("/**") { trimmed.removeLast(3) }
            let foldersOnly = trimmed.hasSuffix("/")
            if foldersOnly { trimmed.removeLast() }
            guard !trimmed.isEmpty, !trimmed.contains("/"), !foldersOnly || isDirectory else { return false }
            return fnmatch(trimmed, name, 0) == 0
        }
    }

    private mutating func skip(_ path: String, bytes size: Int64) {
        skippedFiles += 1
        skippedBytes = skippedBytes.addingReportingOverflow(size).overflow ? .max : skippedBytes + size
        if skippedNames.count < Self.shownSkipped { skippedNames.append(path) }
    }

    private mutating func add(_ size: Int64, limit: Int64?) {
        files += 1
        bytes = bytes.addingReportingOverflow(size).overflow ? .max : bytes + size
        if let limit, size > limit { tooLarge += 1 }
    }

    /// Mac'teki bir klasör (yükleme). `readdir` ve `lstat`; bağlar izlenmez. Dışlanan bir klasörün içi okunmaz ve klasör
    /// atlanan tek öğe sayılır.
    public static func local(root: String, exclusions: [String], skipsLinks: Bool = true, fileSizeLimit: Int64? = nil,
                             limit: Int = maxEntries) -> FolderPreview {
        var preview = FolderPreview()
        var seen = 0
        var folders = [""]
        while let relative = folders.popLast() {
            for name in DirectoryEntries.names(atPath: relative.isEmpty ? root : root + "/" + relative) ?? [] {
                seen += 1
                guard seen <= limit else {
                    preview.isCapped = true
                    return preview
                }
                let path = relative.isEmpty ? name : relative + "/" + name
                var info = stat()
                guard lstat(root + "/" + path, &info) == 0 else { continue }
                let kind = info.st_mode & S_IFMT
                if isExcluded(name, isDirectory: kind == S_IFDIR, patterns: exclusions) {
                    preview.skip(path, bytes: kind == S_IFREG ? Int64(info.st_size) : 0)
                    continue
                }
                switch kind {
                case S_IFDIR: folders.append(path)
                case S_IFREG: preview.add(Int64(info.st_size), limit: fileSizeLimit)
                case S_IFLNK where skipsLinks: preview.skippedLinks += 1
                default: break
                }
            }
        }
        return preview
    }

    /// Sunucudaki bir klasör (indirme): klasör klasör listelenir (`operations/list`), en çok `maxFolders` çağrı.
    /// - Parameter list: Bir klasörün öğeleri (yol sunucudaki tam yoldur).
    public static func remote(root: String, exclusions: [String], fileSizeLimit: Int64? = nil, limit: Int = maxEntries,
                              maxFolders: Int = maxFolders, list: @Sendable (String) async throws -> [RemoteEntry]) async throws -> FolderPreview {
        var preview = FolderPreview()
        var seen = 0
        var listed = 0
        var folders = [root]
        let prefix = RemotePath.normalized(root)
        while let folder = folders.popLast() {
            guard listed < maxFolders else {
                preview.isCapped = true
                return preview
            }
            listed += 1
            try Task.checkCancellation()
            for entry in try await list(folder) {
                seen += 1
                guard seen <= limit else {
                    preview.isCapped = true
                    return preview
                }
                let full = RemotePath.normalized(entry.path)
                let path = prefix.isEmpty ? full : String(full.dropFirst(min(full.count, prefix.count + 1)))
                if isExcluded(entry.name, isDirectory: entry.isDirectory, patterns: exclusions) {
                    preview.skip(path, bytes: entry.isDirectory ? 0 : max(entry.size ?? 0, 0))
                    continue
                }
                if entry.isDirectory {
                    folders.append(entry.path)
                } else {
                    preview.add(max(entry.size ?? 0, 0), limit: fileSizeLimit)
                }
            }
        }
        return preview
    }
}
