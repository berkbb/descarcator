// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Motor güncellemelerini denetle (uygulama menüsü): her motorun kendi öğesi ve kendi uyarısı; yeni sürüm uyarıdan kurulur
/// (rclone resmî ikilisiyle, aria2 ve Transmission kaynaktan derlenerek). Ağa çıkmaz, pencere açmaz, motor gerekmez,
/// hiçbir şeyi derlemez ya da imzalamaz (kurulum adımları yerine yanıt veren kapanışlar çalışır).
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
        model.buildEngineRelease = { _, _, _, _ in throw RcloneUpdateInstaller.InstallError.downloadFailed(0) }
        model.readBundledEngineVersion = { _ in "v1.75.2" }
    }

    /// Kurulum çağrılarının kaydı (kapanış ana aktörün dışında çalışır).
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ item: String) { lock.withLock { items.append(item) } }
        var all: [String] { lock.withLock { items } }
    }

    /// Koşul sağlanana dek bekler (en çok 10 saniye).
    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(10)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        return condition()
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

    @Test func eachEngineIsCheckedOnItsOwnAndItsAlertNamesOnlyThatEngine() async {
        defer { cleanUp() }
        var alerts: [AlertItem] = []
        var opened: [URL] = []
        model.showAppUpdateAlert = { alerts.append($0) }
        model.openURL = { opened.append($0) }
        model.engineStates = [.aria2: .running(version: "1.37.0"), .rclone: .running(version: "v1.75.2")]
        let asked = Calls()
        model.fetchLatestEngineRelease = { kind in
            asked.add(kind.rawValue)
            switch kind {
            case .aria2: return Self.release(.aria2, "1.37.0")
            case .rclone: return Self.release(.rclone, "1.76.0")
            case .transmission: throw URLError(.timedOut)
            }
        }
        // Güncel motor: tek satır, düğme yok.
        await model.checkForEngineUpdate(.aria2)
        #expect(asked.all == ["aria2"], "yalnızca istenen motorun deposu sorulur")
        #expect(model.engineUpdateChecks.isEmpty)
        #expect(alerts.count == 1 && alerts[0].title == settings.t(.engineUpdateTitle))
        #expect(alerts[0].message == settings.t(.engineUpdateUpToDate, "aria2", "1.37.0") && alerts[0].action == nil)

        // Denetlenemeyen motor: nedeni yazılır.
        await model.checkForEngineUpdate(.transmission)
        #expect(alerts.count == 2 && alerts[1].message.hasPrefix("Couldn't check Transmission") && alerts[1].action == nil)

        // rclone'un yeni sürümü uygulamadan kurulur: ilk düğme kurar, ikincisi sürüm sayfasını açar.
        await model.checkForEngineUpdate(.rclone)
        #expect(asked.all == ["aria2", "transmission", "rclone"] && alerts.count == 3)
        let alert = alerts[2]
        #expect(alert.message == settings.t(.engineUpdateAvailable, "rclone", "1.76.0", "v1.75.2") + "\n\n" + settings.t(.engineInstallNote))
        #expect(alert.actionTitle == settings.t(.engineInstallButton, "rclone", "1.76.0") && alert.action != nil)
        #expect(alert.secondaryTitle == settings.t(.engineUpdateOpenPages) && alert.cancelTitle == settings.t(.buttonClose))
        alert.secondaryAction?()
        #expect(opened == [Self.release(.rclone, "1.76.0").pageURL])

        // Çalışmayan motorun yüklü sürümü bilinmez: yalnızca depodaki son sürüm söylenir, kurma önerilmez.
        model.fetchLatestEngineRelease = { Self.release($0, "4.1.5") }
        await model.checkForEngineUpdate(.transmission)
        #expect(alerts.last?.message == settings.t(.engineUpdateLatest, "Transmission", "4.1.5") && alerts.last?.action == nil)
    }

    @Test func aNewerAria2OrTransmissionIsOfferedAsASourceBuildUnlessAFileIsChosen() {
        defer { cleanUp() }
        var opened: [URL] = []
        model.openURL = { opened.append($0) }
        // aria2 ve Transmission bu Mac'te kaynaktan derlenir: not bunu, gereken araçları ve süreyi söyler.
        let aria2 = model.engineUpdateAlert(.aria2, outcome: .available(Self.release(.aria2, "1.38.0"), installed: "1.37.0"))
        #expect(aria2.actionTitle == settings.t(.engineInstallButton, "aria2", "1.38.0") && aria2.action != nil)
        #expect(aria2.secondaryTitle == settings.t(.engineUpdateOpenPages))
        #expect(aria2.message == settings.t(.engineUpdateAvailable, "aria2", "1.38.0", "1.37.0") + "\n\n" + settings.t(.engineBuildNote, "aria2"))
        #expect(aria2.message.contains("Command Line Tools") && !aria2.message.contains("cmake"))
        let transmission = model.engineUpdateAlert(.transmission, outcome: .available(Self.release(.transmission, "4.1.5"), installed: "4.1.4"))
        #expect(transmission.actionTitle == settings.t(.engineInstallButton, "Transmission", "4.1.5"))
        #expect(transmission.message.hasSuffix("\n\n" + settings.t(.engineBuildNote, "Transmission") + "\n" + settings.t(.engineBuildNoteCMake)))
        transmission.secondaryAction?()
        #expect(opened == [Self.release(.transmission, "4.1.5").pageURL])

        // Seçilen bir dosyayı uygulama güncellemez: kurma düğmesi yoktur, yalnızca sürüm sayfası.
        for kind in EngineKind.allCases {
            settings.setCustomEnginePath("/opt/dummy/engine", for: kind)
            let custom = model.engineUpdateAlert(kind, outcome: .available(Self.release(kind, "9.0.0"), installed: "1.0.0"))
            #expect(custom.actionTitle == settings.t(.engineUpdateOpenPages) && custom.secondaryTitle == nil, "\(kind)")
            #expect(custom.message.hasSuffix("\n\n" + settings.t(.engineUpdateCustomNote, kind.displayName)), "\(kind)")
            settings.setCustomEnginePath(nil, for: kind)
        }

        // Süren bir kurulum varken ikincisi önerilmez (hangi motorunki olursa olsun).
        model.engineInstallState = .installing(.aria2, version: "1.38.0")
        let busy = model.engineUpdateAlert(.rclone, outcome: .available(Self.release(.rclone, "1.76.0"), installed: "v1.75.2"))
        #expect(model.isInstallingEngineUpdate && busy.actionTitle == settings.t(.engineUpdateOpenPages) && busy.secondaryTitle == nil)
    }

    @Test func aSourceBuildInstallsIntoTheBundleAndReportsTheVersion() async throws {
        defer { cleanUp() }
        var alerts: [AlertItem] = []
        model.showAppUpdateAlert = { alerts.append($0) }
        let bundle = directory.appendingPathComponent("Fake.app", isDirectory: true)
        model.engineUpdateBundle = bundle
        model.bundledEngineVersions[.transmission] = "4.1.4"
        let calls = Calls()
        model.buildEngineRelease = { kind, version, bundle, sandbox in
            calls.add("\(kind.rawValue) \(version) \(bundle?.lastPathComponent ?? "-") sandbox:\(sandbox != nil)")
            return EngineSourceInstaller.Installed(kind: kind, version: version, programs: [])
        }
        // Uyarıdaki düğme kurulumu kendi görevinde başlatır.
        model.engineUpdateAlert(.transmission, outcome: .available(Self.release(.transmission, "4.1.5"), installed: "4.1.4")).action?()
        await model.engineInstallTask?.value
        #expect(calls.all == ["transmission 4.1.5 Fake.app sandbox:true"], "Transmission'ın kum havuzu açık: derleme de kum havuzunda")
        #expect(model.engineInstallState == .idle && model.bundledEngineVersions[.transmission] == nil)
        // Transmission çalışmıyor: yeni sürüm bir sonraki başlatılışta. Paket yeniden imzalandığı için yeniden başlatma önerilir.
        #expect(alerts.count == 1 && alerts.first?.title == settings.t(.engineUpdateTitle))
        #expect(alerts.first?.message == settings.t(.engineInstallDoneLater, "Transmission", "4.1.5") + "\n" + settings.t(.engineInstallRestartNote))
        #expect(settings.managedEngine(.transmission) == nil, "kaynaktan derlenen motorun destek klasöründe kopyası olmaz")

        // Seçilen bir motor dosyası varken ve rclone için derleme hiç başlamaz.
        settings.setCustomEnginePath("/opt/dummy/aria2c", for: .aria2)
        await model.buildEngineUpdate(Self.release(.aria2, "1.38.0"))
        settings.setCustomEnginePath(nil, for: .aria2)
        await model.buildEngineUpdate(Self.release(.rclone, "1.76.0"))
        #expect(calls.all.count == 1 && alerts.count == 1)
    }

    @Test func aFailedSourceBuildNamesTheMissingToolOrTheReason() async {
        defer { cleanUp() }
        var alerts: [AlertItem] = []
        model.showAppUpdateAlert = { alerts.append($0) }
        model.buildEngineRelease = { _, _, _, _ in throw EngineSourceInstaller.BuildError.missingTool(.cmake) }
        let release = Self.release(.transmission, "4.1.5")
        await model.buildEngineUpdate(release)
        #expect(alerts.count == 1 && alerts.first?.title == settings.t(.engineInstallFailedTitle, "Transmission"))
        #expect(alerts.first?.message == settings.t(.engineInstallErrorCMake) && alerts.first?.message.contains("brew install cmake") == true)
        #expect(model.engineInstallState == .idle)

        typealias BuildError = EngineSourceInstaller.BuildError
        typealias InstallError = RcloneUpdateInstaller.InstallError
        let tools = settings.t(.engineInstallErrorTools, "Transmission")
        #expect(tools.contains("xcode-select --install"))
        let reasons: [(Error, String)] = [
            (BuildError.missingTool(.developerTools), tools),
            (BuildError.bundleRefused(.notAdHoc), settings.t(.engineInstallErrorBundle)),
            (BuildError.bundleRefused(.readOnlyVolume), settings.t(.engineInstallErrorBundle)),
            (BuildError.scriptsMissing, settings.t(.engineInstallErrorBundle)),
            (BuildError.buildFailed("make: *** [all] Error 2"), settings.t(.engineInstallErrorBuild, "Transmission")),
            (EngineError.notResponding(""), settings.t(.engineInstallErrorBuild, "Transmission")),
            (InstallError.digestMissing, settings.t(.engineInstallErrorDigest)),
            (InstallError.notArm64Program, settings.t(.engineInstallErrorArchive, "Transmission")),
            (InstallError.versionMismatch(found: "4.1.4"), settings.t(.engineInstallErrorVersion, "4.1.5", "4.1.4")),
            (InstallError.signingFailed("x"), settings.t(.engineInstallErrorSigning, "Transmission")),
        ]
        for (error, text) in reasons { #expect(model.engineInstallFailureText(error, release: release) == text, "\(error)") }
    }

    @Test func aRunningSourceBuildIsCancelledFromSettingsAndAtQuit() async {
        defer { cleanUp() }
        var alerts: [AlertItem] = []
        model.showAppUpdateAlert = { alerts.append($0) }
        let calls = Calls()
        // Derleme, görev iptal edilene dek sürer (gerçek adım süreci durdurup `CancellationError` atar).
        model.buildEngineRelease = { kind, version, _, _ in
            calls.add("start")
            while !Task.isCancelled { await Task.detached { try? await Task.sleep(for: .milliseconds(10)) }.value }
            calls.add("stopped")
            throw CancellationError()
        }
        model.startEngineInstall(Self.release(.aria2, "1.38.0"))
        #expect(await waitUntil { calls.all == ["start"] })
        #expect(model.engineInstallState == .installing(.aria2, version: "1.38.0"))
        // Süren kurulum varken ikincisi başlamaz.
        model.startEngineInstall(Self.release(.transmission, "4.1.5"))
        model.cancelEngineInstall()
        await model.engineInstallTask?.value
        #expect(calls.all == ["start", "stopped"] && model.engineInstallState == .idle)
        #expect(alerts.isEmpty, "iptal bir hata değildir: uyarı gösterilmez")

        // Uygulama kapanırken de durdurulur.
        model.startEngineInstall(Self.release(.aria2, "1.38.0"))
        #expect(await waitUntil { calls.all.count == 3 })
        await model.prepareForTermination()
        await model.engineInstallTask?.value
        #expect(calls.all.last == "stopped")
    }

    @Test func anInstallIntoTheAppBundleDropsTheManagedCopyAndReportsTheVersion() async throws {
        defer { cleanUp() }
        var alerts: [AlertItem] = []
        model.showAppUpdateAlert = { alerts.append($0) }
        try placeManagedCopy(version: "v1.75.9")
        let bundle = directory.appendingPathComponent("Fake.app", isDirectory: true)
        model.engineUpdateBundle = bundle
        model.bundledEngineVersions[.rclone] = "v1.75.2"
        model.engineUpdateOutcomes[.rclone] = .available(Self.release(.rclone, "1.76.0"), installed: "v1.75.2")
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
        #expect(model.engineUpdateOutcomes[.rclone] == nil, "kurulan sürümün \"yeni sürüm var\" satırı Ayarlar'dan kalkar")
        // rclone çalışmıyor: yeni sürüm bir sonraki başlatılışta. Paket yeniden imzalandığı için yeniden başlatma önerilir.
        #expect(alerts.count == 1 && alerts.first?.title == settings.t(.engineUpdateTitle))
        #expect(alerts.first?.message == settings.t(.engineInstallDoneLater, "rclone", "v1.76.0") + "\n" + settings.t(.engineInstallRestartNote)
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
        #expect(alerts.first?.message == settings.t(.engineInstallDoneLater, "rclone", "v1.76.0") + "\n" + settings.t(.engineInstallFallbackNote))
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
        #expect(alerts.count == 1 && alerts.first?.title == settings.t(.engineInstallFailedTitle, "rclone"))
        #expect(alerts.first?.message == settings.t(.engineInstallErrorDigest))
        #expect(settings.managedEngine(.rclone) == nil && model.engineInstallState == .idle)

        typealias InstallError = RcloneUpdateInstaller.InstallError
        let reasons: [(InstallError, String)] = [
            (.digestMissing, settings.t(.engineInstallErrorDigest)), (.downloadFailed(504), settings.t(.engineInstallErrorDownload)),
            (.tooLarge, settings.t(.engineInstallErrorDownload)), (.invalidVersion, settings.t(.engineInstallErrorDownload)),
            (.archiveUnreadable, settings.t(.engineInstallErrorArchive, "rclone")), (.notArm64Program, settings.t(.engineInstallErrorArchive, "rclone")),
            (.versionMismatch(found: "v1.75.0"), settings.t(.engineInstallErrorVersion, "v1.76.0", "v1.75.0")),
            (.versionMismatch(found: ""), settings.t(.engineInstallErrorVersion, "v1.76.0", "–")),
            (.signingFailed("x"), settings.t(.engineInstallErrorSigning, "rclone")),
            (.installFailed("disk"), settings.t(.engineInstallErrorOther, "rclone", "disk")),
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

    // MARK: Açılıştaki sessiz denetim ve izni (Arhivar, Copiator ve Curatare'deki mantık)

    @Test func theLaunchCheckAsksTheThreeEnginesAndTheAppSilentlyAndKeepsEachResultForSettings() async {
        defer { cleanUp() }
        var alerts: [AlertItem] = []
        model.showAppUpdateAlert = { alerts.append($0) }
        model.engineStates = [.aria2: .running(version: "1.37.0"), .transmission: .running(version: "4.1.4 (abc)"),
                              .rclone: .running(version: "v1.75.2")]
        let asked = Calls()
        model.fetchLatestEngineRelease = { kind in
            asked.add(kind.rawValue)
            switch kind {
            case .aria2: return Self.release(.aria2, "1.37.0")
            case .transmission: return Self.release(.transmission, "4.1.5")
            case .rclone: throw URLError(.timedOut)
            }
        }
        model.fetchLatestAppRelease = {
            asked.add("app")
            throw URLError(.notConnectedToInternet)
        }
        await model.checkForUpdatesAtLaunch()
        #expect(asked.all == EngineKind.allCases.map(\.rawValue) + ["app"], "önce üç motor, sonra uygulama")
        #expect(alerts.isEmpty, "açılıştaki denetim uyarı göstermez")
        #expect(model.engineUpdateChecks.isEmpty)
        #expect(model.engineUpdateOutcomes[.aria2] == .upToDate(installed: "1.37.0"))
        #expect(model.engineUpdateOutcomes[.transmission] == .available(Self.release(.transmission, "4.1.5"), installed: "4.1.4 (abc)"))
        if case .failed = model.engineUpdateOutcomes[.rclone] {} else { Issue.record("denetlenemeyen motorun nedeni saklanır") }
        if case .failed = model.appUpdateState {} else { Issue.record("uygulamanın denetimi de yapılır") }

        // Ayarlar › Motorlar'daki düğme de sessizdir; menü öğesi aynı sonucu bir uyarıyla da gösterir.
        model.fetchLatestEngineRelease = { kind in Self.release(kind, "1.76.0") }
        await model.checkForEngineUpdate(.rclone, interactive: false)
        #expect(alerts.isEmpty)
        #expect(model.engineUpdateOutcomes[.rclone] == .available(Self.release(.rclone, "1.76.0"), installed: "v1.75.2"))
        await model.checkForEngineUpdate(.rclone)
        #expect(alerts.count == 1 && alerts[0].actionTitle == settings.t(.engineInstallButton, "rclone", "1.76.0"))
        // Kurulum notları uyarıda ve Ayarlar'da aynıdır.
        #expect(model.engineUpdateNotes(.rclone) == [settings.t(.engineInstallNote)])
        #expect(model.engineUpdateNotes(.transmission) == [settings.t(.engineBuildNote, "Transmission"), settings.t(.engineBuildNoteCMake)])
    }

    /// Ana penceredeki bant (Arhivar, Copiator ve Curatare'deki gibi): sessiz denetimin bulduğu sürüm yalnızca Ayarlar'da
    /// kalmaz; uygulamanın ve her motorun kendi satırı vardır.
    @Test func theMainWindowBannerHasARowForTheAppAndForEachEngineAndLaterHidesOnlyThatVersion() async {
        defer { cleanUp() }
        #expect(model.updateBannerItems.isEmpty, "denetim yapılmadan bant yok")
        model.engineUpdateOutcomes[.aria2] = .upToDate(installed: "1.37.0")
        model.engineUpdateOutcomes[.rclone] = .failed("offline")
        #expect(model.updateBannerItems.isEmpty, "güncel ya da denetlenemeyen motor için satır yok")

        let rclone = Self.release(.rclone, "1.76.1")
        let transmission = Self.release(.transmission, "4.1.6")
        model.engineUpdateOutcomes[.rclone] = .available(rclone, installed: "v1.76.0")
        model.engineUpdateOutcomes[.transmission] = .available(transmission, installed: "4.1.5 (abc)")
        let first = AppModel.UpdateBannerItem.engine(transmission, installed: "4.1.5 (abc)")
        let second = AppModel.UpdateBannerItem.engine(rclone, installed: "v1.76.0")
        #expect(model.updateBannerItems == [first, second], "her motorun kendi satırı, motor sırasıyla")
        #expect(settings.t(.updateBannerTitle, first.name, first.version) == "Transmission 4.1.6 is available")
        #expect(model.updateBannerDetail(first)
                == ([settings.t(.updateBannerInstalled, "4.1.5 (abc)")] + model.engineUpdateNotes(.transmission)).joined(separator: " "))
        #expect(model.updateBannerActionTitle(first) == .updateBannerInstall)

        // Seçilmiş bir dosyadan çalışan motoru uygulama güncellemez: satırı da yok.
        settings.customEnginePaths[EngineKind.transmission.rawValue] = "/opt/homebrew/bin/transmission-daemon"
        #expect(model.updateBannerItems == [second])
        settings.customEnginePaths = [:]

        // "Sonra" yalnızca o sürümü, bu oturumda gizler; daha yeni bir sürüm yeniden görünür.
        model.dismissUpdateBanner(first)
        #expect(model.updateBannerItems == [second])
        model.dismissUpdateBanner(second)
        #expect(model.updateBannerItems.isEmpty)
        let newer = AppModel.UpdateBannerItem.engine(Self.release(.rclone, "1.76.2"), installed: "v1.76.0")
        model.engineUpdateOutcomes[.rclone] = .available(Self.release(.rclone, "1.76.2"), installed: "v1.76.0")
        #expect(model.updateBannerItems == [newer])

        // Uygulamanın yeni sürümü ilk satırdır; doğrulanabiliyorsa düğmesi indirip doğrular.
        let page = URL(string: "https://github.com/berkbb/descarcator/releases/tag/v9.0.0")!
        let plain = AppRelease(version: "9.0.0", pageURL: page, downloadURL: nil)
        model.appUpdateState = .available(plain)
        #expect(model.updateBannerItems == [.app(plain), newer])
        #expect(model.updateBannerActionTitle(.app(plain)) == .appUpdateDownload)
        #expect(model.updateBannerDetail(.app(plain)) == settings.t(.updateBannerInstalled, AppInfo.version))
        let signed = AppRelease(version: "9.0.0", pageURL: page, downloadURL: page.appendingPathComponent("Descarcator.dmg"),
                                signatureURL: page.appendingPathComponent("Descarcator.dmg.relsig"))
        #expect(model.updateBannerActionTitle(.app(signed)) == .appUpdateDownloadAndVerify)
        var opened: [URL] = []
        model.openURL = { opened.append($0) }
        model.performUpdateBannerAction(.app(plain))
        #expect(opened == [page], "doğrulanacak dosyası olmayan sürümün sayfası açılır")
        model.dismissUpdateBanner(.app(plain))
        #expect(model.updateBannerItems == [newer])
    }

    @Test func theRowButtonInstallsThatEngineAndItsRowLeavesWithIt() async {
        defer { cleanUp() }
        let bundle = directory.appendingPathComponent("Fake.app", isDirectory: true)
        model.engineUpdateBundle = bundle
        let release = Self.release(.rclone, "1.76.1")
        let other = AppModel.UpdateBannerItem.engine(Self.release(.aria2, "1.38.0"), installed: "1.37.0")
        model.engineUpdateOutcomes[.rclone] = .available(release, installed: "v1.76.0")
        model.engineUpdateOutcomes[.aria2] = .available(Self.release(.aria2, "1.38.0"), installed: "1.37.0")
        let calls = Calls()
        let engine = bundle.appendingPathComponent("Contents/MacOS/rclone")
        model.installRcloneRelease = { version, _, _, _ in
            calls.add(version)
            return RcloneUpdateInstaller.Installed(url: engine, version: "v" + version, sha256: "ab", place: .bundle)
        }
        model.performUpdateBannerAction(.engine(release, installed: "v1.76.0"))
        #expect(await waitUntil { calls.all == ["1.76.1"] && model.engineInstallState == .idle })
        #expect(model.updateBannerItems == [other], "kurulan motorun satırı kalkar, ötekininki kalır")
    }

    @Test func theUpdateConsentIsAskedOnceAndOnlyAnAllowedCheckReachesTheNetwork() async {
        defer { cleanUp() }
        var alerts: [AlertItem] = []
        model.showAppUpdateAlert = { alerts.append($0) }
        let asked = Calls()
        model.fetchLatestEngineRelease = { kind in
            asked.add(kind.rawValue)
            throw URLError(.timedOut)
        }
        model.fetchLatestAppRelease = {
            asked.add("app")
            throw URLError(.timedOut)
        }
        #expect(!settings.checkUpdatesAtLaunch && !settings.updateConsentAsked)
        // Açılış bir soru bekletmiyorsa hiçbir şey sorulmaz.
        model.presentUpdateConsentIfPending()
        #expect(alerts.isEmpty)

        model.updateConsentPending = true
        model.presentUpdateConsentIfPending()
        model.presentUpdateConsentIfPending()
        #expect(alerts.count == 1 && alerts.first?.title == settings.t(.consentTitle), "soru bir kez gösterilir")
        let engines = EngineKind.allCases.map(\.displayName).joined(separator: ", ")
        #expect(alerts.first?.message == settings.t(.consentMessage, engines, settings.t(.settingsGeneral)))
        #expect(alerts.first?.message.contains("(Descarcator, \(engines))") == true && alerts.first?.message.contains("Settings › General") == true)
        #expect(alerts.first?.actionTitle == "Check" && alerts.first?.cancelTitle == "Don't Check")
        #expect(asked.all.isEmpty, "yanıt verilmeden GitHub'a bağlanılmaz")

        // Hayır: bir daha sorulmaz, hiçbir şey denetlenmez.
        alerts.first?.cancelAction?()
        #expect(!settings.checkUpdatesAtLaunch && settings.updateConsentAsked)
        model.updateConsentPending = true
        model.presentUpdateConsentIfPending()
        #expect(alerts.count == 1)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(asked.all.isEmpty)

        // Evet: seçenek açılır ve ilk denetim hemen yapılır (üç motor ve uygulama).
        alerts.first?.action?()
        #expect(settings.checkUpdatesAtLaunch && settings.updateConsentAsked)
        #expect(await waitUntil { asked.all.count == EngineKind.allCases.count + 1 })
        #expect(alerts.count == 1, "ilk denetim de sessizdir")

        // Açılış: izin verildiyse denetler, hiç sorulmadıysa soruyu bekletir (kaynak sırası).
        let sources = packageRoot.appendingPathComponent("Sources/Descarcator", isDirectory: true)
        let launch = try? String(contentsOf: sources.appendingPathComponent("AppModel.swift"), encoding: .utf8)
        #expect(launch?.contains("""
                if settings.checkUpdatesAtLaunch {
                    Task { await checkForUpdatesAtLaunch() }
                } else if !settings.updateConsentAsked {
                    updateConsentPending = opens.isEmpty && !receivedLinks && !receivedUploads
                }
        """) == true)
        let app = try? String(contentsOf: sources.appendingPathComponent("DescarcatorApp.swift"), encoding: .utf8)
        #expect(app?.contains("await model.launch()\n                    // Güncelleme izni (ilk açılışta bir kez; kardeş uygulamalardaki gibi).\n                    model.presentUpdateConsentIfPending()") == true)
    }
}
