// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import DescarcatorCore
import SwiftUI

/// Yeni Bağlantı sayfası: SFTP, FTP, WebDAV, S3, SMB ve HTTP sunucuları rclone yapılandırmasına eklenir; Google Drive,
/// OneDrive, Dropbox, Box ve pCloud için tarayıcıda oturum açılır (`RemoteSetup`).
struct NewConnectionSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ConnectionDraft()
    @State private var isSaving = false
    @State private var error: String?
    @State private var confirmsEncryption = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: (model.remoteSetup?.kind ?? draft.kind).systemImage)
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

            if let setup = model.remoteSetup {
                RemoteSetupView(setup: setup, close: close)
            } else {
                form
            }
        }
        .padding(20)
        .frame(width: 560)
        .onChange(of: draft.kind, initial: true) { _, kind in
            if let port = kind.defaultPort, (draft.values[.port] ?? "").isEmpty { draft.values[.port] = port }
        }
        // Escape ya da pencerenin kapanması: yarım kalan oturum açma durdurulur.
        .onDisappear { model.cancelRemoteSetup() }
        .confirmationDialog(settings.t(.encryptTitle), isPresented: $confirmsEncryption) {
            Button(settings.t(.encryptButton)) {
                Task {
                    isSaving = true
                    if let failure = await model.applyRcloneEncryption(true) {
                        error = failure
                    } else {
                        await model.beginRemoteSetup(draft)
                    }
                    isSaving = false
                }
            }
            Button(settings.t(.buttonCancel), role: .cancel) {}
        } message: {
            Text(settings.t(.encryptMessage, OpenSafety.visibleName(settings.rcloneConfigURL.path)))
        }
    }

    private func close() {
        model.cancelRemoteSetup()
        dismiss()
    }

    @ViewBuilder
    private var form: some View {
        let problems = draft.problems(existingNames: Set(model.remotes.map(\.name)))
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
        .frame(minHeight: draft.kind.usesBrowserSignIn ? 200 : 300)

        notes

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
            Button(settings.t(draft.kind.usesBrowserSignIn ? .connectionOwnClientHelp : .connectionHelp)) {
                NSWorkspace.shared.open(draft.kind.usesBrowserSignIn ? draft.kind.documentation : AppLinks.rcloneConfigDocs)
            }
            .buttonStyle(.link)
            Spacer()
            Button(settings.t(.buttonCancel), role: .cancel) { close() }
                .keyboardShortcut(.cancelAction)
            Button(settings.t(draft.kind.usesBrowserSignIn ? .connectionSignIn : .connectionSave)) { save() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
                .disabled(!problems.isEmpty || isSaving || model.engineStates[.rclone]?.isRunning != true)
                .accessibilityIdentifier("descarcator.connection.save")
        }
    }

    @ViewBuilder
    private var notes: some View {
        if draft.kind.usesBrowserSignIn {
            Label(settings.t(.connectionBrowserNote), systemImage: "person.badge.key")
                .font(.caption)
                .foregroundStyle(.secondary)
            switch draft.kind {
            case .drive:
                Label(settings.t(.connectionGoogleNote), systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .onedrive:
                Label(settings.t(.connectionMicrosoftNote), systemImage: "building.2")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            default:
                EmptyView()
            }
            if model.rcloneConfigState != .encrypted {
                Label(settings.t(.connectionEncryptFirst), systemImage: "lock.open")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if let backup = model.rcloneConfigBackup {
                Label(settings.t(.settingsRcloneBackup, OpenSafety.visibleName(backup.path)), systemImage: "doc.on.doc")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            }
        } else {
            Label(settings.t(model.rcloneConfigState == .encrypted ? .connectionStorageEncrypted : .connectionStorageNote),
                  systemImage: "lock.doc")
                .font(.caption)
                .foregroundStyle(.secondary)
            Label(settings.t(.connectionOAuthNote), systemImage: "person.badge.key")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func save() {
        error = nil
        if draft.kind.usesBrowserSignIn {
            // Oturum açma belirteci düz metin dosyaya yazılmasın: yapılandırma önce şifrelenir.
            if model.rcloneConfigState == .encrypted {
                Task { await model.beginRemoteSetup(draft) }
            } else {
                confirmsEncryption = true
            }
            return
        }
        isSaving = true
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
            SecureField(settings.t(field.titleKey), text: binding,
                        prompt: field.isRequired ? nil : Text(settings.t(.fieldOptional)))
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

/// Tarayıcıyla oturum açma ve rclone'un sonraki soruları (ortak drive, OneDrive/SharePoint türü…).
private struct RemoteSetupView: View {
    let setup: RemoteSetup
    let close: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var answer = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            content
                .frame(maxWidth: .infinity, minHeight: 160, alignment: .topLeading)
            HStack {
                Button(settings.t(.connectionOwnClientHelp)) { NSWorkspace.shared.open(setup.kind.documentation) }
                    .buttonStyle(.link)
                Spacer()
                Button(settings.t(.buttonCancel), role: .cancel) { close() }
                    .keyboardShortcut(.cancelAction)
                actionButton
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch setup.phase {
        case .working, .finished:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(settings.t(.setupWorking)).foregroundStyle(.secondary)
            }
        case .browser:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(settings.t(.setupBrowser, setup.kind.displayName)).font(.headline)
                }
                Text(settings.t(.setupBrowserHint, setup.signInTimeoutMinutes))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                notes
            }
        case .question(let step):
            question(step)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                notes
            }
        }
    }

    /// Hizmete özgü açıklama (paylaşılan Google uygulaması, Microsoft 365 yönetici onayı).
    @ViewBuilder
    private var notes: some View {
        switch setup.kind {
        case .drive:
            Text(settings.t(.connectionGoogleNote)).font(.caption).foregroundStyle(.secondary)
        case .onedrive:
            Text(settings.t(.connectionMicrosoftNote)).font(.caption).foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func question(_ step: RcloneConfigStep) -> some View {
        let text = settings.setupQuestion(step)
        VStack(alignment: .leading, spacing: 8) {
            if let error = step.error {
                Text(OpenSafety.visibleName(error))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Text(text.title).font(.headline)
            if let detail = text.detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if !step.choices.isEmpty {
                Picker(text.title, selection: $answer) {
                    ForEach(step.choices, id: \.value) { choice in
                        Text(settings.setupChoice(choice, of: step)).tag(choice.value)
                    }
                    if !step.isExclusive, !step.choices.contains(where: { $0.value == answer }) {
                        Text(answer).tag(answer)
                    }
                }
                .labelsHidden()
                .pickerStyle(.radioGroup)
                if !step.isExclusive {
                    TextField(settings.t(.setupOtherValue), text: $answer)
                }
            } else if step.isPassword || step.option == "client_secret" {
                SecureField(text.title, text: $answer)
                    .labelsHidden()
            } else {
                TextField(text.title, text: $answer)
                    .labelsHidden()
            }
        }
        .onChange(of: step, initial: true) { _, step in
            answer = step.choices.contains(where: { $0.value == step.defaultValue }) || step.choices.isEmpty
                ? step.defaultValue : step.choices.first?.value ?? ""
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch setup.phase {
        case .browser(let url):
            Button(settings.t(.setupOpenBrowser)) { setup.reopenBrowser() }
                .disabled(url == nil)
        case .question(let step):
            Button(settings.t(.setupContinue)) { setup.answer(answer) }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
                .disabled(step.isRequired && answer.isEmpty)
        case .failed:
            Button(settings.t(.setupTryAgain)) { model.cancelRemoteSetup() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
        case .working, .finished:
            EmptyView()
        }
    }
}
