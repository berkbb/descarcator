// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 72: geçmiş kayıtları, kaynağın arındırılması, sınır, arama ve dosyanın eski, yeni, gelecekteki ve bozuk biçimleri.
@Suite struct TransferHistoryTests {
    static let added = Date(timeIntervalSince1970: 1_792_900_000)
    static let ended = Date(timeIntervalSince1970: 1_792_900_600)

    static func record(_ engine: EngineKind, source: String?, direction: TransferDirection = .download, rclone: RcloneSpec? = nil,
                       note: TransferNote? = nil, error: String? = nil) -> TransferRecord {
        var record = TransferRecord(id: TransferID(engine: engine, native: "n1"), name: "film\u{202E}vkm.exe", status: .downloading,
                                    direction: direction, source: source, directory: "/tmp/İndirilenler", localPath: "/tmp/İndirilenler/film.mkv",
                                    totalBytes: 4_000, completedBytes: 1_000, addedAt: added, errorMessage: error, note: note, rclone: rclone)
        record.activeSeconds = 0
        return record
    }

    static func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DescarcatorHistory-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    // MARK: Kayıtlar

    @Test func entriesKeepOnlyWhatEachOutcomeNeeds() {
        let link = Self.record(.aria2, source: "https://user:secret@files.example.com:8443/path/film.mkv?token=abc#x")
        let finished = TransferHistoryEntry(record: link, result: .completed, endedAt: Self.ended)
        #expect(finished.transferID == "aria2:n1" && finished.kind == .link && finished.result == .completed && finished.failure == nil)
        #expect(finished.host == "files.example.com", "yalnızca ana makine: kullanıcı, parola, kapı, yol ve sorgu yok")
        #expect(finished.folder == "/tmp/İndirilenler" && finished.path == "/tmp/İndirilenler/film.mkv")
        #expect(finished.name == link.name, "ad olduğu gibi saklanır, gösterirken visibleName")
        #expect(finished.startedAt == Self.added && finished.endedAt == Self.ended)
        #expect(finished.size == 4_000, "biten aktarımın boyutu toplamdır")

        let failed = TransferHistoryEntry(record: link, result: .failed, failure: .diskFull, endedAt: Self.ended)
        #expect(failed.failure == .diskFull && failed.path == nil && failed.folder == nil && failed.size == 1_000)
        let stopped = TransferHistoryEntry(record: link, result: .stopped, failure: .engineError, endedAt: Self.ended, dataTrashed: true)
        #expect(stopped.failure == nil && stopped.path == nil && stopped.dataTrashed)
        let removed = TransferHistoryEntry(record: link, result: .removed, endedAt: Self.ended)
        #expect(removed.result == .removed && removed.path == nil)

        // Yükleme: yerel yol saklanmaz, Çöp Sepeti işareti hiç konmaz; hedef bağlantının adı.
        let upload = Self.record(.rclone, source: "/Users/me/rapor.pdf", direction: .upload,
                                 rclone: RcloneSpec(srcFs: "/Users/me", srcRemote: "rapor.pdf", dstFs: "Sunucum:", dstRemote: "belgeler/rapor.pdf", isDirectory: false))
        let uploaded = TransferHistoryEntry(record: upload, result: .completed, endedAt: Self.ended, dataTrashed: true)
        #expect(uploaded.kind == .server && uploaded.direction == .upload && uploaded.host == "Sunucum")
        #expect(uploaded.path == nil && uploaded.folder == nil && !uploaded.dataTrashed)

        let server = Self.record(.rclone, source: "nas:filmler/a.mkv",
                                 rclone: RcloneSpec(srcFs: "nas:", srcRemote: "filmler/a.mkv", dstFs: "/tmp", dstRemote: "a.mkv", isDirectory: false))
        #expect(TransferHistoryEntry(record: server, result: .completed, endedAt: Self.ended).host == "nas")
        let sync = Self.record(.rclone, source: "nas:yedek",
                               rclone: RcloneSpec(srcFs: "nas:yedek", srcRemote: nil, dstFs: "/tmp/yedek", dstRemote: nil, isDirectory: true,
                                                  sync: SyncRun(pairID: UUID(), mode: .download, localPath: "/tmp/yedek", linkPath: nil, remoteFs: "nas:yedek",
                                                                localBackup: "/tmp/b", remoteBackup: "nas:b", workdir: "/tmp/w", maxDeletePercent: 50,
                                                                resync: false)))
        #expect(TransferHistory.kind(of: sync) == .folderSync)

        // Torrentler: magnet hiçbir şey bırakmaz (izleyiciler, passkey), torrent bağlantısı yalnızca ana makineyi.
        let magnet = Self.record(.transmission, source: "magnet:?xt=urn:btih:0011&tr=https%3A%2F%2Ftracker.example%2Fa%2Fpasskey123%2Fannounce")
        #expect(TransferHistoryEntry(record: magnet, result: .completed, endedAt: Self.ended).host == nil)
        #expect(TransferHistoryEntry(record: magnet, result: .completed, endedAt: Self.ended).kind == .torrent)
        let torrentLink = Self.record(.transmission, source: "https://Tracker.Example/download.php?id=7&passkey=0123456789abcdef")
        #expect(TransferHistoryEntry(record: torrentLink, result: .completed, endedAt: Self.ended).host == "tracker.example")
        let file = Self.record(.transmission, source: "/Users/me/Downloads/a.torrent")
        #expect(TransferHistoryEntry(record: file, result: .completed, endedAt: Self.ended).host == nil)
    }

