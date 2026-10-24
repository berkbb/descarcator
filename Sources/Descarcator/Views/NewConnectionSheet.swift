// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import DescarcatorCore
import SwiftUI

/// Yeni Bağlantı sayfası: SFTP, FTP, WebDAV, S3, SMB ve HTTP sunucuları rclone yapılandırmasına eklenir.
struct NewConnectionSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ConnectionDraft()
    @State private var isSaving = false
    @State private var error: String?

    var body: some View {
        let problems = draft.problems(existingNames: Set(model.remotes.map(\.name)))
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: draft.kind.systemImage)
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(settings.t(.connectionTitle)).font(.headline)
                    Text(settings.t(.connectionSubtitle))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Form {
                Picker(settings.t(.connectionKind), selection: $draft.kind) {
                    ForEach(ConnectionKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                TextField(settings.t(.connectionName), text: $draft.name, prompt: Text(settings.t(.connectionNamePrompt)))
                    .accessibilityIdentifier("descarcator.connection.name")
                ForEach(draft.kind.fields) { field in
                    fieldView(field)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .frame(minHeight: 300)

            Label(settings.t(model.rcloneConfigState == .encrypted ? .connectionStorageEncrypted : .connectionStorageNote),
                  systemImage: "lock.doc")
                .font(.caption)
                .foregroundStyle(.secondary)
            Label(settings.t(.connectionOAuthNote), systemImage: "person.badge.key")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            } else if let problem = problems.first, !draft.name.isEmpty {
                Text(settings.connectionProblem(problem))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack {
                Button(settings.t(.connectionHelp)) { NSWorkspace.shared.open(AppLinks.rcloneConfigDocs) }
                    .buttonStyle(.link)
                Spacer()
                Button(settings.t(.buttonCancel), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(settings.t(.connectionSave)) {
                    isSaving = true
                    error = nil
                    Task {
                        do {
                            try await model.addConnection(draft)
                            dismiss()
                        } catch {
                            self.error = settings.engineError(error)
                        }
                        isSaving = false
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
                .disabled(!problems.isEmpty || isSaving)
                .accessibilityIdentifier("descarcator.connection.save")
            }
        }
        .padding(20)
        .frame(width: 560)
        .onChange(of: draft.kind, initial: true) { _, kind in
            if let port = kind.defaultPort, (draft.values[.port] ?? "").isEmpty { draft.values[.port] = port }
        }
    }

    @ViewBuilder
    private func fieldView(_ field: ConnectionField) -> some View {
        let binding = Binding(get: { draft.values[field] ?? "" }, set: { draft.values[field] = $0 })
        if field.isToggle {
            Toggle(settings.t(field.titleKey), isOn: Binding(get: { binding.wrappedValue == "true" }, set: { binding.wrappedValue = $0 ? "true" : "false" }))
        } else if let choices = field.choices {
            Picker(settings.t(field.titleKey), selection: Binding(get: { binding.wrappedValue.isEmpty ? choices[0] : binding.wrappedValue },
                                                                   set: { binding.wrappedValue = $0 })) {
                ForEach(choices, id: \.self) { Text($0).tag($0) }
            }
        } else if field.isSecret {
            SecureField(settings.t(field.titleKey), text: binding)
        } else if field == .keyFile {
            HStack {
                TextField(settings.t(field.titleKey), text: binding, prompt: Text(settings.t(.fieldOptional)))
                Button(settings.t(.buttonChoose)) {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = false
                    panel.showsHiddenFiles = true
                    panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
                    if panel.runModal() == .OK, let url = panel.url { binding.wrappedValue = url.path }
                }
            }
        } else {
            TextField(settings.t(field.titleKey), text: binding,
                      prompt: field.isRequired ? nil : Text(settings.t(.fieldOptional)))
        }
    }
}
