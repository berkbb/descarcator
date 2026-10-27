// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import SwiftUI

/// Bağlantı Ekle sayfası: her satır bir bağlantı (http, https, ftp, magnet, .torrent, .metalink). Her satırın hangi
/// motorla indirileceği eklemeden önce gösterilir.
struct AddLinksSheet: View {
    let request: AddLinksRequest
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var directory: URL = AppSettings.systemDownloadsDirectory
    @State private var isAdding = false
    @State private var label: String?

    var body: some View {
        let links = LinkClassifier.classify(text: text)
        let supported = links.filter { $0.kind != .unsupported }
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "link.badge.plus")
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(settings.t(.addLinksTitle)).font(.headline)
                    Text(settings.t(.addLinksSubtitle))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            TextEditor(text: $text)
                .font(.body.monospaced())
                .frame(minHeight: 130)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                .accessibilityLabel(settings.t(.addLinksTitle))
                .accessibilityIdentifier("descarcator.addLinks.text")

            if !links.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(links) { link in
                            HStack(spacing: 6) {
                                Image(systemName: link.kind.engine?.systemImage ?? "xmark.octagon")
                                    .foregroundStyle(link.kind == .unsupported ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
                                    .accessibilityHidden(true)
                                Text(settings.t(link.kind.titleKey))
                                    .foregroundStyle(.secondary)
                                Text(OpenSafety.visibleName(link.text))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .font(.caption)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 110)
            }

            HStack {
                Text(settings.t(.addLinksDestination))
                    .foregroundStyle(.secondary)
                Text(OpenSafety.visibleName(directory.path))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(directory.path)
                Spacer()
                Button(settings.t(.buttonChoose)) {
                    if let chosen = TorrentPanels.chooseFolder(settings: settings, current: directory) { directory = chosen }
                }
            }
            .font(.callout)

            HStack {
                LabelPicker(labels: model.allLabels, selection: Binding(get: { label }, set: { value in
                    label = value
                    // Grubun klasörü varsa (madde 21) hedef o olur.
                    if let folder = model.downloadFolder(forLabel: value) { directory = folder }
                }), settings: settings)
                .accessibilityIdentifier("descarcator.addLinks.label")
                if links.count > supported.count {
                    Label(settings.t(.addLinksUnsupported, links.count - supported.count), systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Spacer()
                Button(settings.t(.buttonCancel), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(settings.t(.addLinksAdd, supported.count)) {
                    isAdding = true
                    Task {
                        await model.add(supported, directory: directory, labels: label.map { [$0] } ?? [])
                        isAdding = false
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
                .disabled(supported.isEmpty || isAdding)
                .accessibilityIdentifier("descarcator.addLinks.add")
            }
        }
        .padding(20)
        .frame(width: 600)
        .onAppear {
            text = request.text
            directory = request.directory
            label = request.label
        }
    }
}

extension LinkKind {
    var titleKey: LKey {
        switch self {
        case .magnet: .linkMagnet
        case .torrentURL: .linkTorrentURL
        case .torrentFile: .linkTorrentFile
        case .metalinkFile: .linkMetalink
        case .web: .linkWeb
        case .unsupported: .linkUnsupported
        }
    }
}
