// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 83 (klasörün diski ve boş alanı), 117 (kural klasöründe {year}/{month}), 124 (bitmiş dosyanın özeti) ve 102
/// (sunucunun alanı ve klasör boyutu).
@Suite struct DownloadInfoTests {
    @Test func ruleFoldersGetTheAddedMonthsSubfolder() throws {
        // 2026-11-30 23:30 UTC: İstanbul'da (UTC+3) Aralık'tır; klasör Mac'in saat dilimiyle seçilir.
        let date = Date(timeIntervalSince1970: 1_796_081_400)
        var rule = DownloadFolderRule(kind: .video, folder: "/Users/someone/Movies")
        #expect(rule.targetURL(at: date).path == "/Users/someone/Movies", "kapalıyken kuralın klasörü")
        rule.dateSubfolders = true
        #expect(rule.targetURL(at: date, timeZone: TimeZone(identifier: "UTC")!).path == "/Users/someone/Movies/2026/11")
        #expect(rule.targetURL(at: date, timeZone: TimeZone(identifier: "Europe/Istanbul")!).path == "/Users/someone/Movies/2026/12")
        // Eski ayarlarda alan yoktur (kapalı); açık değer saklanır ve geri okunur.
        let legacy = DownloadFolderRules.decode(Data(#"[{"kind":"video","folder":"/a"}]"#.utf8))
        #expect(legacy.count == 1 && legacy[0].dateSubfolders == false)
        let saved = try #require(DownloadFolderRules.encode([rule]))
        #expect(DownloadFolderRules.decode(saved).first?.dateSubfolders == true)
    }

    @Test func checksumsAreComputedFromRegularFilesOnlyAndCompared() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("r5info-checksum-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.iso")
        // Bir parçadan büyük: parça sınırı özeti bozmaz.
        var data = Data("abc".utf8)
        data.append(Data(count: FileChecksum.chunkSize + 17))
        try data.write(to: file)
        let small = folder.appendingPathComponent("abc.txt")
        try Data("abc".utf8).write(to: small)
        let abc = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        #expect(try FileChecksum.digest(of: small) == abc)
        #expect(try FileChecksum.digest(of: small, algorithm: .sha512).hasPrefix("ddaf35a193617aba"))
        let big = try FileChecksum.digest(of: file)
        #expect(big.count == 64 && big != abc)
        // Sembolik bağlantı izlenmez, klasör okunmaz, olmayan dosya okunamaz.
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: small)
        #expect(throws: FileChecksum.Failure.notAFile) { try FileChecksum.digest(of: link) }
        #expect(throws: FileChecksum.Failure.notAFile) { try FileChecksum.digest(of: folder) }
        #expect(throws: FileChecksum.Failure.unreadable) { try FileChecksum.digest(of: folder.appendingPathComponent("yok")) }

        // Yapıştırılan değer Bağlantı Ekle'nin özet alanı gibi okunur.
        let digests: [ExpectedChecksum.Algorithm: String] = [.sha256: abc]
        #expect(FileChecksum.compare("", fileName: "abc.txt", digests: digests).comparison == .empty)
        #expect(FileChecksum.compare(abc.uppercased(), fileName: "abc.txt", digests: digests).comparison == .matches(.sha256))
        let sums = "\(big)  a.iso\n\(abc)  abc.txt\n"
        #expect(FileChecksum.compare(sums, fileName: "abc.txt", digests: digests).comparison == .matches(.sha256))
        #expect(FileChecksum.compare(sums, fileName: "a.iso", digests: digests).comparison == .differs(.sha256))
        #expect(FileChecksum.compare("d41d8cd98f00b204e9800998ecf8427e", fileName: "abc.txt", digests: digests).comparison
                == .invalid(.weakAlgorithm("MD5")))
        let sha512 = String(repeating: "a", count: 128)
        #expect(FileChecksum.compare(sha512, fileName: "abc.txt", digests: digests).needs == .sha512, "SHA-512 istenince hesaplanır")
    }

    @Test func folderSpaceReadsTheNearestExistingFolder() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("r5info-space-\(UUID().uuidString)/2026/11").path
        let space = try #require(FolderSpace.read(folder: missing), "henüz olmayan klasörün diski üst klasörden okunur")
        #expect(!space.volumeName.isEmpty && space.capacity.available > 0)
        #expect(space.fits(nil), "boyutu bilinmeyen sığar sayılır")
        #expect(!space.fits(space.capacity.available), "pay boş bırakılır")
        #expect(space.fits(max(0, space.capacity.available - space.reserve)))
        #expect(FolderSpace.read(folder: "relative/path") == nil)
    }

    @Test func serverSpaceAndFolderSizeAreReadFromRclone() async throws {
        let transport = FakeTransport([
            FakeTransport.json(["total": 1000, "used": 400, "free": 600, "trashed": 0]),
            FakeTransport.json(["jobid": 7]),
            FakeTransport.json(["finished": true, "success": true, "error": "", "id": 7,
                                "output": ["count": 3, "bytes": 1024, "sizeless": 1]]),
        ])
        let client = RcloneClient(port: 1, user: "u", password: "p", transport: transport)
        let remote = RemoteConnection(name: "srv", type: "sftp")
        #expect(try await client.space(remote) == RemoteSpace(total: 1000, used: 400, free: 600))
        #expect(transport.recorded[0].url.path == "/operations/about" && transport.recorded[0].body["fs"] == "srv:")
        #expect(try await client.folderSize(remote, path: "dir/sub") == RemoteFolderSize(count: 3, bytes: 1024, sizeless: 1))
        #expect(transport.recorded[1].url.path == "/operations/size" && transport.recorded[1].body["fs"] == "srv:dir/sub"
                && transport.recorded[1].body["_async"] == true)
        #expect(RemoteSpace([:]).isEmpty && RemoteSpace(["free": -1]).isEmpty)
    }
}

/// Madde 102 gerçek rclone ile: bir `alias` bağlantısının (test klasörü) alanı ve boyutu.
@Suite(.serialized, .enabled(if: vendoredEngine(.rclone) != nil))
struct RemoteSpaceLiveTests {
    @Test func aliasFolderReportsItsSpaceAndSize() async throws {
        let workspace = try Workspace("r5info-space")
        let served = try workspace.mkdir("served")
        try Data(count: 1000).write(to: served.appendingPathComponent("a.bin"))
        let sub = served.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data(count: 24).write(to: sub.appendingPathComponent("b.bin"))
        let rclone = try #require(vendoredEngine(.rclone))
        let service = RcloneService(stateDirectory: workspace.url("state"))
        _ = try await service.start(executable: rclone, configFile: workspace.url("config/rclone.conf"),
                                    sandbox: testSandbox(workspace, writable: [workspace.url("cache")]), onExit: { _ in })
        do {
            let client = try #require(await service.client)
            try await client.createRemote(name: "yerel", type: "alias", parameters: ["remote": served.path])
            let remote = RemoteConnection(name: "yerel", type: "alias")
            #expect(try await client.folderSize(remote, path: "") == RemoteFolderSize(count: 2, bytes: 1024))
            #expect(try await client.folderSize(remote, path: "sub") == RemoteFolderSize(count: 1, bytes: 24))
            let space = try await client.space(remote)
            #expect(space.free != nil && space.total != nil && !space.isEmpty)
        } catch {
            await service.stop()
            throw error
        }
        await service.stop()
    }
}
