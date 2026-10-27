// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import DescarcatorCore
import SwiftUI

/// Ekleme sayfalarındaki etiket seçimi (madde 21). Hiç etiket yoksa gösterilmez (sayfa eskisi gibi kalır).
struct LabelPicker: View {
    let labels: [String]
    @Binding var selection: String?
    let settings: AppSettings

    /// Uzun etiket adları seçiciyi sayfanın dışına itmesin.
    static let maxWidth: CGFloat = 220

    var body: some View {
        if !labels.isEmpty || selection != nil {
            Picker(selection: $selection) {
                Text(settings.t(.labelNone)).tag(String?.none)
                Divider()
                ForEach(TransferLabels.sorted(labels + (selection.map { [$0] } ?? [])), id: \.self) { label in
                    Text(OpenSafety.visibleName(label)).lineLimit(1).tag(String?.some(label))
                }
            } label: {
                Label(settings.t(.labelPickerTitle), systemImage: "tag")
                    .labelStyle(.iconOnly)
            }
            .help(settings.t(.labelPickerTitle))
            .frame(maxWidth: Self.maxWidth)
        }
    }
}

/// Aktarımların menüsündeki "Etiketler" alt menüsü: etiketleri açıp kapatır, yeni etiket oluşturur.
struct LabelsMenu: View {
    let ids: Set<TransferID>
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        let chosen = model.transfers.filter { ids.contains($0.id) }
        Menu(settings.t(.menuLabels), systemImage: "tag") {
            ForEach(model.allLabels, id: \.self) { label in
                let applied = !chosen.isEmpty && chosen.allSatisfy { $0.labels.contains(label) }
                Toggle(OpenSafety.visibleName(label), isOn: Binding(get: { applied }, set: { model.setLabel(label, applied: $0, on: ids) }))
            }
            if !model.allLabels.isEmpty { Divider() }
            Button(settings.t(.menuNewLabel)) { model.labelPrompt = LabelPrompt(ids: ids) }
            if chosen.contains(where: { !$0.labels.isEmpty }) {
                Button(settings.t(.menuRemoveLabels)) {
                    Task { await model.applyLabels(chosen.filter { !$0.labels.isEmpty }.map { ($0.id, []) }) }
                }
            }
        }
        .disabled(chosen.isEmpty)
    }
}

/// Kenar çubuğundaki bir etiket: adı, aktarım sayısı, grubun klasörü varsa klasör simgesi; menüsünde klasör seçimi ve
/// etiketi kaldırma.
struct SidebarLabelRow: View {
    let label: String
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        let folder = model.labelGroup(label)?.downloadFolder
        HStack(spacing: 6) {
            Label(OpenSafety.visibleName(label), systemImage: "tag")
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            if let folder {
                Image(systemName: "folder")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(settings.t(.labelFolderHelp, OpenSafety.visibleName(folder)))
                    .accessibilityLabel(settings.t(.labelFolderHelp, OpenSafety.visibleName(folder)))
            }
        }
        .badge(model.count(forLabel: label))
        .help(OpenSafety.visibleName(label))
        .tag(SidebarItem.label(label))
        .accessibilityIdentifier("descarcator.sidebar.label")
        .contextMenu {
            Button(settings.t(.labelChooseFolder), systemImage: "folder.badge.plus") {
                let current = model.downloadFolder(forLabel: label) ?? settings.downloadDirectory
                if let chosen = TorrentPanels.chooseFolder(settings: settings, current: current) {
                    model.setDownloadFolder(chosen, forLabel: label)
                }
            }
            if folder != nil {
                Button(settings.t(.labelClearFolder), systemImage: "folder.badge.minus") { model.setDownloadFolder(nil, forLabel: label) }
            }
            Divider()
            Button(settings.t(.labelRemoveButton), systemImage: "tag.slash", role: .destructive) { model.requestRemoveLabel(label) }
        }
    }
}

/// "Yeni Etiket" penceresinin içeriği (ad alanı ve virgül uyarısı).
struct LabelPromptFields: View {
    @Binding var name: String
    let settings: AppSettings

    var body: some View {
        TextField(settings.t(.labelNamePlaceholder), text: $name)
            .accessibilityIdentifier("descarcator.label.name")
    }

    /// Alanın altında gösterilen sorun (boş değilken).
    static func problem(_ name: String, settings: AppSettings) -> String? {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        switch TransferLabels.validate(name) {
        case .success: return nil
        case .failure(.comma): return settings.t(.labelProblemComma)
        case .failure(.tooLong): return settings.t(.labelProblemTooLong, TransferLabels.maxLength)
        case .failure(.control), .failure(.empty): return settings.t(.labelProblemInvalid)
        }
    }
}
