// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import SwiftUI

/// Kenar çubuğunda bir düzenleme oturumu: dosya ve bağlantı adı, durum işareti. Tıklanınca dosya düzenleyicide yeniden açılır;
/// menüden şimdi yüklenir, sunucudaki klasörü gösterilir ya da düzenleme bitirilir.
struct EditingSessionRow: View {
    let session: EditingSession
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        // Durum işareti düğmenin dışında: kenar çubuğundaki düğme etiketi renkleri kendi rengine çevirir.
        HStack(spacing: 6) {
            Button {
                model.openEditingSession(session.id)
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(OpenSafety.visibleName(session.name))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(OpenSafety.visibleName(session.remote.name))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } icon: {
                    Image(systemName: "pencil.line")
                }
            }
            .buttonStyle(.borderless)
            .disabled(session.state == .downloading)
            .accessibilityIdentifier("descarcator.sidebar.editing")
            Spacer(minLength: 0)
            indicator
        }
        .help(model.editingStatus(session))
        .contextMenu {
            Button(settings.t(.editOpenAgain), systemImage: "pencil") { model.openEditingSession(session.id) }
                .disabled(session.isBusy)
            if [.modified, .conflict].contains(session.state) || isFailed {
                Button(settings.t(.editUploadNow), systemImage: "arrow.up.circle") {
                    Task { await model.uploadEditingSession(session.id) }
                }
                .disabled(model.engineStates[.rclone]?.isRunning != true)
            }
            Button(settings.t(.editShowOnServer), systemImage: "server.rack") { model.showEditingSessionOnServer(session.id) }
            Divider()
            Button(settings.t(.editStop), systemImage: "xmark.circle") { model.requestEndEditing(session.id) }
                .disabled(session.isBusy)
        }
    }

    private var isFailed: Bool {
        if case .failed = session.state { true } else { false }
    }

    @ViewBuilder
    private var indicator: some View {
        switch session.state {
        case .downloading, .uploading:
            ProgressView()
                .controlSize(.mini)
                .accessibilityLabel(model.editingStatus(session))
        case .modified:
            Image(systemName: "arrow.up.circle.fill")
                .foregroundStyle(.orange)
                .accessibilityLabel(model.editingStatus(session))
        case .conflict, .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .accessibilityLabel(model.editingStatus(session))
        case .editing:
            EmptyView()
        }
    }
}
