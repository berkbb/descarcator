// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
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

/// Madde 500, gerçek rclone ve yerel bir `alias` bağlantısıyla: uygulama tek yönlü ve iki yönlü birer eşitleme çalışması
/// sürerken kapanmış. Ayar açıkken tek yönlü çalışma açılışta sıraya geri girer, biter ve sunucudan gelen dosya karantinaya
/// alınır (klasörün hâli başlamadan alınır); iki yönlü çalışma duraklatılmış kalır ve hiçbir şey kopyalamaz.
extension AppModelTests {
    @Test func oneWaySyncRunsResumeAtLaunchAndTwoWayRunsStayPaused() async throws {
        let fixture = try await Fixture(appLog: AppLog(directory: nil))
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        settings.language = .en
        settings.resumeInterruptedAtLaunch = true
        let server = fixture.root.appendingPathComponent("server", isDirectory: true)
        try Self.write("sunucudan", to: server.appendingPathComponent("site/a.txt"))
        try Self.write("iki yönlü", to: server.appendingPathComponent("both/b.txt"))
        try FileManager.default.createDirectory(at: settings.rcloneConfigURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[srv]\ntype = alias\nremote = \(server.path)\n".utf8).write(to: settings.rcloneConfigURL)
        let local = fixture.root.appendingPathComponent("Site", isDirectory: true)
        let both = fixture.root.appendingPathComponent("Both", isDirectory: true)
        for folder in [local, both] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let oneWay = SyncPair(localPath: local.path, remote: "srv", remotePath: "site", mode: .download, confirmed: true)
        let twoWay = SyncPair(localPath: both.path, remote: "srv", remotePath: "both", mode: .twoWay, hasBaseline: true, confirmed: true)
        try FileManager.default.createDirectory(at: model.supportDirectory, withIntermediateDirectories: true)
        try model.syncPairStore.save([oneWay, twoWay])
        // Kapanırken süren çalışmalar (kayıtta etkin, işleri motorla gitti).
        func runRecord(_ pair: SyncPair) -> TransferRecord {
            let run = SyncRun.make(pair, backups: model.syncBackupsDirectory, links: model.syncLinksDirectory, workdir: model.syncWorkDirectory)
            let towardLocal = pair.mode == .download
            var record = TransferRecord(
                id: TransferID(engine: .rclone, native: UUID().uuidString), name: pair.localURL.lastPathComponent, status: .queued,
                direction: towardLocal ? .download : .upload, source: pair.remoteFs, directory: pair.localPath, sawIncomplete: true,
                rclone: RcloneSpec(srcFs: towardLocal ? pair.remoteFs : pair.localPath, srcRemote: nil,
                                   dstFs: towardLocal ? pair.localPath : pair.remoteFs, dstRemote: nil, isDirectory: true, jobID: 3, sync: run))
            record.status = towardLocal ? .downloading : .uploading
            return record
        }
        let first = runRecord(oneWay)
        let second = runRecord(twoWay)
        try TransferRecordStore(url: model.supportDirectory.appendingPathComponent("transfers.json")).save([first, second])

        await model.launch()
        #expect(model.engineStates[.rclone]?.isRunning == true)
        #expect(await waitUntil(model, timeout: 60) { model.records[first.id]?.status == .completed },
                "\(String(describing: model.records[first.id]?.status)) \(model.records[first.id]?.errorMessage ?? "")")
        let arrived = local.appendingPathComponent("a.txt")
        #expect(Self.text(arrived) == "sunucudan")
        #expect(await waitUntil(model, timeout: 10) { DownloadQuarantine.value(of: arrived) != nil }, "the resumed run's files are quarantined")
        #expect(model.shownToasts.contains(settings.t(.toastResumedAtLaunch, 1)), "\(model.shownToasts)")
        #expect(model.records[first.id]?.timeline?.map(\.kind) == [.started, .interrupted, .resumedAtLaunch, .started, .completed])
        for _ in 0..<2 { await model.refresh() }
        #expect(model.records[second.id]?.status == .paused && model.records[second.id]?.note == .interrupted)
        #expect(!FileManager.default.fileExists(atPath: both.appendingPathComponent("b.txt").path), "the two-way run does not start by itself")
    }
}

/// Madde 500: biten bir sunucu indirmesinin Ayrıntılar'ında "Sunucuyla Yeniden Doğrula" düğmesi sunulur ve uzun bir adla
/// en dar denetçiye (270 nk) her dilde sığar. Her dil tek alt süreçte.
@Suite struct VerifyAgainDetailLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func verifyAgainButtonFitsTheNarrowestDetails(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runVerifyAgainDetail(language: language) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }
}

extension WindowLayoutHarness {
    /// - Returns: 0 başarı; 41 düğme sunulmadı; 42 içerik en dar denetçiden geniş.
    static func runVerifyAgainDetail(language: String) -> Int32 {
        withLogModel(language: language) { model, settings in
            let name = "Un nume foarte lung pentru o arhivă descărcată de pe un server (copie de rezervă, octombrie 2026).tar.zst"
            let folder = "/Users/someone/Downloads/A long folder name for server downloads"
            let id = TransferID(engine: .rclone, native: "verify-again")
            model.records[id] = TransferRecord(id: id, name: name, status: .completed, source: "server:backups/" + name,
                                               directory: folder, localPath: folder + "/" + name, totalBytes: 4_200_000_000,
                                               completedBytes: 4_200_000_000,
                                               rclone: RcloneSpec(srcFs: "server:backups", srcRemote: name, dstFs: folder,
                                                                  dstRemote: name, isDirectory: false))
            let transfer = Transfer(id: id, name: name, status: .completed, totalBytes: 4_200_000_000, completedBytes: 4_200_000_000,
                                    directory: URL(fileURLWithPath: folder), localPath: URL(fileURLWithPath: folder + "/" + name),
                                    source: "server:backups/" + name, addedAt: Date(timeIntervalSince1970: 1_792_800_000),
                                    finishedAt: Date(timeIntervalSince1970: 1_792_803_600), verification: .checksumMatched("md5"))
            model.injectForPreview([transfer])
            guard model.canVerifyAgain(transfer) else {
                FileHandle.standardError.write(Data("verify again not offered\n".utf8))
                return 41
            }
            let width = MainWindowLayout.inspector.min
            let host = NSHostingController(rootView: TransferDetailContent(transfer: transfer).environment(model).environment(settings))
            let size = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
            guard size.width <= width + 0.5 else {
                FileHandle.standardError.write(Data("\(language) details need \(size.width) > \(width)\n".utf8))
                return 42
            }
            return 0
        }
    }
}
