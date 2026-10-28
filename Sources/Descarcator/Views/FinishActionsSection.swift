// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import SwiftUI

/// Ayarlar › Aktarımlar › İndirme bitince (madde 24): yerel veriyi doğrulama, bitiş sesi ve arşivleri çıkarma (madde 70). Her motorun neyi
/// doğrulayabildiği notta söylenir; ses bildirimin sesidir, bildirimler kapalıyken seçilemez.
struct FinishActionsSection: View {
    @Bindable var settings: AppSettings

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
        }
    }
}
