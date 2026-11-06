// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// MARK: - Klasör yüklemesinin ya da indirmesinin önizlemesi (madde 115)

/// Başlamadan önce bir klasör aktarımının özeti: aktarılacak dosyalar ve boyutları, Atlanan Dosyalar listesinin dışarıda
/// bıraktıkları, atlanan sembolik bağlar ve FAT32'ye sığmayan dosyalar. Ana iş parçacığının dışında okunur ve sınırlıdır:
/// en çok `maxEntries` öğe (sunucuda en çok `maxFolders` klasör listelenir); sınıra varınca `isCapped`.
///
/// Atlanan Dosyalar desenleri rclone'daki gibi her derinlikte bir ada uyar (`TransferExclusions.rules`); "/" ile biten
/// desen yalnızca klasöre uyar. "/" içeren desen (madde 502) rclone'daki gibi köke göre yolun sonundaki tam bileşenlere
/// uyar, "/" ile başlayan desen yalnızca kökten; `*` "/"yi geçmez (`**` içeren desende geçer). `{a,b}` yaklaşık
/// değerlendirilir (`fnmatch`).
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
    /// Aynı klasördeki başka bir aktarılan addan yalnızca büyük-küçük harfle (ya da Unicode biçimiyle) ayrılan adlar
    /// (madde 502): büyük-küçük harf ayırmayan bir diskte ya da sunucuda tek öğeye düşerler.
    public var clashes = 0
    /// İlk çakışan adlar (köke göre yollar, en çok `shownSkipped`).
    public var clashNames: [String] = []
    public var isCapped = false

    public static let maxEntries = 50_000
    public static let maxFolders = 2_000
    public static let shownSkipped = 5

    public init() {}

    /// Atlanan Dosyalar desenlerinden biri bu öğeye uyar.
    /// - Parameter path: Öğenin aktarılan klasörün köküne göre yolu ("/" içeren desenler için; nil: ad).
    public static func isExcluded(_ name: String, path: String? = nil, isDirectory: Bool, patterns: [String]) -> Bool {
        patterns.contains { pattern in
            guard TransferExclusions.isValid(pattern) else { return false }
            var trimmed = pattern
            if trimmed.hasSuffix("/**") { trimmed.removeLast(3) }
            let foldersOnly = trimmed.hasSuffix("/")
            if foldersOnly { trimmed.removeLast() }
            guard !trimmed.isEmpty, !foldersOnly || isDirectory else { return false }
            guard trimmed.contains("/") else { return fnmatch(trimmed, name, 0) == 0 }
            let flags = trimmed.contains("**") ? 0 : FNM_PATHNAME
            let relative = path ?? name
            if trimmed.hasPrefix("/") { return fnmatch(String(trimmed.dropFirst()), relative, flags) == 0 }
            // Yolun sonundaki tam bileşenler: "a/b/c" için "a/b/c", "b/c" ve "c" denenir.
            var candidate = Substring(relative)
            while true {
                if fnmatch(trimmed, String(candidate), flags) == 0 { return true }
                guard let slash = candidate.firstIndex(of: "/") else { return false }
                candidate = candidate[candidate.index(after: slash)...]
            }
        }
    }

    private mutating func skip(_ path: String, bytes size: Int64) {
        skippedFiles += 1
        skippedBytes = skippedBytes.addingReportingOverflow(size).overflow ? .max : skippedBytes + size
        if skippedNames.count < Self.shownSkipped { skippedNames.append(path) }
    }

    /// Bir klasörün aktarılan adları: ilk addan sonra aynı katlanmış ada sahip her ad bir çakışmadır (Swift'in `String`
    /// eşitliği NFC ile NFD'yi aynı sayar).
    private mutating func noteClashes(_ items: [(name: String, path: String)]) {
        var seen = Set<String>()
        for item in items where !seen.insert(UniqueName.caseFolded(item.name)).inserted {
            clashes += 1
            if clashNames.count < Self.shownSkipped { clashNames.append(item.path) }
        }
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
            var kept: [(name: String, path: String)] = []
            for name in DirectoryEntries.names(atPath: relative.isEmpty ? root : root + "/" + relative) ?? [] {
                seen += 1
                guard seen <= limit else {
                    preview.noteClashes(kept)
                    preview.isCapped = true
                    return preview
                }
                let path = relative.isEmpty ? name : relative + "/" + name
                var info = stat()
                guard lstat(root + "/" + path, &info) == 0 else { continue }
                let kind = info.st_mode & S_IFMT
                if isExcluded(name, path: path, isDirectory: kind == S_IFDIR, patterns: exclusions) {
                    preview.skip(path, bytes: kind == S_IFREG ? Int64(info.st_size) : 0)
                    continue
                }
                kept.append((name, path))
                switch kind {
                case S_IFDIR: folders.append(path)
                case S_IFREG: preview.add(Int64(info.st_size), limit: fileSizeLimit)
                case S_IFLNK where skipsLinks: preview.skippedLinks += 1
                default: break
                }
            }
            preview.noteClashes(kept)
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
            var kept: [(name: String, path: String)] = []
            for entry in try await list(folder) {
                seen += 1
                guard seen <= limit else {
                    preview.noteClashes(kept)
                    preview.isCapped = true
                    return preview
                }
                let full = RemotePath.normalized(entry.path)
                let path = prefix.isEmpty ? full : String(full.dropFirst(min(full.count, prefix.count + 1)))
                if isExcluded(entry.name, path: path, isDirectory: entry.isDirectory, patterns: exclusions) {
                    preview.skip(path, bytes: entry.isDirectory ? 0 : max(entry.size ?? 0, 0))
                    continue
                }
                kept.append((entry.name, path))
                if entry.isDirectory {
                    folders.append(entry.path)
                } else {
                    preview.add(max(entry.size ?? 0, 0), limit: fileSizeLimit)
                }
            }
            preview.noteClashes(kept)
        }
        return preview
    }
}
