// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation
import Testing
@testable import DescarcatorCore

/// Hızlı Bakış ve sürükleme için biten indirmenin öğesi (madde 66). Aktarımlar motorların gerçek biçimli yanıtlarından
/// (`Aria2Mapper`, `TransmissionMapper`) ve rclone kayıtlarından üretilir; dosyalar geçici klasördedir.
@Suite struct TransferItemsTests {
    // MARK: Gerçek biçimli örnekler

    /// `aria2.tellStatus` yanıtı (sayılar metin).
    static func aria2(_ state: String, dir: URL, files: [String], extra: [String: JSONValue] = [:]) -> Transfer? {
        var status: [String: JSONValue] = [
            "gid": "2089b05ecca3d829", "status": .string(state), "totalLength": "11", "completedLength": .string(state == "complete" ? "11" : "4"),
            "downloadSpeed": "0", "uploadSpeed": "0", "connections": "0", "errorCode": "0", "dir": .string(dir.path),
            "files": .array(files.map { path in
                ["path": .string(dir.appendingPathComponent(path).path), "length": "11", "completedLength": "11", "selected": "true",
                 "uris": [["uri": .string("https://example.invalid/\(path)"), "status": "used"]]]
            }),
        ]
        status.merge(extra) { _, new in new }
        return Aria2Mapper.transfer(from: .object(status))
    }

    /// `torrent-get` yanıtı: 6 gönderiyor, 4 indiriyor, 0 durdu (bitti).
    static func torrent(_ code: Int, name: String, dir: URL, left: Int = 0, files: [String]) -> Transfer? {
        let done = left == 0
        return TransmissionMapper.transfer(from: .object([
            "hashString": "c9e15763f722f23e98a29decdfae341b98d53056", "name": .string(name), "status": .number(Double(code)),
            "error": 0, "errorString": "", "sizeWhenDone": 22, "leftUntilDone": .number(Double(left)), "percentDone": done ? 1 : 0.5,
            "metadataPercentComplete": 1, "rateDownload": 0, "rateUpload": 0, "eta": -1, "uploadedEver": 0, "uploadRatio": 0,
            "peersConnected": 0, "downloadDir": .string(dir.path), "addedDate": 1_792_800_000, "doneDate": done ? 1_792_800_100 : 0,
            "downloadedEver": 22,
            "files": .array(files.map { ["name": .string($0), "length": 11, "bytesCompleted": done ? 11 : 5] }),
        ]))
    }

    /// rclone indirmesi ya da yüklemesi (uygulamanın kaydından, rclone'un kendi durumu yoktur).
    static func rclone(_ status: TransferStatus, direction: TransferDirection = .download, directory: URL, localPath: URL?) -> Transfer {
        TransferRecord(id: TransferID(engine: .rclone, native: "0F0A6C1E-6E1B-4C55-9A0E-2D2C7B1B7C11"), name: localPath?.lastPathComponent ?? "sync",
                       status: status, direction: direction, source: "sftp-acasa:/srv/arhiva/raport.pdf", directory: directory.path,
                       localPath: localPath?.path, totalBytes: 11, sawIncomplete: true).transfer
    }

    // MARK: Uygun olanlar

    @Test func aria2FinishedFileIsTheItem() throws {
        let workspace = try Workspace()
        let file = try workspace.write("Descarcari/ubuntu-26.04.iso", Data("hello world".utf8))
        let transfer = try #require(Self.aria2("complete", dir: workspace.url("Descarcari"), files: ["ubuntu-26.04.iso"]))
        #expect(TransferItems.isFinishedDownload(transfer))
        #expect(TransferItems.state(of: transfer) == .available(file.standardizedFileURL))
    }

