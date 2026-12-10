// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Motor güncellemelerini denetleme (uygulama menüsü; Arhivar, Copiator ve Curatare'deki öğenin karşılığı)

extension AppModel {
    /// Bir motorun denetim sonucu.
    enum EngineUpdateOutcome: Equatable {
        case upToDate(installed: String)
        case available(EngineRelease, installed: String)
        /// Motor çalışmıyor ya da sürümü okunamadı: yalnızca depodaki son sürüm bilinir.
        case latestOnly(EngineRelease)
        case failed(String)
    }

    /// Bir motorun kaynak deposundaki son kararlı sürümü sorar. `interactive`: sonuç bir uyarıyla da gösterilir (uygulama
    /// menüsünde her motorun kendi öğesi); açılıştaki denetim (yalnızca kullanıcı izin verdiyse, `checkForUpdatesAtLaunch`)
    /// ve Ayarlar › Motorlar'daki düğme yalnızca durumu günceller (`engineUpdateOutcomes`). Denetim hiçbir şey indirmez
    /// ya da kurmaz: yeni sürüm uyarıdaki ya da Ayarlar'daki düğmeyle kurulur (`startEngineInstall`). Aynı motorun süren
    /// bir denetimi varken yenisi başlamaz.
    func checkForEngineUpdate(_ kind: EngineKind, interactive: Bool = true) async {
        guard !engineUpdateChecks.contains(kind) else { return }
        engineUpdateChecks.insert(kind)
        defer { engineUpdateChecks.remove(kind) }
        let outcome: EngineUpdateOutcome
        let summary: String
        do {
            let release = try await fetchLatestEngineRelease(kind)
            if let installed = installedEngineVersion(kind) {
                let newer = EngineUpdateChecker.isNewer(release, than: installed)
                outcome = newer ? .available(release, installed: installed) : .upToDate(installed: installed)
                summary = newer ? "\(release.version) available (installed \(installed))" : "up to date (\(installed))"
            } else {
                outcome = .latestOnly(release)
                summary = "latest \(release.version) (installed version unknown)"
            }
        } catch {
            outcome = .failed(error.localizedDescription)
            summary = "not checked"
        }
        appLog.info(.update, "Engine update check: \(kind.rawValue) \(summary)")
        engineUpdateOutcomes[kind] = outcome
        if interactive { showAppUpdateAlert(engineUpdateAlert(kind, outcome: outcome)) }
    }

    /// Yeni sürümün nasıl kurulacağını anlatan satırlar (uyarı ve Ayarlar › Motorlar): seçilen bir dosyayı uygulama
    /// güncellemez; rclone resmî ikilisiyle, aria2 ve Transmission kaynaktan derlenerek kurulur.
    func engineUpdateNotes(_ kind: EngineKind) -> [String] {
        if settings.customEnginePath(kind) != nil { return [settings.t(.engineUpdateCustomNote, kind.displayName)] }
        if kind == .rclone { return [settings.t(.engineInstallNote)] }
        var notes = [settings.t(.engineBuildNote, kind.displayName)]
        if kind == .transmission { notes.append(settings.t(.engineBuildNoteCMake)) }
        return notes
    }

    /// Çalışan (ya da en son okunan) motor sürümü; bilinmiyorsa nil.
    func installedEngineVersion(_ kind: EngineKind) -> String? {
        if case .running(let version) = engineStates[kind], !version.isEmpty { return version }
        let version = engineInfos[kind]?.version ?? ""
        return version.isEmpty ? nil : version
    }

    /// Denetimin sonucu: motorun satırı; yeni sürüm varsa nasıl kurulacağı, kurma düğmesi ve sürüm sayfası.
    func engineUpdateAlert(_ kind: EngineKind, outcome: EngineUpdateOutcome) -> AlertItem {
        let title = settings.t(.engineUpdateTitle)
        switch outcome {
        case .upToDate(let installed):
            return AlertItem(title: title, message: settings.t(.engineUpdateUpToDate, kind.displayName, installed))
        case .latestOnly(let release):
            return AlertItem(title: title, message: settings.t(.engineUpdateLatest, kind.displayName, release.version))
        case .failed(let message):
            return AlertItem(title: title, message: settings.t(.engineUpdateFailed, kind.displayName, message))
        case .available(let release, let installed):
            let custom = settings.customEnginePath(kind) != nil
            let notes = engineUpdateNotes(kind)
            let line = settings.t(.engineUpdateAvailable, kind.displayName, release.version, installed)
            var item = AlertItem(title: title, message: line + "\n\n" + notes.joined(separator: "\n"))
            let openPage: () -> Void = { [weak self] in self?.openURL(release.pageURL) }
            item.cancelTitle = settings.t(.buttonClose)
            if !custom, !isInstallingEngineUpdate {
                item.actionTitle = settings.t(.engineInstallButton, kind.displayName, release.version)
                item.action = { [weak self] in self?.startEngineInstall(release) }
                item.secondaryTitle = settings.t(.engineUpdateOpenPages)
                item.secondaryAction = openPage
            } else {
                item.actionTitle = settings.t(.engineUpdateOpenPages)
                item.action = openPage
            }
            return item
        }
    }
}

