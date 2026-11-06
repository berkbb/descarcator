// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// Geçmişte bir bağlantı ve klasör (madde 52): tıklanınca tarayıcıda o klasörde açılır.
struct HistoryRow: View {
    let entry: ConnectionHistory.Entry
    let model: AppModel
    let settings: AppSettings
    /// Madde 134: üzerindeyken ⌫ satırı kaldırır.
    var removeKey: RecentRemovalKey?

    var body: some View {
        Button {
            model.openHistoryEntry(entry)
        } label: {
            Label(HistoryRow.title(entry), systemImage: "clock")
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .buttonStyle(.borderless)
        .help(OpenSafety.visibleName(entry.remote + ":" + entry.path))
        .disabled(model.engineStates[.rclone]?.isRunning != true)
        .accessibilityIdentifier("descarcator.sidebar.recent")
        .onHover { inside in
            guard let removeKey else { return }
            if inside { removeKey.hovered = entry } else if removeKey.hovered == entry { removeKey.hovered = nil }
        }
        .contextMenu {
            Button(settings.t(.historyRemove), systemImage: "minus.circle") { model.removeHistoryEntry(entry) }
            Button(settings.t(.historyClear), systemImage: "trash") { model.clearHistory() }
        }
    }

    /// "bağlantı" ya da "bağlantı › klasör" (klasörün yalnızca son bileşeni; tam yol ipucunda).
    static func title(_ entry: ConnectionHistory.Entry) -> String {
        let name = OpenSafety.visibleName(entry.remote)
        let folder = RemotePath.lastComponent(entry.path)
        return folder.isEmpty ? name : name + " › " + OpenSafety.visibleName(folder)
    }
}