    @Test func singleFileTorrentGivesTheFileAndMultiFileGivesTheFolder() throws {
        let workspace = try Workspace()
        let film = try workspace.write("Torrente/film.mkv", Data("hello world".utf8))
        let seeding = try #require(Self.torrent(6, name: "film.mkv", dir: workspace.url("Torrente"), files: ["film.mkv"]))
        #expect(seeding.status == .seeding)
        #expect(TransferItems.state(of: seeding) == .available(film.standardizedFileURL))

        try workspace.write("Torrente/Album 2026/01.flac", Data("hello world".utf8))
        try workspace.write("Torrente/Album 2026/02.flac", Data("hello world".utf8))
        let finished = try #require(Self.torrent(0, name: "Album 2026", dir: workspace.url("Torrente"),
                                                 files: ["Album 2026/01.flac", "Album 2026/02.flac"]))
        #expect(finished.status == .completed)
        #expect(TransferItems.state(of: finished) == .available(workspace.url("Torrente/Album 2026").standardizedFileURL))
    }

    @Test func rcloneDownloadToTheMacIsEligible() throws {
        let workspace = try Workspace()
        let file = try workspace.write("Descarcari/raport.pdf", Data("hello world".utf8))
        let done = Self.rclone(.completed, directory: workspace.url("Descarcari"), localPath: file)
        #expect(TransferItems.state(of: done) == .available(file.standardizedFileURL))
    }

    // MARK: Uygun olmayanlar

    @Test func runningFailedStoppedAndUploadsAreNotEligible() throws {
        let workspace = try Workspace()
        let file = try workspace.write("Descarcari/ubuntu-26.04.iso", Data("hello world".utf8))
        let dir = workspace.url("Descarcari")
        for state in ["active", "waiting", "paused", "error"] {
            let transfer = try #require(Self.aria2(state, dir: dir, files: ["ubuntu-26.04.iso"]))
            #expect(!TransferItems.isFinishedDownload(transfer), "\(state)")
            #expect(TransferItems.state(of: transfer) == .notEligible, "\(state)")
        }
        // Torrent indiriyor: tek dosya henüz .part.
        try workspace.write("Torrente/film.mkv.part", Data("hello".utf8))
        let downloading = try #require(Self.torrent(4, name: "film.mkv", dir: workspace.url("Torrente"), left: 11, files: ["film.mkv"]))
        #expect(downloading.status == .downloading)
        #expect(TransferItems.state(of: downloading) == .notEligible)
        // rclone: durdurulan, süren ve yükleme (yerel kaynak bu Mac'teki dosyadır, indirme değildir).
        for status in [TransferStatus.stopped, .downloading, .paused, .failed, .queued] {
            #expect(TransferItems.state(of: Self.rclone(status, directory: dir, localPath: file)) == .notEligible, "\(status)")
        }
        #expect(TransferItems.state(of: Self.rclone(.completed, direction: .upload, directory: dir, localPath: file)) == .notEligible)
        // Klasör eşitlemesi: yerel hedefi bir öğe değil, eşitlenen klasördür (localPath yok).
        #expect(TransferItems.state(of: Self.rclone(.completed, directory: dir, localPath: nil)) == .notEligible)
    }

    @Test func movedOrDeletedItemsAreMissing() throws {
        let workspace = try Workspace()
        let aria2 = try #require(Self.aria2("complete", dir: workspace.url("Descarcari"), files: ["sters.iso"]))
        #expect(TransferItems.state(of: aria2) == .missing)
        // Bitmiş tek dosyalı torrentin dosyası taşınmış; yalnızca eski yarım dosya kalmış: o asla gösterilmez.
        try workspace.write("Torrente/film.mkv.part", Data("hello".utf8))
        let seeding = try #require(Self.torrent(6, name: "film.mkv", dir: workspace.url("Torrente"), files: ["film.mkv"]))
        #expect(TransferItems.state(of: seeding) == .missing)
        let rclone = Self.rclone(.completed, directory: workspace.url("Descarcari"), localPath: workspace.url("Descarcari/raport.pdf"))
        #expect(TransferItems.state(of: rclone) == .missing)
    }

    @Test func controlFilesAndPartialFilesAreNeverItems() throws {
        let workspace = try Workspace()
        let dir = workspace.url("Descarcari")
        // Bağlantının kendisi .part ile biten bir dosya: gösterilmez.
        try workspace.write("Descarcari/arhiva.part", Data("hello world".utf8))
        #expect(TransferItems.state(of: try #require(Self.aria2("complete", dir: dir, files: ["arhiva.part"]))) == .notEligible)
        try workspace.write("Descarcari/arhiva.zip.aria2", Data("ctl".utf8))
        #expect(TransferItems.state(of: try #require(Self.aria2("complete", dir: dir, files: ["arhiva.zip.aria2"]))) == .notEligible)
        // aria2 "bitti" dese de denetim dosyası duruyorsa dosya bitmemiştir.
        try workspace.write("Descarcari/arhiva.zip", Data("hello world".utf8))
        #expect(TransferItems.state(of: try #require(Self.aria2("complete", dir: dir, files: ["arhiva.zip"]))) == .notEligible)
        try FileManager.default.removeItem(at: workspace.url("Descarcari/arhiva.zip.aria2"))
        #expect(TransferItems.state(of: try #require(Self.aria2("complete", dir: dir, files: ["arhiva.zip"])))
                == .available(workspace.url("Descarcari/arhiva.zip").standardizedFileURL))
        // rclone'un yarım dosyası.
        let partial = try workspace.write("Descarcari/raport.pdf.a1b2c3d4.partial", Data("hello".utf8))
        #expect(TransferItems.state(of: Self.rclone(.completed, directory: dir, localPath: partial)) == .notEligible)
        #expect(["x.ARIA2", "y.Part", "z.partial"].allSatisfy { TransferItems.isControlFile(URL(fileURLWithPath: "/tmp/\($0)")) })
    }

    @Test func symbolicLinksAreNotFollowed() throws {
        let workspace = try Workspace()
        let target = try workspace.write("Altundeva/secret.txt", Data("hello world".utf8))
        try FileManager.default.createDirectory(at: workspace.url("Descarcari"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: workspace.url("Descarcari/link.txt"), withDestinationURL: target)
        let transfer = try #require(Self.aria2("complete", dir: workspace.url("Descarcari"), files: ["link.txt"]))
        #expect(TransferItems.state(of: transfer) == .notEligible)
    }

    // MARK: Birden çok öğe, karantina, geri bırakma

    @Test func resolveKeepsTheOrderSkipsTheRestAndReportsMissing() throws {
        let workspace = try Workspace()
        let dir = workspace.url("Descarcari")
        let first = try workspace.write("Descarcari/a.iso", Data("hello world".utf8))
        let second = try workspace.write("Descarcari/b.pdf", Data("hello world".utf8))
        let a = try #require(Self.aria2("complete", dir: dir, files: ["a.iso"]))
        let running = try #require(Self.aria2("active", dir: dir, files: ["c.iso"]))
        let gone = try #require(Self.aria2("complete", dir: dir, files: ["gone.iso"]))
        let b = Self.rclone(.completed, directory: dir, localPath: second)
        let (items, missing) = TransferItems.resolve([b, running, a, gone, a])
        #expect(items == [second.standardizedFileURL, first.standardizedFileURL])
        #expect(missing.map(\.name) == ["gone.iso"])
    }

    @Test func checkingTheItemLeavesTheQuarantineFlagAlone() throws {
        let workspace = try Workspace()
        let file = try workspace.write("Descarcari/setup.dmg", Data("hello world".utf8))
        DownloadQuarantine.apply(to: file, agent: "Descarcator", origin: "https://example.invalid/setup.dmg")
        let before = try #require(DownloadQuarantine.value(of: file))
        let transfer = try #require(Self.aria2("complete", dir: workspace.url("Descarcari"), files: ["setup.dmg"]))
        #expect(TransferItems.state(of: transfer) == .available(file.standardizedFileURL))
        _ = TransferItems.resolve([transfer])
        #expect(DownloadQuarantine.value(of: file) == before)
    }

    @Test func droppedFilesAreMatchedToListedDownloads() throws {
        let workspace = try Workspace()
        let dir = workspace.url("Descarcari")
        let torrentFile = try workspace.write("Descarcari/linux.torrent", Data("d4:infoe".utf8))
        let listed = try #require(Self.aria2("complete", dir: dir, files: ["linux.torrent"]))
        // /var ↔ /private/var: geçici klasör sembolik bağlantılıdır.
        let viaVar = URL(fileURLWithPath: torrentFile.path.replacingOccurrences(of: "/private/var/", with: "/var/"))
        #expect(TransferItems.isLocalItem(torrentFile, of: [listed]))
        #expect(TransferItems.isLocalItem(viaVar, of: [listed]))
        #expect(!TransferItems.isLocalItem(workspace.url("Descarcari/other.torrent"), of: [listed]))
        #expect(!TransferItems.isLocalItem(URL(string: "https://example.invalid/linux.torrent")!, of: [listed]))
        // Yüklemenin kaynağı listedeki bir indirme değildir: yeniden bırakılabilir.
        let upload = Self.rclone(.completed, direction: .upload, directory: dir, localPath: torrentFile)
        #expect(!TransferItems.isLocalItem(torrentFile, of: [upload]))
    }
}