// MARK: - Ana penceredeki güncelleme bandı (Arhivar ve Curatare'deki gibi)

extension AppModel {
    /// Bandın bir satırı: yeni Descarcator sürümü ya da bir motorun yeni sürümü.
    enum UpdateBannerItem: Equatable, Identifiable {
        case app(AppRelease)
        case engine(EngineRelease, installed: String)

        var id: String { key }

        var isApp: Bool { engineKind == nil }

        var engineKind: EngineKind? {
            switch self {
            case .app: nil
            case .engine(let release, _): release.kind
            }
        }

        /// "Sonra" kaydının anahtarı: daha yeni bir sürüm çıkınca bant yeniden görünür.
        var key: String {
            switch self {
            case .app(let release): "app \(release.version)"
            case .engine(let release, _): "\(release.kind.rawValue) \(release.version)"
            }
        }

        var name: String {
            switch self {
            case .app: "Descarcator"
            case .engine(let release, _): release.kind.displayName
            }
        }

        var version: String {
            switch self {
            case .app(let release): release.version
            case .engine(let release, _): release.version
            }
        }
    }

    /// Bandın satırları: önce uygulamanın yeni sürümü, sonra yeni sürümü olan her motor sırayla, her biri kendi satırında.
    /// "Sonra" denenler, seçilmiş bir dosyadan çalışan motorlar (uygulama onları güncellemez) ve doğrulanıp Finder'da
    /// gösterilmiş uygulama sürümü yer almaz.
    var updateBannerItems: [UpdateBannerItem] {
        var items: [UpdateBannerItem] = []
        if case .available(let release) = appUpdateState {
            if case .verified = updateDownloadState {} else { items.append(.app(release)) }
        }
        for kind in EngineKind.allCases {
            guard case .available(let release, let installed) = engineUpdateOutcomes[kind], settings.customEnginePath(kind) == nil else { continue }
            items.append(.engine(release, installed: installed))
        }
        return items.filter { !dismissedUpdateBanners.contains($0.key) }
    }

    /// Kurulmakta olan motor ve sürümü (bant kurulumu o motorun satırında gösterir).
    var installingEngineForBanner: (kind: EngineKind, version: String)? {
        if case .installing(let kind, let version) = engineInstallState { (kind, version) } else { nil }
    }

    /// Satırın ipucundaki açıklama: yüklü sürüm ve, motorlarda, nasıl kurulacağı.
    func updateBannerDetail(_ item: UpdateBannerItem) -> String {
        switch item {
        case .app:
            settings.t(.updateBannerInstalled, AppInfo.version)
        case .engine(let release, let installed):
            ([settings.t(.updateBannerInstalled, installed)] + engineUpdateNotes(release.kind)).joined(separator: " ")
        }
    }

    /// Uygulamanın yeni sürümü imzası doğrulanarak indirilebiliyor mu (Ayarlar › Genel'deki düğmelerle aynı koşul).
    private func canDownloadAndVerify(_ release: AppRelease) -> Bool {
        release.downloadURL != nil && (release.signatureURL != nil || release.checksumsURL != nil)
    }

    func updateBannerActionTitle(_ item: UpdateBannerItem) -> LKey {
        switch item {
        case .app(let release): canDownloadAndVerify(release) ? .appUpdateDownloadAndVerify : .appUpdateDownload
        case .engine: .updateBannerInstall
        }
    }

