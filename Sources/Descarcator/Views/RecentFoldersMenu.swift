// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// Seç… düğmesinin yanındaki son kullanılan klasörler menüsü (madde 515). Liste boşken (ya da tek klasör şu an seçili
/// olansa) düğme soluktur. Bir klasör seçmek Seç… ile seçmek gibidir: kurallardan önce gelir.
struct RecentFoldersMenu: View {
    let settings: AppSettings
    let current: URL
    let identifier: String
    let choose: (URL) -> Void

    var body: some View {
        let folders = settings.recentDownloadFolders.others(than: current)
        Menu {
            ForEach(folders, id: \.self) { path in
                Button(OpenSafety.visibleName((path as NSString).abbreviatingWithTildeInPath)) {
                    choose(URL(fileURLWithPath: path, isDirectory: true))
                }
            }
            Divider()
            Button(settings.t(.recentFoldersClear)) { settings.recentDownloadFolders.clear() }
        } label: {
            Image(systemName: "clock.arrow.circlepath")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(folders.isEmpty)
        .help(settings.t(.recentFoldersTitle))
        .accessibilityLabel(settings.t(.recentFoldersTitle))
        .accessibilityIdentifier(identifier)
    }
}
