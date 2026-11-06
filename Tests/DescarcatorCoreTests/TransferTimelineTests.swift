// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 107: aktarımın zaman çizelgesi kayıtta yolsuz, sınırlı ve geriye dönük uyumlu tutulur.
struct TransferTimelineTests {
    private func kinds(_ record: TransferRecord) -> [TransferEvent.Kind] { record.timeline?.map(\.kind) ?? [] }

    @Test func statusChangesBecomeEventsWithoutPathsAndTheListIsCapped() throws {
        var record = TransferRecord(id: TransferID(engine: .aria2, native: "a1"), name: "film.mkv", status: .queued,
                                    directory: "/Volumes/USB/İndirilenler", localPath: "/Volumes/USB/İndirilenler/film.mkv")
        #expect(record.timeline == nil, "başlatıcı olay yazmaz")
        // Sıra ve veri denetimi olay değildir; denetimden sonra veri taşımaya başlamak "başladı"dır.
        for status: TransferStatus in [.checking, .downloading, .downloading, .paused, .queued, .paused, .downloading, .failed,
                                       .waitingForDisk, .downloading, .completed, .seeding] {
            record.status = status
        }
        #expect(kinds(record) == [.started, .paused, .started, .waitingForDisk, .started, .completed],
                "aynı olay art arda yazılmaz; diskini bekleyen aktarımın az önceki hatası beklemeye döner: \(kinds(record))")
        record.verification = .running
        record.verification = .checksumMatched("md5")
        record.verification = .damagedFiles(1)
        record.verification = .unavailable
        #expect(kinds(record).suffix(2) == [.verified, .verificationDamaged])
        // rclone yarıda kalınca önce duraklatılır, sonra notu yazılır: tek olaydır.
        record.status = .paused
        record.note = .interrupted
        #expect(kinds(record).last == .interrupted && kinds(record).filter { $0 == .paused }.count == 1)
        let encoded = String(decoding: try JSONEncoder().encode(record.timeline), as: UTF8.self)
        #expect(!encoded.contains("USB") && !encoded.contains("film"), "olaylar yol ya da ad tutmaz: \(encoded)")

        for index in 0..<(TransferEvent.limit * 2) { record.status = index.isMultiple(of: 2) ? .downloading : .paused }
        #expect(record.timeline?.count == TransferEvent.limit && record.timeline?.last?.kind == .paused)
    }

    @Test func oldRecordsDecodeWithoutATimelineAndUnknownEventsAreDropped() throws {
        // Olaysız kayıt alanı hiç yazmaz (eski sürümlerin dosyası gibi) ve öyle okunur.
        var record = TransferRecord(id: TransferID(engine: .rclone, native: "r2"), name: "x", status: .paused)
        let old = try JSONEncoder().encode(record)
        #expect(!String(decoding: old, as: UTF8.self).contains("timeline"))
        #expect(try JSONDecoder().decode(TransferRecord.self, from: old).timeline == nil)

        record.status = .uploading
        record.noteEvent(.resumedAtLaunch, at: Date(timeIntervalSince1970: 1_000))
        let data = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(TransferRecord.self, from: data)
        #expect(decoded.timeline == record.timeline && decoded == record)

        // Daha yeni bir sürümün olayı ve bozuk satır atılır, öbürleri kalır; liste yalnızca bilinmeyenlerden oluşuyorsa nil.
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["timeline"] = [["kind": "started", "date": 5.0], ["kind": "teleported", "date": 6.0], "bozuk", ["kind": "failed", "date": 7.0]]
        let mixed = try JSONDecoder().decode(TransferRecord.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(mixed.timeline?.map(\.kind) == [.started, .failed])
        object["timeline"] = [["kind": "teleported", "date": 6.0]]
        #expect(try JSONDecoder().decode(TransferRecord.self, from: JSONSerialization.data(withJSONObject: object)).timeline == nil)
        object["timeline"] = "bozuk"
        let corrupt = try JSONDecoder().decode(TransferRecord.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(corrupt.timeline == nil && corrupt.status == .uploading, "bozuk zaman çizelgesi kaydın okunmasını engellemez")
    }

    /// Madde 500: olayı olmayan eski kaydın çizelgesi, tarihi varsa tek bir "Eklendi" ile başlar (önce motorun tarihi);
    /// eklenme zamanı yazılmamış kayıt 1970'e çözülür ve satır gösterilmez.
    @Test func oldRecordsStartTheirTimelineWithTheAddedDateWhenTheyHaveOne() throws {
        let added = Date(timeIntervalSince1970: 1_792_800_000)
        let record = TransferRecord(id: TransferID(engine: .aria2, native: "a3"), name: "x", status: .completed, addedAt: added)
        let decoded = try JSONDecoder().decode(TransferRecord.self, from: JSONEncoder().encode(record))
        #expect(decoded.timeline == nil && decoded.timelineAdded(engine: nil) == added)
        let engine = Date(timeIntervalSince1970: 1_792_700_000)
        #expect(decoded.timelineAdded(engine: engine) == engine)
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        object["addedAt"] = nil
        let undated = try JSONDecoder().decode(TransferRecord.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(undated.timelineAdded(engine: nil) == nil && undated.timelineAdded(engine: Date(timeIntervalSince1970: 0)) == nil)
    }
}
