// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import Foundation

// MARK: - Listenin görünümü (madde 26)

/// Sıralama, sık satırlar ve torrentlerin parça çubuğu. Sıralama yalnızca gösterimdir: liste sırası (`queueOrder`) ve
/// motorların sırası değişmez; sürükleyerek taşıma yalnızca liste sırası artan gösterilirken açıktır.
extension AppModel {
    /// Parça çubuğu istenen en çok torrent (her yenilemede ikinci bir `torrent-get`; bit alanı parça sayısının sekizde biri).
    static let pieceBarLimit = 200

    /// Anahtar seçilince yönü anahtarın önerdiği yöndür; aynı anahtar yeniden seçilince yön değişmez.
    func setSortKey(_ key: TransferSortKey) {
        guard settings.transferSortKey != key else { return }
        settings.transferSort = TransferSort(key: key, ascending: key.defaultAscending)
    }

    func setSortAscending(_ ascending: Bool) {
        settings.transferSortAscending = ascending
    }

    /// Bitmemiş torrentlerin parçaları (normal satırlarda ve ayar açıkken). Ayrıntılardaki torrent bulunabilirliği de alır
    /// (`TransmissionClient.detailFields`).
    func pieceSummaries(_ live: [Transfer], client: TransmissionClient) async -> [TransferID: PieceSummary] {
        guard settings.showPieceBar, !settings.compactRows else { return [:] }
        let wanted = live.filter { $0.engine == .transmission && !$0.status.isDone && $0.status != .failed && $0.totalBytes != nil }
            .sorted { (records[$0.id]?.queueKey ?? 0, $0.id) < (records[$1.id]?.queueKey ?? 0, $1.id) }
            .prefix(Self.pieceBarLimit)
        guard !wanted.isEmpty,
              let replies = try? await client.torrents(fields: TransmissionMapper.pieceFields, hashes: wanted.map(\.id.native))
        else { return [:] }
        var result: [TransferID: PieceSummary] = [:]
        for reply in replies {
            guard let hash = reply["hashString"]?.string, let summary = PieceSummary(torrent: reply) else { continue }
            result[TransferID(engine: .transmission, native: hash)] = summary
        }
        return result
    }
}
