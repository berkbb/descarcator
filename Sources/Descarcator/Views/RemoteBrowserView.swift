// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import DescarcatorCore
import QuickLook
import SwiftUI

/// Uzak dosya tarayıcısı (Cyberduck'taki gibi): klasörlerde gezinme, indirme, yükleme, klasör oluşturma ve silme.
struct RemoteBrowserView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var sortOrder = [KeyPathComparator(\RemoteEntry.name, comparator: .localizedStandard)]
    @State private var newFolderName = ""
    @State private var newFileName = ""
    @State private var dragOut = RemoteDragOut()

    var body: some View {
        @Bindable var model = model
        if let state = model.browser {
            VStack(spacing: 0) {
                pathBar(state)
                Divider()
                if model.offersDescarcatorClient(state.remote) {
                    sharedClientSwitchNotice(state.remote)
                    Divider()
                } else if state.remote.usesSharedGoogleClient {
                    sharedGoogleClientNotice
                    Divider()
                }
                ZStack {
                    Table(sorted(model.displayedBrowserEntries), selection: $model.browserSelection, sortOrder: $sortOrder) {
                        TableColumn(settings.t(.browserName), value: \.name, comparator: .localizedStandard) { entry in
                            Label {
                                if model.renamingEntry == entry.id {
                                    RenameField(entry: entry, model: model)
                                } else {
                                    // Alt klasörlerde aramada geçerli klasöre göre yol gösterilir ("alt/dosya.txt").
                                    Text(OpenSafety.visibleName(model.displayedName(entry)))
                                        .lineLimit(1)
                                        .truncationMode(model.isSearchingSubfolders ? .middle : .tail)
                                        .help(model.isSearchingSubfolders ? OpenSafety.visibleName(model.displayedName(entry)) : "")
                                }
                            } icon: {
                                Image(nsImage: icon(for: entry))
                                    .resizable()
                                    .frame(width: 16, height: 16)
                            }
                        }
                        TableColumn(settings.t(.browserSize)) { entry in
                            Text(entry.size.map(settings.bytes) ?? "—")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        .width(min: 70, ideal: 90, max: 140)
                        TableColumn(settings.t(.browserModified)) { entry in
                            Text(settings.date(entry.modified))
                                .foregroundStyle(.secondary)
                        }
                        .width(min: 120, ideal: 160, max: 220)
                    }
                    .contextMenu(forSelectionType: RemoteEntry.ID.self) { ids in
                        let entries = model.listedBrowserEntries.filter { ids.contains($0.id) }
                        if !entries.isEmpty {
                            Button(settings.t(.browserDownload), systemImage: "arrow.down.circle") { model.download(entries) }
                            Button(settings.t(.browserDownloadTo), systemImage: "folder.badge.arrow.down") {
                                DownloadPanels.chooseFolder(for: entries, model: model)
                            }
                            if entries.count == 1, let entry = entries.first {
                                Button(settings.t(.browserDownloadAs), systemImage: "square.and.arrow.down") {
                                    DownloadPanels.chooseName(for: entry, model: model)
                                }
                            }
                            if entries.count == 1, let entry = entries.first, entry.isDirectory {
                                Button(settings.t(.browserOpen), systemImage: "folder") { model.navigate(to: entry.path) }
                                // Klasör eşitleme (madde 31).
                                Button(settings.t(.syncNew), systemImage: "arrow.triangle.2.circlepath") {
                                    model.beginSyncPair(remote: state.remote.name, path: entry.path)
                                }
                            }
                            if entries.count == 1, let entry = entries.first, !entry.isDirectory {
                                Button(settings.t(.browserQuickLook), systemImage: "eye") { model.quickLook(entry) }
                                    .disabled(model.engineStates[.rclone]?.isRunning != true)
                                Divider()
                                Button(settings.t(.browserEdit), systemImage: "pencil") { model.edit(entry) }
                                    .disabled(model.engineStates[.rclone]?.isRunning != true)
                                Menu(settings.t(.browserEditWith)) {
                                    ForEach(EditorApps.applications(forName: entry.name), id: \.self) { application in
                                        Button {
                                            model.edit(entry, with: application)
                                        } label: {
                                            Label {
                                                Text(EditorApps.displayName(application))
                                            } icon: {
                                                Image(nsImage: EditorApps.icon(application))
                                            }
                                        }
                                    }
                                    Divider()
                                    Button(settings.t(.browserEditWithOther)) {
                                        if let application = EditorApps.chooseOther(prompt: settings.t(.buttonChoose)) {
                                            model.edit(entry, with: application)
                                        }
                                    }
                                }
                                .disabled(model.engineStates[.rclone]?.isRunning != true)
                                Divider()
                            }
                            if entries.count == 1, let entry = entries.first {
                                Button(settings.t(.browserGetInfo), systemImage: "info.circle") { model.showInfo(entry) }
                                Button(settings.t(.browserRename), systemImage: "pencil.and.list.clipboard") { model.beginRename(entry) }
                            }
                            Button(settings.t(.browserMoveTo), systemImage: "folder") { model.requestMove(entries) }
                            Button(settings.t(.browserDuplicate), systemImage: "plus.square.on.square") { model.duplicate(entries) }
                            Divider()
                            if entries.count == 1, let entry = entries.first {
                                if RemoteAddress.hasURL(type: state.remote.type) {
                                    Button(settings.t(.browserCopyAddress), systemImage: "doc.on.clipboard") {
                                        Task { await model.copyAddress(entry) }
                                    }
                                }
                                Button(settings.t(.browserCopyRclonePath), systemImage: "terminal") { model.copyRclonePath(entry) }
                            }
                            if entries.count == 1, let entry = entries.first, model.canShareLink(entry) {
                                Button(settings.t(.browserShareLink), systemImage: "link") { model.requestShareLink(entry) }
                            }
                            if entries.count == 1, let entry = entries.first, !entry.isDirectory {
                                Button(settings.t(.browserVersions), systemImage: "clock.arrow.circlepath") { model.requestVersions(entry) }
                            }
                            Divider()
                            Button(settings.t(.browserDelete), systemImage: "trash", role: .destructive) { model.requestDeleteRemote(entries) }
                        } else {
                            // Boş alanda: geçerli klasörde yeni klasör ya da boş dosya.
                            Button(settings.t(.browserNewFolder), systemImage: "folder.badge.plus") { model.newFolderPrompt = true }
                            Button(settings.t(.browserNewFile), systemImage: "doc.badge.plus") { model.newFilePrompt = true }
                        }
                    } primaryAction: { ids in
                        // Enter yeniden adlandırmayı başlattıysa (ya da ad değiştiriliyorsa) açılmaz.
                        guard model.renamingEntry == nil else { return }
                        if let entry = model.listedBrowserEntries.first(where: { ids.contains($0.id) }) { model.open(entry) }
                    }
                    .accessibilityIdentifier(RemoteDragOut.tableIdentifier)
                    // Enter: seçili öğenin adı yerinde değiştirilir (Cyberduck ve Finder'daki gibi).
                    .onKeyPress(.return) {
                        guard model.renamingEntry == nil, model.browserSelection.count == 1,
                              let entry = model.selectedBrowserEntries.first else { return .ignored }
                        model.beginRename(entry)
                        return .handled
                    }
                    // Boşluk: Finder'daki gibi Hızlı Bakış (yeniden basınca kapanır).
                    .onKeyPress(.space) {
                        guard model.renamingEntry == nil else { return .ignored }
                        if model.quickLookURL != nil || model.quickLookLoading != nil {
                            model.endQuickLook()
                            return .handled
                        }
                        guard model.browserSelection.count == 1, let entry = model.selectedBrowserEntries.first, !entry.isDirectory else {
                            return .ignored
                        }
                        model.quickLook(entry)
                        return .handled
                    }
                    .onAppear { dragOut.install(model: model) }
                    .onDisappear { dragOut.uninstall() }

                    if let empty = model.browserEmptyState { emptyView(empty) }
                }
                // Alt klasörlerde aramanın sınırı aşıldı: yalnızca ilk sonuçlar gösteriliyor (tek satır, yüksekliği sabit).
                if model.browserSearchTruncated {
                    Divider()
                    Text(settings.t(.browserSearchTruncated, RemoteEntryFilter.searchResultLimit))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                }
            }
            .toolbar { browserToolbar(state) }
            .sheet(item: $model.shareLinkRequest) { ShareLinkSheet(request: $0) }
            .sheet(item: $model.versionsRequest) { PreviousVersionsSheet(request: $0) }
            .sheet(item: $model.moveRequest) { MoveToSheet(request: $0) }
            .sheet(item: $model.sameNameRequest) { SameNameSheet(request: $0) }
            // QLPreviewPanel; panel kapanınca bağlantı nil olur ve önbellek silinir.
            .quickLookPreview($model.quickLookURL)
            .onChange(of: model.quickLookURL) { closed, url in
                if url == nil, let closed { model.quickLookClosed(closed) }
            }
            .alert(settings.t(.browserNewFolderTitle), isPresented: $model.newFolderPrompt) {
                TextField(settings.t(.browserNewFolderPlaceholder), text: $newFolderName)
                Button(settings.t(.browserNewFolderCreate)) {
                    let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    newFolderName = ""
                    if !name.isEmpty { model.makeFolder(named: name) }
                }
                Button(settings.t(.buttonCancel), role: .cancel) { newFolderName = "" }
            }
            .alert(settings.t(.browserNewFileTitle), isPresented: $model.newFilePrompt) {
                TextField(settings.t(.browserNewFilePlaceholder), text: $newFileName)
                Button(settings.t(.browserNewFolderCreate)) {
                    let name = newFileName
                    newFileName = ""
                    if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { Task { await model.makeFile(named: name) } }
                }
                Button(settings.t(.buttonCancel), role: .cancel) { newFileName = "" }
            }
        } else if let name = model.disconnectedRemote, model.selectedRemoteName == name {
            ContentUnavailableView {
                Label(settings.t(.browserDisconnectedTitle), systemImage: "eject.circle")
            } description: {
                Text(settings.t(.browserDisconnectedMessage, OpenSafety.visibleName(name)))
            } actions: {
                Button(settings.t(.browserConnect)) { model.reconnect(name) }
                    .disabled(model.engineStates[.rclone]?.isRunning != true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView(settings.t(.browserNoConnection), systemImage: "server.rack",
                                   description: Text(settings.t(.browserNoConnectionHint)))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Liste yerine gösterilen hâl: yükleniyor, hata, boş klasör, aramayla eşleşen öğe yok (madde 29).
    @ViewBuilder
    private func emptyView(_ empty: AppModel.BrowserEmptyState) -> some View {
        switch empty {
        case .loading, .searching:
            ProgressView()
        case .error(let error):
            ContentUnavailableView {
                Label(settings.t(.browserErrorTitle), systemImage: "exclamationmark.icloud")
            } description: {
                Text(error)
            } actions: {
                Button(settings.t(.browserReload)) { Task { await model.reloadBrowser() } }
            }
        case .empty:
            ContentUnavailableView(settings.t(.browserEmpty), systemImage: "folder")
        case .onlyHidden:
            ContentUnavailableView {
                Label(settings.t(.browserOnlyHidden), systemImage: "eye.slash")
            } actions: {
                Button(settings.t(.browserShowHidden)) { model.toggleHiddenFiles() }
            }
        case .noMatches(let query):
            ContentUnavailableView {
                Label(settings.t(.browserNoMatchesTitle, OpenSafety.visibleName(query)), systemImage: "magnifyingglass")
            } description: {
                Text(settings.t(model.isSearchingSubfolders ? .browserNoMatchesSubfoldersMessage : .browserNoMatchesMessage))
            } actions: {
                Button(settings.t(.emptyClearSearch)) { model.setBrowserQuery("") }
                    .accessibilityIdentifier("descarcator.browser.clearSearch")
            }
        }
    }

    private func sorted(_ entries: [RemoteEntry]) -> [RemoteEntry] {
        // Klasörler önce; sonra seçilen sütuna göre.
        let folders = entries.filter(\.isDirectory).sorted(using: sortOrder)
        let files = entries.filter { !$0.isDirectory }.sorted(using: sortOrder)
        return folders + files
    }

    private func icon(for entry: RemoteEntry) -> NSImage {
        if entry.isDirectory { return NSWorkspace.shared.icon(for: .folder) }
        let ext = (entry.name as NSString).pathExtension
        return NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
    }

    private func pathBar(_ state: RemoteBrowserState) -> some View {
        let components = RemotePath.components(state.path)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                Button {
                    model.navigate(to: "")
                } label: {
                    Label(OpenSafety.visibleName(state.remote.name), systemImage: RemoteIcon.systemImage(for: state.remote.type))
                }
                .buttonStyle(.borderless)
                ForEach(Array(components.enumerated()), id: \.offset) { index, component in
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    Button(OpenSafety.visibleName(component)) {
                        model.navigate(to: components.prefix(index + 1).joined(separator: "/"))
                    }
                    .buttonStyle(.borderless)
                }
                if state.isLoading || model.quickLookLoading != nil || model.browserSearch.isRunning {
                    ProgressView().controlSize(.small).padding(.leading, 6)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
        .font(.callout)
    }

    /// rclone'un paylaşılan Google istemci kimliğiyle kurulmuş Drive bağlantısı: kimlik kullanımdan kaldırılıyor.
    /// Metnin yüksekliği pencere boyutunu etkilemez: `fixedSize` yok, satır sayısı sınırlı (gerekirse kısaltılır, tamamı
    /// ipucunda). Sarılan metnin yüksekliği genişliğe bağlıyken pencerenin en küçük boyutuna yansırsa AppKit düzeni
    /// döngüye girer ("more Update Constraints in Window passes than there are views").
    private var sharedGoogleClientNotice: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(settings.t(.browserSharedGoogleClient))
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(settings.t(.browserSharedGoogleClient))
            Button(settings.t(.connectionOwnClientHelp)) { NSWorkspace.shared.open(ConnectionProfile.googleDrive.documentation) }
                .buttonStyle(.link)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    /// rclone'un paylaşılan istemcisini kullanan bağlantı, hizmetin Descarcator kaydı varken: tek tıkla yeniden oturum açılıp
    /// Descarcator'ın istemcisine geçilir. Yerleşim `sharedGoogleClientNotice` ile aynıdır (`fixedSize` yok).
    private func sharedClientSwitchNotice(_ remote: RemoteConnection) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "person.badge.key.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(settings.t(.browserSharedClientSwitch))
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(settings.t(.browserSharedClientSwitch))
            Button(settings.t(.reauthTitle)) { Task { await model.beginReauthorization(remote.name) } }
                .disabled(model.engineStates[.rclone]?.isRunning != true)
                .accessibilityIdentifier("descarcator.browser.reauthorize")
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    @ToolbarContentBuilder
    private func browserToolbar(_ state: RemoteBrowserState) -> some ToolbarContent {
        let selected = model.displayedBrowserEntries.filter { model.browserSelection.contains($0.id) }
        ToolbarItemGroup(placement: .navigation) {
            // Geri ve İleri (madde 34; ⌘[ ve ⌘]).
            Button {
                model.goBack()
            } label: {
                Label(settings.t(.browserBack), systemImage: "chevron.left")
            }
            .help(settings.t(.browserBack))
            .disabled(!model.canGoBack)
            .accessibilityIdentifier("descarcator.browser.back")

            Button {
                model.goForward()
            } label: {
                Label(settings.t(.browserForward), systemImage: "chevron.right")
            }
            .help(settings.t(.browserForward))
            .disabled(!model.canGoForward)
            .accessibilityIdentifier("descarcator.browser.forward")

            Button {
                model.navigate(to: RemotePath.parent(state.path))
            } label: {
                Label(settings.t(.browserUp), systemImage: "chevron.up")
            }
            .help(settings.t(.browserUp))
            .disabled(state.path.isEmpty)

            Button {
                Task { await model.reloadBrowser() }
            } label: {
                Label(settings.t(.browserReload), systemImage: "arrow.clockwise")
            }
            .help(settings.t(.browserReload))

            // Görünüm seçenekleri (madde 29): gizli öğeler ve alt klasörlerde arama.
            Menu {
                Toggle(settings.t(.browserShowHidden), isOn: Binding(get: { settings.browserShowsHiddenFiles },
                                                                     set: { if $0 != settings.browserShowsHiddenFiles { model.toggleHiddenFiles() } }))
                Toggle(settings.t(.browserSearchSubfolders), isOn: Binding(get: { model.browserSearchesSubfolders },
                                                                           set: { model.setSearchesSubfolders($0) }))
                    .help(settings.t(.browserSearchSubfoldersHelp))
            } label: {
                Label(settings.t(.browserViewOptions), systemImage: "eye")
            }
            .help(settings.t(.browserViewOptions))
            .accessibilityIdentifier("descarcator.browser.viewOptions")

            Button {
                model.requestDisconnect(state.remote.name)
            } label: {
                Label(settings.t(.browserDisconnect), systemImage: "eject")
            }
            .help(settings.t(.browserDisconnect))
            .accessibilityIdentifier("descarcator.browser.disconnect")

            // Finder'da bağlama ya da kaldırma (madde 44).
            if model.isMounted(state.remote.name) {
                Button {
                    model.requestUnmount(state.remote.name)
                } label: {
                    Label(settings.t(.volumeUnmount), systemImage: "externaldrive.badge.minus")
                }
                .help(settings.t(.volumeUnmountHelp))
                .accessibilityIdentifier("descarcator.browser.unmount")
            } else {
                Button {
                    model.mount(state.remote.name)
                } label: {
                    Label(settings.t(.volumeMount), systemImage: "externaldrive.badge.plus")
                }
                .help(settings.t(.volumeMountHelp))
                .disabled(!model.canMount(state.remote.name))
                .accessibilityIdentifier("descarcator.browser.mount")
            }
        }
        ToolbarItemGroup(placement: .secondaryAction) {
            Button {
                model.download(selected)
            } label: {
                Label(settings.t(.browserDownload), systemImage: "arrow.down.circle")
            }
            .help(settings.t(.browserDownload))
            .disabled(selected.isEmpty)
            .accessibilityIdentifier("descarcator.browser.download")

            Button {
                model.chooseUpload()
            } label: {
                Label(settings.t(.browserUpload), systemImage: "arrow.up.circle")
            }
            .help(settings.t(.browserUploadHelp))

            Button {
                model.newFolderPrompt = true
            } label: {
                Label(settings.t(.browserNewFolder), systemImage: "folder.badge.plus")
            }
            .help(settings.t(.browserNewFolder))

            Button {
                model.newFilePrompt = true
            } label: {
                Label(settings.t(.browserNewFile), systemImage: "doc.badge.plus")
            }
            .help(settings.t(.browserNewFile))
            .disabled(model.engineStates[.rclone]?.isRunning != true)

            // Geçerli klasörü yerel bir klasörle eşitle (madde 31).
            Button {
                model.beginSyncPair(remote: state.remote.name, path: state.path)
            } label: {
                Label(settings.t(.syncNew), systemImage: "arrow.triangle.2.circlepath")
            }
            .help(settings.t(.syncNew))
            .disabled(model.engineStates[.rclone]?.isRunning != true)
            .accessibilityIdentifier("descarcator.browser.sync")

            Button(role: .destructive) {
                model.requestDeleteRemote(selected)
            } label: {
                Label(settings.t(.browserDelete), systemImage: "trash")
            }
            .help(settings.t(.browserDelete))
            .disabled(selected.isEmpty)
        }
    }
}

/// Tarayıcıda yerinde ad değiştirme alanı (Finder'daki gibi uzantısız ad seçili gelir). Enter ya da odağın başka yere
/// geçmesi adı değiştirir, Esc vazgeçer.
struct RenameField: View {
    let entry: RemoteEntry
    /// Model açıkça verilir: tablo hücreleri ayrı barındırıldığından ortamdaki model hücrenin alt görünümlerine ulaşmaz.
    let model: AppModel
    @State private var text: String
    @State private var selection: TextSelection?
    @State private var finished = false
    @FocusState private var focused: Bool

    init(entry: RemoteEntry, model: AppModel) {
        self.entry = entry
        self.model = model
        _text = State(initialValue: entry.name)
    }

    var body: some View {
        TextField("", text: $text, selection: $selection)
            .textFieldStyle(.plain)
            .focused($focused)
            .onAppear {
                focused = true
                let stem = entry.isDirectory ? entry.name : (entry.name as NSString).deletingPathExtension
                let end = text.index(text.startIndex, offsetBy: min(stem.isEmpty ? text.count : stem.count, text.count))
                selection = TextSelection(range: text.startIndex..<end)
            }
            .onSubmit { commit() }
            .onExitCommand {
                finished = true
                model.renamingEntry = nil
            }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { commit() }
            }
            .accessibilityIdentifier("descarcator.browser.rename")
    }

    private func commit() {
        guard !finished else { return }
        finished = true
        model.rename(entry, to: text)
    }
}

import UniformTypeIdentifiers
