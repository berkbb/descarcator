// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 116: eşitlenmeyen elle çalışan çiftlerin hatırlatma kuralı, donmuş saatle (her an sınamada verilir).
@Suite struct SyncReminderTests {
    static let start = Date(timeIntervalSince1970: 1_793_000_000)
    static let day: TimeInterval = 86_400

    private func pair(interval: Int? = nil, lastSuccess: Date? = start) -> SyncPair {
        var pair = SyncPair(localPath: "/Users/test/Site", remote: "sftp-acasa", remotePath: "site", mode: .twoWay, intervalMinutes: interval,
                            hasBaseline: true, confirmed: true, createdAt: Self.start.addingTimeInterval(-30 * Self.day))
        pair.lastSuccess = lastSuccess
        return pair
    }

    @Test func aManualPairIsOverdueAfterNDaysAndRemindedAtMostOnceADay() {
        var manual = pair()
        #expect(!SyncReminder.isOverdue(manual, days: 7, now: Self.start.addingTimeInterval(7 * Self.day - 60)))
        let now = Self.start.addingTimeInterval(7 * Self.day)
        #expect(SyncReminder.isOverdue(manual, days: 7, now: now))
        #expect(SyncReminder.daysSinceSuccess(manual, now: now) == 7 && !SyncReminder.neverSucceeded(manual))
        #expect(!SyncReminder.isOverdue(manual, days: 0, now: now.addingTimeInterval(365 * Self.day)), "0 is off")
        #expect(!SyncReminder.isOverdue(pair(interval: 60), days: 7, now: now), "pairs on an interval run by themselves")

        #expect(SyncReminder.canRemind(manual, now: now))
        manual.lastReminded = now
        #expect(!SyncReminder.canRemind(manual, now: now))
        #expect(!SyncReminder.canRemind(manual, now: now.addingTimeInterval(Self.day - 1)), "not twice the same day")
        #expect(SyncReminder.canRemind(manual, now: now.addingTimeInterval(Self.day)))
        // Saat bir günden fazla geri alındıysa ileri tarihli kayıt hatırlatmayı susturmaz.
        #expect(SyncReminder.canRemind(manual, now: now.addingTimeInterval(-2 * Self.day)))
        // Başarılı bir çalışma sayacı sıfırlar.
        manual.lastSuccess = now.addingTimeInterval(Self.day)
        #expect(!SyncReminder.isOverdue(manual, days: 7, now: now.addingTimeInterval(2 * Self.day)))

        #expect(SyncReminder.sanitized(nil) == 7 && SyncReminder.sanitized(0) == 0 && SyncReminder.sanitized(14) == 14)
        #expect(SyncReminder.sanitized(5) == 7 && SyncReminder.sanitized(-1) == 7)
    }

    /// Madde 116'dan önceki `sync-pairs.json` (son başarı ve hatırlatma alanları yok) okunur: hatasız biten son çalışma
    /// başarı sayılır, hatayla biten çiftte oluşturulma anı; yeni alanlar yazılıp geri okunur.
    @Test func pairFilesFromBeforeItem116LoadAndKeepTheNewFields() throws {
        let workspace = try Workspace("DescarcatorSyncReminder")
        let url = workspace.url("sync-pairs.json")
        let old = """
        {"version": 1, "pairs": [
          {"id": "6F1C3E2A-0B4D-4E5F-8A9B-1C2D3E4F5A6B", "localPath": "/Users/test/Site", "remote": "sftp-acasa", "remotePath": "site",
           "mode": "upload", "maxDeletePercent": 50, "hasBaseline": false, "confirmed": true, "createdAt": "2026-09-01T10:00:00Z",
           "lastRun": "2026-10-20T10:00:00Z", "lastSummary": {"copied": 3, "backedUp": 0, "conflicts": 0}, "runWhenDiskConnected": false},
          {"id": "7A2B3C4D-5E6F-4A7B-8C9D-0E1F2A3B4C5D", "localPath": "/Users/test/Foto", "remote": "sftp-acasa", "remotePath": "foto",
           "mode": "download", "confirmed": true, "createdAt": "2026-09-02T10:00:00Z", "lastRun": "2026-10-21T10:00:00Z",
           "lastSummary": {"copied": 1}, "lastError": "connection refused"}
        ]}
        """
        try Data(old.utf8).write(to: url)
        let store = SyncPairStore(url: url)
        let pairs = store.load()
        try #require(pairs.count == 2)
        #expect(pairs.allSatisfy { $0.lastSuccess == nil && $0.lastReminded == nil })
        let iso = ISO8601DateFormatter()
        #expect(SyncReminder.lastSuccess(of: pairs[0]) == iso.date(from: "2026-10-20T10:00:00Z"))
        #expect(SyncReminder.lastSuccess(of: pairs[1]) == iso.date(from: "2026-09-02T10:00:00Z"))
        #expect(!SyncReminder.neverSucceeded(pairs[0]) && SyncReminder.neverSucceeded(pairs[1]))

        var updated = pairs
        updated[0].lastSuccess = Self.start
        updated[1].lastReminded = Self.start
        try store.save(updated)
        let reloaded = store.load()
        #expect(reloaded == updated)
        #expect(reloaded[0].lastSuccess == Self.start && reloaded[1].lastReminded == Self.start)
    }
}
