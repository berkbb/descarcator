// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Darwin
import UniformTypeIdentifiers

/// Satır simgelerinin önbelleği (madde 95, Arhivar `FileIcons`'tan uyarlandı): liste aktarımlar sürerken saniyede bir
/// yenilenir ve `NSWorkspace.icon(forFile:)` her satırın her çiziminde çağrılmamalı. Yerel dosyaların simgeleri yol başına,
/// türlerinki tür kimliği başına saklanır; ikisi de en çok `limit` öğe tutar (dolunca boşaltılır). Yol başına simge,
/// dosya değişince (aygıt, inode, tür, değişiklik ve durum zamanı; özel simge ve içerik değişikliği durum zamanını
/// değiştirir) yeniden okunur. Bağlantılar izlenmez (`lstat`).
@MainActor enum FileIconCache {
    static let limit = 256

    private struct Stamp: Equatable {
        var device: dev_t
        var inode: ino_t
        var mode: mode_t
        var modified: timespec
        var changed: timespec

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            mode = info.st_mode
            modified = info.st_mtimespec
            changed = info.st_ctimespec
        }

        static func == (lhs: Stamp, rhs: Stamp) -> Bool {
            lhs.device == rhs.device && lhs.inode == rhs.inode && lhs.mode == rhs.mode
                && lhs.modified.tv_sec == rhs.modified.tv_sec && lhs.modified.tv_nsec == rhs.modified.tv_nsec
                && lhs.changed.tv_sec == rhs.changed.tv_sec && lhs.changed.tv_nsec == rhs.changed.tv_nsec
        }
    }

    private static var byPath: [String: (stamp: Stamp, image: NSImage)] = [:]
    private static var byType: [String: NSImage] = [:]

    /// Saklanan yol simgelerinin sayısı (testler).
    static var cachedPathCount: Int { byPath.count }

    /// Yerel öğenin Finder simgesi; öğe yoksa genel veri simgesi.
    static func icon(forFile path: String) -> NSImage {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            byPath[path] = nil
            return icon(for: .data)
        }
        let stamp = Stamp(info)
        if let cached = byPath[path], cached.stamp == stamp { return cached.image }
        if byPath[path] == nil, byPath.count >= limit { byPath.removeAll(keepingCapacity: true) }
        let image = NSWorkspace.shared.icon(forFile: path)
        byPath[path] = (stamp, image)
        return image
    }

    /// Türün genel simgesi.
    static func icon(for type: UTType) -> NSImage {
        if let cached = byType[type.identifier] { return cached }
        if byType.count >= limit { byType.removeAll(keepingCapacity: true) }
        let image = NSWorkspace.shared.icon(for: type)
        byType[type.identifier] = image
        return image
    }

    /// Sunucudaki öğenin simgesi: klasör ya da adının uzantısının türü (bilinmeyen uzantı genel veri simgesi).
    static func icon(forName name: String, isDirectory: Bool) -> NSImage {
        if isDirectory { return icon(for: .folder) }
        let ext = (name as NSString).pathExtension
        return icon(for: ext.isEmpty ? .data : UTType(filenameExtension: ext) ?? .data)
    }
}