    @Test func sourceHostsNeverCarryCredentialsOrConnectionDetails() {
        #expect(TransferHistory.linkHost("ftp://anonymous:me%40example.com@ftp.example.org/pub/x.iso") == "ftp.example.org")
        #expect(TransferHistory.linkHost("http://127.0.0.1:8080/a") == "127.0.0.1")
        #expect(TransferHistory.linkHost("file:///etc/passwd") == nil)
        #expect(TransferHistory.linkHost("javascript:alert(1)") == nil)
        #expect(TransferHistory.linkHost("not a link") == nil)
        #expect(TransferHistory.linkHost(nil) == nil)
        #expect(TransferHistory.remoteName("İş Sunucusu:klasör") == "İş Sunucusu")
        #expect(TransferHistory.remoteName(":sftp,host=example.com,user=me,pass=c2VjcmV0:path") == nil, "ayrıntılı bağlantı yazımı atılır")
        #expect(TransferHistory.remoteName("s3,access_key_id=AKIA,secret_access_key=x:bucket") == nil)
        #expect(TransferHistory.remoteName("/Users/me/a:b") == nil, "yerel yol")
        #expect(TransferHistory.remoteName("nopath") == nil)
    }

    @Test func failuresAreClassifiedByKindOnly() {
        #expect(TransferHistory.failure(of: Self.record(.aria2, source: nil, note: .checksumMismatch)) == .checksumMismatch)
        #expect(TransferHistory.failure(of: Self.record(.aria2, source: nil, note: .missingInEngine)) == .missingInEngine)
        #expect(TransferHistory.failure(of: Self.record(.transmission, source: nil, error: "No space left on device")) == .diskFull)
        #expect(TransferHistory.failure(of: Self.record(.aria2, source: nil, error: "Download aborted."), problem: .writeFailed) == .diskWrite)
        #expect(TransferHistory.failure(of: Self.record(.aria2, source: nil, error: "Resource not found https://a.example/x?token=1")) == .engineError)
    }

