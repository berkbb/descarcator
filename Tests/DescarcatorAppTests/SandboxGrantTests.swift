// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 520: kum havuzunun yazma izinleri yalnızca uygulamanın ya da kullanıcının verdiği klasörlerden doğar. Motorun
/// bildirdiği klasör (aria2 `dir`, Transmission `downloadDir`) tek başına izin olmaz; korunan bir yerdeki klasör önce
/// kullanıcıya sorulur, iCloud Drive seçilebilir kalır, önceki sürümün kayıtları izinlerini korur (motorsuz).
@Suite @MainActor struct SandboxGrantTests {
    struct Setup {
        let model: AppModel
        let settings: AppSettings
        let store: TestDefaults
        let root: URL
        var home: URL { root.appendingPathComponent("home", isDirectory: true) }
        func cleanUp() {
            store.remove()
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// Sahte ev klasörüyle bir model (aynı ayarlar ve destek klasörüyle yeniden açılış için de).
    private static func model(_ settings: AppSettings, root: URL) -> AppModel {
        let model = AppModel(settings: settings, supportDirectory: root.appendingPathComponent("support", isDirectory: true),
                             keychain: RcloneKeychain(keychain: root.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        model.sandboxHome = root.appendingPathComponent("home", isDirectory: true)
        return model
    }

    private func makeSetup() throws -> Setup {
        let store = try TestDefaults("DescarcatorGrants")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("home/Library/LaunchAgents", isDirectory: true),
                                                withIntermediateDirectories: true)
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
        settings.downloadDirectory = root.appendingPathComponent("Downloads", isDirectory: true)
        return Setup(model: Self.model(settings, root: root), settings: settings, store: store, root: root)
    }

    private func real(_ url: URL) -> String { EngineSandbox.resolved(url).path }

    private func granted(_ model: AppModel, _ kind: EngineKind) -> Set<String> {
        Set(model.requiredWritableFolders(for: kind).map { real($0) })
    }

    /// Motorun bildirdiği klasör kayda ve izne geçmez (uygulamanın bilmediği, benimsenen aktarımda da); uygulamanın verdiği
    /// klasör izin olur, gösterilen klasör motorunkidir.
    @Test func anEngineReportedFolderIsNeverAGrantButTheAppSetOneIs() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let chosen = setup.root.appendingPathComponent("Seçilen", isDirectory: true)
        let reported = setup.home.appendingPathComponent("Belgeler", isDirectory: true)
        let known = TransferID(engine: .aria2, native: "a1")
        let adopted = TransferID(engine: .aria2, native: "a2")
        let late = TransferID(engine: .aria2, native: "a3")
        func live(_ id: TransferID) -> Transfer {
            Transfer(id: id, name: "a.bin", status: .paused, directory: reported, localPath: reported.appendingPathComponent("a.bin"))
        }
        model.insertRecord(TransferRecord(id: known, name: "a.bin", status: .paused, directory: chosen.path))
        #expect(granted(model, .aria2).contains(real(chosen)), "uygulamanın verdiği klasör izin olur")

        model.merge(live: [known: live(known), adopted: live(adopted)], liveEngines: [.aria2])
        #expect(model.records[known]?.directory == chosen.path && model.records[adopted]?.directory == nil)
        let folders = granted(model, .aria2)
        #expect(folders.contains(real(chosen)) && !folders.contains(real(reported)), "\(folders)")
        #expect(model.transfers.first { $0.id == known }?.directory?.path == reported.path, "gösterilen klasör motorunkidir")

        // Yenileme aktarımı eklemenin kaydından önce gördüyse kayıt klasörsüz doğar; eklemenin klasörü sonra yazılır.
        let later = setup.root.appendingPathComponent("Sonra", isDirectory: true)
        model.merge(live: [known: live(known), adopted: live(adopted), late: live(late)], liveEngines: [.aria2])
        #expect(model.records[late]?.directory == nil)
        model.insertRecord(TransferRecord(id: late, name: "a.bin", status: .queued, directory: later.path))
        #expect(model.records[late]?.directory == later.path)
        #expect(granted(model, .aria2).contains(real(later)) && !granted(model, .aria2).contains(real(reported)))
        #expect(model.alert == nil, "korunan bir yer yok, hiçbir şey sorulmaz")
    }

    /// Korunan bir yerdeki klasör kullanıcı izin verene kadar verilmez; soru bir kez sorulur, varsayılan yanıt izin
    /// vermemektir. İzin saklanır, yeniden açılışta sorulmaz.
    @Test func aProtectedFolderIsGrantedOnlyAfterTheUserAllowsIt() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let settings = setup.settings
        let agents = setup.home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        let id = TransferID(engine: .transmission, native: "t1")
        model.insertRecord(TransferRecord(id: id, name: "t", status: .paused, directory: agents.path))
        #expect(!granted(model, .transmission).contains(real(agents)))
        let question = try #require(model.alert)
        #expect(question.title == settings.t(.sandboxProtectedFolderTitle))
        #expect(question.message == settings.t(.sandboxProtectedFolderMessage, OpenSafety.visibleName(real(agents))))
        #expect(question.isDestructive && question.cancelTitle == settings.t(.sandboxProtectedFolderDeny))
        #expect(question.actionTitle == settings.t(.sandboxProtectedFolderAllow))
        _ = model.requiredWritableFolders(for: .transmission)
        #expect(model.alertQueue.count == 1, "yanıt beklenirken yeniden sorulmaz")

        // Vazgeçilen (kapatılan) soru: klasör verilmez ve arka plandaki geçişlerde bu oturumda yeniden sorulmaz.
        model.alert = nil
        #expect(!granted(model, .transmission).contains(real(agents)))
        #expect(model.alertQueue.isEmpty)

        let allow = try #require(question.action)
        allow()
        #expect(granted(model, .transmission).contains(real(agents)), "izin verildi")
        let reopened = Self.model(settings, root: setup.root)
        reopened.insertRecord(TransferRecord(id: id, name: "t", status: .paused, directory: agents.path))
        #expect(granted(reopened, .transmission).contains(real(agents)) && reopened.alert == nil, "izin saklandı")
    }

