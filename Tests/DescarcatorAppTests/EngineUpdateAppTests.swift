// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Motor güncellemelerini denetle (uygulama menüsü): üç motorun sonucu tek uyarıda; rclone'un yeni sürümü uyarıdan kurulur.
/// Ağa çıkmaz, pencere açmaz, motor gerekmez, hiçbir şeyi imzalamaz (kurulum adımı yerine yanıt veren bir kapanış çalışır).
@Suite(.serialized)
@MainActor
struct EngineUpdateAppTests {
    let store: TestDefaults
    let directory: URL
    let settings: AppSettings
    let model: AppModel

    init() throws {
        _ = NSApplication.shared
        store = try TestDefaults("DescarcatorEngineUpdateTests")
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
        let support = directory.appendingPathComponent("support", isDirectory: true)
        model = AppModel(settings: settings, supportDirectory: support,
                         keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")),
                         appLog: AppLog(directory: directory.appendingPathComponent("logs", isDirectory: true)))
        model.fetchLatestEngineRelease = { _ in throw URLError(.notConnectedToInternet) }
        model.showAppUpdateAlert = { _ in }
        model.openURL = { _ in }
        model.installRcloneRelease = { _, _, _, _ in throw RcloneUpdateInstaller.InstallError.downloadFailed(0) }
        model.readBundledEngineVersion = { _ in "v1.75.2" }
    }

