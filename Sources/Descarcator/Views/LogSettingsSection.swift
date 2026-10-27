// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import DescarcatorCore
import SwiftUI

/// Ayarlar › Motorlar › Günlükler (madde 51): ayrıntılı motor günlüğü (varsayılan kapalı), günlük klasörü ve Finder'da
/// gösterme. Değişiklik, motorlar boşalınca yeniden başlatılarak uygulanır.
struct LogSettingsSection: View {
    let model: AppModel
    @Bindable var settings: AppSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Section(settings.t(.settingsLogs)) {
            Toggle(settings.t(.settingsVerboseLogs), isOn: $settings.verboseEngineLogs)
                .accessibilityIdentifier("descarcator.settings.verboseLogs")
            Text(settings.t(.settingsVerboseLogsNote, settings.bytes(Int64(RotatingLogFile.defaultFolderCap))))
                .font(.caption)
                .foregroundStyle(.secondary)
            LabeledContent(settings.t(.settingsLogFolder)) {
                Text(OpenSafety.visibleName(model.logDirectory.path))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(model.logDirectory.path)
                    .textSelection(.enabled)
            }
            if !model.networkRestartsPending.isEmpty {
                Label(settings.t(.settingsNetworkRestartPending,
                                 EngineKind.allCases.filter(model.networkRestartsPending.contains).map(\.displayName).joined(separator: ", ")),
                      systemImage: "clock.arrow.circlepath")
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("descarcator.settings.logsPending")
            }
            HStack {
                Button(settings.t(.buttonShowInFinder)) { model.revealLogFolder() }
                    .accessibilityIdentifier("descarcator.settings.showLogs")
                Button(settings.t(.settingsOpenMessageLog)) { openWindow(id: WindowID.messageLog) }
                    .accessibilityIdentifier("descarcator.settings.openMessageLog")
            }
        }
        .onChange(of: settings.verboseEngineLogs) { model.verboseLoggingChanged() }
    }
}
