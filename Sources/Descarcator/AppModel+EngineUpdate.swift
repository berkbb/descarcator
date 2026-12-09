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

    /// Üç motorun kaynak depolarındaki son kararlı sürümü sorar ve sonucu tek bir uyarıda gösterir. Yalnızca kullanıcı
    /// isteyince çalışır (menü öğesi); açılışta kendiliğinden ağa çıkmaz. Denetim hiçbir şey indirmez ya da kurmaz:
    /// rclone'un yeni sürümü uyarıdaki düğmeyle kurulur (`installRcloneUpdate`), aria2 ve Transmission uygulamanın
    /// sürümüyle gelir. Süren bir denetim varken yenisi başlamaz.
    func checkForEngineUpdates() async {
        guard !isCheckingEngineUpdates else { return }
        isCheckingEngineUpdates = true
        defer { isCheckingEngineUpdates = false }
        let fetch = fetchLatestEngineRelease
        var outcomes: [EngineKind: EngineUpdateOutcome] = [:]
        await withTaskGroup(of: (EngineKind, Result<EngineRelease, Error>).self) { group in
            for kind in EngineKind.allCases {
                group.addTask {
                    do { return (kind, .success(try await fetch(kind))) } catch { return (kind, .failure(error)) }
                }
            }
            for await (kind, result) in group {
                switch result {
                case .success(let release):
                    if let installed = installedEngineVersion(kind) {
                        outcomes[kind] = EngineUpdateChecker.isNewer(release, than: installed)
                            ? .available(release, installed: installed) : .upToDate(installed: installed)
                    } else {
                        outcomes[kind] = .latestOnly(release)
                    }
                case .failure(let error):
                    outcomes[kind] = .failed(error.localizedDescription)
                }
            }
        }
        let summary = EngineKind.allCases.map { kind -> String in
            switch outcomes[kind] {
            case .upToDate(let installed): "\(kind.rawValue) up to date (\(installed))"
            case .available(let release, let installed): "\(kind.rawValue) \(release.version) available (installed \(installed))"
            case .latestOnly(let release): "\(kind.rawValue) latest \(release.version) (installed version unknown)"
            case .failed, nil: "\(kind.rawValue) not checked"
            }
        }
        appLog.info(.update, "Engine update check: " + summary.joined(separator: "; "))
        showAppUpdateAlert(engineUpdateAlert(for: outcomes))
    }

    /// Çalışan (ya da en son okunan) motor sürümü; bilinmiyorsa nil.
    func installedEngineVersion(_ kind: EngineKind) -> String? {
        if case .running(let version) = engineStates[kind], !version.isEmpty { return version }
        let version = engineInfos[kind]?.version ?? ""
        return version.isEmpty ? nil : version
    }

    /// Denetimin sonucu: her motor için bir satır; yeni sürüm varsa motorların nasıl yenilendiği ve sürüm sayfaları.
    func engineUpdateAlert(for outcomes: [EngineKind: EngineUpdateOutcome]) -> AlertItem {
        var lines: [String] = []
        var pages: [URL] = []
        for kind in EngineKind.allCases {
            switch outcomes[kind] {
            case .upToDate(let installed):
                lines.append(settings.t(.engineUpdateUpToDate, kind.displayName, installed))
            case .available(let release, let installed):
                lines.append(settings.t(.engineUpdateAvailable, kind.displayName, release.version, installed))
                pages.append(release.pageURL)
            case .latestOnly(let release):
                lines.append(settings.t(.engineUpdateLatest, kind.displayName, release.version))
            case .failed(let message):
                lines.append(settings.t(.engineUpdateFailed, kind.displayName, message))
            case nil:
                break
            }
        }
        // rclone'un yeni sürümü uygulamanın içinden kurulur; seçilen bir dosyayı uygulama güncellemez.
        var installable: EngineRelease?
        var notes: [String] = []
        if case .available(let release, _) = outcomes[.rclone] {
            if settings.customEnginePath(.rclone) != nil {
                notes.append(settings.t(.engineUpdateCustomNote))
            } else {
                installable = release
                notes.append(settings.t(.engineInstallNote))
            }
        }
        if [EngineKind.aria2, .transmission].contains(where: { if case .available = outcomes[$0] { true } else { false } }) {
            notes.append(settings.t(.engineUpdateNote))
        }
        if !notes.isEmpty { lines.append("\n" + notes.joined(separator: "\n")) }
        var item = AlertItem(title: settings.t(.engineUpdateTitle), message: lines.joined(separator: "\n"))
        guard !pages.isEmpty else { return item }
        let openPages: () -> Void = { [weak self] in pages.forEach { self?.openURL($0) } }
        item.cancelTitle = settings.t(.buttonClose)
        if let installable, !isInstallingEngineUpdate {
            item.actionTitle = settings.t(.engineInstallButton, installable.version)
            item.action = { [weak self] in Task { await self?.installRcloneUpdate(installable) } }
            item.secondaryTitle = settings.t(.engineUpdateOpenPages)
            item.secondaryAction = openPages
        } else {
            item.actionTitle = settings.t(.engineUpdateOpenPages)
            item.action = openPages
        }
        return item
    }
}