    /// rclone yapılandırmasının yerel hedefleri (alias, crypt, union…) motorun bildirdiği klasörlerdir: korunan bir yerde olsun
    /// olmasın her biri bir kez sorulur, yanıta kadar rclone'a da Finder birimlerine de verilmez. Hiçbir soru kaybolmaz;
    /// izin saklanır.
    @Test func everyLocalTargetOfTheRcloneConfigurationIsAskedOnce() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let settings = setup.settings
        let target = setup.root.appendingPathComponent("Sunucu", isDirectory: true)
        let second = setup.root.appendingPathComponent("Yedek", isDirectory: true)
        let ssh = setup.home.appendingPathComponent(".ssh", isDirectory: true)
        model.rcloneConfigPaths = RcloneConfigPaths(targets: ["a": [target.path, ssh.path], "b": [second.path, target.path]])
        // Hedefe yükleme: kaydın klasörü yoktur, yazacağı yer yapılandırmanın hedefidir.
        let upload = TransferRecord(id: TransferID(engine: .rclone, native: "u1"), name: "a.bin", status: .paused, direction: .upload,
                                    rclone: RcloneSpec.upload(setup.root.appendingPathComponent("a.bin"), isDirectory: false,
                                                              to: RemoteConnection(name: "a", type: "alias"), folder: ""))
        model.insertRecord(upload)
        #expect(Set(model.sandboxFolders(for: upload).map { real($0) }) == [real(target), real(ssh)], "aktarım bu klasörleri bekler")

