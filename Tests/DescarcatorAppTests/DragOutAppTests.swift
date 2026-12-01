// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 457, gerçek rclone ile (geçici klasördeki yerel `rclone serve ftp` sunucusu): Finder dışındaki bir uygulamaya bırakılan
/// dosyanın sözü ancak dosya sözün yerinde tamken tamamlanır; klasörler açık bir iletiyle reddedilir.
extension AppModelTests {
    /// Sözün tamamlama çağrıları.
    final class PromiseCalls: @unchecked Sendable {
        private let lock = NSLock()
        private var errors: [Error?] = []

        func record(_ error: Error?) { lock.withLock { errors.append(error) } }
        var all: [Error?] { lock.withLock { errors } }
    }

    @Test func aFileDroppedIntoAnotherAppIsHandedOverOnlyWhenCompleteAndFoldersAreRefused() async throws {
        let fixture = try await Fixture(appLog: AppLog(directory: nil))
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        settings.language = .en
        await model.launch()
        #expect(model.engineStates[.rclone]?.isRunning == true)
        // Yavaş bir FTP sunucusu (`rclone serve ftp --bwlimit`): ilerleme satırı söz tamamlanmadan görülür. Aynı Mac'teki bir
        // `alias` bağlantısından kopya hız sınırına uymaz ve anında biter (2,4 MB 400 KB/sn sınırla 0,65 sn'de, ilerleme 0).
        // Dosya rclone'un hız sınırlayıcısının birikiminden (4 MiB, `accounting` `maxBurstSize`) büyük olmalı (2026-12-01):
        // sınırlayıcı sunucu boştayken 400 KiB/sn ile 4 MiB'a kadar biriktirir ve o kadarını bekletmeden verir. 2,4 MB'lık
        // dosya, sunucu açıldıktan 6 sn sonra istenince (sunucunun dinlediğini soran `lsof` yavaşken) 0,01 sn'de iniyor ve
        // ilerleme hiç görülmüyordu (rclone v1.75.2 ile ölçüldü: 14 sn boşta kalan sunucudan 2,4 MB 0,01 sn, 6,6 MB 5,9 sn).
        // 6,6 MB'ın birikimi aşan 2,4 MB'ı her durumda en az 5,8 sn sürer.
        let (served, remoteName) = try await Self.hosting(fixture, serverOptions: ["--bwlimit", "400k"])
        let payload = Self.pseudoRandom(count: 6_600_000, seed: 457)
        try payload.write(to: served.appendingPathComponent("public_html/rapor.bin"))
        try FileManager.default.createDirectory(at: served.appendingPathComponent("public_html/klasor"), withIntermediateDirectories: true)
        #expect(await Self.browse(model, remoteName, path: "public_html") { model.mainBrowser.browser?.entries.count == 2 })
        let remote = try #require(model.mainBrowser.browser?.remote)
        let file = try #require(model.mainBrowser.browser?.entries.first { $0.name == "rapor.bin" })
        let folder = try #require(model.mainBrowser.browser?.entries.first { $0.name == "klasor" })
        // Alan uygulamanın (Mail) geçici klasörü; söz sürükleme kaynağının gerçek giriş noktasından yazılır, bırakılan yer
        // Finder değil.
        let mail = fixture.root.appendingPathComponent("MailTemp", isDirectory: true)
        try FileManager.default.createDirectory(at: mail, withIntermediateDirectories: true)
        let destination = mail.appendingPathComponent("rapor.bin")
        let dragOut = RemoteDragOut()
        dragOut.install(model: model)
        defer { dragOut.uninstall() }
        dragOut.finderProbe = { _ in false }
        let promise = RemoteFilePromise(entry: file, remote: remote, fileType: "public.data", delegate: dragOut)
        let calls = PromiseCalls()
        dragOut.filePromiseProvider(promise, writePromiseTo: destination) { calls.record($0) }
        #expect(await waitUntil(model, timeout: 20) {
            model.transfers.contains { $0.name == "rapor.bin" && $0.status == .downloading && $0.completedBytes > 0 }
        }, "ilerleme aktarım listesinde; \(calls.all)")
        #expect(calls.all.isEmpty && !FileManager.default.fileExists(atPath: destination.path), "söz dosya inmeden tamamlanmadı")
        // Geçici satır kaydedilmez.
        model.saveRecords(force: true)
        let saved = (try? String(contentsOf: model.supportDirectory.appendingPathComponent("transfers.json"), encoding: .utf8)) ?? ""
        #expect(!saved.contains("rapor.bin"))
        #expect(await waitUntil(model, timeout: 30) { calls.all.count == 1 })
        #expect(calls.all.first.map { $0 == nil } == true, "\(calls.all)")
        #expect(try Data(contentsOf: destination) == payload)
        #expect(DownloadQuarantine.value(of: destination) != nil)
        #expect(!model.transfers.contains { $0.name == "rapor.bin" } && model.records.isEmpty, "satır söz bitince kalkar")
        #expect(Self.contents(model.dragOutDirectory).isEmpty)

        // Klasör: hemen ve açık bir iletiyle reddedilir; hiçbir şey indirilmez.
        let refused = PromiseCalls()
        model.deliverPromised(folder, from: remote, to: mail.appendingPathComponent("klasor"), session: nil) { refused.record($0) }
        #expect(refused.all.count == 1 && (refused.all.first ?? nil) != nil)
        #expect(model.alert?.message == settings.t(.dragOutFolderRefused, "klasor"))
        #expect(!FileManager.default.fileExists(atPath: mail.appendingPathComponent("klasor").path) && model.records.isEmpty)
    }
}
