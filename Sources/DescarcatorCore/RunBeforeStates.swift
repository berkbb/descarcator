// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Madde 505: sunucudan Mac'e yazan bir rclone çalışmasının (klasör indirmesi, indirme ya da iki yönlü eşitleme)
/// başlamadan önceki klasör hâli, uygulama kapanınca da kalsın diye `<support>/run-before-states/<UUID>.json`'da
/// (klasör 0700, dosya 0600; yalnızca göreli yollar, boyut, zaman ve inode). Bellekteki hâl çıkışta kaybolurdu: açılışta
/// ya da Sürdür ile yeniden başlayan çalışmanın hâli o an alınıyor, çıkıştan önce gelen dosyalar "önceden vardı" sayılıp
/// karantinasız kalıyordu. Kaydı biten ya da listede olmayan aktarımların dosyaları açılışta silinir.
public struct RunBeforeStates: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// Yalnızca kimliği UUID olan rclone aktarımlarının dosyası olur (ad kimlikten türetilir, başka bir şey yazılmaz).
    public func url(for id: TransferID) -> URL? {
        guard id.engine == .rclone, let uuid = UUID(uuidString: id.native) else { return nil }
        return directory.appendingPathComponent(uuid.uuidString + ".json")
    }

    @discardableResult
    public func save(_ snapshot: LocalFolderSnapshot, for id: TransferID) -> Bool {
        guard let url = url(for: id), let data = try? JSONEncoder().encode(snapshot) else { return false }
        do {
            try PrivateFiles.directory(directory)
            try PrivateFiles.write(data, to: url)
            return true
        } catch {
            return false
        }
    }

    /// Okunamayan ya da bozuk dosya nil (çalışma o zaman bugünkü gibi yeni bir hâlle sürer).
    public func load(for id: TransferID) -> LocalFolderSnapshot? {
        guard let url = url(for: id), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LocalFolderSnapshot.self, from: data)
    }

    public func remove(for id: TransferID) {
        guard let url = url(for: id) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Yalnızca `keeping`'deki aktarımların dosyaları kalır; klasördeki başka her `<UUID>.json` ve yarım yazılmış
    /// geçici dosya silinir. - Returns: Silinen dosya sayısı.
    @discardableResult
    public func prune(keeping ids: Set<TransferID>) -> Int {
        guard let names = DirectoryEntries.names(atPath: directory.path) else { return 0 }
        let kept = Set(ids.compactMap { url(for: $0)?.lastPathComponent })
        var removed = 0
        for name in names where !kept.contains(name) {
            if (try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))) != nil { removed += 1 }
        }
        return removed
    }
}
