// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Tarayıcıdaki arama ve süzme (madde 29): geçerli klasörün öğeleri ada göre süzülür, gizli öğeler ("." ile başlayan)
/// isteğe göre gösterilir; alt klasörlerde arama geçerli klasörün özyinelemeli listesinden yapılır.
public enum RemoteEntryFilter {
    /// Alt klasörlerde aramanın en çok gösterdiği sonuç (çok büyük klasörlerde liste sınırlanır).
    public static let searchResultLimit = 2000

    /// Öğenin `base` klasörüne göre yolu ("alt/dosya.txt"); öğe klasörün içinde değilse kendi yolu.
    public static func relativePath(_ entry: RemoteEntry, below base: String) -> String {
        let base = RemotePath.normalized(base)
        let path = RemotePath.normalized(entry.path)
        guard !base.isEmpty else { return path }
        return path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : path
    }

    /// Öğe gizli mi: `base` klasöründen sonraki herhangi bir bileşeni "." ile başlıyor (gizli bir klasörün içindekiler de
    /// gizlidir).
    public static func isHidden(_ entry: RemoteEntry, below base: String) -> Bool {
        RemotePath.components(relativePath(entry, below: base)).contains { $0.hasPrefix(".") }
    }

    /// Ad sorguyla eşleşiyor mu: büyük-küçük harf ve aksan duyarsız, dile göre ("ş" "s" ile de bulunur). Boş sorgu her
    /// öğeyle eşleşir.
    public static func matches(_ entry: RemoteEntry, query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || entry.name.localizedStandardContains(query)
    }

    /// Gösterilecek öğeler: gizliler (istenmiyorsa) çıkarılır, kalanlar adlarına göre süzülür. Sıra korunur.
    public static func visible(_ entries: [RemoteEntry], query: String, showsHidden: Bool, below base: String) -> [RemoteEntry] {
        entries.filter { (showsHidden || !isHidden($0, below: base)) && matches($0, query: query) }
    }

    /// Alt klasörlerde aramanın sonuçları: geçerli klasörün kendisi dışındaki eşleşen öğeler, yola göre sıralı ve
    /// `searchResultLimit` ile sınırlı. - Returns: Sonuçlar ve sınırın aşılıp aşılmadığı.
    public static func searchResults(_ entries: [RemoteEntry], query: String, showsHidden: Bool,
                                     below base: String) -> (entries: [RemoteEntry], truncated: Bool) {
        let base = RemotePath.normalized(base)
        let matching = visible(entries.filter { RemotePath.normalized($0.path) != base }, query: query, showsHidden: showsHidden, below: base)
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return (Array(matching.prefix(searchResultLimit)), matching.count > searchResultLimit)
    }
}

extension RcloneClient {
    /// Klasörün bütün alt öğeleri (`operations/list` `recurse`), arka planda bir iş olarak: görev iptal edilince (arama
    /// değişti, klasör değişti) rclone'daki listeleme de durdurulur.
    public func listRecursively(_ remote: RemoteConnection, path: String) async throws -> [RemoteEntry] {
        let (_, status) = try await runJobStatus("operations/list", [
            "fs": .string(remote.fs), "remote": .string(RemotePath.normalized(path)), "opt": ["recurse": true],
        ], poll: .milliseconds(200))
        guard status.success else { throw RPCError.engine(status.error ?? "") }
        return (status.output?["list"]?.array ?? []).compactMap(Self.entry)
    }
}