        let before = granted(model, .rclone)
        #expect(before.isDisjoint(with: [real(target), real(second), real(ssh)]), "\(before)")
        #expect(before.contains(real(settings.downloadDirectory)))
        let mountBefore = try #require(model.mountSandboxSetup())
        #expect(mountBefore.writableFolders.isEmpty, "Finder birimleri de almaz")
        // Üç soru da sırada; korunan yerdeki hedef korunan yer sorusuyla, öbürleri rclone'un hedefi sorusuyla.
        let reportedTitle = settings.t(.sandboxReportedFolderTitle)
        #expect(model.alertQueue.map(\.title) == [reportedTitle, settings.t(.sandboxProtectedFolderTitle), reportedTitle])
        #expect(model.alertQueue.map(\.message) == [settings.t(.sandboxReportedFolderMessage, OpenSafety.visibleName(real(target))),
                                                    settings.t(.sandboxProtectedFolderMessage, OpenSafety.visibleName(real(ssh))),
                                                    settings.t(.sandboxReportedFolderMessage, OpenSafety.visibleName(real(second)))])
        #expect(model.alertQueue.allSatisfy { $0.isDestructive && $0.cancelTitle == settings.t(.sandboxProtectedFolderDeny) })
        _ = granted(model, .rclone)
        #expect(model.alertQueue.count == 3, "yanıt beklenirken yeniden sorulmaz")

        // İlki izin verilir, ikincisi reddedilir, üçüncüsü sırada kalır.
        let allow = try #require(model.alertQueue.first?.action)
        allow()
        model.alert = nil
        model.alert = nil
        #expect(model.alertQueue.count == 1 && model.alert?.message.contains(OpenSafety.visibleName(real(second))) == true)
        let after = granted(model, .rclone)
        #expect(after.contains(real(target)) && !after.contains(real(second)) && !after.contains(real(ssh)))
        let mountAfter = try #require(model.mountSandboxSetup())
        #expect(mountAfter.writableFolders.map { real($0) } == [real(target)])
        #expect(model.alertQueue.count == 1, "reddedilen bu oturumda yeniden sorulmaz")

        let reopened = Self.model(settings, root: setup.root)
        reopened.rcloneConfigPaths = RcloneConfigPaths(targets: ["a": [target.path]])
        #expect(granted(reopened, .rclone).contains(real(target)) && reopened.alert == nil, "izin saklandı")
    }

    /// Uygulamanın destek klasöründeki yerler (profiller ve izin dosyası, kayıtlar, öbür motorların durumu) hiçbir yoldan
    /// verilmez ve sorulmaz: aktarımın klasörü, yapılandırmanın hedefi ya da saklanmış bir izin olarak da. Uygulamanın
    /// rclone'a kendi verdiği klasörler sorulmadan verilir.
    @Test func placesInsideTheSupportFolderAreNeverGrantedOrAskedAbout() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let support = setup.root.appendingPathComponent("support", isDirectory: true)
        let profiles = model.sandboxDirectory
        let state = support.appendingPathComponent("transmission", isDirectory: true)
        model.insertRecord(TransferRecord(id: TransferID(engine: .aria2, native: "a1"), name: "a", status: .paused, directory: profiles.path))
        model.rcloneConfigPaths = RcloneConfigPaths(targets: ["a": [support.path, profiles.path, state.path]])
        #expect(model.folderGrant(support) == .never && model.folderGrant(profiles, reported: true) == .never)
        #expect(!granted(model, .aria2).contains(real(profiles)))
        let rclone = granted(model, .rclone)
        #expect(rclone.isDisjoint(with: [real(support), real(profiles), real(state)]), "\(rclone)")
        let mount = try #require(model.mountSandboxSetup())
        #expect(mount.writableFolders.isEmpty)
        #expect(model.alert == nil, "sorulmaz")
        model.askToGrant(profiles)
        model.askToGrant(state, reported: true)
        #expect(model.alert == nil)

        let own = [model.editingDirectory, model.quickLookDirectory, model.dragOutDirectory, model.syncBackupsDirectory]
        #expect(own.allSatisfy { model.folderGrant($0) == .granted } && rclone.isSuperset(of: own.map { real($0) }))

        // Saklanmış bir izin (dosyası değiştirilmiş olsa da) destek klasörünü açmaz.
        model.loadedApprovedFolders = [real(support)]
        #expect(model.folderGrant(profiles) == .never && model.folderGrant(state, reported: true) == .never)
        #expect(!granted(model, .rclone).contains(real(profiles)))
    }

    // MARK: rclone'un okuma izinleri (madde 520 (d))

    private func write(_ url: URL, _ text: String = "x") throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func readable(_ model: AppModel) -> Set<String> { Set(model.rcloneReadableItems.map { real($0) }) }

    /// rclone yapılandırmasının adını verdiği, kişisel veri tutan bir yerdeki öğe (anahtar dosyası, kimlik bilgisi klasörü)
    /// kullanıcı izin verene kadar rclone'a da Finder birimlerine de okutulmaz. Her öğe bir kez sorulur; İzin Ver de İzin
    /// Verme de saklanır ve yeniden açılışta sorulmaz. Kişisel veri tutmayan yerdeki öğe için soru gerekmez; uygulamanın
    /// sakladığı yerler (profiller ve izin dosyaları, yapılandırma yedekleri) hiç verilmez ve sorulmaz.
    @Test func anItemNamedOnlyByTheRcloneConfigurationIsReadOnlyAfterTheUserAllowsIt() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let settings = setup.settings
        let key = try write(setup.home.appendingPathComponent(".ssh/id_ed25519"))
        let aws = setup.home.appendingPathComponent(".aws", isDirectory: true)
        try FileManager.default.createDirectory(at: aws, withIntermediateDirectories: true)
        let plain = try write(setup.root.appendingPathComponent("anahtarlar/sa.json"))
        let answers = model.sandboxDirectory.appendingPathComponent("approved-folders.json")
        let backup = setup.root.appendingPathComponent("support/rclone/config-backups/rclone.conf")
        let paths = RcloneConfigPaths(readable: [key.path, aws.path, plain.path, answers.path, backup.path])
        model.rcloneConfigPaths = paths

        #expect(readable(model) == [real(plain)], "yalnızca kişisel veri tutmayan yerdeki öğe")
        #expect(model.readGrant(answers) == .never && model.readGrant(backup) == .never && model.readGrant(plain) == .granted)
        #expect(model.alertQueue.map(\.title) == [settings.t(.sandboxReadItemTitle), settings.t(.sandboxReadItemTitle)])
        #expect(model.alertQueue.map(\.message) == [settings.t(.sandboxReadItemMessage, OpenSafety.visibleName(real(key))),
                                                    settings.t(.sandboxReadItemMessage, OpenSafety.visibleName(real(aws)))])
        #expect(model.alertQueue.allSatisfy { $0.isDestructive && $0.cancelTitle == settings.t(.sandboxProtectedFolderDeny)
            && $0.actionTitle == settings.t(.sandboxProtectedFolderAllow) })
        let mount = try #require(model.mountSandboxSetup())
        #expect(mount.readableItems.map { real($0) } == [real(plain)], "Finder birimleri de almaz")
        _ = readable(model)
        #expect(model.alertQueue.count == 2, "yanıt beklenirken yeniden sorulmaz")

        // Anahtar dosyasına izin verilir, kimlik bilgisi klasörü reddedilir.
        let allow = try #require(model.alertQueue.first?.action)
        allow()
        model.alert = nil
        let deny = try #require(model.alert?.cancelAction)
        deny()
        model.alert = nil
        #expect(readable(model) == [real(plain), real(key)])
        #expect(model.alertQueue.isEmpty, "reddedilen yeniden sorulmaz")
        #expect(model.readGrant(aws) == .needsAnswer, "reddedilen kapalı kalır")

        // İki yanıt da saklandı: yeniden açılışta hiçbir şey sorulmaz.
        let reopened = Self.model(settings, root: setup.root)
        reopened.rcloneConfigPaths = paths
        #expect(readable(reopened) == [real(plain), real(key)] && reopened.alert == nil)
        #expect(reopened.readAnswers().allowed == [real(key)] && reopened.readAnswers().declined == [real(aws)])
        // Eksik alanlı (ya da olmayan) yanıt dosyası okunur: bilinmeyen öğe bir kez sorulur.
        try Data(#"{"allowed": ["\#(real(key))"]}"#.utf8).write(to: reopened.readAnswersFile)
        let partial = Self.model(settings, root: setup.root)
        partial.rcloneConfigPaths = paths
        #expect(readable(partial) == [real(plain), real(key)] && partial.alertQueue.count == 1)
        // Saklanmış bir izin (dosyası değiştirilmiş olsa da) uygulamanın sakladığı yeri açmaz.
        partial.loadedReadAnswers?.allowed.append(real(answers))
        #expect(partial.readGrant(answers) == .never && !readable(partial).contains(real(answers)))
    }

    /// Bağlantısı izin verilmemiş bir anahtar dosyasını okumak zorunda olan aktarım bekler ve nedenini söyler
    /// (`waitingForFileAccess`; klasör izni bekleyenle aynı yoldan). Reddedilen soru arka planda yeniden sorulmaz;
    /// kullanıcının aktarımı kendisi sürdürmesi yeniden sordurur. İzinden sonra aktarım, rclone'un kum havuzu öğeyi
    /// kapsayana (yeniden başlatılana) kadar bekler.
    @Test func aTransferWaitsVisiblyUntilItsConnectionsKeyFileMayBeRead() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let settings = setup.settings
        let key = try write(setup.home.appendingPathComponent(".ssh/id_ed25519"))
        // "kasa", "sunucu"nun üzerine kurulu bir crypt bağlantısıdır: onun anahtarını okur.
        model.rcloneConfigPaths = RcloneConfigPaths(readable: [key.path], readableBy: ["sunucu": [key.path], "kasa": [key.path]])
        func sandbox() throws -> EngineSandbox {
            EngineSandbox.make(executable: URL(fileURLWithPath: "/usr/bin/true"), writableFolders: [], setup: try #require(model.sandboxSetup(for: .rclone)))
        }
        model.activeSandboxes[.rclone] = try sandbox()
        let id = TransferID(engine: .rclone, native: "u1")
        let other = TransferID(engine: .rclone, native: "u2")
        func upload(_ id: TransferID, to name: String) -> TransferRecord {
            TransferRecord(id: id, name: "a.bin", status: .queued, direction: .upload, note: .waitingForFolderAccess,
                           rclone: RcloneSpec.upload(setup.root.appendingPathComponent("a.bin"), isDirectory: false,
                                                     to: RemoteConnection(name: name, type: "crypt"), folder: ""))
        }
        model.insertRecord(upload(id, to: "kasa"))
        model.insertRecord(upload(other, to: "baska"))
        let record = try #require(model.records[id])
        let unrelated = try #require(model.records[other])
        #expect(model.waitsForFolderAccess(record) && !model.waitsForFolderAccess(unrelated))
        model.rebuildTransfers()
        #expect(model.transfers.first { $0.id == id }?.noteKey == .waitingForFileAccess)
        #expect(settings.note(.waitingForFileAccess) == settings.t(.noteWaitingForFileAccess))

        // İzin Verme: aktarım beklemeyi sürdürür, arka planda yeniden sorulmaz.
        let deny = try #require(model.alert?.cancelAction)
        deny()
        model.alert = nil
        _ = model.rcloneReadableItems
        #expect(model.alertQueue.isEmpty && model.waitsForFolderAccess(record))
        // Kullanıcının kendi Sürdür'ü yeniden sordurur.
        model.askAgainAboutFolders(of: record)
        #expect(model.alertQueue.count == 1 && model.alert?.title == settings.t(.sandboxReadItemTitle))
        let allow = try #require(model.alert?.action)
        allow()
        model.alert = nil
        #expect(model.readGrant(key) == .granted)
        #expect(model.waitsForFolderAccess(record), "çalışan kum havuzu öğeyi henüz kapsamıyor")
        let stale = try #require(model.activeSandboxes[.rclone])
        #expect(model.missingGrants(.rclone, in: stale).contains("r:" + key.path))
        let restarted = try sandbox()
        model.activeSandboxes[.rclone] = restarted
        #expect(!model.waitsForFolderAccess(record), "yeniden başlatılan rclone anahtarı okur")
        #expect(!model.missingGrants(.rclone, in: restarted).contains { $0.hasPrefix("r:") })
    }

    /// Kullanıcının Bağlantı sayfasında kendisi verdiği (yazdığı ya da seçtiği) anahtar dosyası sorulmadan okunur.
    /// Düzenlemede dokunulmamış değer yapılandırmadan gelir, kullanıcının seçimi sayılmaz: bir kez sorulur.
    @Test func aKeyFileTheUserChoseInTheConnectionSheetIsNotAskedAbout() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let key = try write(setup.home.appendingPathComponent(".ssh/id_ed25519"))
        let second = try write(setup.home.appendingPathComponent(".ssh/id_rsa"))
        model.approveReadItems(chosenIn: ConnectionDraft(name: "sunucu", profile: .sftp, values: [.host: "example.com", .keyFile: "~/.ssh/id_ed25519"]))
        model.rcloneConfigPaths = RcloneConfigPaths(readable: [key.path])
        #expect(readable(model) == [real(key)] && model.alert == nil)

        let edited = ConnectionDraft(name: "ikinci", profile: .sftp, values: [.host: "example.com", .keyFile: second.path])
        model.approveReadItems(chosenIn: edited, original: ["type": "sftp", "host": "example.com", "key_file": second.path])
        model.rcloneConfigPaths = RcloneConfigPaths(readable: [key.path, second.path])
        #expect(readable(model) == [real(key)] && model.alertQueue.count == 1, "dokunulmamış değer sorulur")
        model.approveReadItems(chosenIn: edited, original: ["type": "sftp", "host": "example.com", "key_file": key.path])
        #expect(readable(model) == [real(key), real(second)], "kullanıcının değiştirdiği değer izin sayılır")
    }

    /// Madde 520 (f): klasörü uygulamanın destek klasöründe olan aktarım hiç izin almayacaktır; satırı sessizce
    /// "klasör izni bekleniyor" demez, nedenini söyler. Sıradan bir klasörü bekleyen aktarımın notu değişmez.
    @Test func aTransferWhoseFolderIsInsideTheSupportFolderSaysWhyItWaits() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let inside = TransferID(engine: .aria2, native: "a1")
        let ordinary = TransferID(engine: .aria2, native: "a2")
        model.insertRecord(TransferRecord(id: inside, name: "a", status: .paused, directory: model.sandboxDirectory.path,
                                          note: .waitingForFolderAccess))
        model.insertRecord(TransferRecord(id: ordinary, name: "b", status: .paused,
                                          directory: setup.root.appendingPathComponent("Filme", isDirectory: true).path,
                                          note: .waitingForFolderAccess))
        model.rebuildTransfers()
        #expect(model.transfers.first { $0.id == inside }?.noteKey == .folderInAppData)
        #expect(model.transfers.first { $0.id == ordinary }?.noteKey == .waitingForFolderAccess)
        #expect(model.records[inside]?.note == .waitingForFolderAccess, "kayıttaki not değişmez")
        #expect(setup.settings.note(.folderInAppData) == setup.settings.t(.noteFolderInAppData))
        #expect(model.alert == nil, "hiç verilmeyecek klasör sorulmaz")
    }

    /// Sorulmadan verilmiş bir klasörün yerine sonradan korunan bir yere giden sembolik bağ konursa (motor, yazabildiği üst
    /// klasörde bunu yapabilir) eski yanıt geçmez: gerçek yol her seferinde çözülür, klasör verilmez ve sorulur.
    @Test func aFolderSwappedForALinkIntoAProtectedPlaceIsNotGrantedFromMemory() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let parent = setup.root.appendingPathComponent("Üst", isDirectory: true)
        let folder = parent.appendingPathComponent("Filme", isDirectory: true)
        let agents = setup.home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        model.insertRecord(TransferRecord(id: TransferID(engine: .aria2, native: "a1"), name: "a", status: .paused, directory: folder.path))
        #expect(granted(model, .aria2).contains(real(folder)) && model.alert == nil)

        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: agents)
        #expect(real(folder) == real(agents))
        #expect(!granted(model, .aria2).contains(real(agents)), "korunan yere giden bağ verilmez")
        #expect(model.alert?.message == setup.settings.t(.sandboxProtectedFolderMessage, OpenSafety.visibleName(real(agents))))
    }

    /// Varsayılan indirme klasörü de yanıta uyar: korunan bir yerdeyse ve kullanıcı izin vermediyse aria2 ve Transmission onu
    /// almaz (servis onu oluşturur ve yazılabilir kılardı); motor kendi durum klasöründeki boş bir klasörle başlar. İzin
    /// gelince ya da kum havuzu kapalıyken asıl klasör verilir.
    @Test func theDefaultDownloadFolderIsNotHandedToAnEngineBeforeTheUserAllowsIt() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let ordinary = setup.settings.downloadDirectory
        #expect(model.engineDefaultFolder(for: .aria2).path == ordinary.path && model.engineDefaultFolder(for: .transmission).path == ordinary.path)

        let protected = setup.home.appendingPathComponent("Library/LaunchAgents/İndirilenler", isDirectory: true)
        setup.settings.downloadDirectory = protected
        let states: [EngineKind: URL] = [.aria2: model.aria2.stateDirectory, .transmission: model.transmission.configDirectory]
        for (kind, state) in states {
            let used = model.engineDefaultFolder(for: kind)
            #expect(used.path == state.appendingPathComponent("no-default-folder", isDirectory: true).path, "\(kind): \(used.path)")
            #expect(!granted(model, kind).contains(real(protected)))
        }
        #expect(!FileManager.default.fileExists(atPath: protected.path), "korunan yerde hiçbir şey oluşturulmaz")
        #expect(model.alertQueue.count == 1, "klasör bir kez sorulur")

        setup.settings.setSandboxed(false, for: .aria2)
        #expect(model.engineDefaultFolder(for: .aria2).path == protected.path, "kum havuzu kapalıyken klasör motorundur")
        #expect(model.engineDefaultFolder(for: .transmission).path != protected.path)
        let allow = try #require(model.alert?.action)
        allow()
        #expect(model.engineDefaultFolder(for: .transmission).path == protected.path, "izin verildi")
    }

    /// Reddedilen (ya da kapatılan) soru arka plandaki geçişlerde yeniden sorulmaz; kullanıcının aktarımı kendisi sürdürmesi
    /// (`resumeTransfers(byUser: true)` → `askAgainAboutFolders`) yeniden sordurur. Yanıtı beklenen soru ikinci kez eklenmez.
    @Test func resumingByHandAsksAgainAboutADeclinedFolder() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let agents = setup.home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        let record = TransferRecord(id: TransferID(engine: .transmission, native: "t1"), name: "t", status: .paused, directory: agents.path)
        model.insertRecord(record)
        _ = granted(model, .transmission)
        #expect(model.alertQueue.count == 1)
        model.alert = nil
        _ = granted(model, .transmission)
        #expect(model.alertQueue.isEmpty, "arka planda yeniden sorulmaz")

        model.askAgainAboutFolders(of: record)
        #expect(!granted(model, .transmission).contains(real(agents)))
        #expect(model.alertQueue.count == 1, "kullanıcı sürdürünce yeniden sorulur")
        model.askAgainAboutFolders(of: record)
        _ = granted(model, .transmission)
        #expect(model.alertQueue.count == 1, "yanıtı beklenen soru ikinci kez eklenmez")
        let allow = try #require(model.alert?.action)
        allow()
        #expect(granted(model, .transmission).contains(real(agents)))
    }

    /// iCloud Drive (`~/Library/Mobile Documents`) indirme klasörü olarak seçilebilir kalır: sorulmadan verilir.
    @Test func iCloudDriveStaysChoosableWithoutAQuestion() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let iCloud = setup.home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/İndirilenler", isDirectory: true)
        setup.settings.downloadDirectory = iCloud
        for kind in EngineKind.allCases { #expect(granted(model, kind).contains(real(iCloud)), "\(kind)") }
        #expect(model.alert == nil)
    }

    /// Önceki sürümün kaydı (yalnızca motorun son bildirdiği klasör, yeni alan yok) izinlerini korur: korunan yerde olmayan
    /// klasörü sorulmadan verilir, korunan yerdeki bir kez sorulur ve yanıta kadar verilmez.
    @Test func recordsFromAnEarlierVersionKeepTheirAccess() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let films = setup.root.appendingPathComponent("Filme", isDirectory: true)
        let agents = setup.home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        let support = setup.root.appendingPathComponent("support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try Data("""
        {"version": 1, "records": [
          {"id": {"engine": "aria2", "native": "eski1"}, "name": "film.mkv", "status": "paused", "directory": "\(films.path)"},
          {"id": {"engine": "transmission", "native": "eski2"}, "name": "t", "status": "seeding", "directory": "\(agents.path)"}
        ]}
        """.utf8).write(to: support.appendingPathComponent("transfers.json"))
        let model = setup.model
        model.loadRecords()
        #expect(model.records.count == 2)
        #expect(granted(model, .aria2).contains(real(films)) && model.alert == nil)
        #expect(!granted(model, .transmission).contains(real(agents)))
        let question = try #require(model.alert)
        #expect(question.message == setup.settings.t(.sandboxProtectedFolderMessage, OpenSafety.visibleName(real(agents))))
        let allow = try #require(question.action)
        allow()
        #expect(granted(model, .transmission).contains(real(agents)))
    }
}