// MARK: - rclone'u uygulamanın içinden güncelleme (kardeş uygulamalardaki gibi uygulama paketinin içine)

extension AppModel {
    enum EngineInstallState: Equatable {
        case idle
        /// Kurulan sürüm ("1.76.0").
        case installing(version: String)
    }

    var isInstallingEngineUpdate: Bool { engineInstallState != .idle }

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
        engineInstallState = .installing(version: release.version)
        defer { engineInstallState = .idle }
        appLog.info(.update, "Installing rclone \(release.version) from inside the app")
        showToast(settings.t(.engineInstalling, release.version), systemImage: "arrow.down.circle")
        let install = installRcloneRelease
        let installed: RcloneUpdateInstaller.Installed
        do {
            installed = try await install(release.version, managedEngineDirectory, engineUpdateBundle, oneShotSandbox(for: .rclone))
        } catch {
            appLog.error(.update, "rclone \(release.version) was not installed", detail: "\(error)")
            showAppUpdateAlert(AlertItem(title: settings.t(.engineInstallFailedTitle), message: engineInstallFailureText(error, release: release)))
            return
        }
        var lines: [String] = []
        switch installed.place {
        case .bundle:
            // Paketteki motor artık yenisi: önceki bir yönetilen kopya gereksizdir.
            removeManagedEngine(.rclone)
            bundledEngineVersions[.rclone] = nil
            appLog.info(.update, "rclone \(installed.version) was installed into the app bundle; the bundle was signed again")
        case .managed(let refusal):
            settings.setManagedEngine(ManagedEngine(version: installed.version, sha256: installed.sha256), for: .rclone)
            appLog.info(.update, "rclone \(installed.version) was installed in the app's support folder "
                        + "(the app bundle could not be updated: \(refusal.rawValue))")
        }
        // Boştaki rclone hemen yenisiyle başlar; veri taşıyan rclone kesilmez.
        var inUse = false
        if engineStates[.rclone]?.isRunning == true, !sandboxRestarts.contains(.rclone), await engineIsIdle(.rclone) {
            await restartForSandbox(.rclone, reason: "rclone was updated from inside the app")
            inUse = engineInfos[.rclone]?.version == installed.version
        }
        lines.append(settings.t(inUse ? .engineInstallDone : .engineInstallDoneLater, installed.version))
        switch installed.place {
        // Çalışan programın diskteki imzası artık başka (`codesign --verify <pid>` tutmaz): izin soruları ve Apple
        // olayları yeniden başlatılana dek eski kimlikle değerlendirilebilir.
        case .bundle: lines.append(settings.t(.engineInstallRestartNote))
        case .managed: lines.append(settings.t(.engineInstallFallbackNote))
        }
        showAppUpdateAlert(AlertItem(title: settings.t(.engineUpdateTitle), message: lines.joined(separator: "\n")))
    }

    /// Kurulumun neden yapılmadığı (ayrıntısı günlüktedir).
    func engineInstallFailureText(_ error: Error, release: EngineRelease) -> String {
        guard let error = error as? RcloneUpdateInstaller.InstallError else {
            return settings.t(.engineInstallErrorOther, error.localizedDescription)
        }
        switch error {
        case .digestMissing, .digestMismatch:
            return settings.t(.engineInstallErrorDigest)
        case .invalidVersion, .downloadFailed, .tooLarge:
            return settings.t(.engineInstallErrorDownload)
        case .archiveUnreadable, .notArm64Program:
            return settings.t(.engineInstallErrorArchive)
        case .versionMismatch(let found):
            return settings.t(.engineInstallErrorVersion, "v" + release.version, found.isEmpty ? "–" : found)
        case .signingFailed:
            return settings.t(.engineInstallErrorSigning)
        case .installFailed(let reason):
            return settings.t(.engineInstallErrorOther, reason)
        }
    }
}
