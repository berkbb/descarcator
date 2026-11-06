// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// Ayarlar › Aktarımlar › İndirme bitince (madde 24): yerel veriyi doğrulama, bitiş sesi ve arşivleri çıkarma (madde 70). Her motorun neyi
/// doğrulayabildiği notta söylenir; ses bildirimin sesidir, bildirimler kapalıyken seçilemez. Gatekeeper değerlendirmeleri
/// kapalıysa (madde 446) bölüm turuncu bir notla biter.
struct FinishActionsSection: View {
    @Bindable var settings: AppSettings
    /// Gatekeeper değerlendirmeleri kapalı okundu (madde 446): bölümün sonunda turuncu not.
    var gatekeeperOff = false

    var body: some View {
        Section(settings.t(.settingsFinishActions)) {
            Toggle(isOn: $settings.verifyAfterDownload) {
                Text(settings.t(.settingsVerifyAfterDownload))
                Text(settings.t(.settingsVerifyAfterDownloadNote))
            }
            .accessibilityIdentifier("descarcator.settings.verifyAfterDownload")
            Toggle(isOn: $settings.finishSound) {
                Text(settings.t(.settingsFinishSound))
                Text(settings.t(settings.notifyOnFinish ? .settingsFinishSoundNote : .settingsFinishSoundNeedsNotifications))
            }
            .disabled(!settings.notifyOnFinish)
            .accessibilityIdentifier("descarcator.settings.finishSound")
            // Biten arşivler (madde 70): Arhivar'ın Buraya Çıkar'ı ya da türün varsayılan uygulaması.
            Toggle(isOn: $settings.extractArchivesWhenDone) {
                Text(settings.t(.settingsExtractArchives))
                Text(settings.t(.settingsExtractArchivesNote))
            }
            .accessibilityIdentifier("descarcator.settings.extractArchives")
            // Madde 127: Arhivar'ın `revealAfterOperation`'ı gibi.
            Toggle(isOn: $settings.revealAfterDownload) {
                Text(settings.t(.settingsRevealAfterDownload))
                Text(settings.t(.settingsRevealAfterDownloadNote))
            }
            .accessibilityIdentifier("descarcator.settings.revealAfterDownload")
            // Madde 446: karantina işareti Gatekeeper kapalıyken denetime yol açmaz; yalnızca bilgi verilir.
            if gatekeeperOff {
                Label(settings.t(.settingsGatekeeperOff), systemImage: "exclamationmark.shield")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("descarcator.settings.gatekeeperOff")
            }
        }
    }
}
