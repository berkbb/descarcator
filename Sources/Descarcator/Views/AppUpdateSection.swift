// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// Ayarlar › Genel › Uygulama Güncellemeleri (Verificator'dan uyarlandı): yüklü sürüm, GitHub'daki son sürümün denetimi,
/// Ed25519 ile doğrulanan indirme ve açılışta denetleme seçeneği (varsayılan kapalı).
struct AppUpdateSection: View {
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        @Bindable var settings = settings
        Section(settings.t(.appUpdateSection)) {
            LabeledContent(settings.t(.appUpdateVersion), value: "\(AppInfo.version) (\(AppInfo.build))")
            appUpdateStatus
            // Üç düğme dar pencerede ya da uzun çevirilerde tek satıra sığmazsa alt alta dizilir.
            ViewThatFits(in: .horizontal) {
                HStack { actions }
                VStack(alignment: .leading) { actions }
            }
            updateDownloadStatus
            Toggle(settings.t(.updateAutoCheck), isOn: $settings.checkUpdatesAtLaunch)
                .onChange(of: settings.checkUpdatesAtLaunch) { settings.updateConsentAsked = true }
                .accessibilityIdentifier("descarcator.settings.update.auto")
        }
    }

    @ViewBuilder private var actions: some View {
        Button(settings.t(.updateCheck)) {
            Task { await model.checkForAppUpdate(interactive: true) }
        }
        .disabled(model.appUpdateState == .checking)
        .accessibilityIdentifier("descarcator.settings.update.check")

        if case .available(let release) = model.appUpdateState {
            if release.downloadURL != nil && (release.signatureURL != nil || release.checksumsURL != nil) {
                Button(settings.t(.appUpdateDownloadAndVerify)) {
                    Task { await model.downloadAndVerifyAppUpdate(release: release) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.updateDownloadState == .downloading)

                Button(settings.t(.appUpdateOpenInBrowser)) { model.openAppDownload() }
            } else {
                Button(settings.t(.appUpdateDownload)) { model.openAppDownload() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    @ViewBuilder private var appUpdateStatus: some View {
        switch model.appUpdateState {
        case .idle:
            EmptyView()
        case .checking:
            Label { Text(settings.t(.updateChecking)) } icon: { ProgressView().controlSize(.small) }
        case .available(let release):
            Label(settings.t(.appUpdateAvailable, release.version, AppInfo.version), systemImage: "arrow.down.circle.fill")
                .foregroundStyle(.tint)
        case .upToDate:
            Label(settings.t(.appUpdateUpToDate, AppInfo.version), systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .noReleases:
            Label(settings.t(.appUpdateNoReleases, AppInfo.version), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }

    @ViewBuilder private var updateDownloadStatus: some View {
        switch model.updateDownloadState {
        case .idle:
            EmptyView()
        case .downloading:
            Label { Text(settings.t(.appUpdateDownloading)) } icon: { ProgressView().controlSize(.small) }
        case .verified(let result):
            VStack(alignment: .leading, spacing: 6) {
                Label(settings.t(result.successMessageKey, String(result.sha256.prefix(12)), result.fileURL.lastPathComponent),
                      systemImage: "checkmark.seal.fill")
                    .font(.footnote)
                    .foregroundStyle(.green)
                    .textSelection(.enabled)

                HStack(spacing: 8) {
                    Button(settings.t(.appUpdateOpenInstaller), systemImage: "arrow.up.forward.app") {
                        model.openVerifiedUpdate(result.fileURL)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button(settings.t(.buttonShowInFinder), systemImage: "folder") {
                        model.revealVerifiedUpdate(result.fileURL)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        case .failed(let message):
            Label(settings.t(.appUpdateVerifyFailed, message), systemImage: "xmark.octagon.fill")
                .font(.footnote)
                .foregroundStyle(.red)
        }
    }
}