    /// Satırın düğmesi: motoru kurar; uygulamanın `.dmg`'sini doğrulayarak indirir (ya da sürüm sayfasını açar).
    func performUpdateBannerAction(_ item: UpdateBannerItem) {
        switch item {
        case .engine(let release, _):
            startEngineInstall(release)
        case .app(let release):
            if canDownloadAndVerify(release) {
                Task { await downloadAndVerifyAppUpdate(release: release) }
            } else {
                openAppDownload()
            }
        }
    }

    /// "Sonra": bu sürüm bu oturumda bir daha gösterilmez (sonraki açılışta denetim yine bulursa yeniden görünür).
    func dismissUpdateBanner(_ item: UpdateBannerItem) {
        dismissedUpdateBanners.insert(item.key)
    }
}

// MARK: - Motoru uygulamanın içinden güncelleme (kardeş uygulamalardaki gibi uygulama paketinin içine)

extension AppModel {
    enum EngineInstallState: Equatable {
        case idle
        /// Kurulan motor ve sürümü ("1.76.0").
        case installing(EngineKind, version: String)
    }

    var isInstallingEngineUpdate: Bool { engineInstallState != .idle }

    /// Kurulumu kendi görevinde başlatır: görev iptal edilebilir (`cancelEngineInstall`) ve uygulama kapanırken
    /// durdurulur (`prepareForTermination`).
    func startEngineInstall(_ release: EngineRelease) {
        guard !isInstallingEngineUpdate else { return }
        engineInstallTask = Task { [weak self] in await self?.installEngineUpdate(release) }
    }

    func installEngineUpdate(_ release: EngineRelease) async {
        if release.kind == .rclone { await installRcloneUpdate(release) } else { await buildEngineUpdate(release) }
    }

    /// Süren kurulumu durdurur (Ayarlar › Motorlar'daki Vazgeç): derleme süreci ve alt süreçleri sonlandırılır, paket
    /// değişmez.
    func cancelEngineInstall() {
        engineInstallTask?.cancel()
    }

    /// aria2'nin ya da Transmission'ın bu sürümünü resmî kaynak paketinden bu Mac'te derleyip uygulama paketine kurar
    /// (`EngineSourceInstaller`). Dakikalarca sürer; bu sürede uygulama kullanılmaya devam eder. Seçilen bir motor dosyası
    /// varken çalışmaz. Paket güncellenemiyorsa ya da araçlar eksikse hiçbir şey indirilmez.
    func buildEngineUpdate(_ release: EngineRelease) async {
        let kind = release.kind
        guard EngineSourceInstaller.isBuiltFromSource(kind), settings.customEnginePath(kind) == nil, !isInstallingEngineUpdate else { return }
        engineInstallState = .installing(kind, version: release.version)
        defer { engineInstallState = .idle }
        appLog.info(.update, "Building \(kind.rawValue) \(release.version) from source inside the app"
                    + (oneShotSandbox(for: kind) == nil ? " (the engine's sandbox is off: the build is not sandboxed)" : ""))
        showToast(settings.t(.engineBuilding, kind.displayName, release.version), systemImage: "hammer")
        let build = buildEngineRelease
        let installed: EngineSourceInstaller.Installed
        do {
            installed = try await build(kind, release.version, engineUpdateBundle, oneShotSandbox(for: kind))
        } catch {
            if error is CancellationError || Task.isCancelled {
                appLog.info(.update, "The build of \(kind.rawValue) \(release.version) was cancelled; nothing was installed")
                showToast(settings.t(.engineBuildCancelled, kind.displayName), systemImage: "xmark.circle")
                return
            }
            appLog.error(.update, "\(kind.rawValue) \(release.version) was not installed", detail: "\(error)")
            showAppUpdateAlert(AlertItem(title: settings.t(.engineInstallFailedTitle, kind.displayName),
                                         message: engineInstallFailureText(error, release: release)))
            return
        }
        bundledEngineVersions[kind] = nil
        appLog.info(.update, "\(kind.rawValue) \(installed.version) was built from source and installed into the app bundle; "
                    + "the bundle was signed again")
        await finishEngineInstall(kind, version: installed.version, note: .engineInstallRestartNote)
    }

