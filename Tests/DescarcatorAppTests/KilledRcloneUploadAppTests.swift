// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 410, gerçek rclone, testin başlattığı yerel FTP sunucusu (`rclone serve ftp`, yalnızca 127.0.0.1; FTP yarım dosyayı
/// `<ad>.<8 onaltılık>.partial` adıyla yazar) ve testin kendi klasörüyle: düz bir yükleme sürerken rclone ölür. Kayıt
/// işaretlenir; yükleme sürdürülüp bitince hedef klasör bir kez listelenir, yalnızca yüklemenin kendi adının yarım dosyası
/// balonla ve satırın notuyla sayılır, hiçbir şey kendiliğinden silinmez. Kaldırma, tarayıcının Sil onayından sonra yalnızca
/// o dosyayı siler.
extension AppModelTests {
    @Test func z410uKilledUploadReportsOnlyItsOwnServerPartialsAndRemovesThemOnlyAfterConsent() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let served = fixture.root.appendingPathComponent("z410u-ftp", isDirectory: true)
        let folder = served.appendingPathComponent("up", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let port = try await fixture.serveFTP(served, user: "z410u", password: "z410u-parola").port
        let draft = ConnectionDraft(name: "z410u-ftp", profile: .ftp,
                                    values: [.host: "127.0.0.1", .port: String(port), .user: "z410u", .password: "z410u-parola"],
                                    startFolder: "/up/")
        try await model.saveConnection(draft, mode: .new)
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.path == "up" && model.mainBrowser.browser?.isLoading == false })

        // Yavaş bir yükleme sürerken rclone ölür.
        let local = fixture.root.appendingPathComponent("big.bin")
        try Data((0..<2_000_000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) }).write(to: local)
        fixture.settings.uploadLimitKB = 100
        model.applyEngineSettings()
        model.requestUpload([local])
        func upload() -> TransferRecord? { model.records.values.first { $0.direction == .upload } }
        #expect(await waitUntil(model, timeout: 30) { upload().map { $0.status.isActive && $0.rclone?.jobID != nil } == true })
        let id = try #require(upload()?.id)
        model.engineExited(.rclone, diagnostic: "z410u")
        #expect(model.records[id]?.status == .paused && model.records[id]?.note == .interrupted)
        #expect(model.records[id]?.rclone?.killed == true)
        await model.stopEngine(.rclone)
        fixture.settings.uploadLimitKB = 0
        model.applyEngineSettings()
        await model.startEngine(.rclone)
        #expect(model.engineStates[.rclone]?.isRunning == true)

        // Öldürülen çalışmanın kaynağı sonra değişmiş gibi (ölçüldü: rclone eki kaynağın parmak izinden türetir) farklı ekli
        // yarım dosya; yanında yüklemenin yazamayacağı adlar ve alt klasördeki aynı ad. Testin diski büyük küçük harf ayırmaz:
        // büyük harfli ek başka harflerdir (aynı harflerle aynı dosya olurdu).
        let own = "big.bin.0badf00d.partial"
        let others = ["big.bin.DEADBEEF.partial", "big.bin.0badf00.partial", "other.bin.0badf00d.partial", "big.bin.0badf00d.partial.txt",
                      "alt/big.bin.0badf00d.partial"]
        for name in [own] + others {
            let url = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("yarım".utf8).write(to: url)
        }
        await model.resumeTransfers([id])
        #expect(await waitUntil(model, timeout: 60) { model.records[id]?.status == .completed }, "\(model.records[id]?.errorMessage ?? "")")
        let toast = fixture.settings.t(.toastServerPartialsLeft, "big.bin", 1)
        #expect(await waitUntil(model, timeout: 30) { model.shownToasts.contains(toast) }, "\(model.shownToasts)")
        #expect(model.records[id]?.rclone?.serverPartials == [own] && model.records[id]?.rclone?.killed == nil)
        let transfer = try #require(model.transfers.first { $0.id == id })
        #expect(transfer.serverPartials == 1 && model.canRemoveServerPartials(transfer))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("big.bin").path))
        for name in [own] + others { #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path), "nothing is deleted: \(name)") }

        // Kaldırma tarayıcının Sil onayıyla: kalıcı olduğunu söyler; onaydan sonra yalnızca yüklemenin yarım dosyası gider.
        while model.alert != nil { model.alert = nil }
        model.requestRemoveServerPartials(id)
        let alert = try #require(model.alert)
        #expect(alert.isDestructive && alert.title == fixture.settings.t(.deleteRemoteTitle, 1) && alert.message.contains(own))
        alert.action?()
        #expect(await waitUntil(model, timeout: 30) { model.records[id]?.rclone?.serverPartials == nil }, "\(model.records[id]?.rclone?.serverPartials ?? [])")
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(own).path))
        for name in others + ["big.bin"] { #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path), "\(name)") }
        #expect(model.transfers.first { $0.id == id }?.serverPartials == 0)
    }
}
