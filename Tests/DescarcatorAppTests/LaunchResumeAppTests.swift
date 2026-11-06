// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 107–109, gerçek motorlarla (geçici klasöre giden bir rclone `alias` bağlantısı): uygulama süren bir sunucu
/// indirmesiyle kapanmış (kayıtta etkin); açılışta yarıda kalır, yalnızca ayar açıksa kendiliğinden sürer ve bunu söyler.
/// Biten indirme istendiğinde sunucuyla yeniden doğrulanır; her adım zaman çizelgesindedir.
extension AppModelTests {
    @Test func interruptedServerDownloadsResumeAtLaunchOnlyWhenAskedAndAreVerifiedAgainOnDemand() async throws {
        for resumes in [false, true] {
            let fixture = try await Fixture(appLog: AppLog(directory: nil))
            defer { await fixture.cleanUp() }
            let model = fixture.model
            let settings = fixture.settings
            settings.language = .en
            settings.resumeInterruptedAtLaunch = resumes
            let server = fixture.root.appendingPathComponent("server", isDirectory: true)
            try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
            let payload = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 7) })
            try payload.write(to: server.appendingPathComponent("veri.bin"))
            try FileManager.default.createDirectory(at: settings.rcloneConfigURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("[srv]\ntype = alias\nremote = \(server.path)\n".utf8).write(to: settings.rcloneConfigURL)
            let local = fixture.downloads.appendingPathComponent("veri.bin")
            let id = TransferID(engine: .rclone, native: UUID().uuidString)
            var record = TransferRecord(id: id, name: "veri.bin", status: .queued, source: "srv:veri.bin", directory: fixture.downloads.path,
                                        localPath: local.path, totalBytes: Int64(payload.count), sawIncomplete: true,
                                        rclone: RcloneSpec(srcFs: "srv:", srcRemote: "veri.bin", dstFs: fixture.downloads.path,
                                                           dstRemote: "veri.bin", isDirectory: false, jobID: 7))
            record.status = .downloading
            try FileManager.default.createDirectory(at: model.supportDirectory, withIntermediateDirectories: true)
            try TransferRecordStore(url: model.supportDirectory.appendingPathComponent("transfers.json")).save([record])

            await model.launch()
            #expect(model.engineStates[.rclone]?.isRunning == true)
            let resumedToast = settings.t(.toastResumedAtLaunch, 1)
            guard resumes else {
                // Kapalı (varsayılan): duraklatılmış kalır, Sürdür'ü bekler; kendiliğinden başlamaz.
                for _ in 0..<3 { await model.refresh() }
                #expect(model.records[id]?.status == .paused && model.records[id]?.note == .interrupted)
                #expect(model.records[id]?.timeline?.map(\.kind) == [.started, .interrupted])
                #expect(!model.shownToasts.contains(resumedToast) && !FileManager.default.fileExists(atPath: local.path))
                continue
            }
            #expect(await waitUntil(model, timeout: 60) { model.records[id]?.status == .completed }, "\(String(describing: model.records[id]))")
            #expect(try Data(contentsOf: local) == payload)
            #expect(model.shownToasts.contains(resumedToast), "sessizce sürmez: \(model.shownToasts)")
            #expect(model.records[id]?.timeline?.map(\.kind) == [.started, .interrupted, .resumedAtLaunch, .started, .completed])

            // Madde 109: sunucuyla yeniden doğrula (MD5); bozulan kopyada fark bulunur; yerinde olmayan öğe söylenir.
            let finished = try #require(model.transfer(id))
            #expect(model.canVerifyAgain(finished))
            model.verifyAgain(id)
            await model.waitForVerifications()
            #expect(model.records[id]?.verification == .checksumMatched("md5"))
            #expect(model.shownToasts.last == settings.t(.verificationChecksum, "MD5"))
            var damaged = payload
            damaged[10] ^= 0xFF
            try damaged.write(to: local)
            model.verifyAgain(id)
            await model.waitForVerifications()
            #expect(model.records[id]?.verification == .damagedFiles(1))
            #expect(model.records[id]?.timeline?.map(\.kind).suffix(2) == [.verified, .verificationDamaged])
            #expect(model.records[id]?.verificationAttempts == 0, "istendiğinde doğrulama bitişteki deneme sayısına sayılmaz")
            try FileManager.default.removeItem(at: local)
            model.verifyAgain(id)
            #expect(model.shownToasts.last == model.missingItemsMessage(["veri.bin"], disks: [nil]))
            #expect(model.verificationTasks.isEmpty && model.records[id]?.verification == .damagedFiles(1))
        }
    }
}