    @Test func durationPrefersActiveTimeAndSpeedNeedsASecond() {
        var record = Self.record(.aria2, source: nil)
        record.completedBytes = 4_000
        let wall = TransferHistoryEntry(record: record, result: .completed, endedAt: Self.ended)
        #expect(wall.activeSeconds == nil && wall.duration == 600 && wall.averageSpeed == 6)
        record.activeSeconds = 8
        let active = TransferHistoryEntry(record: record, result: .completed, endedAt: Self.ended)
        #expect(active.duration == 8 && active.averageSpeed == 500)
        let instant = TransferHistoryEntry(record: record, result: .completed, endedAt: Self.added.addingTimeInterval(0.4))
        record.activeSeconds = 0
        let instantWall = TransferHistoryEntry(record: record, result: .completed, endedAt: Self.added.addingTimeInterval(0.4))
        #expect(instant.averageSpeed == 500 && instantWall.averageSpeed == nil && instantWall.sortSpeed == -1)
        let nothing = TransferHistoryEntry(record: Self.record(.aria2, source: nil), result: .removed, endedAt: Self.ended)
        #expect(TransferHistoryEntry(transferID: "", name: "", kind: .link, result: .removed, startedAt: Self.ended, endedAt: Self.added).duration == 0)
        #expect(nothing.size == 1_000)
    }

    @Test func runsAreFoundByIdAndStartAndTrimmingDropsTheOldestEnded() {
        let id = TransferID(engine: .aria2, native: "g")
        var entries = (0..<6).map { index in
            TransferHistoryEntry(transferID: "aria2:x\(index)", name: "e\(index)", kind: .link, result: .completed,
                                 startedAt: Self.added, endedAt: Self.ended.addingTimeInterval(Double([5, 1, 4, 0, 3, 2][index])))
        }
        entries.append(TransferHistoryEntry(transferID: id.description, name: "run", kind: .link, result: .failed,
                                            startedAt: Self.added.addingTimeInterval(0.6), endedAt: Self.ended.addingTimeInterval(10)))
        #expect(TransferHistory.runIndex(of: id, startedAt: Self.added, in: entries) == 6, "saniye altı fark aynı çalışmadır")
        #expect(TransferHistory.runIndex(of: id, startedAt: Self.added.addingTimeInterval(5), in: entries) == nil, "başka bir çalışma")
        entries[6].removedAt = Self.ended
        #expect(TransferHistory.runIndex(of: id, startedAt: Self.added, in: entries) == nil, "kaldırılan çalışma bitmiştir")

        #expect(TransferHistory.trim(&entries, capacity: 10) == 0 && entries.count == 7)
        #expect(TransferHistory.trim(&entries, capacity: 4) == 3)
        #expect(entries.map(\.name) == ["e0", "e2", "e4", "run"], "en eski üç bitiş silindi, sıra korundu")
        #expect(TransferHistory.trim(&entries, capacity: 0) == 4 && entries.isEmpty)
    }

