// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// Sunucudaki bir klasörü seçmek için yol çubuğu ve alt klasör listesi: "Taşı…" ve "Descarcator ile Yükle" (madde 97)
/// sayfaları aynı görünümü kullanır. Klasörleri sayfa yükler; bu görünüm yalnızca gösterir ve yolu değiştirir.
struct RemoteFolderPicker: View {
    let remote: RemoteConnection
    @Binding var path: String
    /// nil: yükleniyor.
    let folders: [RemoteEntry]?
    let error: String?
    let height: CGFloat
    let identifier: String
    /// Seçilemeyen klasörler (ör. taşınan klasörün kendisi).
    var isDisabled: (RemoteEntry) -> Bool = { _ in false }
    // Özel değil: görünüm öbür sayfalardan üyeli başlatıcısıyla kurulur.
    @Environment(AppSettings.self) var settings

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Button {
                    path = RemotePath.parent(path)
                } label: {
                    Label(settings.t(.browserUp), systemImage: "chevron.up")
                        .labelStyle(.iconOnly)
                }
                .help(settings.t(.browserUp))
                .disabled(path.isEmpty)
                Label(OpenSafety.visibleName(([remote.name] + RemotePath.components(path)).joined(separator: " › ")),
                      systemImage: RemoteIcon.systemImage(for: remote.type))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.callout)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if let folders {
                        if folders.isEmpty {
                            Text(settings.t(.moveNoFolders))
                                .foregroundStyle(.secondary)
                                .padding(8)
                        }
                        ForEach(folders) { folder in
                            Button {
                                path = folder.path
                            } label: {
                                Label(OpenSafety.visibleName(folder.name), systemImage: "folder")
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .disabled(isDisabled(folder))
                        }
                    } else if error == nil {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(8)
                    }
                }
            }
            .frame(height: height)
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
            .accessibilityIdentifier(identifier)
        }
    }
}

