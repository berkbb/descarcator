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

    /// Testin FTP sunucusu ve bağlantısı (`z606` adlarıyla); tarayıcı "up" klasöründe açılır.
    private func z606Server(_ fixture: Fixture, _ name: String) async throws -> URL {
        let served = fixture.root.appendingPathComponent(name, isDirectory: true)
        let folder = served.appendingPathComponent("up", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let port = try await fixture.serveFTP(served, user: "z606", password: "z606-parola").port
        let draft = ConnectionDraft(name: name, profile: .ftp,
                                    values: [.host: "127.0.0.1", .port: String(port), .user: "z606", .password: "z606-parola"],
                                    startFolder: "/up/")
        try await fixture.model.saveConnection(draft, mode: .new)
        #expect(await waitUntil(fixture.model, timeout: 15) {
            fixture.model.mainBrowser.browser?.path == "up" && fixture.model.mainBrowser.browser?.isLoading == false
        })
        return folder
    }

    /// Yavaş yüklemesi sürerken rclone ölür; motor sınırsız yeniden başlar. - Returns: Yüklemenin kaydı.
    private func z606KilledUpload(_ fixture: Fixture, _ item: URL) async throws -> TransferID {
        let model = fixture.model
        fixture.settings.uploadLimitKB = 100
        model.applyEngineSettings()
        model.requestUpload([item])
        func upload() -> TransferRecord? { model.records.values.first { $0.direction == .upload } }
        #expect(await waitUntil(model, timeout: 30) { upload().map { $0.status.isActive && $0.rclone?.jobID != nil } == true })
        let id = try #require(upload()?.id)
        model.engineExited(.rclone, diagnostic: "z606")
        #expect(model.records[id]?.status == .paused && model.records[id]?.rclone?.killed == true)
        await model.stopEngine(.rclone)
        fixture.settings.uploadLimitKB = 0
        model.applyEngineSettings()
        await model.startEngine(.rclone)
        #expect(model.engineStates[.rclone]?.isRunning == true)
        return id
    }

    private func z606Plant(_ names: [String], in folder: URL) throws {
        for name in names {
            let url = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("yarım".utf8).write(to: url)
        }
    }

    /// Madde 410, klasör yüklemesi: rclone ölünce kayıt işaretlenir; bitince yüklenen klasör bir kez özyinelemeli listelenir
    /// ve yalnızca gönderilen bir dosyanın kendi klasöründeki yarım dosyaları sayılır. Kaldırma yalnızca onaydan sonra.
    @Test func z606KilledFolderUploadReportsOnlyPartialsOfSentFilesAndRemovesThemOnlyAfterConsent() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let folder = try await z606Server(fixture, "z606-ftp")
        let local = fixture.root.appendingPathComponent("z606src", isDirectory: true)
        try FileManager.default.createDirectory(at: local.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data((0..<2_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) }).write(to: local.appendingPathComponent("a.bin"))
        try Data("b".utf8).write(to: local.appendingPathComponent("sub/b.bin"))
        let id = try await z606KilledUpload(fixture, local)

        let uploaded = folder.appendingPathComponent("z606src", isDirectory: true)
        let own = ["a.bin.0badf00d.partial", "sub/b.bin.1a2b3c4d.partial"]
        let others = ["sub/a.bin.0badf00d.partial", "other.bin.0badf00d.partial", "a.bin.DEADBEEF.partial", "sub/b.bin.1a2b3c4.partial",
                      "sub/b.bin.1a2b3c4d.partial.txt"]
        try z606Plant(own + others, in: uploaded)
        try z606Plant(["a.bin.0badf00d.partial"], in: folder)
        await model.resumeTransfers([id])
        #expect(await waitUntil(model, timeout: 60) { model.records[id]?.status == .completed }, "\(model.records[id]?.errorMessage ?? "")")
        let toast = fixture.settings.t(.toastServerPartialsLeftInFolder, "z606src", 2)
        #expect(await waitUntil(model, timeout: 30) { model.shownToasts.contains(toast) }, "\(model.shownToasts)")
        #expect(model.records[id]?.rclone?.serverPartials == own && model.records[id]?.rclone?.killed == nil)
        let transfer = try #require(model.transfers.first { $0.id == id })
        #expect(transfer.serverPartials == 2 && model.canRemoveServerPartials(transfer))
        for name in own + others { #expect(FileManager.default.fileExists(atPath: uploaded.appendingPathComponent(name).path), "nothing is deleted: \(name)") }

        while model.alert != nil { model.alert = nil }
        model.requestRemoveServerPartials(id)
        let alert = try #require(model.alert)
        #expect(alert.isDestructive && alert.title == fixture.settings.t(.deleteRemoteTitle, 2) && own.allSatisfy { alert.message.contains($0) })
        alert.action?()
        #expect(await waitUntil(model, timeout: 30) { model.records[id]?.rclone?.serverPartials == nil }, "\(model.records[id]?.rclone?.serverPartials ?? [])")
        for name in own { #expect(!FileManager.default.fileExists(atPath: uploaded.appendingPathComponent(name).path), "\(name)") }
        for name in others + ["a.bin", "sub/b.bin"] { #expect(FileManager.default.fileExists(atPath: uploaded.appendingPathComponent(name).path), "\(name)") }
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("a.bin.0badf00d.partial").path))
    }

    /// Madde 410: rclone'un öldüğü yükleme bitmeden kaldırılınca aynı tek bakış yapılır: yalnızca kendi yarım dosyası
    /// bildirilir ve kaldırılması tarayıcının Sil onayıyla sunulur; onaysız hiçbir şey silinmez.
    @Test func z606RemovingAKilledUnfinishedUploadOffersTheSameCheckAndDeletesOnlyAfterConsent() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let folder = try await z606Server(fixture, "z606-ftp2")
        let local = fixture.root.appendingPathComponent("big.bin")
        try Data((0..<2_000_000).map { UInt8(truncatingIfNeeded: $0 &* 11 &+ 1) }).write(to: local)
        let id = try await z606KilledUpload(fixture, local)
        let own = "big.bin.0badf00d.partial"
        let others = ["big.bin.DEADBEEF.partial", "other.bin.0badf00d.partial", "alt/big.bin.0badf00d.partial"]
        try z606Plant([own] + others, in: folder)

        while model.alert != nil { model.alert = nil }
        model.requestRemoveFromList([id])
        let remove = try #require(model.alert)
        // Düğme uyarıyı kapatır (sıradaki uyarı ondan sonra gösterilir).
        model.alert = nil
        remove.action?()
        #expect(await waitUntil(model, timeout: 30) { model.records[id] == nil })
        let toast = fixture.settings.t(.toastServerPartialsLeft, "big.bin", 1)
        #expect(await waitUntil(model, timeout: 30) { model.shownToasts.contains(toast) }, "\(model.shownToasts)")
        #expect(await waitUntil(model, timeout: 10) { model.alert?.title == fixture.settings.t(.deleteRemoteTitle, 1) })
        let consent = try #require(model.alert)
        #expect(consent.isDestructive && consent.message.contains(own))
        for name in [own] + others { #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path), "nothing is deleted: \(name)") }
        consent.action?()
        #expect(await waitUntil(model, timeout: 30) { !FileManager.default.fileExists(atPath: folder.appendingPathComponent(own).path) })
        for name in others { #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path), "\(name)") }
    }
}
