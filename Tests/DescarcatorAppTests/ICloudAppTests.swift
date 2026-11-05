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
        let fixture = try Fixture()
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

        model.requestUpload([folder])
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
}

extension CreateTorrentAppTests {
    /// transmission-create dışlayamaz: iCloud'da bekleyen dosyası olan kaynakta yalnızca "Önce iCloud'dan İndir" ya da
    /// Vazgeç sorulur; Vazgeç hiçbir dosya yazmaz.
    @Test func iCloudOnlyFilesAreAskedAboutBeforeCreating() async throws {
        let fixture = try Fixture()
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
