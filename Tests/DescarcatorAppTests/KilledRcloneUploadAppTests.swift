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
        fixture.settings.downloadLimitKB = 100
        model.applyEngineSettings()
        // Yerelden yerele (`alias`) kopyayı yalnızca yükleme sınırı her zaman yavaşlatmaz: iki yön de sınırlanır ve
        // sınır işten önce beklenerek verilir (2026-11-07).
        try await (await model.rclone.client)?.setBandwidth(download: 100 * 1024, upload: 100 * 1024)
        _ = await model.requestUpload([local])?.value
        func upload() -> TransferRecord? { model.records.values.first { $0.direction == .upload } }
        #expect(await waitUntil(model, timeout: 30) { upload().map { $0.status.isActive && $0.rclone?.jobID != nil } == true })
        let id = try #require(upload()?.id)
        model.engineExited(.rclone, diagnostic: "z410u")
        #expect(model.records[id]?.status == .paused && model.records[id]?.note == .interrupted)
        #expect(model.records[id]?.rclone?.killed == true)
        await model.stopEngine(.rclone)
        fixture.settings.uploadLimitKB = 0
        fixture.settings.downloadLimitKB = 0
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
        fixture.settings.downloadLimitKB = 100
        model.applyEngineSettings()
        // Yerelden yerele (`alias`) kopyayı yalnızca yükleme sınırı her zaman yavaşlatmaz: iki yön de sınırlanır ve
        // sınır işten önce beklenerek verilir (2026-11-07).
        try await (await model.rclone.client)?.setBandwidth(download: 100 * 1024, upload: 100 * 1024)
        _ = await model.requestUpload([item])?.value
        func upload() -> TransferRecord? { model.records.values.first { $0.direction == .upload } }
        #expect(await waitUntil(model, timeout: 30) { upload().map { $0.status.isActive && $0.rclone?.jobID != nil } == true })
        let id = try #require(upload()?.id)
        model.engineExited(.rclone, diagnostic: "z606")
        #expect(model.records[id]?.status == .paused && model.records[id]?.rclone?.killed == true)
        await model.stopEngine(.rclone)
        fixture.settings.uploadLimitKB = 0
        fixture.settings.downloadLimitKB = 0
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

    /// `klasör` içinde `ad.<8 küçük onaltılık>.partial` biçimindeki üst düzey dosya adları (sıralı). Öldürülen yükleme rclone
    /// öldürülmeden önce kendi yarım dosyasını yazmış olabilir (yük altında yazar); beklenen sayı bu listeden kurulur.
    private func z606Partials(of name: String, in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { entry in
            guard entry.hasPrefix(name + "."), entry.hasSuffix(".partial") else { return false }
            let middle = entry.dropFirst(name.count + 1).dropLast(".partial".count)
            return middle.count == 8 && middle.allSatisfy { $0.isHexDigit && !$0.isUppercase }
        }.sorted()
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

    /// Madde 410, klasör yüklemesi, testin `alias` bağlantısı ve klasörleriyle: gönderilenler listesi rclone'un sunucuya
    /// yazdığı yollardır. Bağlar izlenince bağın gösterdiği dosya ve klasörün dosyaları bağın yolunun altında, benzer adlar
    /// açıkken (`portableNames`; uygulama bugün yüklemelerde açmaz) rclone'un adıyla (`a:b.bin`) sayılır; düz benzer ad,
    /// bağ dosyası adı ve başka klasördeki aynı ad sayılmaz. Hiçbir şey kendiliğinden silinmez.
    @Test func z704KilledFolderUploadMatchesFilesSentThroughFollowedLinksAndUnderLookAlikeNames() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let server = fixture.root.appendingPathComponent("z704-sunucu", isDirectory: true)
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "z704-sunucu", type: "alias", parameters: ["remote": server.path])
        await model.refreshRemotes()
        model.sidebarSelection = .remote("z704-sunucu")
        model.selectRemote("z704-sunucu")
        #expect(await waitUntil(model, timeout: 15) {
            model.mainBrowser.browser?.remote.name == "z704-sunucu" && model.mainBrowser.browser?.isLoading == false
        })

        let local = fixture.root.appendingPathComponent("z704src", isDirectory: true)
        let outside = fixture.root.appendingPathComponent("z704dis", isDirectory: true)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside.appendingPathComponent("dir"), withIntermediateDirectories: true)
        try Data((0..<2_000_000).map { UInt8(truncatingIfNeeded: $0 &* 5 &+ 9) }).write(to: local.appendingPathComponent("big.bin"))
        try Data("t".utf8).write(to: outside.appendingPathComponent("target.bin"))
        try Data("i".utf8).write(to: outside.appendingPathComponent("dir/inner.bin"))
        try FileManager.default.createSymbolicLink(atPath: local.appendingPathComponent("lf.bin").path, withDestinationPath: "../z704dis/target.bin")
        try FileManager.default.createSymbolicLink(atPath: local.appendingPathComponent("ld").path, withDestinationPath: "../z704dis/dir")

        // Bağları izleyen yavaş yükleme sürerken rclone ölür.
        fixture.settings.uploadLimitKB = 100
        fixture.settings.downloadLimitKB = 100
        model.applyEngineSettings()
        // Yerelden yerele (`alias`) kopyayı yalnızca yükleme sınırı her zaman yavaşlatmaz: iki yön de sınırlanır ve
        // sınır işten önce beklenerek verilir (2026-11-07).
        try await (await model.rclone.client)?.setBandwidth(download: 100 * 1024, upload: 100 * 1024)
        _ = await model.requestUpload([local], symlinks: .follow)?.value
        func z704Upload() -> TransferRecord? { model.records.values.first { $0.direction == .upload } }
        #expect(await waitUntil(model, timeout: 30) { z704Upload().map { $0.status.isActive && $0.rclone?.jobID != nil } == true })
        let id = try #require(z704Upload()?.id)
        #expect(model.records[id]?.rclone?.symlinks == .follow)
        model.engineExited(.rclone, diagnostic: "z704")
        #expect(model.records[id]?.status == .paused && model.records[id]?.rclone?.killed == true)
        await model.stopEngine(.rclone)
        fixture.settings.uploadLimitKB = 0
        fixture.settings.downloadLimitKB = 0
        model.applyEngineSettings()
        await model.startEngine(.rclone)
        #expect(model.engineStates[.rclone]?.isRunning == true)

        // Benzer adlı dosya öldürülen çalışmadan sonra eklenir; sürdürme kaynağı benzer adlarla okur.
        try Data("ab".utf8).write(to: local.appendingPathComponent("a：b.bin"))
        model.records[id]?.rclone?.portableNames = true
        let uploaded = server.appendingPathComponent("z704src", isDirectory: true)
        let own = ["a:b.bin.0badf00d.partial", "ld/inner.bin.1a2b3c4d.partial", "lf.bin.2b3c4d5e.partial"].sorted()
        let others = ["a：b.bin.0badf00d.partial", "ld/other.bin.1a2b3c4d.partial", "inner.bin.1a2b3c4d.partial",
                      "ld.rclonelink.0badf00d.partial", "lf.bin.rclonelink.2b3c4d5e.partial"]
        for name in own + others {
            let url = uploaded.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("yarım".utf8).write(to: url)
        }
        await model.resumeTransfers([id])
        #expect(await waitUntil(model, timeout: 60) { model.records[id]?.status == .completed }, "\(model.records[id]?.errorMessage ?? "")")
        let toast = fixture.settings.t(.toastServerPartialsLeftInFolder, "z704src", 3)
        #expect(await waitUntil(model, timeout: 30) { model.shownToasts.contains(toast) }, "\(model.shownToasts)")
        #expect(model.records[id]?.rclone?.serverPartials == own, "\(model.records[id]?.rclone?.serverPartials ?? [])")
        // rclone listenin tuttuğu yolları yazdı: izlenen bağların dosyaları bağın yolunun altında, benzer ad rclone'un adıyla.
        for name in ["big.bin", "lf.bin", "ld/inner.bin", "a:b.bin"] {
            #expect(FileManager.default.fileExists(atPath: uploaded.appendingPathComponent(name).path), "\(name)")
        }
        #expect(!FileManager.default.fileExists(atPath: uploaded.appendingPathComponent("a：b.bin").path))
        for name in own + others { #expect(FileManager.default.fileExists(atPath: uploaded.appendingPathComponent(name).path), "nothing is deleted: \(name)") }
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
        // Yavaş yükleme öldürülmeden önce kendi yarım dosyasını yazmış olabilir: beklenen küme klasörde gerçekte duranlardan
        // kurulur (zamanlamaya bağlı değil); testin koyduğu ad her durumda içindedir, başkaları (büyük harfli ek, başka ad,
        // alt klasör) hiçbir durumda değildir.
        let expected = try z606Partials(of: "big.bin", in: folder)
        #expect(expected.contains(own) && Set(expected).isDisjoint(with: others))

        while model.alert != nil { model.alert = nil }
        model.requestRemoveFromList([id])
        let remove = try #require(model.alert)
        // Düğme uyarıyı kapatır (sıradaki uyarı ondan sonra gösterilir).
        model.alert = nil
        remove.action?()
        #expect(await waitUntil(model, timeout: 30) { model.records[id] == nil })
        let toast = fixture.settings.t(.toastServerPartialsLeft, "big.bin", expected.count)
        #expect(await waitUntil(model, timeout: 30) { model.shownToasts.contains(toast) }, "\(model.shownToasts)")
        #expect(await waitUntil(model, timeout: 10) { model.alert?.title == fixture.settings.t(.deleteRemoteTitle, expected.count) })
        let consent = try #require(model.alert)
        #expect(consent.isDestructive && expected.allSatisfy { consent.message.contains($0) })
        for name in [own] + others { #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path), "nothing is deleted: \(name)") }
        consent.action?()
        #expect(await waitUntil(model, timeout: 30) { expected.allSatisfy { !FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) } })
        for name in others { #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path), "\(name)") }
    }
}
