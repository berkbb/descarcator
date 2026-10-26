// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Sıradaki yer değişikliği (madde 18): en üste, bir yukarı, bir aşağı, en alta.
public enum QueueMove: String, CaseIterable, Sendable {
    case top
    case up
    case down
    case bottom

    /// Transmission'ın yöntemi (`queue-move-top`, `-up`, `-down`, `-bottom`).
    public var transmissionMethod: String { "queue-move-\(rawValue)" }
}

/// Listedeki sıra (madde 18). Görünen sıra Descarcator'ındır (`TransferRecord.queueOrder`); her motor kendi sırasını ve
/// sınırlarını tutar. Bir taşıma görünen sırayı değiştirir ve taşınan aktarımların kendi motorlarındaki yerini görünen
/// sıraya göre yeniden yazar: Transmission'da bütün torrentlerin sırası (`queuePosition`), aria2'de bekleyen indirmelerin
/// sırası (`changePosition`), rclone'da sıradaki aktarımların başlama sırası. Farklı motorların aktarımları birbirinin
/// yerini almaz (her motorun ayrı yeri vardır); bir bağlantıyı bir torrentin üstüne taşımak ikisinin de motorunda bir şey
/// değiştirmez.
public enum QueueOrder {
    /// Seçili aktarımları görünen listede taşır; seçilenler kendi aralarındaki sırayı korur.
    public static func moving<ID: Hashable>(_ ids: Set<ID>, in visible: [ID], _ move: QueueMove) -> [ID] {
        var list = visible
        switch move {
        case .top:
            list = visible.filter { ids.contains($0) } + visible.filter { !ids.contains($0) }
        case .bottom:
            list = visible.filter { !ids.contains($0) } + visible.filter { ids.contains($0) }
        case .up:
            guard list.count > 1 else { return list }
            for index in 1..<list.count where ids.contains(list[index]) && !ids.contains(list[index - 1]) {
                list.swapAt(index, index - 1)
            }
        case .down:
            guard list.count > 1 else { return list }
            for index in stride(from: list.count - 2, through: 0, by: -1) where ids.contains(list[index]) && !ids.contains(list[index + 1]) {
                list.swapAt(index, index + 1)
            }
        }
        return list
    }

    /// Listede sürükleme (SwiftUI `onMove`): `offsets`'teki öğeler, sıraları korunarak `destination`'ın önüne alınır
    /// (`destination` taşımadan önceki dizindir).
    public static func moving<ID>(fromOffsets offsets: IndexSet, toOffset destination: Int, in visible: [ID]) -> [ID] {
        let valid = offsets.filter { visible.indices.contains($0) }
        let moved = valid.map { visible[$0] }
        var rest = visible.enumerated().filter { !valid.contains($0.offset) }.map(\.element)
        let insertion = min(max(destination - valid.filter { $0 < destination }.count, 0), rest.count)
        rest.insert(contentsOf: moved, at: insertion)
        return rest
    }

    /// Süzgeçte görünen listenin yeni sırasını bütün listeye yazar: görünen aktarımların bütün listedeki yerleri aynı kalır
    /// ve yeni sırayla doldurulur; görünmeyenler yerinden oynamaz.
    public static func merging<ID: Hashable>(_ newVisible: [ID], into full: [ID]) -> [ID] {
        let shown = Set(newVisible)
        var next = newVisible.makeIterator()
        return full.map { shown.contains($0) ? (next.next() ?? $0) : $0 }
    }

    /// Motor sırasını hedefe getiren en az adım: her adım bir öğeyi çıkarıp verilen dizine koyar (Transmission'ın
    /// `queuePosition`'ı ve aria2'nin `POS_SET`'i böyle çalışır). Hedefte olmayan öğeler kendi aralarındaki sırayla
    /// yerinde kalır; hedefte olup motorda olmayanlar atlanır.
    public static func positionChanges<ID: Hashable>(from current: [ID], to target: [ID]) -> [(id: ID, position: Int)] {
        let present = Set(current)
        let wanted = target.filter { present.contains($0) }
        let desired = merging(wanted, into: current)
        var state = current
        var changes: [(id: ID, position: Int)] = []
        for (position, id) in desired.enumerated() where state[position] != id {
            guard let from = state.firstIndex(of: id) else { continue }
            state.remove(at: from)
            state.insert(id, at: position)
            changes.append((id, position))
        }
        return changes
    }
}
