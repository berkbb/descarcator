// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import SwiftUI

extension EnvironmentValues {
    /// Sayfaların sığması gereken ekran yüksekliği; nil ise ana ekranın kullanılabilir yüksekliği (testler küçük ekran verir).
    @Entry var sheetScreenHeight: CGFloat? = nil
}

/// Yeni Bağlantı sayfası. Tür menüsü Cyberduck'taki gibi bölümlenmiş bağlantı profillerinden oluşur (dosya aktarımı,
/// nesne depolama ve S3 uyumlu sağlayıcılar alt menüsü, bulut sürücüler). Sunucular rclone yapılandırmasına eklenir;
/// Google Drive, OneDrive, SharePoint, Dropbox, Box ve pCloud için tarayıcıda oturum açılır (`RemoteSetup`).
/// Aynı sayfa bağlantı düzenlemede (⌘E) ve çoğaltmada da kullanılır: gizli değerler gösterilmez, boş bırakılırsa değişmez.
struct NewConnectionSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sheetScreenHeight) private var screenHeight
    @State private var draft: ConnectionDraft
    @State private var isSaving = false
    @State private var error: String?
    @State private var confirmsEncryption = false
    /// Descarcator'ın kaydı olan hizmette kullanıcı kendi istemci kimliğini girmek istiyor (gelişmiş).
    @State private var usesOwnClient: Bool
    /// "Yeni yüklemeler için varsayılanlar" bölümü açık (değeri olan bağlantıda açık başlar).
    @State private var showsUploadDefaults: Bool
    private let mode: NewConnectionRequest.Mode

    init(request: NewConnectionRequest = NewConnectionRequest()) {
        _draft = State(initialValue: request.draft)
        _usesOwnClient = State(initialValue: !(request.draft.values[.clientID] ?? "").isEmpty)
        _showsUploadDefaults = State(initialValue: request.draft.values.contains { $0.key.isUploadDefault && !$0.value.isEmpty })
        mode = request.mode
    }

    /// Düzenlenen ya da çoğaltılan bağlantının bölümü (yeni bağlantıda nil).
    private var original: [String: String]? { mode.section }

    /// Formda ayar alanları gösterilir. Tarayıcıda oturum açılan ve Descarcator'ın tanımadığı bağlantılar düzenlenirken
    /// yalnızca ad ve başlangıç klasörü değişir.
    private var editsSettings: Bool {
        guard let original else { return true }
        return ConnectionProfile.matching(type: original["type"] ?? "", values: original).map { !$0.usesSetupFlow } ?? false
    }

    private var editedName: String? { if case .edit(let name, _) = mode { name } else { nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: (model.remoteSetup?.profile ?? draft.profile).systemImage)
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    if let setup = model.remoteSetup, setup.mode.isReauthorization {
                        Text(settings.t(.reauthTitle)).font(.headline)
                        Text(settings.t(.reauthSubtitle, OpenSafety.visibleName(setup.name)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        switch mode {
                        case .new: Text(settings.t(.connectionTitle)).font(.headline)
                        case .edit: Text(settings.t(.connectionEditTitle)).font(.headline)
                        case .duplicate: Text(settings.t(.connectionDuplicateTitle)).font(.headline)
                        }
                        Text(settings.t(original == nil ? .connectionSubtitle : .connectionEditSubtitle))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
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
        .onChange(of: draft.profile, initial: true) { previous, profile in
            // Başka bir S3 sağlayıcısına geçilince öncekinin uç noktası, bölgesi ve yükleme varsayılanları bırakılır.
            if previous != profile, previous.s3Provider != nil, previous.s3Provider != profile.s3Provider {
                draft.values[.endpoint] = nil
                draft.values[.region] = nil
                for field in ConnectionProfile.s3UploadDefaults { draft.values[field] = nil }
            }
            // Önceki türün dokunulmamış hazır değerleri (kapı) yeni türünkilerle değişir.
            draft.replaceDefaults(of: previous)
            applyDefaults()
        }
        .onChange(of: model.s3Hints.count) { applyDefaults() }
        .onChange(of: usesOwnClient) { _, own in
            // Descarcator'ın kaydına dönülünce yazılan kimlik bırakılır.
            if !own {
                draft.values[.clientID] = nil
                draft.values[.clientSecret] = nil
            }
        }
        .task { await model.loadS3Hints() }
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

    /// Profilin hazır değerleri boş alanlara yazılır; rclone'un tek bir uç nokta önerdiği sağlayıcıda o uç nokta seçilir.
    private func applyDefaults() {
        for (field, value) in draft.profile.defaults where (draft.values[field] ?? "").isEmpty { draft.values[field] = value }
        if let endpoints = suggestions(for: .endpoint), endpoints.count == 1, (draft.values[.endpoint] ?? "").isEmpty {
            draft.values[.endpoint] = endpoints[0].value
        }
    }

    /// rclone'un önerileri: S3'te sağlayıcıya göre uç nokta, bölge ve yükleme varsayılanları; GCS'de yükleme varsayılanları.
    private func suggestions(for field: ConnectionField) -> [RcloneConfigStep.Choice]? {
        if draft.kind == .gcs, field.isUploadDefault { return model.gcsHints[draft.profile.parameter(for: field)] }
        guard let provider = draft.profile.s3Provider, let hints = model.s3Hints[provider] else { return nil }
        switch field {
        case .endpoint: return hints.endpoints
        case .region: return hints.regions
        default: return field.isUploadDefault ? hints.suggestions[field.parameter] : nil
        }
    }

    /// Alan bu sağlayıcıda geçerli (rclone'un S3 seçeneklerindeki sağlayıcı listesine göre; öneriler okunmadıysa hepsi).
    private func applies(_ field: ConnectionField) -> Bool {
        guard field.isUploadDefault, let provider = draft.profile.s3Provider, let hints = model.s3Hints[provider] else { return true }
        return hints.options.contains(field.parameter)
    }

    private var uploadDefaults: [ConnectionField] { draft.profile.fields.filter { $0.isUploadDefault && applies($0) } }

    /// Formun satır sayısı: form kaydırılmaz, yüksekliği gösterilen satırlara göre ayarlanır.
    private var formRows: Int {
        guard editsSettings else { return 3 }
        let clientFields: Set<ConnectionField> = [.clientID, .clientSecret]
        var rows = 3 + draft.profile.fields.filter { !$0.isUploadDefault && !clientFields.contains($0) && !draft.isHidden($0) }.count
        if draft.profile.allowsAnonymous { rows += 1 }
        if original == nil, draft.profile.usesBrowserSignIn {
            if hasDescarcatorClient { rows += 1 }
            if !hasDescarcatorClient || usesOwnClient { rows += 3 }
        }
        if !uploadDefaults.isEmpty { rows += 1 + (showsUploadDefaults ? uploadDefaults.count + 1 : 0) }
        return rows
    }

    private func suggestionTitle(_ choice: RcloneConfigStep.Choice) -> String {
        choice.help == choice.value ? choice.value : OpenSafety.visibleName(choice.help) + " — " + choice.value
    }

    /// Tür menüsü: Cyberduck'taki gibi bölümler; S3 uyumlu sağlayıcılar Amazon S3'ün altında bir alt menüdür. Düzenlerken
    /// yalnızca aynı rclone arka ucunun profilleri (ör. FTP ve FTP-SSL, S3 sağlayıcıları) seçilebilir.
    @ViewBuilder
    private var typeMenu: some View {
        let sections = ConnectionProfile.menuSections.map { section in
            section.filter { original == nil || $0.kind == draft.kind }
        }.filter { !$0.isEmpty }
        LabeledContent(settings.t(.connectionKind)) {
            if editsSettings {
                Menu {
                    ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
                        if index > 0 { Divider() }
                        profilePicker(section)
                        if section.contains(.amazonS3) {
                            Menu(settings.t(.connectionS3Providers)) { profilePicker(ConnectionProfile.s3Providers) }
                        }
                    }
                } label: {
                    Label(settings.profileName(draft.profile), systemImage: draft.profile.systemImage)
                }
                .fixedSize()
                .accessibilityIdentifier("descarcator.connection.type")
            } else if let original, let profile = ConnectionProfile.matching(type: original["type"] ?? "", values: original) {
                Label(settings.profileName(profile), systemImage: profile.systemImage)
            } else {
                Text(OpenSafety.visibleName(original?["type"] ?? ""))
            }
        }
    }

    private func profilePicker(_ profiles: [ConnectionProfile]) -> some View {
        Picker(settings.t(.connectionKind), selection: $draft.profile) {
            ForEach(profiles) { profile in
                Label(settings.profileName(profile), systemImage: profile.systemImage).tag(profile)
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }

    /// Hizmetin Descarcator kaydı var: istemci kimliği alanları yalnızca "kendi istemci kimliğim" seçilince gösterilir.
    private var hasDescarcatorClient: Bool {
        draft.profile.usesBrowserSignIn && model.oauthRegistrations.client(forBackend: draft.kind.backend) != nil
    }

    /// Formdaki sorunlar; düzenlemede bağlantının kendi adı kullanılabilir ve yalnızca ad değişebiliyorsa alanlar denetlenmez.
    private var problems: [ConnectionDraft.Problem] {
        let names = Set(model.remotes.map(\.name)).subtracting(editedName.map { [$0] } ?? [])
        let problems = draft.problems(existingNames: names, keeping: original)
        return editsSettings ? problems : problems.filter { $0 == .invalidName || $0 == .nameInUse }
    }

    /// Formun en fazla yüksekliği: sayfa ekranın kullanılabilir yüksekliğini aşmasın (başlık, notlar, hata satırı ve
    /// düğmeler için pay bırakılır). Yükseklik satır sayısından ve ekrandan hesaplanır, içerikten ölçülmez: düzen geri
    /// beslemesi olmaz.
    private var formHeightLimit: CGFloat {
        let visible = screenHeight ?? NSScreen.main?.visibleFrame.height ?? 800
        return max(220, visible - Self.formChromeHeight)
    }

    /// Sayfada formun dışında kalan bölümler için ayrılan yükseklik (başlık, en uzun notlar, düğmeler, boşluklar).
    static let formChromeHeight: CGFloat = 390

    @ViewBuilder
    private var form: some View {
        let problems = self.problems
        let clientFields: Set<ConnectionField> = [.clientID, .clientSecret]
        let naturalHeight = max(170, CGFloat(formRows) * 38 + 30)
        // Sığarsa form kaydırılmaz ve satırlarına göre uzar; sığmazsa sınırda durur ve kaydırılır.
        let fits = naturalHeight <= formHeightLimit
        Form {
            typeMenu
            TextField(settings.t(.connectionName), text: $draft.name, prompt: Text(settings.t(.connectionNamePrompt)))
                .accessibilityIdentifier("descarcator.connection.name")
            if editsSettings {
                if draft.profile.allowsAnonymous {
                    Toggle(settings.t(.connectionAnonymous), isOn: $draft.isAnonymous)
                        .accessibilityIdentifier("descarcator.connection.anonymous")
                }
                ForEach(draft.profile.fields.filter { !clientFields.contains($0) && !draft.isHidden($0) && !$0.isUploadDefault }) { field in
                    fieldView(field)
                }
            }
            if original == nil, hasDescarcatorClient {
                Toggle(settings.t(.connectionOwnClientToggle), isOn: $usesOwnClient)
            }
            if original == nil, !hasDescarcatorClient || usesOwnClient {
                ForEach(draft.profile.fields.filter { clientFields.contains($0) }) { field in
                    fieldView(field)
                }
                // İstemci kimliği oluşturma yardımı yalnızca kimlik alanlarının yanında (ilk sayfanın alt bağlantısı genel
                // oturum açma yardımıdır; kullanıcı onu "Oturum Aç" yerine tıklamasın).
                if draft.profile.usesBrowserSignIn {
                    Button(settings.t(.connectionOwnClientHelp)) { NSWorkspace.shared.open(draft.profile.documentation) }
                        .buttonStyle(.link)
                }
            }
            TextField(settings.t(.fieldStartFolder), text: $draft.startFolder, prompt: Text(settings.t(.fieldStartFolderPrompt)))
                .accessibilityIdentifier("descarcator.connection.startFolder")
            if editsSettings, !uploadDefaults.isEmpty {
                DisclosureGroup(settings.t(.connectionUploadDefaults), isExpanded: $showsUploadDefaults) {
                    ForEach(uploadDefaults) { field in
                        fieldView(field)
                    }
                    Text(settings.t(.connectionUploadDefaultsNote))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("descarcator.connection.uploadDefaults")
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(fits)
        .frame(minHeight: fits ? naturalHeight : formHeightLimit, maxHeight: fits ? nil : formHeightLimit)

        // Notlar sarılmış yüksekliklerini bildirir: form sınırlanınca kısaltılmazlar, form kaydırılır. Sayfanın
        // genişliği sabit olduğundan (560) bu yükseklik genişliğe geri beslenemez (bkz. GoogleClientGuide).
        notes
            .fixedSize(horizontal: false, vertical: true)

        if let error {
            Text(error)
                .font(.caption)
                .foregroundStyle(.red)
                .textSelection(.enabled)
        } else if let problem = problems.first, !draft.name.isEmpty {
            Text(settings.connectionProblem(problem, profile: draft.profile))
                .font(.caption)
                .foregroundStyle(.orange)
        }

        HStack {
            if draft.profile.usesBrowserSignIn {
                // Sayfanın genişliği sabittir: uzun adlarda iki satıra sarılması pencere boyutunu etkilemez.
                Button {
                    NSWorkspace.shared.open(draft.profile.helpPage)
                } label: {
                    Text(settings.t(.connectionSignInHelp, settings.profileName(draft.profile)))
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.link)
            } else {
                Button(settings.t(.connectionHelp)) { NSWorkspace.shared.open(draft.profile.documentation) }
                    .buttonStyle(.link)
            }
            Spacer()
            Button(settings.t(.buttonCancel), role: .cancel) { close() }
                .keyboardShortcut(.cancelAction)
            Button(settings.t(original != nil ? .connectionSaveChanges : draft.profile.usesBrowserSignIn ? .connectionSignIn : .connectionSave)) {
                save()
            }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
                .disabled(!problems.isEmpty || isSaving || model.engineStates[.rclone]?.isRunning != true)
                .accessibilityIdentifier("descarcator.connection.save")
        }
    }

    @ViewBuilder
    private var notes: some View {
        if !editsSettings {
            if original.flatMap({ OAuthService.forBackend($0["type"] ?? "") }) != nil {
                HStack(alignment: .firstTextBaseline) {
                    Label(settings.t(.connectionEditSignInNote), systemImage: "person.badge.key")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let name = editedName, let remote = model.remotes.first(where: { $0.name == name }), model.canReauthorize(remote) {
                        Button(settings.t(.connectionReauthorize)) { Task { await model.beginReauthorization(name) } }
                            .disabled(model.engineStates[.rclone]?.isRunning != true)
                    }
                }
            } else {
                Label(settings.t(.connectionEditLimited), systemImage: "terminal")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else if draft.profile.usesSetupFlow {
            let descarcatorClient = draft.usesDescarcatorClient(model.oauthRegistrations)
            if draft.profile.usesBrowserSignIn {
                Label(settings.t(.connectionBrowserNote), systemImage: "person.badge.key")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if descarcatorClient, let service = OAuthService.forBackend(draft.kind.backend) {
                Label(settings.t(.connectionDescarcatorApp, service.displayName), systemImage: "checkmark.seal")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            switch draft.kind {
            case .drive:
                // Yalnızca rclone'un paylaşılan Google istemcisi kullanılacaksa kullanımdan kaldırma uyarısı gösterilir.
                if descarcatorClient || !(draft.values[.clientID] ?? "").isEmpty {
                    Label(settings.t(.connectionGoogleDrives), systemImage: "externaldrive")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Label(settings.t(.connectionGoogleNote), systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .onedrive:
                Label(settings.t(descarcatorClient ? .connectionMicrosoftNoteOwnApp : .connectionMicrosoftNote), systemImage: "building.2")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .gcs:
                Label(settings.t(.connectionGCSNote), systemImage: "cloud")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .iclouddrive:
                Label(settings.t(.connectionICloudNote), systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .protondrive:
                Label(settings.t(.connectionProtonNote), systemImage: "lock.shield")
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
            if draft.kind == .s3 {
                Label(settings.t(.connectionS3Note), systemImage: "cloud")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if draft.kind == .gcs {
                Label(settings.t(.connectionGCSNote), systemImage: "cloud")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if draft.profile.davPath != nil {
                Label(settings.t(.connectionDAVNote), systemImage: "globe")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Label(settings.t(model.rcloneConfigState == .encrypted ? .connectionStorageEncrypted : .connectionStorageNote),
                  systemImage: "lock.doc")
                .font(.caption)
                .foregroundStyle(.secondary)
            if original == nil {
                Label(settings.t(.connectionOAuthNote), systemImage: "person.badge.key")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func save() {
        error = nil
        if original != nil {
            isSaving = true
            Task {
                do {
                    try await model.saveConnection(draft, mode: mode)
                    dismiss()
                } catch {
                    self.error = settings.engineError(error)
                }
                isSaving = false
            }
            return
        }
        if draft.profile.usesSetupFlow {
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
        // Düzenlemede saklı gizli değer gösterilmez: alan boş bırakılırsa değişmez.
        let keepsSecret = field.isSecret && original?[draft.profile.parameter(for: field)]?.isEmpty == false
        let prompt = keepsSecret ? Text(settings.t(.fieldUnchanged))
            : draft.profile.required.contains(field) ? nil : Text(settings.t(.fieldOptional))
        let title = settings.fieldTitle(field, in: draft.profile)
        if let choices = field.choices {
            Picker(title, selection: Binding(get: { binding.wrappedValue.isEmpty ? choices[0] : binding.wrappedValue },
                                             set: { binding.wrappedValue = $0 })) {
                ForEach(choices, id: \.self) { Text($0).tag($0) }
            }
        } else if field.isSecret {
            SecureField(title, text: binding, prompt: prompt)
        } else if field.isFile {
            HStack {
                TextField(title, text: binding, prompt: prompt)
                Button(settings.t(.buttonChoose)) {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = false
                    panel.showsHiddenFiles = true
                    let home = FileManager.default.homeDirectoryForCurrentUser
                    panel.directoryURL = field == .keyFile ? home.appendingPathComponent(".ssh") : home.appendingPathComponent("Downloads")
                    if panel.runModal() == .OK, let url = panel.url { binding.wrappedValue = url.path }
                }
            }
        } else if let suggestions = suggestions(for: field), !suggestions.isEmpty {
            HStack {
                TextField(title, text: binding, prompt: prompt)
                Menu(settings.t(.connectionSuggestions)) {
                    ForEach(suggestions, id: \.value) { choice in
                        Button(suggestionTitle(choice)) { binding.wrappedValue = choice.value }
                    }
                }
                .fixedSize()
            }
        } else {
            TextField(title, text: binding, prompt: prompt)
        }
    }
}

/// Tarayıcıyla oturum açma ve rclone'un sonraki soruları (ortak drive, OneDrive/SharePoint türü…).
private struct RemoteSetupView: View {
    let setup: RemoteSetup
    let close: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    /// Seçilen seçenek (radyo düğmeleri); `otherTag` ise yanıt aşağıdaki alanlardan gelir.
    @State private var selection = ""
    /// "Diğer drive'lar" arasından seçilen adsız drive ya da `manualTag` (kimliği elle yazma).
    @State private var otherDrive = ""
    /// Serbest metin (seçeneksiz sorular ve "Diğer…").
    @State private var typed = ""

    private static let otherTag = "\u{1}other"
    private static let manualTag = "\u{1}manual"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            content
                .frame(maxWidth: .infinity, minHeight: 160, alignment: .topLeading)
            HStack {
                // Yalnızca istemci kimliği adımında (sonraki sorularda, ör. ortak drive sorusunda, anlamsız).
                if case .question(let step) = setup.phase, step.isClientIDStep {
                    Button(settings.t(.connectionOwnClientHelp)) { NSWorkspace.shared.open(setup.profile.documentation) }
                        .buttonStyle(.link)
                }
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
        case .verifying:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(settings.t(.setupVerifying)).foregroundStyle(.secondary)
            }
        case .browser:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(settings.t(setup.usesDescarcatorClient ? .setupBrowserDescarcator : .setupBrowser,
                                    settings.profileName(setup.profile)))
                        .font(.headline)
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
            Text(settings.t(setup.usesDescarcatorClient ? .connectionGoogleDrives : .connectionGoogleNote))
                .font(.caption)
                .foregroundStyle(.secondary)
        case .onedrive:
            Text(settings.t(setup.usesDescarcatorClient ? .connectionMicrosoftNoteOwnApp : .connectionMicrosoftNote))
                .font(.caption)
                .foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }

    /// OneDrive drive sorusunda adsız drive'lar ayrı tutulur; diğer sorularda tüm seçenekler radyo düğmesidir.
    private func drives(_ step: RcloneConfigStep) -> DriveChoices? {
        step.option == DriveChoices.questionOption ? DriveChoices(step) : nil
    }

    /// "Diğer…" seçeneği: rclone serbest değer kabul ediyorsa ya da adsız drive'lar varsa.
    private func offersOther(_ step: RcloneConfigStep) -> Bool {
        !step.isExclusive || drives(step)?.unnamed.isEmpty == false
    }

    /// rclone'a gönderilecek yanıt.
    private func answer(for step: RcloneConfigStep) -> String {
        guard !step.choices.isEmpty else { return typed }
        guard selection == Self.otherTag else { return selection }
        if let drives = drives(step), !drives.unnamed.isEmpty, otherDrive != Self.manualTag { return otherDrive }
        return step.isExclusive ? "" : typed
    }

    @ViewBuilder
    private func question(_ step: RcloneConfigStep) -> some View {
        let text = settings.setupQuestion(step)
        let drives = drives(step)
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
                Picker(text.title, selection: $selection) {
                    ForEach(drives?.named ?? step.choices, id: \.value) { choice in
                        Text(settings.setupChoice(choice, of: step)).tag(choice.value)
                    }
                    if offersOther(step) {
                        Text(settings.t(.setupOtherChoice)).tag(Self.otherTag)
                    }
                }
                .labelsHidden()
                .pickerStyle(.radioGroup)
                .accessibilityIdentifier("descarcator.setup.choices")
                if selection == Self.otherTag {
                    otherAnswer(step, drives: drives)
                }
            } else if step.isPassword || step.option == "client_secret" {
                SecureField(text.title, text: $typed)
                    .labelsHidden()
            } else {
                TextField(text.title, text: $typed)
                    .labelsHidden()
            }
            // Paylaşılan Google istemci kimliği kullanımdan kaldırılıyor: kendi kimliğini oluşturmanın kısa yolu.
            if step.isClientIDStep, setup.kind == .drive {
                GoogleClientGuide()
            }
        }
        .onChange(of: step, initial: true) { _, step in prepare(for: step) }
    }

    /// "Diğer…" seçilince: adsız drive'lar (kısa açıklamayla) ve gerekirse serbest metin alanı.
    @ViewBuilder
    private func otherAnswer(_ step: RcloneConfigStep, drives: DriveChoices?) -> some View {
        if let drives, !drives.unnamed.isEmpty {
            Text(settings.t(.setupOtherDrives)).font(.caption.bold())
            Text(settings.t(.setupOtherDrivesNote))
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker(settings.t(.setupOtherDrives), selection: $otherDrive) {
                ForEach(drives.unnamed, id: \.value) { choice in
                    Text(settings.unnamedDrive(choice)).tag(choice.value)
                }
                if !step.isExclusive {
                    Text(settings.t(.setupEnterDriveID)).tag(Self.manualTag)
                }
            }
            .labelsHidden()
            .pickerStyle(.radioGroup)
        }
        if !step.isExclusive, drives?.unnamed.isEmpty != false || otherDrive == Self.manualTag {
            TextField(settings.t(.setupOtherValue), text: $typed)
        }
    }

    /// Yeni soruda başlangıç seçimi: SharePoint profilinde site adresi, drive sorusunda hesabın varsayılan drive'ı,
    /// diğerlerinde rclone'un varsayılanı (seçeneklerde yoksa "Diğer…" ve değeri metin alanında).
    private func prepare(for step: RcloneConfigStep) {
        typed = step.choices.isEmpty ? step.defaultValue : ""
        otherDrive = drives(step)?.unnamed.first?.value ?? Self.manualTag
        guard !step.choices.isEmpty else { return }
        if step.option == "config_type", setup.profile == .sharePoint, step.choices.contains(where: { $0.value == "url" }) {
            selection = "url"
        } else if let drives = drives(step) {
            selection = drives.preferred ?? Self.otherTag
        } else if step.choices.contains(where: { $0.value == step.defaultValue }) {
            selection = step.defaultValue
        } else if !step.defaultValue.isEmpty, offersOther(step) {
            selection = Self.otherTag
            typed = step.defaultValue
        } else {
            selection = step.choices.first?.value ?? ""
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch setup.phase {
        case .browser(let url):
            Button(settings.t(.setupOpenBrowser)) { setup.reopenBrowser() }
                .disabled(url == nil)
        case .question(let step):
            Button(settings.t(.setupContinue)) { setup.answer(answer(for: step)) }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
                .disabled(step.isRequired && answer(for: step).isEmpty)
        case .failed:
            Button(settings.t(.setupTryAgain)) { model.retryRemoteSetup() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
        case .working, .verifying, .finished:
            EmptyView()
        }
    }
}

/// Google Cloud Console'da masaüstü OAuth istemcisi oluşturmanın kısa yolu (rclone belgesindeki adımların özeti).
/// Sayfa boyunu içeriğine göre aldığından adımlar sarılmış yüksekliklerini bildirmeli (`fixedSize` dikeyde; yoksa
/// kısaltılırlar). Bu güvenlidir çünkü sayfanın genişliği sabittir (`.frame(width: 560)`): yükseklik genişliği
/// değiştiremez, düzen döngüye giremez. Uzak tarayıcıdaki uyarı şeridi ise pencereyle genişlediği için `fixedSize`
/// kullanmaz. İkisini de `WindowLayoutTests` gerçek pencerede birkaç genişlikte dener.
private struct GoogleClientGuide: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let steps: [LKey] = [.googleGuideStepProject, .googleGuideStepConsent, .googleGuideStepClient, .googleGuideStepPublish]
        VStack(alignment: .leading, spacing: 4) {
            Text(settings.t(.googleGuideTitle)).font(.caption.bold())
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(index + 1).").monospacedDigit()
                    Text(settings.t(step))
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Button(settings.t(.googleGuideOpenConsole)) { NSWorkspace.shared.open(ConnectionProfile.googleCloudCredentials) }
                .buttonStyle(.link)
                .font(.caption)
        }
        .padding(.top, 4)
    }
}
