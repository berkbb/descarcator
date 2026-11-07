// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Yalnızca iCloud'da duran (dataless) dosyalar (madde 449) uygulama modeliyle. Bayrak `SourceCheck.injectedDataless`
/// kapısıyla verilir (gerçek bir dataless dosya iCloud olmadan oluşturulamaz); yükleme bir `alias` bağlantısına,
/// geçici klasörlere yapılır. "Önce iCloud'dan İndir"in gerçek iCloud davranışı elle denenir.
extension AppModelTests {
    /// Klasör yüklemesi başlamadan bir kez sorulur (sayı ve mantıksal boyut); Vazgeç hiçbir şey başlatmaz, aktarım
    /// duraklatılmış kalır; Dışarıda Bırak köke bağlı kurallarla onları işin dışında tutar ve aktarım bunu söyler.
    @Test func iCloudOnlyFilesAreAskedAboutBeforeAnUploadStarts() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        await model.launch()
        let server = try await Self.localServer(fixture, name: "sunucu")
        model.sidebarSelection = .remote("sunucu")
        model.selectRemote("sunucu")
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.entries != nil })

        let folder = fixture.root.appendingPathComponent("Belgeler", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("alt"), withIntermediateDirectories: true)
        try Data("yerel".utf8).write(to: folder.appendingPathComponent("yerel.txt"))
        try Data(count: 2048).write(to: folder.appendingPathComponent("bulut[1].pdf"))
        try Data(count: 1024).write(to: folder.appendingPathComponent("alt/bulut.txt"))
        let real = EngineSandbox.resolved(folder).path
        let injected: Set = [real + "/bulut[1].pdf", real + "/alt/bulut.txt"]
        SourceCheck.injectedDataless.withLock { $0.formUnion(injected) }
        defer { SourceCheck.injectedDataless.withLock { $0.subtract(injected) } }

        _ = await model.requestUpload([folder])?.value
        #expect(await waitUntil(model, timeout: 30) { model.alert?.title == settings.t(.datalessTitle) })
        let question = try #require(model.alert)
        #expect(question.message.hasPrefix(settings.t(.datalessMessage, 2, "Belgeler", settings.bytes(3072))), "\(question.message)")
        #expect(question.actionTitle == settings.t(.datalessLeaveOut))
        let transfer = try #require(model.transfers.first { $0.name.hasSuffix("Belgeler") })
        #expect(transfer.status == .paused)

        // Vazgeç: rclone'a hiçbir iş verilmez, aktarım duraklatılmış kalır.
        model.alert = nil
        try await Task.sleep(for: .seconds(1))
        #expect(model.transfers.first { $0.id == transfer.id }?.status == .paused)
        #expect(!FileManager.default.fileExists(atPath: server.appendingPathComponent("Belgeler").path))

        // Sürdür yeniden sorar; Dışarıda Bırak: yalnızca yerel dosyalar yüklenir.
        model.resume([transfer.id])
        #expect(await waitUntil(model, timeout: 30) { model.alert?.title == settings.t(.datalessTitle) })
        let again = try #require(model.alert)
        model.alert = nil
        again.action?()
        #expect(await waitUntil(model, timeout: 30) { model.transfers.first { $0.id == transfer.id }.map { $0.status.isDone || $0.status == .failed } == true })
        let done = try #require(model.transfers.first { $0.id == transfer.id })
        #expect(done.status == .completed, "\(done.errorMessage ?? "")")
        #expect(done.leftOutICloud == ["alt/bulut.txt", "bulut[1].pdf"] && done.leftOut.isEmpty)
        #expect(FileManager.default.fileExists(atPath: server.appendingPathComponent("Belgeler/yerel.txt").path))
        #expect(!FileManager.default.fileExists(atPath: server.appendingPathComponent("Belgeler/bulut[1].pdf").path))
        #expect(!FileManager.default.fileExists(atPath: server.appendingPathComponent("Belgeler/alt/bulut.txt").path))
        #expect(model.alert == nil, "bir kez sorulur")
    }

    /// Madde 478: eşitleme çiftinde Dışarıda Bırak çifte yazılır; zamanlanmış sonraki çalışma sormadan dışarıda bırakır.
    /// Çiftin ayarlarındaki Yeniden Sor yanıtı hemen unutur (sayfanın kaydı onu geri getirmez), sonraki çalışma yeniden sorar.
    @Test func leaveThemOutIsRememberedPerSyncPairUntilAskedAgain() async throws {
        let fixture = try await Self.shortFixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        await model.launch()
        let server = try await Self.localServer(fixture, files: [:])
        let site = server.appendingPathComponent("site", isDirectory: true)
        let local = fixture.root.appendingPathComponent("Fotograflar", isDirectory: true)
        try Self.write("yerel", to: local.appendingPathComponent("yerel.txt"))
        try Self.write(String(repeating: "b", count: 2048), to: local.appendingPathComponent("bulut.heic"))
        let injected: Set = [EngineSandbox.resolved(local).path + "/bulut.heic"]
        SourceCheck.injectedDataless.withLock { $0.formUnion(injected) }
        defer { SourceCheck.injectedDataless.withLock { $0.subtract(injected) } }

        model.beginSyncPair(remote: "yerel", path: "site")
        model.updateSyncDraft {
            $0.localPath = local.path
            $0.intervalMinutes = 15
        }
        _ = try #require(await Self.compare(model))
        model.saveSyncDraft(runNow: true)
        let id = try #require(model.syncPairs.first?.id)
        #expect(model.syncPair(id)?.iCloudOnly == .ask)

        // İlk çalışma sorar; ileti yanıtın çift için hatırlandığını söyler.
        #expect(await waitUntil(model, timeout: 30) { model.alert?.title == settings.t(.datalessTitle) })
        let question = try #require(model.alert)
        #expect(question.message.contains(settings.t(.datalessRememberedForPair)), "\(question.message)")
        model.alert = nil
        question.action?()
        #expect(await waitUntil(model, timeout: 60) { Self.syncRun(model)?.status.isFinished == true })
        let first = try #require(Self.syncRun(model))
        #expect(first.status == .completed && first.rclone?.leftOutDataless == ["bulut.heic"], "\(first.errorMessage ?? "")")
        #expect(model.syncPair(id)?.iCloudOnly == .leaveOut && model.syncPairStore.load().first?.iCloudOnly == .leaveOut)
        #expect(FileManager.default.fileExists(atPath: site.appendingPathComponent("yerel.txt").path))

        // Aralık doldu: zamanlanmış çalışma sormadan dışarıda bırakır.
        try Self.write("ikinci", to: local.appendingPathComponent("ikinci.txt"))
        model.syncPairs[0].lastRun = Date(timeIntervalSinceNow: -16 * 60)
        #expect(await waitUntil(model, timeout: 60) {
            guard let run = Self.syncRun(model), run.id != first.id else { return false }
            return run.status.isFinished
        })
        let second = try #require(Self.syncRun(model))
        #expect(second.status == .completed && second.rclone?.leftOutDataless == ["bulut.heic"], "\(second.errorMessage ?? "")")
        #expect(model.alert == nil)
        #expect(FileManager.default.fileExists(atPath: site.appendingPathComponent("ikinci.txt").path))
        #expect(!FileManager.default.fileExists(atPath: site.appendingPathComponent("bulut.heic").path))

        // Yeniden Sor (çiftin ayarlarında): sayfanın kaydı yanıtı geri getirmez, sonraki çalışma yeniden sorar.
        model.beginEditSyncPair(id)
        model.askAgainAboutICloudOnly(id)
        model.saveSyncDraft(runNow: false)
        #expect(model.syncPair(id)?.iCloudOnly == .ask && model.syncPairStore.load().first?.iCloudOnly == .ask)
        model.syncNow(id)
        #expect(await waitUntil(model, timeout: 30) { model.alert?.title == settings.t(.datalessTitle) })
        model.alert = nil
    }
}