    /// Kurulum çağrılarının kaydı (kapanış ana aktörün dışında çalışır).
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ item: String) { lock.withLock { items.append(item) } }
        var all: [String] { lock.withLock { items } }
    }

    private var managedFile: URL { model.managedEngineDirectory.appendingPathComponent("rclone") }

    /// Yönetilen klasöre bir kopya koyar ve (istenirse) kaydını yazar.
    private func placeManagedCopy(_ text: String = "rclone 1.76", recorded: Bool = true, version: String = "v1.76.0") throws {
        try FileManager.default.createDirectory(at: model.managedEngineDirectory, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: managedFile)
        if recorded { settings.setManagedEngine(ManagedEngine(version: version, sha256: try UpdateChecksums.sha256(of: managedFile)), for: .rclone) }
    }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
        store.remove()
    }

    private nonisolated static func release(_ kind: EngineKind, _ version: String) -> EngineRelease {
        EngineRelease(kind: kind, version: version,
                      pageURL: URL(string: "https://github.com/\(EngineUpdateChecker.repository(for: kind))/releases/tag/\(version)")!)
    }

    @Test func oneAlertNamesEveryEngineAndOpensOnlyTheNewerOnesPages() async {
        defer { cleanUp() }
        var alerts: [AlertItem] = []
        var opened: [URL] = []
        model.showAppUpdateAlert = { alerts.append($0) }
        model.openURL = { opened.append($0) }
        model.engineStates = [.aria2: .running(version: "1.37.0"), .rclone: .running(version: "v1.75.2")]
        model.fetchLatestEngineRelease = { kind in
            switch kind {
            case .aria2: Self.release(.aria2, "1.37.0")
            case .rclone: Self.release(.rclone, "1.76.0")
            case .transmission: throw URLError(.timedOut)
            }
        }
        await model.checkForEngineUpdates()
        #expect(!model.isCheckingEngineUpdates)
        let alert = try? #require(alerts.first)
        #expect(alerts.count == 1 && alert?.title == settings.t(.engineUpdateTitle))
        let lines = (alert?.message ?? "").split(separator: "\n").map(String.init)
        #expect(lines.count == 4)
        #expect(lines.first == settings.t(.engineUpdateUpToDate, "aria2", "1.37.0"))
        #expect(lines.contains(settings.t(.engineUpdateAvailable, "rclone", "1.76.0", "v1.75.2")))
        #expect(lines.contains { $0.hasPrefix("Couldn't check Transmission") })
        // rclone'un yeni sürümü uygulamadan kurulur: ilk düğme kurar, ikincisi sürüm sayfasını açar.
        #expect(lines.last == settings.t(.engineInstallNote))
        #expect(alert?.actionTitle == settings.t(.engineInstallButton, "1.76.0") && alert?.action != nil)
        #expect(alert?.secondaryTitle == settings.t(.engineUpdateOpenPages) && alert?.cancelTitle == settings.t(.buttonClose))
        alert?.secondaryAction?()
        #expect(opened == [Self.release(.rclone, "1.76.0").pageURL], "yalnızca yeni sürümü olan motorun sayfası açılır")
    }

    @Test func onlyRcloneWithoutAChosenFileIsOfferedForInstallation() {
        defer { cleanUp() }
        var opened: [URL] = []
        model.openURL = { opened.append($0) }
        // aria2 ve Transmission uygulamanın sürümüyle gelir: yalnızca sürüm sayfaları.
        let others = model.engineUpdateAlert(for: [.aria2: .available(Self.release(.aria2, "1.38.0"), installed: "1.37.0"),
                                                    .transmission: .available(Self.release(.transmission, "4.1.5"), installed: "4.1.4"),
                                                    .rclone: .upToDate(installed: "v1.76.0")])
        #expect(others.actionTitle == settings.t(.engineUpdateOpenPages) && others.secondaryTitle == nil && others.secondaryAction == nil)
        #expect(others.message.hasSuffix("\n\n" + settings.t(.engineUpdateNote)))
        others.action?()
        #expect(opened.count == 2)

        // Üçü de yeni: rclone kurulur, iki not da yazılır.
        let all: [EngineKind: AppModel.EngineUpdateOutcome] = [
            .aria2: .available(Self.release(.aria2, "1.38.0"), installed: "1.37.0"),
            .transmission: .failed("x"), .rclone: .available(Self.release(.rclone, "1.76.0"), installed: "v1.75.2")]
        let both = model.engineUpdateAlert(for: all)
        #expect(both.actionTitle == settings.t(.engineInstallButton, "1.76.0"))
        #expect(both.message.hasSuffix("\n\n" + settings.t(.engineInstallNote) + "\n" + settings.t(.engineUpdateNote)))

        // Seçilen bir dosyayı uygulama güncellemez: kurma düğmesi yoktur.
        settings.setCustomEnginePath("/opt/dummy/rclone", for: .rclone)
        let custom = model.engineUpdateAlert(for: all)
        #expect(custom.actionTitle == settings.t(.engineUpdateOpenPages) && custom.secondaryTitle == nil)
        #expect(custom.message.contains(settings.t(.engineUpdateCustomNote)) && !custom.message.contains(settings.t(.engineInstallNote)))
        settings.setCustomEnginePath(nil, for: .rclone)

        // Süren bir kurulum varken ikincisi önerilmez.
        model.engineInstallState = .installing(version: "1.76.0")
        #expect(model.isInstallingEngineUpdate && model.engineUpdateAlert(for: all).actionTitle == settings.t(.engineUpdateOpenPages))
    }

    @Test func anInstallIntoTheAppBundleDropsTheManagedCopyAndReportsTheVersion() async throws {
        defer { cleanUp() }
        var alerts: [AlertItem] = []
        model.showAppUpdateAlert = { alerts.append($0) }
        try placeManagedCopy(version: "v1.75.9")
        let bundle = directory.appendingPathComponent("Fake.app", isDirectory: true)
        model.engineUpdateBundle = bundle
        model.bundledEngineVersions[.rclone] = "v1.75.2"
        let calls = Calls()
        let engine = bundle.appendingPathComponent("Contents/MacOS/rclone")
        model.installRcloneRelease = { version, folder, bundle, sandbox in
            calls.add("\(version) \(folder.lastPathComponent) \(bundle?.lastPathComponent ?? "-") sandbox:\(sandbox != nil)")
            return RcloneUpdateInstaller.Installed(url: engine, version: "v" + version, sha256: "ab", place: .bundle)
        }
        await model.installRcloneUpdate(Self.release(.rclone, "1.76.0"))
        #expect(calls.all == ["1.76.0 engine Fake.app sandbox:true"], "rclone'un kum havuzu açık: yardımcı adımlar da kum havuzunda")
        #expect(model.engineInstallState == .idle)
        #expect(settings.managedEngine(.rclone) == nil && !FileManager.default.fileExists(atPath: managedFile.path),
                "paketteki motor artık yenisi: yönetilen kopya ve kaydı kaldırılır")
        #expect(model.bundledEngineVersions[.rclone] == nil, "paketteki sürüm yeniden okunur")
        // rclone çalışmıyor: yeni sürüm bir sonraki başlatılışta. Paket yeniden imzalandığı için yeniden başlatma önerilir.
        #expect(alerts.count == 1 && alerts.first?.title == settings.t(.engineUpdateTitle))
        #expect(alerts.first?.message == settings.t(.engineInstallDoneLater, "v1.76.0") + "\n" + settings.t(.engineInstallRestartNote)
                && alerts.first?.action == nil)
    }

    @Test func anInstallBesideTheAppIsRecordedWithItsDigestAndSaysWhereItWent() async throws {
        defer { cleanUp() }
        var alerts: [AlertItem] = []
        model.showAppUpdateAlert = { alerts.append($0) }
        let target = managedFile
        model.installRcloneRelease = { version, _, _, _ in
            RcloneUpdateInstaller.Installed(url: target, version: "v" + version, sha256: "cd", place: .managed(.notWritable))
        }
        await model.installRcloneUpdate(Self.release(.rclone, "1.76.0"))
        #expect(settings.managedEngine(.rclone) == ManagedEngine(version: "v1.76.0", sha256: "cd") && model.usesManagedEngine(.rclone))
        #expect(alerts.first?.message == settings.t(.engineInstallDoneLater, "v1.76.0") + "\n" + settings.t(.engineInstallFallbackNote))
        // Kayıt bir tercih değildir: ayar listesinde yoktur, dışa aktarılmaz, sıfırlama silmez.
        #expect(!AppSettings.storedKeys.contains("managedEngines") && SettingsTransfer.neverExported.contains("managedEngines"))
        settings.resetAll()
        settings.language = .en
        #expect(settings.managedEngine(.rclone) != nil)
        // Seçilen dosya her zaman önce gelir.
        settings.setCustomEnginePath("/opt/dummy/rclone", for: .rclone)
        #expect(!model.usesManagedEngine(.rclone))
        model.removeManagedEngine(.rclone)
        #expect(settings.managedEngine(.rclone) == nil && store.defaults.object(forKey: "managedEngines") == nil)
    }

    @Test func aFailedInstallChangesNothingAndNamesTheReason() async throws {
        defer { cleanUp() }
        var alerts: [AlertItem] = []
        model.showAppUpdateAlert = { alerts.append($0) }
        model.installRcloneRelease = { _, _, _, _ in throw RcloneUpdateInstaller.InstallError.digestMismatch }
        let release = Self.release(.rclone, "1.76.0")
        await model.installRcloneUpdate(release)
        #expect(alerts.count == 1 && alerts.first?.title == settings.t(.engineInstallFailedTitle))
        #expect(alerts.first?.message == settings.t(.engineInstallErrorDigest))
        #expect(settings.managedEngine(.rclone) == nil && model.engineInstallState == .idle)

        typealias InstallError = RcloneUpdateInstaller.InstallError
        let reasons: [(InstallError, String)] = [
            (.digestMissing, settings.t(.engineInstallErrorDigest)), (.downloadFailed(504), settings.t(.engineInstallErrorDownload)),
            (.tooLarge, settings.t(.engineInstallErrorDownload)), (.invalidVersion, settings.t(.engineInstallErrorDownload)),
            (.archiveUnreadable, settings.t(.engineInstallErrorArchive)), (.notArm64Program, settings.t(.engineInstallErrorArchive)),
            (.versionMismatch(found: "v1.75.0"), settings.t(.engineInstallErrorVersion, "v1.76.0", "v1.75.0")),
            (.versionMismatch(found: ""), settings.t(.engineInstallErrorVersion, "v1.76.0", "–")),
            (.signingFailed("x"), settings.t(.engineInstallErrorSigning)), (.installFailed("disk"), settings.t(.engineInstallErrorOther, "disk")),
        ]
        for (error, text) in reasons { #expect(model.engineInstallFailureText(error, release: release) == text, "\(error)") }

        // Seçilen bir motor dosyası varken ve başka bir motor için kurulum hiç başlamaz.
        let calls = Calls()
        model.installRcloneRelease = { _, _, _, _ in calls.add("install"); throw InstallError.tooLarge }
        settings.setCustomEnginePath("/opt/dummy/rclone", for: .rclone)
        await model.installRcloneUpdate(release)
        settings.setCustomEnginePath(nil, for: .rclone)
        await model.installRcloneUpdate(Self.release(.aria2, "1.38.0"))
        #expect(calls.all.isEmpty && alerts.count == 1)
    }

    @Test func theManagedCopyRunsOnlyWhileItMatchesItsRecordAndIsNewerThanTheBundledEngine() async throws {
        defer { cleanUp() }
        var asked = 0
        model.readBundledEngineVersion = { _ in asked += 1; return "v1.75.2" }
        // Kopya da kayıt da yok: hiçbir şey okunmaz, paketteki motor çalışır.
        #expect(await model.enginePathToRun(.rclone) == nil && asked == 0)
        #expect(!model.sandboxPrograms.contains(model.managedEngineDirectory))

        try placeManagedCopy()
        #expect(await model.enginePathToRun(.rclone) == managedFile.path && asked == 1)
        #expect(await model.usableManagedEngine(.aria2) == nil, "yalnızca rclone")
        #expect(model.sandboxPrograms.contains(model.managedEngineDirectory), "klasör hiçbir motora yazdırılmaz")
        // Seçilen dosya önce gelir; yönetilen kopyaya dokunulmaz.
        settings.setCustomEnginePath("/opt/dummy/rclone", for: .rclone)
        #expect(await model.enginePathToRun(.rclone) == "/opt/dummy/rclone")
        settings.setCustomEnginePath(nil, for: .rclone)

        // Değişen dosya çalıştırılmaz: kopya ve kaydı kaldırılır.
        try Data("başka program".utf8).write(to: managedFile)
        #expect(await model.enginePathToRun(.rclone) == nil)
        #expect(settings.managedEngine(.rclone) == nil && !FileManager.default.fileExists(atPath: managedFile.path))

        // Kaydı olmayan dosya da.
        try placeManagedCopy(recorded: false)
        #expect(await model.enginePathToRun(.rclone) == nil && !FileManager.default.fileExists(atPath: managedFile.path))

        // Bir Descarcator güncellemesi aynı sürümü getirdi: kopya gereksiz.
        try placeManagedCopy()
        model.bundledEngineVersions[.rclone] = "v1.76.0"
        #expect(await model.enginePathToRun(.rclone) == nil)
        #expect(settings.managedEngine(.rclone) == nil && !FileManager.default.fileExists(atPath: managedFile.path))
    }

    @Test func upToDateEnginesAndAnUnknownVersionOfferNothingToOpen() async {
        defer { cleanUp() }
        var alerts: [AlertItem] = []
        model.showAppUpdateAlert = { alerts.append($0) }
        // Transmission çalışmıyor: yüklü sürümü bilinmez, yalnızca depodaki son sürüm söylenir.
        model.engineStates = [.aria2: .running(version: "1.37.0"), .rclone: .running(version: "v1.75.2")]
        model.fetchLatestEngineRelease = { kind in
            switch kind {
            case .aria2: Self.release(.aria2, "1.37.0")
            case .rclone: Self.release(.rclone, "1.75.2")
            case .transmission: Self.release(.transmission, "4.1.4")
            }
        }
        await model.checkForEngineUpdates()
        let alert = alerts.first
        #expect(alerts.count == 1 && alert?.action == nil && alert?.actionTitle == nil)
        #expect(alert?.message == [settings.t(.engineUpdateUpToDate, "aria2", "1.37.0"),
                                   settings.t(.engineUpdateLatest, "Transmission", "4.1.4"),
                                   settings.t(.engineUpdateUpToDate, "rclone", "v1.75.2")].joined(separator: "\n"))

        let allFailed = model.engineUpdateAlert(for: [.aria2: .failed("x"), .transmission: .failed("y"), .rclone: .failed("z")])
        #expect(allFailed.action == nil && allFailed.message.split(separator: "\n").count == 3)
    }
}
