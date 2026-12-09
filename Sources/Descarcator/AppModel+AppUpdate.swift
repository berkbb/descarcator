// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import Foundation

// MARK: - Güncelleme denetimi ve kriptografik doğrulama (Ed25519 + SHA-256; Verificator'dan uyarlandı)

extension AppModel {
    enum AppUpdateState: Equatable {
        case idle
        case checking
        case available(AppRelease)
        case upToDate
        case noReleases
        case failed(String)
    }

    enum UpdateDownloadState: Equatable {
        case idle
        case downloading
        case verified(VerifiedUpdateResult)
        case failed(String)
    }

    /// GitHub'daki son sürümü sorar. `interactive`: sonuç bir uyarıyla da gösterilir (menü öğesi ve Ayarlar'daki düğme);
    /// açılıştaki denetim yalnızca durumu günceller. Süren bir denetim varken yenisi başlamaz, onun sonucu beklenir.
    func checkForAppUpdate(interactive: Bool) async {
        if appUpdateState == .checking {
            if let task = activeUpdateCheckTask, interactive {
                presentUpdateAlert(for: await task.value)
            }
            return
        }
        let checkTask = Task<AppUpdateState, Never> { [weak self] in
            guard let self else { return .idle }
            self.appUpdateState = .checking
            let finalState: AppUpdateState
            do {
                let release = try await self.fetchLatestAppRelease()
                if AppUpdateChecker.isNewer(release.version, than: AppInfo.version) {
                    finalState = .available(release)
                    self.appLog.info(.update, "Update available: \(release.version)")
                } else {
                    finalState = .upToDate
                    self.appLog.info(.update, "App is up to date (\(AppInfo.version))")
                }
            } catch AppUpdateChecker.CheckError.noReleases {
                finalState = .noReleases
                self.appLog.warning(.update, "No GitHub releases published yet")
            } catch {
                finalState = .failed(error.localizedDescription)
                self.appLog.warning(.update, "Update check failed", detail: error.localizedDescription)
            }
            self.appUpdateState = finalState
            return finalState
        }
        activeUpdateCheckTask = checkTask
        let resultState = await checkTask.value
        activeUpdateCheckTask = nil
        if interactive { presentUpdateAlert(for: resultState) }
    }

    func presentUpdateAlert(for state: AppUpdateState) {
        guard let item = appUpdateAlert(for: state) else { return }
        showAppUpdateAlert(item)
    }

    /// Denetimin sonucunu anlatan uyarı; süren ya da hiç yapılmamış denetim için nil.
    func appUpdateAlert(for state: AppUpdateState) -> AlertItem? {
        switch state {
        case .available(let release):
            var item = AlertItem(title: settings.t(.appUpdateAvailableTitle),
                                 message: settings.t(.appUpdateAvailable, release.version, AppInfo.version))
            item.cancelTitle = settings.t(.buttonClose)
            if release.downloadURL != nil && (release.signatureURL != nil || release.checksumsURL != nil) {
                item.actionTitle = settings.t(.appUpdateDownloadAndVerify)
                item.action = { [weak self] in Task { await self?.downloadAndVerifyAppUpdate(release: release) } }
                item.secondaryTitle = settings.t(.appUpdateOpenInBrowser)
                item.secondaryAction = { [weak self] in self?.openAppDownload() }
            } else {
                item.actionTitle = settings.t(.appUpdateDownload)
                item.action = { [weak self] in self?.openAppDownload() }
            }
            return item
        case .upToDate:
            return AlertItem(title: settings.t(.appUpdateUpToDateTitle), message: settings.t(.appUpdateUpToDate, AppInfo.version))
        case .noReleases:
            return AlertItem(title: settings.t(.appUpdateNoReleasesTitle), message: settings.t(.appUpdateNoReleases, AppInfo.version))
        case .failed(let message):
            return AlertItem(title: settings.t(.appUpdateFailedTitle), message: message)
        case .idle, .checking:
            return nil
        }
    }

