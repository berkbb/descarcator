// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 77 (klasördeki ve çok parçalı arşivler), madde 94 (açılışta durdurulan motorların günlüğü) ve madde 95 (satır
/// simgelerinin önbelleği). Hiçbir uygulama açılmaz (`ArchiveHandoffRecorder`), Launch Services'in sahtesi kullanılır;
/// dosyalar geçici klasördedir.
@Suite @MainActor struct SplitArchiveAppTests {
    /// aria2'nin gerçek biçimli bir indirmesi (`tellStatus` alanları).
    private static func aria2(_ gid: String, _ file: URL, done: Bool) -> Transfer {
        Aria2Mapper.transfer(from: [
            "gid": .string(gid), "status": .string(done ? "complete" : "active"), "totalLength": "16",
            "completedLength": .string(done ? "16" : "4"), "downloadSpeed": .string(done ? "0" : "1000"), "uploadSpeed": "0",
            "connections": "1", "errorCode": "0", "dir": .string(file.deletingLastPathComponent().path),
            "files": [["path": .string(file.path), "length": "16", "completedLength": .string(done ? "16" : "4"), "selected": "true",
                       "uris": [["uri": .string("https://example.invalid/\(file.lastPathComponent)"), "status": "used"]]]],
        ])!
    }

    private static func running(_ transfer: Transfer) -> TransferRecord {
        TransferRecord(id: transfer.id, name: transfer.name, status: .downloading, direction: .download, source: transfer.source,
                       directory: transfer.directory?.path, localPath: transfer.localPath?.path, totalBytes: 16, sawIncomplete: true)
    }

    private static func settle(_ model: AppModel) async {
        for task in Array(model.quarantineTasks.values) { await task.value }
        await model.waitForAutoExtractions()
    }

    @Test func aSplitArchiveIsExtractedOnceWhenItsLastPartFinishes() async throws {
        let fixture = try ArchiveFixture()
        let (model, _, cleanUp) = try ArchiveFixture.makeModel()
        defer { cleanUp() }
        model.settings.extractArchivesWhenDone = true
        let recorder = ArchiveHandoffRecorder()
        recorder.install(on: model)
        let first = fixture.downloads.appendingPathComponent("film.part1.rar")
        let second = fixture.downloads.appendingPathComponent("film.part2.rar")
        for url in [first, second] { try Data("Rar!".utf8).write(to: url) }
        let one = Self.aria2("7701a2b3c4d5e601", first, done: true), two = Self.aria2("7701a2b3c4d5e602", second, done: false)
        model.records[one.id] = Self.running(one)
        model.records[two.id] = Self.running(two)

        // Birinci parça bitti, ikincisi iniyor: çıkarılmaz ve karar verilmiş sayılmaz.
        model.merge(live: [one.id: one, two.id: two], liveEngines: [.aria2])
        await Self.settle(model)
        #expect(recorder.calls.isEmpty && model.records[one.id]?.archiveHandled == false)

        // Son parça bitti: birinci parça bir kez, bütün parçalar karantinadayken Arhivar'a verilir.
        let twoDone = Self.aria2("7701a2b3c4d5e602", second, done: true)
        model.merge(live: [one.id: one, two.id: twoDone], liveEngines: [.aria2])
        await Self.settle(model)
        #expect(recorder.calls == [.init(kind: .extractHere, urls: [first.standardizedFileURL], app: "Arhivar", activates: nil, quarantined: [true])])
        #expect(DownloadQuarantine.value(of: second) != nil)
        #expect(model.records[one.id]?.archiveHandled == true)
        model.merge(live: [one.id: one, two.id: twoDone], liveEngines: [.aria2])
        await Self.settle(model)
        #expect(recorder.calls.count == 1)

        // Klasörde bir indirmeye ait olmayan parça varsa takım tamam sayılmaz.
        let other = fixture.downloads.appendingPathComponent("dizi.7z.001")
        let stray = fixture.downloads.appendingPathComponent("dizi.7z.002")
        for url in [other, stray] { try Data("7z".utf8).write(to: url) }
        let three = Self.aria2("7701a2b3c4d5e603", other, done: true)
        model.records[three.id] = Self.running(three)
        model.merge(live: [one.id: one, two.id: twoDone, three.id: three], liveEngines: [.aria2])
        await Self.settle(model)
        #expect(recorder.calls.count == 1 && model.records[three.id]?.archiveHandled == false)
        #expect(model.autoExtractTarget(three.id) == .failure(.splitPartsPending))
    }