    @Test func searchMatchesNamesAndHostsIgnoringCaseAndAccents() {
        let entry = TransferHistoryEntry(transferID: "", name: "Şarkılar — Çok Uzun Albüm", kind: .link, result: .completed,
                                         startedAt: Self.added, endedAt: Self.ended, host: "Cdn.Example.com")
        #expect(TransferHistory.matches(entry, query: ""))
        #expect(TransferHistory.matches(entry, query: "uzun album"))
        #expect(TransferHistory.matches(entry, query: "şarkı"))
        #expect(TransferHistory.matches(entry, query: "cdn.example"))
        #expect(!TransferHistory.matches(entry, query: "folder"))
        #expect(!TransferHistory.matches(TransferHistoryEntry(transferID: "", name: "a", kind: .link, result: .completed, startedAt: Self.added,
                                                              endedAt: Self.ended), query: "example"))
    }

    // MARK: Dosya

    @Test func savesPrivatelyAndReadsBackTheSameEntries() throws {
        let folder = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TransferHistoryStore(url: folder.appendingPathComponent("support/history.json"))
        #expect(store.load() == .init(entries: [], setAside: nil, skipped: 0), "dosya yoksa boş")
        var record = Self.record(.aria2, source: "https://a.example/x")
        record.activeSeconds = 12.5
        let entries = [TransferHistoryEntry(record: record, result: .completed, endedAt: Self.ended),
                       TransferHistoryEntry(record: record, result: .failed, failure: .checksumMismatch, endedAt: Self.ended, dataTrashed: true)]
        try store.save(entries)
        let attributes = try FileManager.default.attributesOfItem(atPath: store.url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let folderAttributes = try FileManager.default.attributesOfItem(atPath: store.url.deletingLastPathComponent().path)
        #expect((folderAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.url.deletingLastPathComponent().path) == ["history.json"], "geçici dosya kalmadı")
        let loaded = store.load()
        #expect(loaded.setAside == nil && loaded.skipped == 0)
        #expect(loaded.entries == entries)
    }

    @Test func oldMinimalAndFutureEntriesAreReadAndFutureValuesSurviveASave() throws {
        let folder = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TransferHistoryStore(url: folder.appendingPathComponent("history.json"))
        let text = """
        {"version": 99, "futureTopLevel": {"a": 1}, "entries": [
          {"endedAt": "2026-10-29T10:00:00Z", "name": "eski.iso"},
          {"id": "6B1D9C4E-2F1A-4C55-9C3B-5D2B1E0F1A2B", "transferID": "aria2:abc", "name": "yeni.iso", "kind": "ipfs",
           "direction": "sideways", "result": "archived", "failure": "quantum", "totalBytes": -5, "completedBytes": 10,
           "startedAt": "2026-10-29T09:00:00.250Z", "endedAt": 1792900600, "activeSeconds": -3, "host": "a.example",
           "rating": 5, "tags": ["x"], "dataTrashed": "maybe"},
          {"endedAt": "2026-10-29T11:00:00.5+02:00", "result": "completed", "totalBytes": 9223372036854775807}
        ]}
        """
        try Data(text.utf8).write(to: store.url)
        let loaded = store.load()
        #expect(loaded.skipped == 0 && loaded.setAside == nil)
        try #require(loaded.entries.count == 3)
        let old = loaded.entries[0]
        #expect(old.name == "eski.iso" && old.result.rawValue == "" && !old.result.isKnown && old.startedAt == old.endedAt)
        #expect(old.completedBytes == 0 && old.totalBytes == nil && old.direction == .download && !old.dataTrashed)
        let future = loaded.entries[1]
        #expect(future.result.rawValue == "archived" && future.kind.rawValue == "ipfs" && future.failure?.rawValue == "quantum")
        #expect(future.direction == .download && future.totalBytes == nil && future.activeSeconds == nil && !future.dataTrashed)
        #expect(future.endedAt == Date(timeIntervalSince1970: 1_792_900_600))
        #expect(abs(future.startedAt.timeIntervalSince1970 - 1_793_264_400.25) < 0.01, "kesirli saniye")
        #expect(loaded.entries[2].result == .completed && loaded.entries[2].size == Int64.max)
        // Yeniden yazılınca gelecekteki sonuç ve tür korunur.
        try store.save(loaded.entries)
        let again = store.load()
        #expect(again.entries.map(\.result.rawValue) == ["", "archived", "completed"])
        #expect(again.entries[1].kind.rawValue == "ipfs" && again.entries[1].id == future.id)
    }

    @Test func unreadableEntriesAreSkippedAndTheOriginalIsKeptAside() throws {
        let folder = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TransferHistoryStore(url: folder.appendingPathComponent("history.json"))
        let text = #"{"version": 1, "entries": [{"name": "bitişsiz"}, 42, {"endedAt": "dün"}, {"endedAt": "2026-10-29T10:00:00Z", "name": "iyi"}]}"#
        try Data(text.utf8).write(to: store.url)
        let loaded = store.load(now: Self.ended)
        #expect(loaded.entries.map(\.name) == ["iyi"] && loaded.skipped == 3)
        let aside = try #require(loaded.setAside)
        #expect(aside.lastPathComponent.hasPrefix("history.json.unreadable-"))
        #expect(try Data(contentsOf: aside) == Data(text.utf8), "kopya özgün dosyadır")
        #expect(FileManager.default.fileExists(atPath: store.url.path), "özgün dosya yerinde (bir sonraki kayıtta yeniden yazılır)")
        let attributes = try FileManager.default.attributesOfItem(atPath: aside.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test(arguments: ["{not json", "[]", #"{"version": 1}"#, #"{"entries": "x"}"#, "\u{0}\u{1}binary"])
    func aCorruptFileIsSetAsideNeverDeleted(_ text: String) throws {
        let folder = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TransferHistoryStore(url: folder.appendingPathComponent("history.json"))
        try Data(text.utf8).write(to: store.url)
        let loaded = store.load(now: Self.ended)
        #expect(loaded.entries.isEmpty && loaded.skipped == 0)
        let aside = try #require(loaded.setAside)
        #expect(aside.lastPathComponent.hasPrefix("history.json.corrupt-") && !aside.lastPathComponent.contains(":"))
        #expect(try Data(contentsOf: aside) == Data(text.utf8))
        #expect(!FileManager.default.fileExists(atPath: store.url.path))
        try store.save([])
        #expect(store.load().entries.isEmpty && FileManager.default.fileExists(atPath: aside.path))
    }

    @Test func recordsReadOldAndInvalidActiveTimesAsZero() throws {
        let base = #"{"id": {"engine": "aria2", "native": "g"}, "name": "a", "status": "completed""#
        for (suffix, expected) in [("}", 0.0), (#", "activeSeconds": -4}"#, 0), (#", "activeSeconds": "x"}"#, 0), (#", "activeSeconds": 42.5}"#, 42.5)] {
            let record = try JSONDecoder().decode(TransferRecord.self, from: Data((base + suffix).utf8))
            #expect(record.activeSeconds == expected, "\(suffix)")
        }
    }

    /// 10 000 kayıtlık geçmişin okunması, yazılması, sınırı ve araması kısa sürer (madde 70 dersi: satır başına iş ucuz kalır).
    @Test func tenThousandEntriesStayFast() throws {
        let folder = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TransferHistoryStore(url: folder.appendingPathComponent("history.json"))
        var entries = (0..<TransferHistory.capacity).map { index in
            TransferHistoryEntry(transferID: "aria2:\(index)", name: "Çok uzun bir indirme adı \(index) " + String(repeating: "x", count: 120),
                                 kind: .link, result: index % 3 == 0 ? .failed : .completed, totalBytes: Int64(index) * 1_000,
                                 completedBytes: Int64(index) * 1_000, startedAt: Self.added, endedAt: Self.added.addingTimeInterval(Double(index)),
                                 activeSeconds: Double(index % 100 + 1), host: "cdn\(index % 50).example.com", folder: "/tmp/d", path: "/tmp/d/\(index)")
        }
        let started = Date()
        try store.save(entries)
        let loaded = store.load()
        #expect(loaded.entries.count == TransferHistory.capacity)
        entries.append(TransferHistoryEntry(transferID: "aria2:new", name: "yeni", kind: .link, result: .completed, startedAt: Self.ended,
                                            endedAt: Self.ended.addingTimeInterval(99_999)))
        #expect(TransferHistory.trim(&entries) == 1 && entries.first?.transferID == "aria2:1" && entries.last?.transferID == "aria2:new")
        #expect(entries.filter { TransferHistory.matches($0, query: "cdn7.example") }.count == 200)
        #expect(Date().timeIntervalSince(started) < 5, "\(Date().timeIntervalSince(started)) s")
    }
}
