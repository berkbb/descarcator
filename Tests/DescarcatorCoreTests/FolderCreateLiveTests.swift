// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

extension LiveEngineTests {
    /// Madde 474 ölçümü (aria2 1.37.0, 2026-11-05): aria2 indirme klasörünü oluşturamayınca hata 18 verir, iletisi yalnızca
    /// "Download aborted." (neden yok). Yalnızca geçici klasörler: biri izinleri 0500 yapılmış (POSIX, EACCES), biri motorun
    /// kum havuzunun yazmaya kapattığı bir yer (macOS'un engellediği yerin sınamadaki benzeri, EPERM); ikisi aynı biçimi
    /// verir. Var olan ama yazılamayan klasöre indirme de nedensiz biter (hata 16, "Download aborted."; madde 485).
    @Test(.enabled(if: vendoredEngine(.aria2) != nil && vendoredEngine(.rclone) != nil))
    func aria2SaysOnlyDownloadAbortedWhenItCannotCreateTheFolder() async throws {
        let workspace = try Workspace("aria2-mkdir")
        try workspace.write("www/payload.bin", pseudoRandomData(count: 200_000, seed: 474))
        let downloads = try workspace.mkdir("downloads")
        let locked = try workspace.mkdir("downloads/locked")
        let outside = try workspace.mkdir("outside")
        #expect(chmod(locked.path, 0o500) == 0)
        defer { chmod(locked.path, 0o700) }
        let server = try await LocalHTTPServer(serving: workspace.url("www"))
        let service = Aria2Service(stateDirectory: workspace.url("state"))
        _ = try await service.start(executable: try #require(vendoredEngine(.aria2)), downloadDirectory: downloads,
                                    settings: Aria2Configuration.Settings(), sandbox: testSandbox(workspace, writable: [downloads]),
                                    onExit: { _ in })
        do {
            let client = try #require(await service.client)
            func raw(_ gid: String) async throws -> JSONValue { try await client.call("aria2.tellStatus", [.string(gid)]) }
            func failed(_ gid: String) async -> Bool { (try? await raw(gid))?["status"]?.string == "error" }
            let cases: [(URL, String, TransferNote?)] = [
                (locked.appendingPathComponent("new/deeper"), "18", .folderNotCreated),
                (outside.appendingPathComponent("new"), "18", .folderNotCreated),
                // Madde 485: var olan ama yazılamayan klasör hata 16 ile aynı biçimde biter; aynı biçimde sınıflandırılır.
                (locked, "16", .folderNotWritable),
                (outside, "16", .folderNotWritable),
            ]
            for (folder, code, note) in cases {
                let gid = try await client.addURIs([server.url("payload.bin")], directory: folder)
                #expect(await eventually(timeout: 20) { await failed(gid) })
                let shape = try await raw(gid)
                #expect(shape["errorCode"]?.string == code && shape["errorMessage"]?.string == "Download aborted.", "\(folder.path): \(shape)")
                let transfer = try #require(Aria2Mapper.transfer(from: shape))
                #expect(transfer.noteKey == note && transfer.diskProblem == .writeFailed)
                #expect(!FolderPrivacy.isPermissionError(message: transfer.errorMessage, engine: .aria2), "neden yok")
            }
            #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("new").path))
            #expect(try FileManager.default.contentsOfDirectory(atPath: locked.path).isEmpty)
        } catch {
            await service.stop()
            await server.stop()
            throw error
        }
        await service.stop()
        await server.stop()
    }
}
