// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import SwiftUI

/// Uzak dosya tarayıcısı (Cyberduck'taki gibi): klasörlerde gezinme, indirme, yükleme, klasör oluşturma ve silme.
struct RemoteBrowserView: View {
    /// Bu görünümün tarayıcısı: ana pencerede `AppModel.mainBrowser`, tarayıcı penceresinde kendi oturumu (madde 37).
    @Bindable var session: BrowserSession
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var sortOrder = [KeyPathComparator(\RemoteEntry.name, comparator: .localizedStandard)]
    @State private var newFolderName = ""
    @State private var newFileName = ""
    @State private var dragOut = RemoteDragOut()

    var body: some View {
        // Tarayıcı penceresinin kendi uyarısı (madde 37); ana pencerenin tarayıcısının uyarıları `AppModel.alert`'tedir.
        browserContent
            .alertItem($session.alert, settings: settings)
            // Finder'a sürükleme yalnızca bu görünümün penceresinde başlar (her pencerenin kendi oturumu vardır).
            .background(HostWindowReader { dragOut.window = $0 })
    }

    @ViewBuilder
    private var browserContent: some View {
        if let state = session.browser {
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
                    Table(session.sortedDisplayedEntries(using: sortOrder), selection: $session.selection, sortOrder: $sortOrder) {
                        TableColumn(settings.t(.browserName), value: \.name, comparator: .localizedStandard) { entry in
                            Label {
                                if session.renamingEntry == entry.id {
                                    RenameField(entry: entry, model: model, session: session)
                                } else {
                                    // Alt klasörlerde aramada geçerli klasöre göre yol gösterilir ("alt/dosya.txt").
                                    Text(OpenSafety.visibleName(session.displayedName(entry)))
                                        .lineLimit(1)
                                        .truncationMode(session.isSearchingSubfolders ? .middle : .tail)
                                        .help(session.isSearchingSubfolders ? OpenSafety.visibleName(session.displayedName(entry)) : "")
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
                        let entries = session.listedEntries.filter { ids.contains($0.id) }
                        if !entries.isEmpty {
                            Button(settings.t(.browserDownload), systemImage: "arrow.down.circle") { model.download(entries, in: session) }
                            Button(settings.t(.browserDownloadTo), systemImage: "folder.badge.arrow.down") {
                                DownloadPanels.chooseFolder(for: entries, model: model, session: session)
                            }
                            if entries.count == 1, let entry = entries.first {
                                Button(settings.t(.browserDownloadAs), systemImage: "square.and.arrow.down") {
                                    DownloadPanels.chooseName(for: entry, model: model, session: session)
                                }
                            }
                            if entries.count == 1, let entry = entries.first, entry.isDirectory {
                                Button(settings.t(.browserOpen), systemImage: "folder") { model.navigate(to: entry.path, in: session) }
                                // Madde 115: başlamadan önce dosya sayısı, boyut ve dışarıda kalanlar.
                                Button(settings.t(.browserPreviewDownload), systemImage: "list.bullet.rectangle") {
                                    model.previewDownload(entry, in: session)
                                }
                                .disabled(model.engineStates[.rclone]?.isRunning != true)
                                // Klasör eşitleme (madde 31).
                                Button(settings.t(.syncNew), systemImage: "arrow.triangle.2.circlepath") {
                                    model.beginSyncPair(remote: state.remote.name, path: entry.path)
                                }
                            }
                            if entries.count == 1, let entry = entries.first, !entry.isDirectory {
                                Button(settings.t(.browserQuickLook), systemImage: "eye") { model.quickLook(entry, in: session) }
                                    .disabled(model.engineStates[.rclone]?.isRunning != true)
                                Divider()
                                Button(settings.t(.browserEdit), systemImage: "pencil") { model.edit(entry, in: session) }
                                    .disabled(model.engineStates[.rclone]?.isRunning != true)
                                Menu(settings.t(.browserEditWith)) {
                                    ForEach(EditorApps.applications(forName: entry.name), id: \.self) { application in
                                        Button {
                                            model.edit(entry, with: application, in: session)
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
                                            model.edit(entry, with: application, in: session)
                                        }
                                    }
                                }
                                .disabled(model.engineStates[.rclone]?.isRunning != true)
                                Divider()
                            }
                            if entries.count == 1, let entry = entries.first {
                                Button(settings.t(.browserGetInfo), systemImage: "info.circle") { model.showInfo(entry, in: session) }
                                Button(settings.t(.browserRename), systemImage: "pencil.and.list.clipboard") { model.beginRename(entry, in: session) }
                            }
                            Button(settings.t(.browserMoveTo), systemImage: "folder") { model.requestMove(entries, in: session) }
                            Button(settings.t(.browserDuplicate), systemImage: "plus.square.on.square") { model.duplicate(entries, in: session) }
                            Divider()
                            if entries.count == 1, let entry = entries.first {
                                if RemoteAddress.hasURL(type: state.remote.type) {
                                    Button(settings.t(.browserCopyAddress), systemImage: "doc.on.clipboard") {
                                        Task { await model.copyAddress(entry, in: session) }
                                    }
                                }
                                Button(settings.t(.browserCopyRclonePath), systemImage: "terminal") { model.copyRclonePath(entry, in: session) }
                            }
                            if entries.count == 1, let entry = entries.first, model.canShareLink(entry, in: session) {
                                Button(settings.t(.browserShareLink), systemImage: "link") { model.requestShareLink(entry, in: session) }
                            }
                            if entries.count == 1, let entry = entries.first, !entry.isDirectory {
                                Button(settings.t(.browserVersions), systemImage: "clock.arrow.circlepath") { model.requestVersions(entry, in: session) }
                            }
                            Divider()
                            Button(settings.t(.browserDelete), systemImage: "trash", role: .destructive) { model.requestDeleteRemote(entries, in: session) }
                        } else {
                            // Boş alanda: geçerli klasörde yeni klasör ya da boş dosya.
                            Button(settings.t(.browserNewFolder), systemImage: "folder.badge.plus") { session.newFolderPrompt = true }
                            Button(settings.t(.browserNewFile), systemImage: "doc.badge.plus") { session.newFilePrompt = true }
                        }
                    } primaryAction: { ids in
                        // Enter yeniden adlandırmayı başlattıysa (ya da ad değiştiriliyorsa) açılmaz.
                        guard session.renamingEntry == nil else { return }
                        if let entry = session.listedEntries.first(where: { ids.contains($0.id) }) { model.open(entry, in: session) }
                    }
                    .accessibilityIdentifier(RemoteDragOut.tableIdentifier)
                    // Enter: seçili öğenin adı yerinde değiştirilir (Cyberduck ve Finder'daki gibi).
                    .onKeyPress(.return) {
                        guard session.renamingEntry == nil, session.selection.count == 1,
                              let entry = session.selectedEntries.first else { return .ignored }
                        model.beginRename(entry, in: session)
                        return .handled
                    }
                    // Boşluk: Finder'daki gibi Hızlı Bakış (yeniden basınca kapanır).
                    // Görünüm › Hızlı Bakış menüsü Boşluk'u önce alır (madde 66); menü devre dışıyken tuş buraya gelir.
                    .onKeyPress(.space) { model.toggleBrowserQuickLook(in: session) ? .handled : .ignored }
                    // ← / →: üst klasöre çık / tek seçili klasöre gir (yalnızca ad değiştirilmiyorsa ve metin düzenlenmiyorsa).
                    .onKeyPress(.leftArrow, phases: .down) { press in
                        guard press.modifiers.intersection([.command, .option, .control]).isEmpty else { return .ignored }
                        return model.navigateToParentBrowserFolder(in: session) ? .handled : .ignored
                    }
                    .onKeyPress(.rightArrow, phases: .down) { press in
                        guard press.modifiers.intersection([.command, .option, .control]).isEmpty else { return .ignored }
                        return model.enterSelectedBrowserFolder(in: session) ? .handled : .ignored
                    }
                    // ⌫ / ⌦: seçili öğelerin silinmesi sorulur (aktarım listesindeki düz ⌫ gibi; ⌘⌫ menüdeki Kaldır'dır).
                    .onKeyPress(keys: [.delete, .deleteForward], phases: .down) { press in
                        guard press.modifiers.intersection([.command, .option, .control]).isEmpty,
                              model.canRemoveSelection(in: session) else { return .ignored }
                        model.removeSelectionCommand(in: session)
                        return .handled
                    }
                    .onAppear { dragOut.install(model: model, session: session) }
                    .onDisappear { dragOut.uninstall() }
                    // ↑ / ↓: açılan klasörün listesi klavye odağını alır (Finder'daki gibi); kenar çubuğundan bağlantı
                    // seçilince odak kenar çubuğunda kalıyor ve ok tuşları bağlantı değiştiriyordu.
                    .onChange(of: [state.remote.name, state.path], initial: true) { dragOut.focusTable() }

                    if let empty = session.emptyState { emptyView(empty) }
                }
                // Madde 534: süren sunucu işleri ve bu bağlantının aktarımları; liste kullanılabilir kalır.
                // Canlandırma yalnızca kartındır: listeyi de kapsayınca silmeden sonra satırların kalkması canlandırılıyor ve
                // tablonun şeritli arka planı bozuluyordu (1.2.5'in ilk derlemesi).
                .overlay(alignment: .bottomTrailing) {
                    BrowserActivityCard(session: session, remote: state.remote.name)
                        .padding(12)
                        .animation(.easeInOut(duration: 0.2), value: session.activities.map(\.id))
                }
                // Alt klasörlerde aramanın sınırı aşıldı: yalnızca ilk sonuçlar gösteriliyor (tek satır, yüksekliği sabit).
                if session.searchTruncated {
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
            .sheet(item: $session.shareLinkRequest) { ShareLinkSheet(request: $0) }
            .sheet(item: $session.versionsRequest) { PreviousVersionsSheet(request: $0) }
            .sheet(item: $session.moveRequest) { MoveToSheet(request: $0) }
            .sheet(item: $session.sameNameRequest) { SameNameSheet(request: $0) }
            // Hızlı Bakış paneli ana pencerenin kökündedir (`QuickLookPanelHost`, madde 89); önizleme bitince (panel kapandı,
            // Boşluk, başka bir dosya) gösterilen dosyanın önbelleği silinir.
            .onChange(of: session.quickLookURL) { closed, url in
                if url == nil, let closed { model.quickLookClosed(closed, in: session) }
            }
            .alert(settings.t(.browserNewFolderTitle), isPresented: $session.newFolderPrompt) {
                TextField(settings.t(.browserNewFolderPlaceholder), text: $newFolderName)
                Button(settings.t(.browserNewFolderCreate)) {
                    let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    newFolderName = ""
                    if !name.isEmpty { model.makeFolder(named: name, in: session) }
                }
                Button(settings.t(.buttonCancel), role: .cancel) { newFolderName = "" }
            }
            .alert(settings.t(.browserNewFileTitle), isPresented: $session.newFilePrompt) {
                TextField(settings.t(.browserNewFilePlaceholder), text: $newFileName)
                Button(settings.t(.browserNewFolderCreate)) {
                    let name = newFileName
                    newFileName = ""
                    if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { Task { await model.makeFile(named: name, in: session) } }
                }
                Button(settings.t(.buttonCancel), role: .cancel) { newFileName = "" }
            }
        } else if let name = session.disconnectedRemote, !session.isMain || model.selectedRemoteName == name {
            ContentUnavailableView {
                Label(settings.t(.browserDisconnectedTitle), systemImage: "eject.circle")
            } description: {
                Text(settings.t(.browserDisconnectedMessage, OpenSafety.visibleName(name)))
            } actions: {
                Button(settings.t(.browserConnect)) { model.reconnect(name, in: session) }
                    .disabled(model.engineStates[.rclone]?.isRunning != true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if session.isMain {
            ContentUnavailableView(settings.t(.browserNoConnection), systemImage: "server.rack",
                                   description: Text(settings.t(.browserNoConnectionHint)))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // Tarayıcı penceresinde kenar çubuğu yok: bağlantı buradan seçilir (madde 37).
            ContentUnavailableView {
                Label(settings.t(.browserNoConnection), systemImage: "server.rack")
            } description: {
                Text(settings.t(.browserWindowNoConnectionHint))
            } actions: {
                BrowserConnectionMenu(session: session)
            }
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
                Button(settings.t(.browserReload)) { Task { await model.reloadBrowser(in: session) } }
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
                Text(settings.t(session.isSearchingSubfolders ? .browserNoMatchesSubfoldersMessage : .browserNoMatchesMessage))
            } actions: {
                Button(settings.t(.emptyClearSearch)) { model.setBrowserQuery("", in: session) }
                    .accessibilityIdentifier("descarcator.browser.clearSearch")
            }
        }
    }

    private func icon(for entry: RemoteEntry) -> NSImage {
        FileIconCache.icon(forName: entry.name, isDirectory: entry.isDirectory)
    }

    private func pathBar(_ state: RemoteBrowserState) -> some View {
        let components = RemotePath.components(state.path)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                Button {
                    model.navigate(to: "", in: session)
                } label: {
                    Label(OpenSafety.visibleName(state.remote.name), systemImage: RemoteIcon.systemImage(for: state.remote.type))
                }
                .buttonStyle(.borderless)
                .modifier(PathBarDropTarget(model: model, session: session, folder: ""))
                ForEach(Array(components.enumerated()), id: \.offset) { index, component in
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    let folder = components.prefix(index + 1).joined(separator: "/")
                    Button(OpenSafety.visibleName(component)) {
                        model.navigate(to: folder, in: session)
                    }
                    .buttonStyle(.borderless)
                    .modifier(PathBarDropTarget(model: model, session: session, folder: folder))
                }
                if state.isLoading || session.quickLookLoading != nil || session.search.isRunning {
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
            Button(settings.t(.reauthTitle)) { Task { await model.beginReauthorization(remote.name, from: session) } }
                .disabled(model.engineStates[.rclone]?.isRunning != true)
                .accessibilityIdentifier("descarcator.browser.reauthorize")
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    @ToolbarContentBuilder
    private func browserToolbar(_ state: RemoteBrowserState) -> some ToolbarContent {
        let selected = session.displayedEntries.filter { session.selection.contains($0.id) }
        ToolbarItemGroup(placement: .navigation) {
            // Geri ve İleri (madde 34; ⌘[ ve ⌘]).
            Button {
                model.goBack(in: session)
            } label: {
                Label(settings.t(.browserBack), systemImage: "chevron.left")
            }
            .help(settings.t(.browserBack))
            .disabled(!session.canGoBack)
            .accessibilityIdentifier("descarcator.browser.back")

            Button {
                model.goForward(in: session)
            } label: {
                Label(settings.t(.browserForward), systemImage: "chevron.right")
            }
            .help(settings.t(.browserForward))
            .disabled(!session.canGoForward)
            .accessibilityIdentifier("descarcator.browser.forward")

            Button {
                model.navigate(to: RemotePath.parent(state.path), in: session)
            } label: {
                Label(settings.t(.browserUp), systemImage: "chevron.up")
            }
            .help(settings.t(.browserUp))
            .disabled(state.path.isEmpty)

            Button {
                Task { await model.reloadBrowser(in: session) }
            } label: {
                Label(settings.t(.browserReload), systemImage: "arrow.clockwise")
            }
            .help(settings.t(.browserReload))

            // Görünüm seçenekleri (madde 29): gizli öğeler ve alt klasörlerde arama.
            Menu {
                Toggle(settings.t(.browserShowHidden), isOn: Binding(get: { settings.browserShowsHiddenFiles },
                                                                     set: { if $0 != settings.browserShowsHiddenFiles { model.toggleHiddenFiles() } }))
                Toggle(settings.t(.browserSearchSubfolders), isOn: Binding(get: { session.searchesSubfolders },
                                                                           set: { model.setSearchesSubfolders($0, in: session) }))
                    .help(settings.t(.browserSearchSubfoldersHelp))
            } label: {
                Label(settings.t(.browserViewOptions), systemImage: "eye")
            }
            .help(settings.t(.browserViewOptions))
            .accessibilityIdentifier("descarcator.browser.viewOptions")

            Button {
                model.requestDisconnect(state.remote.name, in: session)
            } label: {
                Label(settings.t(.browserDisconnect), systemImage: "eject")
            }
            .help(settings.t(.browserDisconnect))
            .accessibilityIdentifier("descarcator.browser.disconnect")

            // Finder'da bağlama ya da kaldırma (madde 44).
            if model.isMounted(state.remote.name) {
                Button {
                    model.requestUnmount(state.remote.name, in: session)
                } label: {
                    Label(settings.t(.volumeUnmount), systemImage: "externaldrive.badge.minus")
                }
                .help(settings.t(.volumeUnmountHelp))
                .accessibilityIdentifier("descarcator.browser.unmount")
            } else {
                Button {
                    model.mount(state.remote.name, in: session)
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
                model.download(selected, in: session)
            } label: {
                Label(settings.t(.browserDownload), systemImage: "arrow.down.circle")
            }
            .help(settings.t(.browserDownload))
            .disabled(selected.isEmpty)
            .accessibilityIdentifier("descarcator.browser.download")

            Button {
                model.chooseUpload(in: session)
            } label: {
                Label(settings.t(.browserUpload), systemImage: "arrow.up.circle")
            }
            .help(settings.t(.browserUploadHelp))

            Button {
                model.choosePreviewUpload(in: session)
            } label: {
                Label(settings.t(.browserPreviewUpload), systemImage: "list.bullet.rectangle")
            }
            .help(settings.t(.browserPreviewUpload))

            Button {
                session.newFolderPrompt = true
            } label: {
                Label(settings.t(.browserNewFolder), systemImage: "folder.badge.plus")
            }
            .help(settings.t(.browserNewFolder))

            Button {
                session.newFilePrompt = true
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
                model.requestDeleteRemote(selected, in: session)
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
    let session: BrowserSession
    @State private var text: String
    @State private var selection: TextSelection?
    @State private var finished = false
    @FocusState private var focused: Bool

    init(entry: RemoteEntry, model: AppModel, session: BrowserSession) {
        self.entry = entry
        self.model = model
        self.session = session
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
                session.renamingEntry = nil
            }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { commit() }
            }
            .accessibilityIdentifier("descarcator.browser.rename")
    }

    private func commit() {
        guard !finished else { return }
        finished = true
        model.rename(entry, to: text, in: session)
    }
}

import UniformTypeIdentifiers