    /// Madde 76: Arhivar penceresiz isteği destekliyorsa takımın birinci parçası istekle (bir kez) verilir; Arhivar'ın sonucu
    /// hizmetin sonucu gibi kullanılır (çıkarılamadıysa kısa bildirim, yolsuz App Log satırı).
    @Test func aSplitArchiveGoesToArhivarAsABackgroundRequest() async throws {
        let fixture = try ArchiveFixture()
        let (model, settings, cleanUp) = try ArchiveFixture.makeModel()
        defer { cleanUp() }
        model.settings.extractArchivesWhenDone = true
        let recorder = ArchiveHandoffRecorder()
        recorder.install(on: model)
        recorder.backgroundSupported = true
        let first = fixture.downloads.appendingPathComponent("dizi.part1.rar")
        let second = fixture.downloads.appendingPathComponent("dizi.part2.rar")
        for url in [first, second] { try Data("Rar!".utf8).write(to: url) }
        let one = Self.aria2("7761a2b3c4d5e601", first, done: true), two = Self.aria2("7761a2b3c4d5e602", second, done: true)
        model.records[one.id] = Self.running(one)
        model.records[two.id] = Self.running(two)

        model.merge(live: [one.id: one, two.id: two], liveEngines: [.aria2])
        await Self.settle(model)
        #expect(recorder.calls == [.init(kind: .extractHere, urls: [first.standardizedFileURL], app: "Arhivar", activates: false,
                                         quarantined: [true], background: true)])
        #expect(model.records[one.id]?.archiveHandled == true)
        let requestID = try #require(recorder.requestIDs.first)
        #expect(model.pendingArhivarRequests[requestID] == .init(count: 1, appName: "Arhivar", automatic: true))

        model.arhivarResultsArrived(requestID: requestID, codes: ["failed"])
        #expect(model.shownToasts.last == settings.t(.toastArhivarExtractFailed, "Arhivar", 1, 1))
        let line = try #require(model.appLog.entries.last { $0.message.hasPrefix("Arhivar finished") })
        #expect(line.message == "Arhivar finished an automatic background extract of 1 archive(s): 0 extracted, 0 warnings, 1 failed, 0 cancelled, 0 skipped")
        #expect(!line.message.contains("dizi") && line.detail == nil)
        // Karar bir kez verildi: yeniden yenilemede yeniden verilmez.
        model.merge(live: [one.id: one, two.id: two], liveEngines: [.aria2])
        await Self.settle(model)
        #expect(recorder.calls.count == 1)
    }

    @Test(arguments: ["tr", "en", "ro"])
    func aFinishedFolderOffersItsTopLevelArchives(language: String) async throws {
        let fixture = try ArchiveFixture()
        let (model, settings, cleanUp) = try ArchiveFixture.makeModel(language)
        defer { cleanUp() }
        let recorder = ArchiveHandoffRecorder()
        recorder.install(on: model)
        let folder = fixture.downloads.appendingPathComponent("Paket", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("alt"), withIntermediateDirectories: true)
        for name in ["b.zip", "a.7z", "film.part1.rar", "film.part2.rar", "notlar.txt", "alt/ic.zip"] {
            try Data("PK".utf8).write(to: folder.appendingPathComponent(name))
        }
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("bag.zip"), withDestinationURL: fixture.url(fixture.zip))
        let torrent = try #require(TransmissionMapper.transfer(from: [
            "hashString": "7a1b8d2f3e4c6b7a8d9e0f1a2b3c4d5e6f7a8b77", "name": "Paket", "status": 6, "error": 0, "errorString": "",
            "sizeWhenDone": 32, "leftUntilDone": 0, "percentDone": 1, "metadataPercentComplete": 1, "rateDownload": 0, "rateUpload": 0,
            "eta": -1, "uploadedEver": 0, "uploadRatio": 0, "peersConnected": 0, "downloadDir": .string(fixture.downloads.path),
            "addedDate": 1_792_800_000, "doneDate": 1_792_800_100, "downloadedEver": 32,
            "files": [["name": "Paket/a.7z", "length": 16, "bytesCompleted": 16], ["name": "Paket/b.zip", "length": 16, "bytesCompleted": 16]],
        ]))
        model.injectForPreview(fixture.transfers + [torrent])

        // Arhivar'da: birden çok arşiv açılmaz, Buraya Çıkar hepsini (ad sırasıyla; alt klasör, bağlantı, sonraki parça yok).
        let actions = model.archiveActions(for: [torrent.id])
        #expect(actions.map(\.kind) == [.extractHere])
        let action = try #require(actions.first)
        #expect(action.folderItems == ["a.7z", "b.zip", "film.part1.rar"])
        #expect(model.archiveActionTitle(action) == settings.t(.menuExtractFolderArchivesWithApp, "Arhivar"))
        // Birden çok satır seçiliyken klasördeki arşivler sunulmaz.
        #expect(model.archiveActions(for: [torrent.id, fixture.zip.id]).allSatisfy { $0.folderItems.isEmpty })

        // Tıklama anında silinen arşiv söylenir; kalanlar verilir.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("b.zip"))
        await model.performArchiveAction(action)
        #expect(recorder.calls.map(\.urls) == [[folder.appendingPathComponent("a.7z"), folder.appendingPathComponent("film.part1.rar")]])
        let missingMessage = try #require(model.missingItemsMessage(["b.zip"], disks: [nil]))
        #expect(model.shownToasts == [missingMessage])
        #expect(try Data(contentsOf: folder.appendingPathComponent("a.7z")) == Data("PK".utf8), "arşive dokunulmadı")
    }

    /// Madde 94: önceki oturumdan kalan motorlar yolsuz birer satırla yazılır; beklenmeyen ad "engine" olur.
    @Test func reapedEnginesAreLoggedWithoutPaths() throws {
        let (model, _, cleanUp) = try ArchiveFixture.makeModel()
        defer { cleanUp() }
        model.logReapedEngines([
            ChildProcessGuard.Record(pid: 4242, startSeconds: 1, startMicroseconds: 2, name: "aria2c"),
            ChildProcessGuard.Record(pid: 4343, startSeconds: 1, startMicroseconds: 2, name: "/Users/someone/rclone"),
        ])
        let lines = model.appLog.entries.filter { $0.message.hasPrefix("Stopped ") }
        #expect(lines.map(\.message) == ["Stopped aria2c (process 4242) left running by a session that ended without quitting",
                                         "Stopped engine (process 4343) left running by a session that ended without quitting"])
        #expect(lines.allSatisfy { $0.level == .warning && $0.category == .engine && !$0.message.contains("/") })
    }

    /// Madde 95: aynı dosyanın simgesi önbellekten gelir, dosya değişince yeniden okunur; önbellek sınırlıdır.
    @Test func rowIconsAreCachedUntilTheFileChanges() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DescarcatorIcons-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("film.mkv")
        try Data("a".utf8).write(to: file)
        let first = FileIconCache.icon(forFile: file.path)
        #expect(FileIconCache.icon(forFile: file.path) === first)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: file.path)
        #expect(FileIconCache.icon(forFile: file.path) !== first, "değişen dosya yeniden okundu")
        #expect(FileIconCache.icon(forFile: folder.appendingPathComponent("yok.bin").path) === FileIconCache.icon(for: .data))
        #expect(FileIconCache.icon(forName: "a.ZIP", isDirectory: false) === FileIconCache.icon(forName: "b.zip", isDirectory: false))
        #expect(FileIconCache.icon(forName: "x", isDirectory: true) === FileIconCache.icon(for: .folder))
        for index in 0..<(FileIconCache.limit + 4) {
            let url = folder.appendingPathComponent("\(index).txt")
            FileManager.default.createFile(atPath: url.path, contents: Data())
            _ = FileIconCache.icon(forFile: url.path)
        }
        #expect(FileIconCache.cachedPathCount <= FileIconCache.limit)
    }
}
