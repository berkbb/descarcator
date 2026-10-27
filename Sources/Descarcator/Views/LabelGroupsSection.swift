// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import SwiftUI

/// Ayarlar › Aktarımlar › Etiketler ve gruplar (madde 21): her grubun indirme klasörü, yeni grup, grubu kaldırma (grubun
/// etiketi aktarımlarda kalır; kenar çubuğundaki "Etiketi Kaldır" aktarımlardan da kaldırır).
struct LabelGroupsSection: View {
    let model: AppModel
    @Bindable var settings: AppSettings
    @State private var newName = ""

    var body: some View {
        Section(settings.t(.settingsLabels)) {
            ForEach(settings.labelGroups) { group in
                HStack(spacing: 8) {
                    Label(OpenSafety.visibleName(group.name), systemImage: "tag")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(OpenSafety.visibleName(group.name))
                        .layoutPriority(1)
                    Spacer(minLength: 8)
                    Text(group.downloadFolder.map(OpenSafety.visibleName) ?? settings.t(.labelDefaultFolder))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .help(group.downloadFolder ?? settings.downloadDirectory.path)
                    Button(settings.t(.buttonChoose)) {
                        if let url = TorrentPanels.chooseFolder(settings: settings, current: group.folderURL ?? settings.downloadDirectory) {
                            model.setDownloadFolder(url, forLabel: group.name)
                        }
                    }
                    if group.downloadFolder != nil {
                        Button {
                            model.setDownloadFolder(nil, forLabel: group.name)
                        } label: {
                            Image(systemName: "folder.badge.minus")
                        }
                        .buttonStyle(.borderless)
                        .help(settings.t(.labelClearFolder))
                        .accessibilityLabel(settings.t(.labelClearFolder))
                    }
                    Button {
                        settings.labelGroups.removeAll { $0.name == group.name }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help(settings.t(.labelRemoveGroup))
                    .accessibilityLabel(settings.t(.labelRemoveGroup))
                }
                .accessibilityIdentifier("descarcator.settings.labelGroup")
            }
            HStack {
                TextField(settings.t(.labelNamePlaceholder), text: $newName)
                    .onSubmit(add)
                    .accessibilityIdentifier("descarcator.settings.newLabel")
                Button(settings.t(.labelAddGroup), action: add)
                    .disabled(!TransferLabels.isValid(newName) || model.labelGroup(newName.trimmingCharacters(in: .whitespaces)) != nil)
            }
            if let problem = LabelPromptFields.problem(newName, settings: settings) {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }
            Text(settings.t(.settingsLabelsNote))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func add() {
        guard model.addLabelGroup(newName) != nil else { return }
        newName = ""
    }
}