extension CreateTorrentAppTests {
    /// transmission-create dışlayamaz: iCloud'da bekleyen dosyası olan kaynakta yalnızca "Önce iCloud'dan İndir" ya da
    /// Vazgeç sorulur; Vazgeç hiçbir dosya yazmaz.
    @Test func iCloudOnlyFilesAreAskedAboutBeforeCreating() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let source = fixture.root.appendingPathComponent("Albüm", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Self.first.write(to: source.appendingPathComponent("1.bin"))
        try Data(count: 4096).write(to: source.appendingPathComponent("2.bin"))
        let injected: Set = [EngineSandbox.resolved(source).path + "/2.bin"]
        SourceCheck.injectedDataless.withLock { $0.formUnion(injected) }
        defer { SourceCheck.injectedDataless.withLock { $0.subtract(injected) } }
        let target = fixture.root.appendingPathComponent("Albüm.torrent")

        model.beginCreateTorrent(source: source)
        model.updateCreateTorrent { $0.pieceSizeKiB = 32 }
        #expect(await !model.createTorrent(saveTo: target))
        let question = try #require(model.alert)
        #expect(question.title == fixture.settings.t(.datalessTitle))
        #expect(question.message.hasPrefix(fixture.settings.t(.datalessDownloadOnlyMessage, 1, "Albüm", fixture.settings.bytes(4096))))
        #expect(question.secondaryTitle == nil, "dışarıda bırakma önerilmez")
        #expect(model.createTorrentRequest?.isCreating == false)
        model.alert = nil
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }
}