    /// Kurulumdan sonra: boştaki motor hemen yenisiyle başlar, veri taşıyan motor kesilmez (yeni sürüm bir sonraki
    /// başlatılışında kullanılır); sonuç bir uyarıda gösterilir.
    /// - Parameter version: Motorun bildirdiği biçimde ("v1.76.0", "4.1.5").
    private func finishEngineInstall(_ kind: EngineKind, version: String, note: LKey) async {
        // Kurulan sürümün "yeni sürüm var" satırı artık geçersizdir.
        engineUpdateOutcomes[kind] = nil
        var inUse = false
        if engineStates[kind]?.isRunning == true, !sandboxRestarts.contains(kind), await engineIsIdle(kind) {
            await restartForSandbox(kind, reason: "\(kind.rawValue) was updated from inside the app")
            inUse = engineInfos[kind]?.version == version
        }
        let line = settings.t(inUse ? .engineInstallDone : .engineInstallDoneLater, kind.displayName, version)
        showAppUpdateAlert(AlertItem(title: settings.t(.engineUpdateTitle), message: line + "\n" + settings.t(note)))
    }

    /// Paket güncellenemediğinde (yazılamıyor, ad-hoc imzalı değil) motorun kurulduğu klasör.
    var managedEngineDirectory: URL { supportDirectory.appendingPathComponent(ManagedEngines.folderName, isDirectory: true) }

    /// Ayarlar ve tanılama için: motor yönetilen kopyadan mı çalışır (seçilen dosya her zaman önce gelir).
    func usesManagedEngine(_ kind: EngineKind) -> Bool {
        settings.customEnginePath(kind) == nil && settings.managedEngine(kind) != nil
    }

    /// Motorun çalıştırılacağı dosya: seçilen dosya, yoksa doğrulanmış yönetilen kopya; nil: paketteki motor.
    func enginePathToRun(_ kind: EngineKind) async -> String? {
        if let chosen = settings.customEnginePath(kind), !chosen.isEmpty { return chosen }
        return await usableManagedEngine(kind)?.path
    }

    /// Yönetilen kopya yalnızca özeti kurulduğu andaki kayıtla aynıysa ve paketteki motordan yeniyse kullanılır; değilse
    /// kaldırılır (kullanıcının yazabildiği bir klasördeki program doğrulanmadan çalıştırılmaz). Kopya da kaydı da yoksa
    /// hiçbir şey okunmaz.
    func usableManagedEngine(_ kind: EngineKind) async -> URL? {
        guard kind == .rclone else { return nil }
        let record = settings.managedEngine(kind)
        let file = ManagedEngines.url(for: kind, in: managedEngineDirectory)
        guard record != nil || FileManager.default.fileExists(atPath: file.path) else { return nil }
        let bundled = await bundledEngineVersion(kind)
        // Özet ≈70 MB okur: ana aktörün dışında.
        let choice = await Task.detached { ManagedEngines.evaluate(record: record, file: file, bundledVersion: bundled) }.value
        switch choice {
        case .use(let url):
            return url
        case .none:
            return nil
        case .removeChanged:
            appLog.warning(.engine, "The in-app update copy of \(kind.rawValue) does not match its recorded checksum; "
                           + "it was removed and the bundled engine is used")
            removeManagedEngine(kind)
            return nil
        case .removeNotNewer:
            appLog.info(.engine, "The bundled \(kind.rawValue) is as new as the in-app update copy; the copy was removed")
            removeManagedEngine(kind)
            return nil
        }
    }

    /// Paketteki motorun sürümü (bir kez okunur; paket güncellenince unutulur).
    private func bundledEngineVersion(_ kind: EngineKind) async -> String? {
        if let known = bundledEngineVersions[kind] { return known }
        let version: String?
        if let read = readBundledEngineVersion {
            version = await read(kind)
        } else {
            version = try? await EngineLocator.probe(kind, customPath: nil, sandbox: oneShotSandbox(for: kind)).version
        }
        if let version, !version.isEmpty { bundledEngineVersions[kind] = version }
        return version
    }

    /// Yönetilen kopyayı ve kaydını kaldırır (uygulamanın kendi indirdiği program: kullanıcı verisi değildir).
    func removeManagedEngine(_ kind: EngineKind) {
        try? FileManager.default.removeItem(at: ManagedEngines.url(for: kind, in: managedEngineDirectory))
        settings.setManagedEngine(nil, for: kind)
    }

    /// Ayarlar › Motorlar'daki "Uygulamadakini Kullan": seçilen dosyayı ve yönetilen kopyayı bırakır.
    func usePackagedEngine(_ kind: EngineKind) {
        settings.setCustomEnginePath(nil, for: kind)
        removeManagedEngine(kind)
        restartEngine(kind)
    }

