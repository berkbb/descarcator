// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 498, aria2 1.37.0'ın ölçülen biçimiyle (2026-11-07, yerel sunucu, testin klasörleri): hata 16 "Download aborted."
/// hem 255 bayttan uzun adda hem yazılamayan klasörde gelir; ayrımı aria2'nin bildirdiği dosyanın adı yapar.
@Suite struct Z801Code16NoteTests {
    static func status(path: String) -> JSONValue {
        ["gid": "z801aaaaaaaaaaaa", "status": "error", "errorCode": "16", "errorMessage": "Download aborted.",
         "totalLength": "0", "completedLength": "0", "dir": "/tmp/z801",
         "files": [["path": .string(path), "length": "0", "completedLength": "0", "selected": "true",
                    "uris": [["uri": "http://127.0.0.1:1/files/x", "status": "waiting"]]]]]
    }

    @Test func z801Code16NotesTellALongNameFromTheFolder() {
        let long = Aria2Mapper.transfer(from: Self.status(path: "/tmp/z801/" + String(repeating: "a", count: 300) + ".bin"))
        #expect(long?.noteKey == .fileNameTooLong)
        #expect(long?.diskProblem == .writeFailed, "disk dolu da 16'dır: birime yine bakılır")
        // Tam 255 bayt sığar; Türkçe harfler ikişer bayttır (128 × "ş" = 256 bayt).
        let fits = Aria2Mapper.transfer(from: Self.status(path: "/tmp/z801/" + String(repeating: "b", count: 251) + ".bin"))
        #expect(fits?.noteKey == .folderNotWritable)
        let turkish = Aria2Mapper.transfer(from: Self.status(path: "/tmp/z801/" + String(repeating: "ş", count: 128)))
        #expect(turkish?.noteKey == .fileNameTooLong)
        #expect(TransferNote.fileNameTooLong.replacesAria2Message && !TransferNote.fileNameTooLong.isAria2FolderFailure)
        #expect(TransferNote.folderNotWritable.replacesAria2Message)
        // Ölçülen: 0 bayt boş 4 MB'lık diskte dosya oluşturulamaz (16); birime bakılır ve indirme yer bekler.
        let full = DiskWaitRules.VolumeState(volume: DiskVolume(mountPath: "/Volumes/Z801Full", name: "Z801Full"), isMounted: true,
                                             capacity: DiskCapacity(available: 0, total: 4_000_000), isRemovable: true)
        #expect(DiskWaitRules.verdict(status: .failed, total: 1_000, completed: 0, problem: DiskProblem.aria2(errorCode: "16"),
                                      failedNow: true, state: full) == .wait(.notEnoughSpace, needed: 1_000, available: 0))
    }
}

