// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// Ana pencerenin üstündeki güncelleme bandı (Arhivar, Copiator ve Curatare'deki gibi): açılıştaki sessiz denetimin ya da
/// menüdeki denetimin bulduğu yeni Descarcator sürümü ve her motorun yeni sürümü yalnızca Ayarlar'da kalmaz. Uygulamanın
/// ve her motorun kendi satırı ve kendi düğmesi vardır (`AppModel.updateBannerItems`); ✕ ("Sonra") o sürümü bu oturumda
/// gizler. Kurulan motorun satırı kurulumu gösterir. Her satır tek satırdır (tam metin ipucunda): bandın yüksekliği
/// genişliğe bağlı değildir ve en dar içerik genişliğine sığar (`NotificationPermissionBanner` gibi).
struct UpdateBanner: View {
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        let items = model.updateBannerItems
        let installing = model.installingEngineForBanner
        if !items.isEmpty || installing != nil {
            VStack(spacing: 0) {
                // "Sonra" denmiş ya da uyarıdan başlatılmış bir kurulum da burada görünür.
                if let installing, !items.contains(where: { $0.engineKind == installing.kind }) {
                    installRow(installing.kind, version: installing.version)
                }
                ForEach(items) { item in
                    if let installing, item.engineKind == installing.kind {
                        installRow(installing.kind, version: installing.version)
                    } else {
                        row(item)
                    }
                }
                Divider()
            }
            .background(Color.accentColor.opacity(0.12))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("descarcator.update.banner")
        }
    }

    @ViewBuilder
    private func row(_ item: AppModel.UpdateBannerItem) -> some View {
        let title = settings.t(.updateBannerTitle, item.name, item.version)
        let action = settings.t(model.updateBannerActionTitle(item))
        HStack(spacing: 8) {
            if item.isApp, model.updateDownloadState == .downloading {
                ProgressView().controlSize(.small)
                line(settings.t(.appUpdateDownloading), help: settings.t(.appUpdateDownloading))
            } else {
                if item.isApp, case .failed(let detail) = model.updateDownloadState {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    line(detail, help: detail)
                } else {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    line(title, help: title + "\n" + model.updateBannerDetail(item))
                }
                Button(settings.t(item.isApp ? .updateBannerDownload : .updateBannerInstall)) { model.performUpdateBannerAction(item) }
                    .buttonStyle(.glassProminent)
                    .disabled(!item.isApp && model.isInstallingEngineUpdate)
                    .help(action)
                    .accessibilityLabel(action + ": " + title)
                    .accessibilityIdentifier("descarcator.update.banner.install." + item.id)
                Button(settings.t(.permissionLater), systemImage: "xmark") { model.dismissUpdateBanner(item) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .help(settings.t(.permissionLater))
                    .accessibilityIdentifier("descarcator.update.banner.later." + item.id)
            }
        }
        .controlSize(.small)
        .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func installRow(_ kind: EngineKind, version: String) -> some View {
        let building = EngineSourceInstaller.isBuiltFromSource(kind)
        let text = settings.t(building ? .engineBuilding : .engineInstalling, kind.displayName, version)
        return HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            line(text, help: text)
            // Derleme dakikalarca sürer ve durdurulabilir (Ayarlar › Motorlar'daki Vazgeç ile aynı).
            if building {
                Button(settings.t(.buttonCancel)) { model.cancelEngineInstall() }
                    .buttonStyle(.glass)
            }
        }
        .controlSize(.small)
        .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func line(_ text: String, help: String) -> some View {
        Text(text)
            .font(.callout)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(help)
    }
}
