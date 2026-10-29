// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorShared
import Foundation

// MARK: - Sıralama (madde 26)

/// Listenin sıralama anahtarı. `queue` uygulamanın liste sırasıdır (`TransferRecord.queueOrder`, madde 18): sürükleyerek
/// taşıma ve Sıra menüsü onu değiştirir; öbür anahtarlar yalnızca gösterimi sıralar, motorların sırasına dokunmaz.
public enum TransferSortKey: String, CaseIterable, Codable, Identifiable, Sendable {
    case queue
    case name
    case progress
    case dateAdded
    case speed
    case ratio

    public var id: String { rawValue }

    /// Anahtar seçilince önerilen yön: sıra ve ad artan, öbürleri büyükten küçüğe (en yeni, en hızlı önce).
    public var defaultAscending: Bool { self == .queue || self == .name }
}

/// Listenin sıralaması. Eşit değerlerde liste sırası korunur (kararlı), böylece satırlar yenilemelerde yer değiştirmez.
public struct TransferSort: Equatable, Sendable {
    public var key: TransferSortKey
    public var ascending: Bool

    public init(key: TransferSortKey = .queue, ascending: Bool = true) {
        self.key = key
        self.ascending = ascending
    }

    /// Sürükleyerek taşıma yalnızca liste sırası artan gösterilirken anlamlıdır.
    public var allowsManualOrder: Bool { key == .queue && ascending }

    /// - Parameter transfers: Liste sırasıyla (uygulamanın `transfers` dizisi gibi).
    public func sorted(_ transfers: [Transfer]) -> [Transfer] {
        if key == .queue { return ascending ? transfers : transfers.reversed() }
        let indexed = Array(transfers.enumerated())
        return indexed.sorted { lhs, rhs in
            let order = compare(lhs.element, rhs.element)
            if order == .orderedSame { return lhs.offset < rhs.offset }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }.map(\.element)
    }

    private func compare(_ lhs: Transfer, _ rhs: Transfer) -> ComparisonResult {
        switch key {
        case .queue: .orderedSame
        case .name: lhs.name.localizedStandardCompare(rhs.name)
        case .progress: Self.compare(lhs.fraction ?? 0, rhs.fraction ?? 0)
        case .dateAdded: Self.compare(lhs.addedAt ?? .distantPast, rhs.addedAt ?? .distantPast)
        case .speed: Self.compare(lhs.downloadSpeed.saturatingAdding(lhs.uploadSpeed), rhs.downloadSpeed.saturatingAdding(rhs.uploadSpeed))
        // Oranı olmayanlar (torrent olmayanlar, henüz göndermeyenler) en küçük sayılır.
        case .ratio: Self.compare(lhs.ratio ?? -1, rhs.ratio ?? -1)
        }
    }

    private static func compare<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
        lhs < rhs ? .orderedAscending : lhs > rhs ? .orderedDescending : .orderedSame
    }
}

// MARK: - Parça ve bulunabilirlik çubuğu (madde 26)

/// Torrentin parçaları çubuğa sığan dilimlerde: her dilimde elde olan parçaların payı ve (ayrıntılarda) bağlı eşlerin
/// hiçbirinde bulunmayan eksik parçaların payı. Transmission 4.1.4 (doğrulandı) `pieces`'ı base64 bit alanı olarak
/// (parça 0 ilk baytın en yüksek biti) ve `pieceCount`'u verir; `availability` her parça için bağlı eşlerden kaçında
/// olduğunu (elde olan parçada -1) bildirir. Bu dizi parça sayısı kadar uzundur: yalnızca seçili torrentin ayrıntısında
/// istenir, listede yalnızca bit alanı.
public struct PieceSummary: Equatable, Sendable {
    public static let bucketCount = 100
    /// Bundan büyük parça sayıları okunmaz (bozuk yanıt; 4.1.4 torrentlerinde pratikte birkaç yüz bin).
    public static let maxPieces = 10_000_000

    public let pieceCount: Int
    /// Dilim başına elde olan parçaların payı (0…255).
    public let have: [UInt8]
    /// Dilim başına bağlı hiçbir eşte bulunmayan eksik parçaların payı (0…255); `availability` yoksa nil.
    public let unavailable: [UInt8]?

    public init(pieceCount: Int, have: [UInt8], unavailable: [UInt8]? = nil) {
        self.pieceCount = pieceCount
        self.have = have
        self.unavailable = unavailable
    }

    /// - Returns: Bit alanı parça sayısına uymuyorsa nil.
    public init?(pieces base64: String, pieceCount: Int, availability: [Int]? = nil, buckets: Int = bucketCount) {
        guard pieceCount > 0, pieceCount <= Self.maxPieces, buckets > 0,
              let bits = Data(base64Encoded: base64), bits.count == (pieceCount + 7) / 8 else { return nil }
        let availability = availability.flatMap { $0.count == pieceCount ? $0 : nil }
        let count = min(buckets, pieceCount)
        var have = [UInt8](repeating: 0, count: count)
        var unavailable = availability.map { _ in [UInt8](repeating: 0, count: count) }
        bits.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for bucket in 0..<count {
                let start = bucket * pieceCount / count
                let end = (bucket + 1) * pieceCount / count
                var owned = 0
                var missingNowhere = 0
                for piece in start..<end {
                    if bytes[piece >> 3] & (0x80 >> UInt8(piece & 7)) != 0 {
                        owned += 1
                    } else if availability?[piece] == 0 {
                        missingNowhere += 1
                    }
                }
                let size = max(1, end - start)
                have[bucket] = UInt8(owned * 255 / size)
                unavailable?[bucket] = UInt8(missingNowhere * 255 / size)
            }
        }
        self.init(pieceCount: pieceCount, have: have, unavailable: unavailable)
    }

    /// `torrent-get` yanıtından (`pieces`, `pieceCount`, isteğe bağlı `availability`).
    public init?(torrent: JSONValue) {
        guard let pieces = torrent["pieces"]?.string, let count = torrent["pieceCount"]?.int else { return nil }
        self.init(pieces: pieces, pieceCount: count, availability: torrent["availability"]?.array?.compactMap(\.int))
    }

    /// Elde olan parçaların payı (dilimlerden, yaklaşık).
    public var haveFraction: Double {
        guard !have.isEmpty else { return 0 }
        return Double(have.map(Int.init).reduce(0, +)) / Double(have.count * 255)
    }

    /// Bağlı eşlerin hiçbirinde olmayan eksik parça var mı (yalnızca `availability` ile bilinir).
    public var hasUnavailablePieces: Bool { unavailable?.contains { $0 > 0 } == true }
}
