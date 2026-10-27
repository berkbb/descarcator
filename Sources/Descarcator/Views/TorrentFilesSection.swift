// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import SwiftUI

/// Ayarlar › Torrentler › Torrent dosyaları: izleme klasörü (madde 19) ve eklenen .torrent dosyalarını Çöp Sepeti'ne
/// taşıma (madde 27).
struct TorrentFilesSection: View {
    let model: AppModel
    @Bindable var settings: AppSettings

    var body: some View {
        Section(settings.t(.settingsTorrentFiles)) {
            Toggle(isOn: Binding(get: { settings.watchFolder != nil }, set: { on in
                if !on {
                    model.setWatchFolder(nil)
                } else if let url = TorrentPanels.chooseFolder(settings: settings, current: settings.downloadDirectory) {
                    model.setWatchFolder(url)
                }
            })) {
                Text(settings.t(.settingsWatchFolder))
                Text(settings.t(.settingsWatchFolderNote))
            }
            .accessibilityIdentifier("descarcator.settings.watchFolder")
            if let folder = settings.watchFolder {
                LabeledContent(settings.t(.settingsWatchFolderPath)) {
                    HStack {
                        Text(OpenSafety.visibleName(folder.path))
                            .lineLimit(1)
                            .truncationMode(.head)
                            .help(folder.path)
                        Button(settings.t(.buttonChoose)) {
                            if let url = TorrentPanels.chooseFolder(settings: settings, current: folder) { model.setWatchFolder(url) }
                        }
                    }
                }
                if model.watchFolderUnavailable {
                    Label(settings.t(.settingsWatchFolderUnavailable), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .lineLimit(3)
                }
            }
            Toggle(isOn: $settings.trashAddedTorrentFiles) {
                Text(settings.t(.settingsTrashTorrentFiles))
                Text(settings.t(.settingsTrashTorrentFilesNote))
            }
            .accessibilityIdentifier("descarcator.settings.trashTorrentFiles")
        }
    }
}