extension AppModelTests {
    static func z801SHA256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// Madde 498, gerçek aria2 ve yerel sunucuyla: 300 baytlık adı olan bağlantı hata 16 verir; satır klasör notu yerine adın
    /// uzunluğunu söyler.
    @Test func z801ALinkWithANameLongerThan255BytesSaysSo() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)
        let name = String(repeating: "a", count: 300) + ".bin"
        let server = try NamingHTTPServer(files: [name: Data(repeating: 7, count: 20_000)], redirects: [:], dispositions: [:])
        try await server.start()
        defer { server.stop() }
        #expect(await model.add([try #require(LinkClassifier.classify(server.url("files/" + name)))], directory: fixture.downloads).isEmpty)
        #expect(await waitUntil(model, timeout: 60) { model.transfers.contains { $0.status == .failed } },
                "\(model.transfers.map { ($0.status, $0.errorMessage ?? "-") })")
        let failed = try #require(model.transfers.first { $0.status == .failed })
        #expect(failed.noteKey == .fileNameTooLong, "\(String(describing: failed.noteKey)) \(failed.errorMessage ?? "-")")
        #expect(model.records[failed.id]?.note == .fileNameTooLong)
        #expect(fixture.settings.note(.fileNameTooLong) == fixture.settings.t(.noteFileNameTooLong))
        await fixture.shutdown()
    }

    /// Madde 507, gerçek aria2 ve yerel sunucularla: aria2 bir indirmeyle meşgulken Başka Klasöre İndir'in satırı klasör
    /// izni bekler. Meşgul indirme duraklatılınca `reconcileSandboxGrants` aria2'yi yeniden başlatır ve oturum kaybolur
    /// (kaydedilemeyen oturum: durdurmadan sonra silinir). İki indirme de kayıttan bir kez yeniden eklenir: klasör izni
    /// bekleyen sürer ve özetiyle yeni klasörde biter; duraklatılmış olan duraklatılmış kalır, sürdürülünce `.aria2`
    /// dosyasıyla kaldığı yerden aynı dosyaya tamamlanır ("busy.1.bin" yok). Hiçbir satır "motorda yok" olmaz.
    @Test func z801PausedDownloadsLostAtASandboxRestartAreAddedAgain() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)
        let slowServed = fixture.root.appendingPathComponent("z801-slow", isDirectory: true)
        let fastServed = fixture.root.appendingPathComponent("z801-fast", isDirectory: true)
        try FileManager.default.createDirectory(at: slowServed, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fastServed, withIntermediateDirectories: true)
        let busy = Self.pseudoRandom(count: 3_000_000, seed: 801)
        let moving = Self.pseudoRandom(count: 600_000, seed: 802)
        try busy.write(to: slowServed.appendingPathComponent("busy.bin"))
        try moving.write(to: fastServed.appendingPathComponent("moving.bin"))
        let (slow, slowPort) = try await Self.slowServer(slowServed, bwlimit: "200k")
        defer { Task { await slow.terminate(gracePeriod: 2) } }
        let (_, fastPort) = try await fixture.serve(fastServed)

        // Diski takılı olmayan klasöre eklenen indirme diski bekler (sınamanın bağlama tablosu; gerçek bir diske dokunulmaz).
        let probe = FakeDiskProbe()
        let fakeDisk = "/Volumes/DescFakeZ801-\(UUID().uuidString.prefix(6))"
        probe.attach(fakeDisk, name: "Z801 Fake", uuid: "Z801-UUID-1")
        model.diskProbe = probe
        model.refreshDiskMounts()
        probe.eject(fakeDisk)
        #expect(await model.add([try #require(LinkClassifier.classify("http://127.0.0.1:\(fastPort)/moving.bin"))],
                                directory: URL(fileURLWithPath: fakeDisk + "/In", isDirectory: true),
                                checksum: Self.expectedSHA256(moving)).isEmpty)
        let waitingID = try #require(model.transfers.first { $0.name == "moving.bin" }?.id)
        #expect(await waitUntil(model, timeout: 10) { model.transfer(waitingID)?.status == .waitingForDisk })

        #expect(await model.add([try #require(LinkClassifier.classify("http://127.0.0.1:\(slowPort)/busy.bin"))],
                                directory: fixture.downloads).isEmpty)
        let busyID = try #require(model.transfers.first { $0.name == "busy.bin" }?.id)
        #expect(await waitUntil(model, timeout: 30) {
            model.transfer(busyID)?.status == .downloading && (model.transfer(busyID)?.completedBytes ?? 0) > 100_000
        })

        let session = fixture.root.appendingPathComponent("support/aria2/aria2.session")
        var restarts = 0
        model.engineStoppedForSandboxRestart = { kind in
            guard kind == .aria2 else { return }
            restarts += 1
            try? FileManager.default.removeItem(at: session)
        }
        let elsewhere = fixture.root.appendingPathComponent("z801-elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        #expect(await model.downloadElsewhere(waitingID, to: elsewhere), "\(model.shownToasts)")
        let moved = try #require(model.transfers.first { $0.name == "moving.bin" })
        #expect(model.records[moved.id]?.note == .waitingForFolderAccess, "aria2 meşgul: satır klasör izni bekler")
        #expect(restarts == 0)

        // Meşgul indirme duraklatılır: aria2 boşalır, yenileme onu yeni klasör için yeniden başlatır ve oturum kaybolur.
        await model.pauseTransfers([busyID])
        #expect(await waitUntil(model, timeout: 30) { restarts == 1 })
        #expect(await waitUntil(model, timeout: 60) {
            model.transfers.contains { $0.name == "moving.bin" && $0.status == .completed }
        }, "\(model.transfers.map { ($0.name, $0.status, $0.noteKey.map(String.init(describing:)) ?? "-") })")
        let done = try #require(model.transfers.first { $0.name == "moving.bin" })
        #expect(done.id != moved.id && model.records[moved.id] == nil)
        #expect(done.verification == .expectedChecksumMatched("sha-256"))
        #expect(try Data(contentsOf: elsewhere.appendingPathComponent("moving.bin")) == moving)

        let paused = try #require(model.transfers.first { $0.name == "busy.bin" })
        #expect(paused.id != busyID && paused.status == .paused, "\(paused.status)")
        #expect(model.records[paused.id]?.directory == fixture.downloads.path)
        #expect(!model.records.values.contains { $0.note == .missingInEngine })
        #expect(restarts == 1, "bir kez")
        await model.resumeTransfers([paused.id])
        #expect(await waitUntil(model, timeout: 90) { model.transfer(paused.id)?.status == .completed },
                "\(String(describing: model.transfer(paused.id)?.status))")
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("busy.bin")) == busy)
        #expect(!FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("busy.1.bin").path))
        await fixture.shutdown()
    }

    /// Madde 498, gerçek aria2, yerel `rclone serve ftp` (anonim) ve yerel HTTP sunucularıyla: dosyalarının yalnızca `ftp://`
    /// adresi olan Metalink. Uygulamanın indirdiği belge (`.meta4`) var olan "Proj/" yerine "Proj 2/" klasörüne iner; aria2'nin
    /// bağlantıdan açtığı belgenin dosyaları duraklatılmış oluşur ve adları denetlenince sürer. Uyan özetler biter, uymayan
    /// dosya hata 32 ile "özet uymadı" olur.
    @Test func z801FtpOnlyMetalinkFilesDownloadAndVerify() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)
        let ftpFolder = fixture.root.appendingPathComponent("z801-ftp", isDirectory: true)
        try FileManager.default.createDirectory(at: ftpFolder.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let a = Self.pseudoRandom(count: 300_000, seed: 803)
        let b = Self.pseudoRandom(count: 200_000, seed: 804)
        try a.write(to: ftpFolder.appendingPathComponent("a.bin"))
        try b.write(to: ftpFolder.appendingPathComponent("sub/b.bin"))
        let (_, ftpPort) = try await fixture.serveFTP(ftpFolder)
        func metalink(_ files: [(name: String, served: String, data: Data, hash: Data)]) -> Data {
            let entries = files.map {
                "  <file name=\"\($0.name)\"><size>\($0.data.count)</size><hash type=\"sha-256\">\(Self.z801SHA256($0.hash))</hash>"
                    + "<url>ftp://127.0.0.1:\(ftpPort)/\($0.served)</url></file>"
            }
            let text = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<metalink xmlns=\"urn:ietf:params:xml:ns:metalink\">\n"
                + entries.joined(separator: "\n") + "\n</metalink>\n"
            return Data(text.utf8)
        }

        let project = fixture.downloads.appendingPathComponent("Proj", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("kullanıcının dosyası".utf8).write(to: project.appendingPathComponent("a.bin"))
        let before = MetalinkNameAppTests.snapshot(project)
        let web = fixture.root.appendingPathComponent("z801-web", isDirectory: true)
        try FileManager.default.createDirectory(at: web, withIntermediateDirectories: true)
        try metalink([("Proj/a.bin", "a.bin", a, a), ("Proj/sub/b.bin", "sub/b.bin", b, b)]).write(to: web.appendingPathComponent("ftp.meta4"))
        let (_, webPort) = try await fixture.serve(web)
        let link = try #require(LinkClassifier.classify("http://127.0.0.1:\(webPort)/ftp.meta4"))
        #expect(await model.add([link], directory: fixture.downloads).isEmpty, "\(model.alert?.message ?? "-")")
        let kept = fixture.downloads.appendingPathComponent("Proj 2", isDirectory: true)
        #expect(await waitUntil(model, timeout: 60) {
            MetalinkNameAppTests.snapshot(kept) == ["a.bin": a, "sub/b.bin": b]
                && model.transfers.filter { $0.status == .completed && $0.localPath?.path.contains("/downloads/Proj 2/") == true }.count == 2
        }, "\(model.transfers.map { ($0.name, $0.status, $0.errorMessage ?? "-") })")
        #expect(MetalinkNameAppTests.snapshot(project) == before, "var olan klasör bayt bayt aynı kalır")
        #expect(model.shownToasts.contains(fixture.settings.t(.toastMetalinkKeptBoth, "Proj", "Proj 2")), "\(model.shownToasts)")

        // aria2'nin kendisinin açtığı belge (`Content-Type`): dosyalar duraklatılmış oluşur, "Fresh/" boş olduğu için sürer.
        let server = try NamingHTTPServer(files: [:], redirects: [:], dispositions: [:])
        try await server.start()
        defer { server.stop() }
        server.metalinks = ["z801list": metalink([("Fresh/a.bin", "a.bin", a, a), ("Fresh/bad.bin", "sub/b.bin", b, a)])]
        let opened = try #require(LinkClassifier.classify(server.url("ml/z801list")))
        #expect(await model.add([opened], directory: fixture.downloads).isEmpty, "\(model.alert?.message ?? "-")")
        let fresh = fixture.downloads.appendingPathComponent("Fresh", isDirectory: true)
        #expect(await waitUntil(model, timeout: 60) {
            model.transfers.contains { $0.localPath?.path.hasSuffix("/Fresh/a.bin") == true && $0.status == .completed }
                && model.transfers.contains { $0.localPath?.path.hasSuffix("/Fresh/bad.bin") == true && $0.status == .failed }
        }, "\(model.transfers.map { ($0.name, $0.status, $0.localPath?.path ?? "-") })")
        #expect(try Data(contentsOf: fresh.appendingPathComponent("a.bin")) == a)
        let bad = try #require(model.transfers.first { $0.localPath?.path.hasSuffix("/Fresh/bad.bin") == true })
        #expect(bad.noteKey == .checksumMismatch, "\(String(describing: bad.noteKey))")
        #expect(model.records[bad.id]?.fromMetalink == true && model.records[bad.id]?.source == opened.text)
        await fixture.shutdown()
    }
}