    /// Uyarıyı uygulama düzeyinde gösterir: menü öğesi ana pencere kapalıyken de çalışır (ana pencerenin uyarı sırası
    /// yalnızca o pencerede görünür).
    static func runAppUpdateAlert(_ item: AlertItem) {
        NSApplication.shared.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = item.title
        alert.informativeText = item.message
        guard let actionTitle = item.actionTitle, let action = item.action else {
            alert.addButton(withTitle: AppSettings.shared.t(.buttonOK))
            alert.runModal()
            return
        }
        alert.addButton(withTitle: actionTitle)
        if let secondaryTitle = item.secondaryTitle { alert.addButton(withTitle: secondaryTitle) }
        alert.addButton(withTitle: item.cancelTitle ?? AppSettings.shared.t(.buttonCancel))
        switch alert.runModal() {
        case .alertFirstButtonReturn: action()
        case .alertSecondButtonReturn where item.secondaryTitle != nil: item.secondaryAction?()
        default: item.cancelAction?()
        }
    }

    // MARK: Açılıştaki denetim ve izni (Arhivar, Copiator ve Curatare'deki mantık)

    /// Açılıştaki sessiz denetim: önce üç motor, sonra uygulama. Yalnızca kullanıcı izin verdiyse çalışır; uyarı
    /// göstermez, sonuçlar Ayarlar › Motorlar ve Ayarlar › Genel › Uygulama Güncellemeleri'nde görünür.
    func checkForUpdatesAtLaunch() async {
        for kind in EngineKind.allCases { await checkForEngineUpdate(kind, interactive: false) }
        await checkForAppUpdate(interactive: false)
    }

    /// İlk açılışta, GitHub'a bağlanmadan önce bir kez izin ister. Ana pencere açılışı bitince çağırır; soru yalnızca
    /// kullanıcı seçeneği hiç değiştirmediyse ve açılış başka bir sayfa açmadıysa (`updateConsentPending`) gösterilir.
    func presentUpdateConsentIfPending() {
        guard updateConsentPending, !settings.updateConsentAsked else { return }
        updateConsentPending = false
        let engines = EngineKind.allCases.map(\.displayName).joined(separator: ", ")
        var item = AlertItem(title: settings.t(.consentTitle),
                             message: settings.t(.consentMessage, engines, settings.t(.settingsGeneral)))
        item.actionTitle = settings.t(.consentAllow)
        item.action = { [weak self] in self?.respondToUpdateConsent(true) }
        item.cancelTitle = settings.t(.consentDeny)
        item.cancelAction = { [weak self] in self?.respondToUpdateConsent(false) }
        showAppUpdateAlert(item)
    }

    /// İzin sorusunun yanıtı: bir daha sorulmaz; izin verildiyse ilk denetim hemen yapılır.
    func respondToUpdateConsent(_ allow: Bool) {
        settings.checkUpdatesAtLaunch = allow
        settings.updateConsentAsked = true
        guard allow else { return }
        Task { await checkForUpdatesAtLaunch() }
    }

    func openAppDownload() {
        guard case .available(let release) = appUpdateState else { return }
        openURL(release.downloadURL ?? release.pageURL)
    }

    /// Sürümü indirir ve doğrular (Ed25519 imzası zorunlu); doğrulanan dosya İndirilenler klasöründe Finder'da gösterilir.
    func downloadAndVerifyAppUpdate(release: AppRelease? = nil) async {
        let target: AppRelease?
        if let release {
            target = release
        } else if case .available(let available) = appUpdateState {
            target = available
        } else {
            target = nil
        }
        guard let target else { return }
        guard updateDownloadState != .downloading else { return }
        updateDownloadState = .downloading

        do {
            let result = try await downloadVerifiedAppUpdate(target)
            updateDownloadState = .verified(result)
            revealInFinder(result.fileURL)
        } catch {
            let detail = (error as? AppUpdateChecker.VerifiedDownloadError) == .missingSignature
                ? settings.t(.appUpdateMissingSignature)
                : error.localizedDescription
            updateDownloadState = .failed(detail)
            appLog.error(.update, "Update download or cryptographic verification failed", detail: detail)
        }
    }

    func openVerifiedUpdate(_ fileURL: URL) {
        openURL(fileURL)
    }

    func revealVerifiedUpdate(_ fileURL: URL) {
        revealInFinder(fileURL)
    }
}