/// "Descarcator ile Yükle" (madde 97): Finder hizmetinden ya da hedefi belirsiz bir kestirmeden gelen öğeler için bağlantı ve
/// sunucudaki klasör seçilir. Buraya Yükle'ye basılana kadar hiçbir şey yüklenmez; basılınca öğeler ana tarayıcıda o
/// klasörden `requestUpload`'a gider (aynı adlı öğe sayfası, korunan klasör uyarısı). Sayfa kendiliğinden hiçbir sunucuya
/// bağlanmaz (anayasa 16; hizmeti her uygulama çağırabilir): klasör listesi yalnızca Klasörleri Göster'e basılınca yüklenir.
struct UploadTargetSheet: View {
    let request: UploadTargetRequest
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sheetScreenHeight) private var screenHeight
    @State private var remoteName: String
    @State private var path: String
    @State private var folders: [RemoteEntry]?
    @State private var error: String?
    /// Klasör listesi gösteriliyor (kullanıcı Klasörleri Göster'e bastı; ekran dışı çizimde önizleme listesiyle baştan).
    @State private var showsFolders: Bool
    /// Madde 103: bu yüklemenin klasörlerindeki sembolik bağlar (nil: Ayarlar'daki seçenek; Yükle… penceresindeki gibi).
    @State private var symlinks: SymlinkMode?
    /// Öğelerden biri klasör: sembolik bağ seçeneği yalnızca o zaman gösterilir (tek dosya yüklemesinde anlamı yok).
    private let hasFolders: Bool

    static let width: CGFloat = 520
    /// Sayfada klasör listesinin dışında kalan bölümler için ayrılan yükseklik (sembolik bağ satırı dahil).
    static let chromeHeight: CGFloat = 380
    static let listHeight: CGFloat = 240

    init(request: UploadTargetRequest) {
        self.request = request
        _remoteName = State(initialValue: request.remote ?? "")
        _path = State(initialValue: RemotePath.normalized(request.folder ?? ""))
        _showsFolders = State(initialValue: request.preview != nil)
        hasFolders = request.items.contains(where: AppModel.isLocalDirectory)
    }

    private var remote: RemoteConnection? { model.remotes.first { $0.name == remoteName } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.up.doc")
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(settings.t(.uploadTargetTitle)).font(.headline)
                    Text(request.items.count == 1 ? OpenSafety.visibleName(request.items[0].lastPathComponent)
                                                  : settings.t(.moveItems, request.items.count))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Text(settings.t(.uploadTargetNote))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .help(settings.t(.uploadTargetNote))
                .accessibilityIdentifier("descarcator.uploadTarget.note")
            if model.remotes.isEmpty {
                Text(settings.t(.uploadTargetNoConnections))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            } else {
                Picker(settings.t(.uploadTargetConnection), selection: $remoteName) {
                    ForEach(model.remotes) { remote in
                        Text(OpenSafety.visibleName(remote.name)).tag(remote.name)
                    }
                }
                .accessibilityLabel(settings.t(.uploadTargetConnection))
                .accessibilityIdentifier("descarcator.uploadTarget.connection")
                .onChange(of: remoteName) { _, name in path = settings.startFolder(for: name) }
                if let remote {
                    if showsFolders {
                        RemoteFolderPicker(remote: remote, path: $path, folders: folders, error: error,
                                           height: min(Self.listHeight, SheetHeight.limit(screenHeight: screenHeight, chrome: Self.chromeHeight)),
                                           identifier: "descarcator.uploadTarget.folders")
                    } else {
                        HStack(spacing: 8) {
                            Label(OpenSafety.visibleName(([remote.name] + RemotePath.components(path)).joined(separator: " › ")),
                                  systemImage: RemoteIcon.systemImage(for: remote.type))
                                .lineLimit(1)
                                .truncationMode(.head)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button(settings.t(.uploadTargetShowFolders)) { showsFolders = true }
                                .disabled(model.engineStates[.rclone]?.isRunning != true)
                                .accessibilityIdentifier("descarcator.uploadTarget.showFolders")
                        }
                        .font(.callout)
                    }
                }
            }
            if hasFolders {
                Picker(settings.t(.settingsUploadSymlinks),
                       selection: Binding(get: { symlinks ?? settings.uploadSymlinks }, set: { symlinks = $0 })) {
                    ForEach(SymlinkMode.allCases) { mode in
                        Text(settings.t(mode.titleKey)).tag(mode)
                    }
                }
                .accessibilityIdentifier("descarcator.uploadTarget.symlinks")
            }
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .lineLimit(5)
            }
            HStack {
                Spacer()
                Button(settings.t(.buttonCancel), role: .cancel) {
                    model.cancelUploadTarget()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(settings.t(.uploadTargetUpload)) { upload() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(remote == nil || error != nil || request.items.isEmpty || model.engineStates[.rclone]?.isRunning != true)
                    .accessibilityIdentifier("descarcator.uploadTarget.upload")
            }
        }
        .padding(20)
        .frame(width: Self.width)
        .task(id: "\(remoteName)\n\(path)\n\(showsFolders)") { await load() }
        .onAppear {
            // Önerilen bağlantı yoksa (ör. bağlantılar açılış sürerken geldi) ilk bağlantı seçilir.
            if remote == nil, let first = model.remotes.first { remoteName = first.name }
        }
        .onChange(of: model.remotes) { _, remotes in
            if remote == nil, let first = remotes.first { remoteName = first.name }
        }
    }

    private func load() async {
        folders = nil
        error = nil
        guard let remote, showsFolders else { return }
        if let preview = request.preview {
            folders = preview
            return
        }
        do {
            folders = try await model.remoteFolders(in: path, on: remote)
        } catch {
            folders = []
            self.error = settings.engineError(error)
        }
    }

    private func upload() {
        guard let remote else { return }
        let items = request.items
        let folder = path
        let symlinks = hasFolders ? symlinks : nil
        dismiss()
        Task {
            // Madde 487: aynı adlı öğe sorusu açılmadıysa kestirmenin kopyaları artık yalnızca başlayan yüklemeleriyle kalır.
            if await model.uploadFromOtherApp(items, toRemote: remote.name, folder: folder, symlinks: symlinks) != .asking {
                model.sheetReleasedShortcutFiles(items)
            }
        }
    }
}
