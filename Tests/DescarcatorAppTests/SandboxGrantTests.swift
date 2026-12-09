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

    /// Korunan bir yerdeki klasör (aktarımın ya da rclone yapılandırmasının yerel hedefi) kullanıcı izin verene kadar
    /// verilmez; soru bir kez sorulur, varsayılan yanıt izin vermemektir. İzin saklanır, yeniden açılışta sorulmaz.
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

        // rclone yapılandırmasının korunan yerdeki hedefi de: sıradan hedef verilir, korunan yerdeki sorulur.
        let target = setup.root.appendingPathComponent("Sunucu", isDirectory: true)
        let ssh = setup.home.appendingPathComponent(".ssh", isDirectory: true)
        model.rcloneConfigPaths = RcloneConfigPaths(targets: ["sunucu": [target.path, ssh.path]])
        let rclone = granted(model, .rclone)
        #expect(rclone.contains(real(target)) && !rclone.contains(real(ssh)))
        let mountFolders = try #require(model.mountSandboxSetup()).writableFolders.map { real($0) }
        #expect(mountFolders == [real(target)])
        #expect(model.alertQueue.count == 2)

        // Vazgeçilen (kapatılan) sorular: klasörler verilmez ve bu oturumda yeniden sorulmaz.
        model.alert = nil
        model.alert = nil
        #expect(!granted(model, .rclone).contains(real(ssh)) && !granted(model, .transmission).contains(real(agents)))
        #expect(model.alertQueue.isEmpty)

        let allow = try #require(question.action)
        allow()
        #expect(granted(model, .transmission).contains(real(agents)), "izin verildi")
        let reopened = Self.model(settings, root: setup.root)
        reopened.insertRecord(TransferRecord(id: id, name: "t", status: .paused, directory: agents.path))
        #expect(granted(reopened, .transmission).contains(real(agents)) && reopened.alert == nil, "izin saklandı")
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