    /// rclone'un bu sürümünü indirir, iki özetle doğrular ve kurar: uygulama paketinin içine (paket yeniden imzalanır),
    /// paket güncellenemiyorsa yönetilen klasöre. rclone boştaysa yeni sürümle yeniden başlatılır; aktarım sürüyorsa
    /// kesilmez, yeni sürüm rclone'un bir sonraki başlatılışında kullanılır. Seçilen bir motor dosyası varken çalışmaz.
    func installRcloneUpdate(_ release: EngineRelease) async {
        guard release.kind == .rclone, settings.customEnginePath(.rclone) == nil, !isInstallingEngineUpdate else { return }
        engineInstallState = .installing(.rclone, version: release.version)
        defer { engineInstallState = .idle }
        appLog.info(.update, "Installing rclone \(release.version) from inside the app")
        showToast(settings.t(.engineInstalling, EngineKind.rclone.displayName, release.version), systemImage: "arrow.down.circle")
        let install = installRcloneRelease
        let installed: RcloneUpdateInstaller.Installed
        do {
            installed = try await install(release.version, managedEngineDirectory, engineUpdateBundle, oneShotSandbox(for: .rclone))
        } catch {
            appLog.error(.update, "rclone \(release.version) was not installed", detail: "\(error)")
            showAppUpdateAlert(AlertItem(title: settings.t(.engineInstallFailedTitle, EngineKind.rclone.displayName),
                                         message: engineInstallFailureText(error, release: release)))
            return
        }
        let note: LKey
        switch installed.place {
        case .bundle:
            // Paketteki motor artık yenisi: önceki bir yönetilen kopya gereksizdir. Çalışan programın diskteki imzası
            // artık başka (`codesign --verify <pid>` tutmaz): izin soruları ve Apple olayları yeniden başlatılana dek
            // eski kimlikle değerlendirilebilir.
            removeManagedEngine(.rclone)
            bundledEngineVersions[.rclone] = nil
            appLog.info(.update, "rclone \(installed.version) was installed into the app bundle; the bundle was signed again")
            note = .engineInstallRestartNote
        case .managed(let refusal):
            settings.setManagedEngine(ManagedEngine(version: installed.version, sha256: installed.sha256), for: .rclone)
            appLog.info(.update, "rclone \(installed.version) was installed in the app's support folder "
                        + "(the app bundle could not be updated: \(refusal.rawValue))")
            note = .engineInstallFallbackNote
        }
        await finishEngineInstall(.rclone, version: installed.version, note: note)
    }

    /// Kurulumun neden yapılmadığı (ayrıntısı günlüktedir).
    func engineInstallFailureText(_ error: Error, release: EngineRelease) -> String {
        let name = release.kind.displayName
        if let error = error as? EngineSourceInstaller.BuildError {
            switch error {
            case .missingTool(.developerTools): return settings.t(.engineInstallErrorTools, name)
            case .missingTool(.cmake): return settings.t(.engineInstallErrorCMake)
            case .bundleRefused, .scriptsMissing: return settings.t(.engineInstallErrorBundle)
            case .buildFailed, .unsupportedEngine: return settings.t(.engineInstallErrorBuild, name)
            }
        }
        // Derleme süresinde bitmedi ya da kum havuzunda başlatılamadı.
        if release.kind != .rclone, error is EngineError { return settings.t(.engineInstallErrorBuild, name) }
        guard let error = error as? RcloneUpdateInstaller.InstallError else {
            return settings.t(.engineInstallErrorOther, name, error.localizedDescription)
        }
        switch error {
        case .digestMissing, .digestMismatch:
            return settings.t(.engineInstallErrorDigest)
        case .invalidVersion, .downloadFailed, .tooLarge:
            return settings.t(.engineInstallErrorDownload)
        case .archiveUnreadable, .notArm64Program:
            return settings.t(.engineInstallErrorArchive, name)
        case .versionMismatch(let found):
            // rclone sürümünü "v" ile bildirir.
            let expected = (release.kind == .rclone ? "v" : "") + release.version
            return settings.t(.engineInstallErrorVersion, expected, found.isEmpty ? "–" : found)
        case .signingFailed:
            return settings.t(.engineInstallErrorSigning, name)
        case .installFailed(let reason):
            return settings.t(.engineInstallErrorOther, name, reason)
        }
    }
}
