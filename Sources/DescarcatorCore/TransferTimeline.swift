// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// MARK: - Aktarımın zaman çizelgesi (madde 107)

/// Aktarımın zaman çizelgesinin bir satırı: ne oldu ve ne zaman. Yol, ad, adres ya da motor iletisi saklanmaz; metni
/// arayüz türünden çevirir (Copiator'ın iş günlüğü gibi, ama yalnızca olaylar).
public struct TransferEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case started, paused, interrupted, waitingForDisk, completed, failed, stopped
        case verified, verificationDamaged, verificationFailed
        /// Motora yeniden eklendi (aria2'de Yeniden Dene, Başka Yere İndir).
        case restarted
        /// Uygulama kapanırken yarıda kalan sunucu aktarımı açılışta kendiliğinden sürdü (madde 108).
        case resumedAtLaunch
    }

    public var kind: Kind
    public var date: Date

    /// Zaman saniyeye indirilir: kayıtlar ISO 8601 ile (saniye kesirleri olmadan) yazılır, kesirli bir zaman okunduğunda
    /// kayıt kendisine eşit çıkmazdı.
    public init(_ kind: Kind, at date: Date = Date()) {
        self.kind = kind
        self.date = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    /// Kayıtta en çok bu kadar olay tutulur; daha eskiler atılır.
    public static let limit = 50

    /// Durum değişikliğinin olayı (nil: gösterilecek bir şey yok). Sırada bekleme ve veri denetimi olay sayılmaz;
    /// indirme, denetimden ya da sıradan sonra veri taşımaya başlayınca "başladı" olur.
    public static func kind(from old: TransferStatus, to new: TransferStatus) -> Kind? {
        guard old != new else { return nil }
        let moving: Set<TransferStatus> = [.fetchingMetadata, .downloading, .uploading]
        switch new {
        case .paused: return .paused
        case .failed: return .failed
        case .stopped: return .stopped
        case .waitingForDisk: return .waitingForDisk
        case .completed, .seeding:
            // Biten ve gönderen torrent arasındaki geçiş olay değildir; duraklatılmış biten torrentin sürmesi başlamadır.
            if old.isDone { return nil }
            if new == .seeding, [.paused, .stopped, .queued].contains(old) { return .started }
            return .completed
        case .fetchingMetadata, .downloading, .uploading:
            return moving.contains(old) ? nil : .started
        case .queued, .checking:
            return nil
        }
    }

    /// Doğrulama sonucunun olayı (sürerken ve aria2'nin karşılaştıramadığı indirmede nil).
    public static func kind(for verification: TransferVerification) -> Kind? {
        switch verification {
        case .running, .unavailable: nil
        case .piecesMatched, .checksumMatched, .sizesMatched, .expectedChecksumMatched: .verified
        case .damagedBytes, .damagedFiles, .expectedChecksumMismatch: .verificationDamaged
        case .failed: .verificationFailed
        }
    }

    /// Olayı listeye ekler: aynı olay art arda yazılmaz; "yarıda kaldı" ve "diski bekliyor" aynı anda (2 sn içinde) yazılan
    /// "duraklatıldı" ya da "hata verdi"nin yerini alır (rclone yarıda kalınca önce duraklatılır, diski yüzünden hata veren
    /// aktarım önce hatalı okunur); liste `limit`'i aşınca en eskiler atılır.
    public static func append(_ event: TransferEvent, to events: inout [TransferEvent]) {
        if let last = events.last {
            if last.kind == event.kind { return }
            if [.interrupted, .waitingForDisk].contains(event.kind), [.paused, .failed].contains(last.kind),
               abs(event.date.timeIntervalSince(last.date)) < 2 {
                events[events.count - 1] = event
                return
            }
        }
        events.append(event)
        if events.count > limit { events.removeFirst(events.count - limit) }
    }

}

/// Kayıttan okunan zaman çizelgesi: bilinmeyen olaylar (daha yeni bir sürüm) ve bozuk satırlar atılır, en çok
/// `TransferEvent.limit` olay kalır (en yeniler).
struct TransferEventList: Decodable {
    let events: [TransferEvent]

    init(from decoder: Decoder) throws {
        var list = try decoder.unkeyedContainer()
        var events: [TransferEvent] = []
        while !list.isAtEnd {
            if let event = try? list.decode(TransferEvent.self) {
                events.append(event)
            } else if (try? list.decode(Skipped.self)) == nil {
                break
            }
        }
        self.events = Array(events.suffix(TransferEvent.limit))
    }

    /// Okunamayan bir satırı atlamak için (her değer çözülür).
    private struct Skipped: Decodable {
        init(from decoder: Decoder) throws {}
    }
}
