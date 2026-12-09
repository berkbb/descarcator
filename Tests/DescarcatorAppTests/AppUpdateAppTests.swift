// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Uygulama güncellemesinin model ve Ayarlar tarafı (Verificator'dan uyarlandı): denetimin durumları ve uyarıları, indirme
/// ve doğrulama sonucu, açılışta denetleme seçeneği, menü öğesi ve Ayarlar bölümü. Ağa çıkmaz, pencere açmaz, motor gerekmez.
@Suite(.serialized)
@MainActor
struct AppUpdateAppTests {
    let store: TestDefaults
    let directory: URL
    let settings: AppSettings
    let model: AppModel
    static let base = "https://github.com/berkbb/descarcator/releases"

    init() throws {
        _ = NSApplication.shared
        store = try TestDefaults("DescarcatorAppUpdateTests")
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
        let support = directory.appendingPathComponent("support", isDirectory: true)
        model = AppModel(settings: settings, supportDirectory: support,
                         keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")),
                         appLog: AppLog(directory: directory.appendingPathComponent("logs", isDirectory: true)))
        // Varsayılan çağrılar ağa çıkar ve pencere açar: testte hiçbiri kalmaz.
        model.fetchLatestAppRelease = { throw URLError(.notConnectedToInternet) }
        model.downloadVerifiedAppUpdate = { _ in throw URLError(.notConnectedToInternet) }
        model.showAppUpdateAlert = { _ in }
        model.openURL = { _ in }
        model.revealInFinder = { _ in }
    }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
        store.remove()
    }

    private func release(_ version: String, signature: Bool = true, checksums: Bool = true, download: Bool = true) -> AppRelease {
        let name = "Descarcator-\(version).dmg"
        return AppRelease(version: version, pageURL: URL(string: "\(Self.base)/tag/v\(version)")!,
                          downloadURL: download ? URL(string: "\(Self.base)/download/v\(version)/\(name)") : nil,
                          signatureURL: signature ? URL(string: "\(Self.base)/download/v\(version)/\(name).sig") : nil,
                          checksumsURL: checksums ? URL(string: "\(Self.base)/download/v\(version)/SHA256SUMS.txt") : nil)
    }

    @Test func aCheckEndsInTheStateItsAnswerNamesAndOnlyAnInteractiveOneShowsAnAlert() async {
        defer { cleanUp() }
        var alerts: [AlertItem] = []
        model.showAppUpdateAlert = { alerts.append($0) }
        #expect(model.appUpdateState == .idle && model.appUpdateAlert(for: .idle) == nil && model.appUpdateAlert(for: .checking) == nil)

        let newer = release("999.0.0")
        model.fetchLatestAppRelease = { newer }
        await model.checkForAppUpdate(interactive: false)
        #expect(model.appUpdateState == .available(newer))
        #expect(alerts.isEmpty, "açılıştaki denetim uyarı göstermez")

        await model.checkForAppUpdate(interactive: true)
        #expect(alerts.count == 1)
        #expect(alerts.last?.title == settings.t(.appUpdateAvailableTitle))
        #expect(alerts.last?.message == settings.t(.appUpdateAvailable, "999.0.0", AppInfo.version))
        #expect(alerts.last?.actionTitle == settings.t(.appUpdateDownloadAndVerify))
        #expect(alerts.last?.secondaryTitle == settings.t(.appUpdateOpenInBrowser))
        #expect(alerts.last?.cancelTitle == settings.t(.buttonClose))

        // Doğrulanabilir dosyası olmayan sürüm yalnızca tarayıcıda açılır.
        let pageOnly = release("999.0.0", signature: false, checksums: false, download: false)
        let pageAlert = model.appUpdateAlert(for: .available(pageOnly))
        #expect(pageAlert?.actionTitle == settings.t(.appUpdateDownload) && pageAlert?.secondaryTitle == nil)
        var opened: [URL] = []
        model.openURL = { opened.append($0) }
        model.fetchLatestAppRelease = { pageOnly }
        await model.checkForAppUpdate(interactive: false)
        pageAlert?.action?()
        #expect(opened == [pageOnly.pageURL])

        let same = release(AppInfo.version)
        model.fetchLatestAppRelease = { same }
        await model.checkForAppUpdate(interactive: true)
        #expect(model.appUpdateState == .upToDate)
        #expect(alerts.last?.title == settings.t(.appUpdateUpToDateTitle) && alerts.last?.actionTitle == nil)
        #expect(alerts.last?.message == settings.t(.appUpdateUpToDate, AppInfo.version))

        model.fetchLatestAppRelease = { throw AppUpdateChecker.CheckError.noReleases }
        await model.checkForAppUpdate(interactive: true)
        #expect(model.appUpdateState == .noReleases)
        #expect(alerts.last?.title == settings.t(.appUpdateNoReleasesTitle))
        #expect(alerts.last?.message == settings.t(.appUpdateNoReleases, AppInfo.version))

        model.fetchLatestAppRelease = { throw AppUpdateChecker.CheckError.badResponse(500) }
        await model.checkForAppUpdate(interactive: true)
        guard case .failed = model.appUpdateState else {
            Issue.record("beklenen: failed, bulunan: \(model.appUpdateState)")
            return
        }
        #expect(alerts.last?.title == settings.t(.appUpdateFailedTitle))
        #expect(alerts.count == 4)
    }

    @Test func aVerifiedDownloadIsShownInFinderAndAFailureSaysWhy() async {
        defer { cleanUp() }
        var revealed: [URL] = []
        var opened: [URL] = []
        model.revealInFinder = { revealed.append($0) }
        model.openURL = { opened.append($0) }
        let newer = release("999.0.0")

        // Bilinen bir sürüm yokken indirme başlamaz.
        await model.downloadAndVerifyAppUpdate()
        #expect(model.updateDownloadState == .idle)

        let file = directory.appendingPathComponent("Descarcator-999.0.0.dmg")
        let verified = VerifiedUpdateResult(fileURL: file, sha256: String(repeating: "ab", count: 32), signatureVerified: true, checksumVerified: true)
        var requested: [AppRelease] = []
        model.downloadVerifiedAppUpdate = { requested.append($0); return verified }
        model.fetchLatestAppRelease = { newer }
        await model.checkForAppUpdate(interactive: false)
        await model.downloadAndVerifyAppUpdate()
        #expect(requested == [newer])
        #expect(model.updateDownloadState == .verified(verified))
        #expect(revealed == [file])
        model.openVerifiedUpdate(file)
        model.revealVerifiedUpdate(file)
        #expect(opened == [file] && revealed == [file, file])

        // İmzasız sürüm: kullanıcının dilindeki açıklama; başka hatalar kendi iletileriyle.
        model.downloadVerifiedAppUpdate = { _ in throw AppUpdateChecker.VerifiedDownloadError.missingSignature }
        await model.downloadAndVerifyAppUpdate(release: newer)
        #expect(model.updateDownloadState == .failed(settings.t(.appUpdateMissingSignature)))
        model.downloadVerifiedAppUpdate = { _ in throw AppUpdateChecker.VerifiedDownloadError.signatureInvalid }
        await model.downloadAndVerifyAppUpdate(release: newer)
        #expect(model.updateDownloadState == .failed("Ed25519 signature verification failed."))
        #expect(revealed.count == 2, "doğrulanmayan dosya gösterilmez")

        // Tarayıcıda Aç dosyanın (yoksa sayfanın) adresini açar.
        opened = []
        model.openAppDownload()
        #expect(opened == [newer.downloadURL])
        // Tüm Ayarları Sıfırla indirme durumunu da temizler (Verificator'daki gibi).
        model.resetAllSettings()
        #expect(model.updateDownloadState == .idle)
    }

    /// Açılışta denetleme varsayılan olarak kapalıdır (uygulama kendiliğinden GitHub'a bağlanmaz), eski ayarlarla uyumludur,
    /// kalıcıdır ve Tüm Ayarları Sıfırla onu kapatır.
    @Test func checkingAtLaunchIsOffByDefaultPersistsAndResets() throws {
        defer { cleanUp() }
        #expect(!settings.checkUpdatesAtLaunch && !settings.updateConsentAsked)
        #expect(AppSettings.storedKeys.contains("checkUpdatesAtLaunch") && AppSettings.storedKeys.contains("updateConsentAsked"))
        settings.checkUpdatesAtLaunch = true
        settings.updateConsentAsked = true
        let reopened = AppSettings(defaults: store.defaults, bundle: .main)
        #expect(reopened.checkUpdatesAtLaunch && reopened.updateConsentAsked)
        reopened.resetAll()
        #expect(!reopened.checkUpdatesAtLaunch && !reopened.updateConsentAsked)
        #expect(store.defaults.object(forKey: "checkUpdatesAtLaunch") == nil)

        let sources = packageRoot.appendingPathComponent("Sources/Descarcator", isDirectory: true)
        let app = try String(contentsOf: sources.appendingPathComponent("DescarcatorApp.swift"), encoding: .utf8)
        #expect(app.contains("Button(settings.t(.menuCheckAppUpdates)) {\n                Task { await model.checkForAppUpdate(interactive: true) }"))
        let launch = try String(contentsOf: sources.appendingPathComponent("AppModel.swift"), encoding: .utf8)
        #expect(launch.contains("if settings.checkUpdatesAtLaunch {\n            Task { await checkForUpdatesAtLaunch() }"))
        let update = try String(contentsOf: sources.appendingPathComponent("AppModel+AppUpdate.swift"), encoding: .utf8)
        #expect(update.contains("await checkForAppUpdate(interactive: false)"))
        let general = try String(contentsOf: sources.appendingPathComponent("Views/SettingsView.swift"), encoding: .utf8)
        #expect(general.contains("AppUpdateSection(model: model, settings: settings)"))
        #expect(AppLog.Category.update.titleKey == .appLogCategoryUpdate)
    }

    /// Ayarlar bölümü her durumda ve her dilde çizilir; metinleri üç dilde ayrıdır ve uygulamanın adını taşır.
    @Test func theSettingsSectionRendersEveryStateInEveryLanguage() async {
        defer { cleanUp() }
        let newer = release("999.0.0")
        let file = directory.appendingPathComponent("Descarcator-999.0.0.dmg")
        let both = VerifiedUpdateResult(fileURL: file, sha256: String(repeating: "ab", count: 32), signatureVerified: true, checksumVerified: true)
        let signatureOnly = VerifiedUpdateResult(fileURL: file, sha256: both.sha256, signatureVerified: true, checksumVerified: false)
        let states: [(AppModel.AppUpdateState, AppModel.UpdateDownloadState)] = [
            (.idle, .idle), (.checking, .idle), (.available(newer), .downloading), (.available(newer), .verified(both)),
            (.available(newer), .verified(signatureOnly)), (.available(release("999.0.0", signature: false, checksums: false)), .idle),
            (.available(newer), .failed("x")), (.upToDate, .idle), (.noReleases, .idle), (.failed("x"), .idle),
        ]
        for language in AppLanguage.allCases where language.nativeName != nil {
            settings.language = language
            #expect(settings.t(.appUpdateUpToDate, "1.0.0").contains("Descarcator"))
            #expect(settings.t(.appUpdateVerifiedSuccess, "abc", "f.dmg").contains("f.dmg"))
            for (check, download) in states {
                model.appUpdateState = check
                model.updateDownloadState = download
                let host = NSHostingView(rootView: Form { AppUpdateSection(model: model, settings: settings) }.formStyle(.grouped)
                    .environment(model).environment(settings))
                host.frame = NSRect(x: 0, y: 0, width: 600, height: 420)
                host.layoutSubtreeIfNeeded()
                #expect(host.fittingSize.height > 0, "\(language) \(check) \(download)")
            }
        }
        let titles = Set(["tr", "en", "ro"].map { settings.strings.string(.appUpdateSection, language: $0) })
        #expect(titles.count == 3)
    }
}
