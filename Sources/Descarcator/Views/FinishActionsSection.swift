// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import SwiftUI

/// Ayarlar › Aktarımlar › İndirme bitince (madde 24): yerel veriyi doğrulama ve bitiş sesi. Her motorun neyi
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
        }
    }
}
