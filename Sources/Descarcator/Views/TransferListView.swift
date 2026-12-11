// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    /// Madde 134: imlecin üzerinde durduğu Son satırı ⌫ ile kaldırılır.
    @State private var removeKey = RecentRemovalKey()

    var body: some View {
        @Bindable var model = model
        List(selection: Binding<SidebarItem?>(get: { model.sidebarSelection }, set: { model.sidebarSelection = $0 ?? .filter(.all) })) {
            // Ana sayfa (Arhivar'daki gibi): aktarım varken de karşılama ekranına dönülür.
            Section {
                Label(settings.t(.sidebarHome), systemImage: "house")
                    .tag(SidebarItem.home)
                    .accessibilityIdentifier("descarcator.sidebar.home")
            }
            Section(settings.t(.sidebarTransfers)) {
                // Madde 530: yedi sayı listenin tek bir geçişinden (her süzgeç listeyi ayrıca gezerdi).
                let counts = model.filterCounts
                ForEach(model.sidebarFilters) { filter in
                    Label(settings.t(filter.titleKey), systemImage: filter.systemImage)
                        .badge(counts[filter] ?? 0)
                        .tag(SidebarItem.filter(filter))
                        .accessibilityIdentifier("descarcator.sidebar.filter.\(filter.rawValue)")
                }
            }
            // Etiketler ve gruplar (madde 21): seçilen etiketin aktarımları listelenir.
            let labels = model.allLabels
            if !labels.isEmpty {
                Section(settings.t(.sidebarLabels)) {
                    ForEach(labels, id: \.self) { label in
                        SidebarLabelRow(label: label, model: model, settings: settings)
                    }
                }
            }
            Section(settings.t(.sidebarConnections)) {
                ForEach(model.remotes) { remote in
                    HStack(spacing: 6) {
                        Label(OpenSafety.visibleName(remote.name), systemImage: RemoteIcon.systemImage(for: remote.type))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        // Finder'da bağlı birim.
                        if let volume = model.volume(remote.name), volume.isMounted {
                            Image(systemName: "externaldrive.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .help(settings.t(.volumeMountedHelp, OpenSafety.visibleName(volume.mountPoint.path)))
                                .accessibilityLabel(settings.t(.volumeMountedHelp, OpenSafety.visibleName(volume.mountPoint.path)))
                        }
                        // Açık oturum (tarayıcıda açık, aktarımı süren ya da rclone'un önbelleğinde duran bağlantı).
                        if model.openSessions.contains(remote.name) {
                            Circle()
                                .fill(.green)
                                .frame(width: 7, height: 7)
                                .help(settings.t(.sessionOpen))
                                .accessibilityLabel(settings.t(.sessionOpen))
                        }
                    }
                        .help(remote.type)
                        .tag(SidebarItem.remote(remote.name))
                        // Finder'dan bırakılan öğeler bu bağlantıya yüklenir (madde 97; açık klasörüne ya da başlangıç
                        // klasörüne, `requestUpload`'ın soruları ve denetimleriyle).
                        .dropDestination(for: URL.self) { urls, _ in
                            _ = model.uploadDropped(urls, onConnection: remote.name)
                        }
                        .contextMenu {
                            // Bağlantı ayrı bir tarayıcı penceresinde (madde 37): iki sunucu yan yana.
                            Button(settings.t(.browserOpenInNewWindow), systemImage: "macwindow.badge.plus") {
                                model.openBrowserWindow(remote.name)
                            }
                            .disabled(model.engineStates[.rclone]?.isRunning != true)
                            .accessibilityIdentifier("descarcator.sidebar.openInNewWindow")
                            Divider()
                            Button(settings.t(.menuEditConnection), systemImage: "pencil") {
                                Task { await model.beginEditConnection(remote.name) }
                            }
                            .disabled(model.engineStates[.rclone]?.isRunning != true)
                            Button(settings.t(.menuDuplicateConnection), systemImage: "plus.square.on.square") {
                                Task { await model.beginDuplicateConnection(remote.name) }
                            }
                            .disabled(model.engineStates[.rclone]?.isRunning != true)
                            Divider()
                            if model.canReauthorize(remote) {
                                Button(settings.t(.connectionReauthorize), systemImage: "person.badge.key") {
                                    Task { await model.beginReauthorization(remote.name) }
                                }
                                .disabled(model.engineStates[.rclone]?.isRunning != true)
                                Divider()
                            }
                            if model.disconnectTarget(remote.name) != nil {
                                Button(settings.t(.browserDisconnect), systemImage: "eject") { model.requestDisconnect(remote.name) }
                                Divider()
                            }
                            // Finder'da bağlama (madde 44).
                            if model.isMounted(remote.name) {
                                Button(settings.t(.buttonShowInFinder), systemImage: "folder") { model.showVolume(remote.name) }
                                Button(settings.t(.volumeUnmount), systemImage: "externaldrive.badge.minus") { model.requestUnmount(remote.name) }
                            } else {
                                Button(settings.t(.volumeMount), systemImage: "externaldrive.badge.plus") { model.mount(remote.name) }
                                    .disabled(!model.canMount(remote.name))
                            }
                            Divider()
                            Button(settings.t(.connectionRemove), systemImage: "trash", role: .destructive) {
                                model.requestRemoveConnection(remote.name)
                            }
                        }
                }
                Button {
                    model.beginNewConnection()
                } label: {
                    Label(settings.t(.menuNewConnection), systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .disabled(model.engineStates[.rclone]?.isRunning != true)
                .accessibilityIdentifier("descarcator.sidebar.newConnection")
            }
            // Klasör eşitleme çiftleri (madde 31): tıklanınca sayfası açılır, menüden eşitlenir.
            if !model.syncPairs.isEmpty {
                Section(settings.t(.sidebarSync)) {
                    ForEach(model.syncPairs) { pair in
                        SyncPairRow(pair: pair, model: model, settings: settings)
                    }
                }
            }
            // Finder'da bağlı bağlantılar (madde 44): tıklanınca Finder'da açılır, menüden kaldırılır.
            if !model.volumes.isEmpty {
                Section(settings.t(.sidebarVolumes)) {
                    ForEach(model.volumes) { volume in
                        VolumeRow(volume: volume, model: model, settings: settings)
                    }
                }
            }
            // Son açılan bağlantılar ve klasörler (madde 52).
            let recent = model.recentConnections.prefix(5)
            if !recent.isEmpty {
                Section(settings.t(.sidebarRecent)) {
                    ForEach(recent) { entry in
                        HistoryRow(entry: entry, model: model, settings: settings, removeKey: removeKey)
                    }
                }
            }
            // Sunucudaki dosyaların düzenleme oturumları: tıklanınca düzenleyicide yeniden açılır, menüden bitirilir.
            if !model.editingSessions.isEmpty {
                Section(settings.t(.sidebarEditing)) {
                    ForEach(model.editingSessions) { session in
                        EditingSessionRow(session: session)
                    }
                }
            }
            // Yerel ağdaki sunucular: kullanıcı açınca taranır (macOS yerel ağ izni), tıklanınca bağlantı sayfası dolu açılır.
            Section(settings.t(.sidebarNearby)) {
                if !settings.discoverNearbyServers {
                    Button {
                        settings.discoverNearbyServers = true
                        model.startNearbyDiscovery()
                    } label: {
                        Label(settings.t(.nearbyFind), systemImage: "dot.radiowaves.left.and.right")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("descarcator.sidebar.findNearby")
                } else if model.nearbyServers.isEmpty {
                    // Sunucu yoksa bir süre sonra "bulunamadı" denir; tarama sürer, sağ tıkla durdurulur.
                    Label(settings.t(model.nearbySearchIsQuiet ? .nearbyNoneFound : .nearbySearching),
                          systemImage: "dot.radiowaves.left.and.right")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(settings.t(.nearbyListeningHelp))
                        .contextMenu {
                            Button(settings.t(.nearbyStop)) {
                                settings.discoverNearbyServers = false
                                model.stopNearbyDiscovery()
                            }
                        }
                        .accessibilityIdentifier("descarcator.sidebar.nearbySearching")
                } else {
                    ForEach(model.nearbyServers) { server in
                        Button {
                            Task { await model.openNearby(server) }
                        } label: {
                            Label(OpenSafety.visibleName(server.name), systemImage: server.type.systemImage)
                                .lineLimit(1)
                        }
                        .buttonStyle(.borderless)
                        .help(settings.t(.nearbyHelp, server.type.displayName, OpenSafety.visibleName(server.name)))
                        .disabled(model.engineStates[.rclone]?.isRunning != true)
                        .accessibilityIdentifier("descarcator.sidebar.nearby")
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .onAppear { removeKey.install { model.removeHistoryEntry($0) } }
        .onDisappear { removeKey.uninstall() }
        .safeAreaInset(edge: .bottom) {
            let failed = EngineKind.allCases.filter { if case .failed = model.engineStates[$0] { true } else { false } }
            if !failed.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(failed) { kind in
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .accessibilityHidden(true)
                            Text(settings.t(.engineFailed, kind.displayName))
                                .lineLimit(1)
                            Spacer()
                            Button(settings.t(.engineRestart)) { model.restartEngine(kind) }
                                .buttonStyle(.borderless)
                        }
                        .help({ if case .failed(let message) = model.engineStates[kind] { message } else { "" } }())
                    }
                }
                .font(.caption)
                .padding(10)
            }
        }
    }
}

enum RemoteIcon {
    static func systemImage(for type: String) -> String {
        switch type {
        case "sftp", "ftp", "smb": "server.rack"
        case "webdav", "http": "globe"
        case "s3", "b2", "azureblob", "gcs", "google cloud storage", "swift": "cloud"
        case "drive", "dropbox", "onedrive", "box", "pcloud", "mega", "yandex", "icloud", "iclouddrive": "icloud"
        case "protondrive": "lock.icloud"
        case "filescom": "folder.badge.person.crop"
        case "local", "alias": "folder"
        case "crypt": "lock.shield"
        default: "externaldrive.connected.to.line.below"
        }
    }
}

struct TransferListView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var model = model
        // Madde 530: gösterilen aktarımlar gövde başına bir kez süzülüp sıralanır; boş hâl onlardan çıkar.
        let transfers = model.visibleTransfers
        Group {
            if let empty = model.transferListEmptyState(visible: transfers) {
                TransferEmptyStateView(state: empty, model: model, settings: settings)
            } else {
                let compact = settings.compactRows
                List(selection: $model.selection) {
                    ForEach(transfers) { transfer in
                        Group {
                            if compact {
                                TransferCompactRow(transfer: transfer, model: model, settings: settings)
                            } else {
                                TransferRow(transfer: transfer, model: model, settings: settings)
                            }
                        }
                        .tag(transfer.id)
                        .contextMenu { TransferContextMenu(transfer: transfer, model: model, settings: settings) }
                        // Finder'a ya da başka bir uygulamaya sürükleme (madde 66): satır düzeyinde, tablo seçili satırların
                        // hepsini birlikte sürükler; öğesi olmayan satır yalnızca listede taşınır (sıralama bozulmaz).
                        .itemProvider { model.dragItemProvider(for: transfer.id) }
                    }
                    // Sürükleyerek sıralama (madde 18): görünen listede taşır, motorların sırası da izler. Başka bir
                    // sıralamada (madde 26) kapalıdır: bırakılan yer gösterilen sırayla liste sırası arasında belirsiz kalırdı.
                    .onMove(perform: settings.transferSort.allowsManualOrder ? { offsets, destination in
                        model.moveVisibleTransfers(fromOffsets: offsets, toOffset: destination)
                    } : nil)
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                // Kimlik listenin kendisinde, şeridi eklemeden önce: şeritle birlikte sarılınca şeridin düğmelerine de
                // yayılıyor ve onların kendi kimliklerini (`descarcator.transfers.sort`…) gölgeliyordu (madde 144).
                .accessibilityIdentifier("descarcator.transfers")
                .safeAreaInset(edge: .top, spacing: 0) { TransferListHeader(model: model, settings: settings) }
                // Satırların menüsü satırın kendisindedir; boş alanın menüsü (seçim boş) listeyi temizler.
                .contextMenu(forSelectionType: TransferID.self) { ids in
                    if ids.isEmpty {
                        ClearListButton(model: model, settings: settings)
                        Button(settings.t(.menuRemoveCompleted), systemImage: "checkmark.circle") { model.removeCompleted() }
                            .disabled(!model.transfers.contains { $0.status == .completed })
                    }
                } primaryAction: { ids in
                    if let id = ids.first { model.reveal(id) }
                }
                // ⌘C (madde 122): seçili biten indirmeler Finder'a yapıştırılacak dosyalar olarak kopyalanır.
                .onCopyCommand { model.copyableDownloads(model.selection).map { NSItemProvider(object: $0 as NSURL) } }
                .onDeleteCommand { model.requestRemoveFromList(model.selection) }
                // Boşluk: Görünüm › Hızlı Bakış menüsü tuşu önce alır; menü henüz güncellenmediyse tuş buraya gelir.
                .onKeyPress(.space) {
                    guard model.canToggleQuickLook else { return .ignored }
                    model.toggleQuickLook()
                    return .handled
                }
            }
        }
        // Hızlı Bakış paneli (madde 66) ana pencerenin kökündedir (`QuickLookPanelHost`, madde 89): birden çok öğe panelde
        // ok tuşlarıyla adımlanır; panel kapanınca `transferPreviewURL` nil olur.
    }
}

/// Bir satırın menüsü. Madde 530: ayrı bir görünümdür (`ArchiveMenuItems` gibi): menü içeriği her satırın gövdesinde,
/// her yenilemede kurulur; denetimleri (seçimin aktarımları ve hız sınırı hedefleri bütün listeyi gezer) yalnızca menü
/// gösterilirken hesaplansın.
struct TransferContextMenu: View {
    let transfer: Transfer
    let model: AppModel
    let settings: AppSettings

    private func transfers(_ ids: Set<TransferID>) -> [Transfer] { model.transfers.filter { ids.contains($0.id) } }

    var body: some View {
        let ids: Set<TransferID> = model.selection.contains(transfer.id) ? model.selection : [transfer.id]
        if AppModel.canResume(transfer) {
            Button(settings.t(transfer.status == .failed ? .menuRetry : .menuResume), systemImage: "play.fill") { model.resume(ids) }
        }
        // macOS klasöre yazdırmadı (madde 447): sık satırlarda da Gizlilik ayarlarına buradan gidilir.
        if transfer.status == .failed, transfer.noteKey == .blockedByMacOS {
            Button(settings.t(.openPrivacySettings), systemImage: "lock.shield") { model.openPrivacySettings() }
        }
        if AppModel.canPause(transfer) {
            Button(settings.t(.menuPause), systemImage: "pause.fill") { model.pause(ids) }
        }
        if let stop = AppModel.stopKind(transfer) {
            Button(settings.t(stop == .stopSeeding ? .rowStopSeeding : .rowStop), systemImage: "stop.fill") { model.requestStop(ids) }
        }
        if AppModel.canResumeNow(transfer) {
            Button(settings.t(.menuResumeNow), systemImage: "forward.end.fill") { model.resumeNow(ids) }
        }
        QueueMenu(ids: ids, model: model, settings: settings)
        LabelsMenu(ids: ids, model: model, settings: settings)
        // Aktarım başına hız sınırı (madde 112): bağlantılar ve sunucu aktarımları.
        if !model.itemLimitTargets(ids).isEmpty {
            Button(settings.t(.menuItemSpeedLimit), systemImage: "speedometer") { model.itemLimitRequest = ItemLimitRequest(ids: ids) }
                .accessibilityIdentifier("descarcator.transfer.speedLimit")
        }
        Divider()
        // Hızlı Bakış (madde 66): biten indirmelerin öğeleri; Boşluk da açar.
        Button(settings.t(.menuQuickLook), systemImage: "eye") { model.quickLookTransfers(ids) }
            .disabled(!transfers(ids).contains(where: TransferItems.isFinishedDownload))
            .accessibilityIdentifier("descarcator.transfer.quickLook")
        Button(settings.t(.menuReveal), systemImage: "folder") { model.reveal(transfer.id) }
        // Biten dosyanın SHA-256'sı (madde 124): kopyalanır, yapıştırılan değerle karşılaştırılır.
        Button(settings.t(.menuChecksum), systemImage: "number") { model.requestFileChecksum(transfer.id) }
            .disabled(!model.canComputeChecksum(transfer))
            .accessibilityIdentifier("descarcator.transfer.checksum")
        // Verisi Çöp Sepeti'nde duran torrent (madde 448).
        if transfer.noteKey?.isTrashedData == true {
            Button(settings.t(.menuShowInTrash), systemImage: "trash") { model.revealInTrash(transfer.id) }
                .accessibilityIdentifier("descarcator.transfer.showInTrashMenu")
        }
        // Biten arşivler (madde 70): o anda çözülen uygulamanın adıyla; uygulama yoksa gösterilmez.
        ArchiveMenuItems(ids: ids, model: model)
        // Biten sunucu indirmesi (madde 109): istendiğinde sunucuyla yeniden karşılaştırılır.
        if transfer.engine == .rclone, transfer.direction == .download, transfer.status == .completed {
            Button(settings.t(.menuVerifyAgain), systemImage: "checkmark.shield") { model.verifyAgain(transfer.id) }
                .disabled(!model.canVerifyAgain(transfer))
                .accessibilityIdentifier("descarcator.transfer.verifyAgain")
        }
        if transfer.source != nil {
            Button(settings.t(.menuCopySource), systemImage: "doc.on.clipboard") { model.copySource(transfer.id) }
        }
        // Madde 111: bağlantı indirmesi doldurulmuş Bağlantı Ekle sayfasına çoğaltılır.
        if model.canDuplicate(transfer) {
            Button(settings.t(.menuDuplicateTransfer), systemImage: "plus.square.on.square") { model.duplicateTransfer(transfer.id) }
                .accessibilityIdentifier("descarcator.transfer.duplicate")
        }
        // Diski gelmeyecek bekleyen aktarım başka bir klasöre (baştan) indirilir (madde 67); sırada bekleyen ya da
        // duraklatılan, henüz veri gelmemiş indirme de (madde 111).
        if transfer.status == .waitingForDisk || model.canDownloadElsewhere(transfer) {
            Button(settings.t(.menuDownloadElsewhere), systemImage: "externaldrive.badge.plus") {
                if let target = TorrentPanels.chooseFolder(settings: settings, current: settings.downloadDirectory) {
                    model.requestDownloadElsewhere(transfer.id, to: target)
                }
            }
            .disabled(!model.canDownloadElsewhere(transfer))
            .accessibilityIdentifier("descarcator.transfer.downloadElsewhere")
        }
        // Madde 111: verisi gelmiş, duraklatılmış bağlantı indirmesi de `.aria2` denetim dosyasıyla taşınır.
        if transfer.engine == .aria2, model.canMoveData(transfer) {
            Divider()
            Button(settings.t(.menuMoveData), systemImage: "folder.badge.gearshape") {
                if let target = TorrentPanels.chooseFolder(settings: settings, current: transfer.directory ?? settings.downloadDirectory) {
                    model.requestMoveData(transfer.id, to: target)
                }
            }
        }
        if transfer.engine == .transmission {
            Divider()
            Button(settings.t(.menuMoveData), systemImage: "folder.badge.gearshape") {
                if let target = TorrentPanels.chooseFolder(settings: settings, current: transfer.directory ?? settings.downloadDirectory) {
                    model.requestMoveData(transfer.id, to: target)
                }
            }
            .disabled(!model.canMoveData(transfer))
            // Torrentin .torrent dosyası (madde 27).
            Button(settings.t(.menuSaveTorrentFile), systemImage: "doc.badge.arrow.up") {
                TorrentFilePanels.save(transfer, model: model, settings: settings)
            }
            .disabled(!model.canExportTorrentFile(transfer))
            Button(settings.t(.menuShareTorrentFile), systemImage: "square.and.arrow.up") { TorrentFilePanels.share(transfer, model: model) }
                .disabled(!model.canExportTorrentFile(transfer))
            Button(settings.t(.menuVerify), systemImage: "checkmark.shield") { model.verify(transfer.id) }
            Button(settings.t(.menuReannounce), systemImage: "antenna.radiowaves.left.and.right") { model.reannounce(transfer.id) }
        }
        // Madde 410: öldürülen yüklemenin sunucuda kalan yarım dosyaları, tarayıcının Sil'indeki onayla.
        if model.canRemoveServerPartials(transfer) {
            Button(settings.t(.menuRemoveServerPartials), systemImage: "trash", role: .destructive) {
                model.requestRemoveServerPartials(transfer.id)
            }
            .accessibilityIdentifier("descarcator.transfer.removeServerPartials")
        }
        Divider()
        Button(settings.t(.menuRemove), systemImage: "minus.circle") { model.requestRemove(ids, trashData: false) }
        // Verisi zaten Çöp Sepeti'nde olan torrentte (madde 448) taşınacak bir şey yoktur.
        if transfer.direction == .download, transfer.noteKey?.isTrashedData != true {
            Button(settings.t(.menuRemoveAndTrash), systemImage: "trash", role: .destructive) { model.requestRemove(ids, trashData: true) }
        }
    }
}

/// Satır menüsünün arşiv eylemleri (madde 70). Ayrı bir görünümdür: menü içeriği her satırın gövdesinde kurulur, eylemler
/// (Launch Services, disk) yalnızca menü gösterilirken hesaplansın.
struct ArchiveMenuItems: View {
    let ids: Set<TransferID>
    let model: AppModel

    var body: some View {
        ForEach(model.archiveActions(for: ids)) { action in
            Button(model.archiveActionTitle(action), systemImage: action.kind == .open ? "archivebox" : "arrow.up.bin") {
                Task { await model.performArchiveAction(action) }
            }
            .accessibilityIdentifier(action.kind == .open ? "descarcator.transfer.openInArchiveApp" : "descarcator.transfer.extractHere")
        }
    }
}

/// Sıra menüsü (madde 18): seçilenleri görünen listede ve motorlarının sırasında taşır.
struct QueueMenu: View {
    let ids: Set<TransferID>
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        // Madde 530: dört düğmenin durumu görünen listenin tek bir süzülmesinden.
        let moves = model.possibleMoves(ids)
        Menu(settings.t(.menuQueue), systemImage: "list.number") {
            Button(settings.t(.menuMoveTop), systemImage: "arrow.up.to.line") { model.moveInQueue(ids, .top) }
                .disabled(!moves.contains(.top))
            Button(settings.t(.menuMoveUp), systemImage: "arrow.up") { model.moveInQueue(ids, .up) }
                .disabled(!moves.contains(.up))
            Button(settings.t(.menuMoveDown), systemImage: "arrow.down") { model.moveInQueue(ids, .down) }
                .disabled(!moves.contains(.down))
            Button(settings.t(.menuMoveBottom), systemImage: "arrow.down.to.line") { model.moveInQueue(ids, .bottom) }
                .disabled(!moves.contains(.bottom))
        }
    }
}

/// Bir aktarım satırı: ad, motor, durum, ilerleme, boyut, hız, kalan süre.
/// Liste satırları ortamdan değil, açık özelliklerden okur: SwiftUI satırları yeniden eklerken ortam nesnelerini
/// iletmeyebilir (bkz. .agents/rules/ui_rules.md).
struct TransferRow: View {
    let transfer: Transfer
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            TransferIcon(transfer: transfer)
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(OpenSafety.visibleName(transfer.name))
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    StatusBadge(status: transfer.status, isWarning: transfer.isWarning, settings: settings)
                }
                progressBar
                // Bitmemiş torrentin parçaları (madde 26).
                if settings.showPieceBar, let pieces = transfer.pieces, !transfer.status.isDone {
                    PieceBar(pieces: pieces, settings: settings)
                        .frame(height: PieceBar.rowHeight)
                }
                Text(detailLine)
                    .font(.caption)
                    .foregroundStyle(transfer.status == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .lineLimit(2)
                    .monospacedDigit()
                // Diski bekleyen aktarım (madde 67): ne beklediği ayrı bir satırda, tek satır; açıklaması ipucunda.
                if transfer.status == .waitingForDisk, let wait = transfer.diskWait {
                    Text(settings.diskWait(wait))
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(settings.diskWait(wait) + "\n" + settings.diskWaitHelp(wait))
                        .accessibilityIdentifier("descarcator.transfer.diskWait")
                }
                // macOS klasöre yazdırmadı (madde 447): Gizlilik ayarlarına bağlantı; Yeniden Dene satırın düğmesidir.
                if transfer.status == .failed, transfer.noteKey == .blockedByMacOS {
                    Button(settings.t(.openPrivacySettings)) { model.openPrivacySettings() }
                        .buttonStyle(.link)
                        .font(.caption)
                        .lineLimit(1)
                        .help(settings.t(.blockedByMacOSHelp))
                        .accessibilityIdentifier("descarcator.transfer.privacySettings")
                }
            }
            TransferRowButtons(transfer: transfer, model: model, settings: settings)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("descarcator.transfer")
    }

    @ViewBuilder
    private var progressBar: some View {
        switch transfer.status {
        case .fetchingMetadata, .checking:
            ProgressView().progressViewStyle(.linear)
        case .seeding:
            ProgressView(value: 1).tint(.green)
        case .completed:
            ProgressView(value: 1).tint(.green)
        case .failed:
            ProgressView(value: transfer.fraction ?? 0).tint(.red)
        case .paused, .queued, .stopped:
            ProgressView(value: transfer.fraction ?? 0).tint(.gray)
        case .waitingForDisk:
            ProgressView(value: transfer.fraction ?? 0).tint(.orange)
        case .downloading, .uploading:
            if let fraction = transfer.fraction {
                ProgressView(value: fraction)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
        }
    }

    private var detailLine: String {
        if transfer.status == .failed {
            // Motorun "yer yok" iletisi yer bildiren birimde yanıltır (madde 137): uygulamanın notu önce.
            if transfer.noteKey == .noSpaceDespiteFreeSpace { return settings.note(.noSpaceDespiteFreeSpace) }
            // macOS klasöre yazdırmadı (madde 447): motorun "izin verilmedi" iletisi yerine; ileti ve ne yapılacağı ipucunda.
            if transfer.noteKey == .blockedByMacOS { return settings.note(.blockedByMacOS) }
            // aria2 klasörü oluşturamadı ya da klasöre yazamadı (madde 474, 485): "Download aborted." yerine.
            if let note = transfer.noteKey, note.replacesAria2Message { return settings.note(note) }
            if let message = transfer.errorMessage { return OpenSafety.visibleName(message) }
            if let note = transfer.noteKey { return settings.note(note) }
            return settings.t(.statusFailed)
        }
        var parts: [String] = []
        if let total = transfer.totalBytes {
            parts.append(transfer.status.isDone
                         ? settings.bytes(total)
                         : settings.t(.progressOf, settings.bytes(transfer.completedBytes), settings.bytes(total)))
        } else if transfer.completedBytes > 0 {
            parts.append(settings.bytes(transfer.completedBytes))
        }
        if let fraction = transfer.fraction, !transfer.status.isDone { parts.append(settings.percent(fraction)) }
        switch transfer.status {
        case .downloading, .uploading, .seeding:
            if transfer.downloadSpeed > 0 { parts.append("↓ " + settings.speed(transfer.downloadSpeed)) }
            if transfer.uploadSpeed > 0 { parts.append("↑ " + settings.speed(transfer.uploadSpeed)) }
            if let eta = transfer.etaSeconds { parts.append(settings.t(.progressRemaining, settings.duration(seconds: eta))) }
            if transfer.engine == .transmission, let peers = transfer.connections {
                parts.append(settings.t(.progressPeers, peers))
            }
            if transfer.status == .seeding, let ratio = transfer.ratio { parts.append(settings.t(.progressRatio, settings.ratio(ratio))) }
        default:
            break
        }
        // Gönderim sırası ve durgun torrent notları (madde 16) gönderilen ve inen torrentte de görünür.
        if let note = transfer.noteKey, [.paused, .queued, .seeding, .downloading, .stopped].contains(transfer.status) {
            parts.append(settings.note(note))
        }
        if transfer.isWarning, let message = transfer.errorMessage { parts.append(OpenSafety.visibleName(message)) }
        // Klasör eşitlemesinin özeti (madde 31): kopyalanan, yedeğe taşınan, çakışan.
        if let summary = transfer.syncSummary, transfer.status == .completed { parts.append(model.summaryText(summary)) }
        // Klasörün içinde dışarıda bırakılan korunan öğeler (madde 90–91).
        if !transfer.leftOut.isEmpty { parts.append(settings.t(.leftOutProtected, transfer.leftOut.count)) }
        // Yalnızca iCloud'da duran, dışarıda bırakılan öğeler (madde 449).
        if !transfer.leftOutICloud.isEmpty { parts.append(settings.t(.leftOutICloud, transfer.leftOutICloud.count)) }
        // Klasör yüklemesinde atlanan sembolik bağlar (madde 103; eşitlemelerde özettedir).
        if transfer.skippedLinks > 0 { parts.append(settings.t(.skippedSymlinks, transfer.skippedLinks)) }
        // Bitince yapılan doğrulama (madde 24).
        if let verification = transfer.verification, verification != .unavailable { parts.append(model.verificationText(verification)) }
        // Etiketler (madde 21) satırın sonunda.
        if !transfer.labels.isEmpty { parts.append(transfer.labels.map(OpenSafety.visibleName).joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }
}

/// Seçili süzgeçte aktarım yokken ya da arama hiçbiriyle eşleşmezken: simge, süzgece özgü başlık ve açıklama, gerekirse
/// "Tüm Aktarımları Göster" ya da "Aramayı Temizle".
struct TransferEmptyStateView: View {
    let state: TransferListEmptyState
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
        } actions: {
            switch state {
            case .search, .labelSearch:
                Button(settings.t(.emptyClearSearch)) { model.searchText = "" }
            case .label:
                if !model.transfers.isEmpty { Button(settings.t(.emptyShowAll)) { model.sidebarSelection = .filter(.all) } }
            case .welcome, .filter:
                if model.currentFilter != .all, !model.transfers.isEmpty {
                    Button(settings.t(.emptyShowAll)) { model.sidebarSelection = .filter(.all) }
                }
            }
        }
        .accessibilityIdentifier("descarcator.transfers.empty")
    }

    private var title: String {
        switch state {
        case .welcome: settings.t(.emptyAllTitle)
        case .filter(let filter): settings.t(filter.emptyTitleKey)
        case .search(let query, _), .labelSearch(let query, _): settings.t(.emptySearchTitle, OpenSafety.visibleName(query))
        case .label(let label): settings.t(.emptyLabelTitle, OpenSafety.visibleName(label))
        }
    }

    private var message: String {
        switch state {
        case .welcome: settings.t(.emptyAllMessage)
        case .filter(let filter): settings.t(filter.emptyMessageKey)
        case .search(_, let filter): settings.t(.emptySearchMessage, settings.t(filter.titleKey))
        case .labelSearch(_, let label): settings.t(.emptySearchMessage, OpenSafety.visibleName(label))
        case .label: settings.t(.emptyLabelMessage)
        }
    }

    private var systemImage: String {
        switch state {
        case .welcome: TransferFilter.all.systemImage
        case .filter(let filter): filter.systemImage
        case .search, .labelSearch: "magnifyingglass"
        case .label: "tag"
        }
    }
}

/// "Listeyi Temizle": seçili süzgeçteki biten (bitti, hatalı, durduruldu) aktarımları listeden kaldırır; "Tümü"nde adı
/// "Tümünü Temizle"dir. Araç çubuğundaki Kaldır menüsünde, listenin boş alanının menüsünde ve Aktarımlar menüsünde.
struct ClearListButton: View {
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        if let label = model.currentSidebarLabel {
            // Etiket seçiliyken (madde 21) yalnızca o etiketin biten aktarımları.
            let name = OpenSafety.visibleName(label)
            Button(settings.t(.menuClearFilter, name), systemImage: "xmark.bin") { model.clearList(label: label) }
                .help(settings.t(.menuClearFilterHelp, name))
                .disabled(model.clearableTransfers(inLabel: label).isEmpty)
        } else {
            let filter = model.currentFilter
            let name = settings.t(filter.titleKey)
            Button(filter == .all ? settings.t(.menuClearAll) : settings.t(.menuClearFilter, name), systemImage: "xmark.bin") {
                model.clearList(filter)
            }
            .help(filter == .all ? settings.t(.menuClearHelp) : settings.t(.menuClearFilterHelp, name))
            .disabled(model.clearableTransfers(in: filter).isEmpty)
        }
    }
}

/// Satırın sağındaki, her zaman görünen küçük düğmeler: Duraklat/Sürdür, Durdur (ya da Göndermeyi Durdur) ve ✕.
/// Her düğmenin sabit bir yeri vardır; gösterilmeyen düğmenin yeri boş kalır, ✕ satırlarda hep aynı hizadadır.
/// Liste hücresinde ortam nesnesi okunmaz: model ve ayarlar açıkça verilir (bkz. reflexion 20). Düğmeler yalnızca
/// kendi alanlarındaki tıklamayı alır; satırın geri kalanı seçmeyi ve çift tıklamayla Finder'da göstermeyi korur.
struct TransferRowButtons: View {
    let transfer: Transfer
    let model: AppModel
    let settings: AppSettings

    /// Bir düğmenin kare alanı (nokta).
    static let slot: CGFloat = 22

    var body: some View {
        let actions = AppModel.rowActions(for: transfer)
        HStack(spacing: 2) {
            Group {
                switch actions.toggle {
                case .pause:
                    RowIconButton(systemImage: "pause.circle.fill", title: settings.t(.menuPause), prominent: true,
                                  identifier: "descarcator.transfer.toggle") { model.pause([transfer.id]) }
                case .resume:
                    RowIconButton(systemImage: "play.circle.fill", title: settings.t(.menuResume), prominent: true,
                                  identifier: "descarcator.transfer.toggle") { model.resume([transfer.id]) }
                case .retry:
                    RowIconButton(systemImage: "arrow.clockwise.circle.fill", title: settings.t(.menuRetry), prominent: true,
                                  identifier: "descarcator.transfer.toggle") { model.resume([transfer.id]) }
                case nil:
                    // Verisi Çöp Sepeti'nde duran torrent (madde 448): Çöp Sepeti'nde Göster; ✕ listeden kaldırır.
                    if transfer.noteKey?.isTrashedData == true {
                        RowIconButton(systemImage: "trash.circle", title: settings.t(.menuShowInTrash),
                                      identifier: "descarcator.transfer.showInTrash") { model.revealInTrash(transfer.id) }
                    } else {
                        Color.clear
                    }
                }
            }
            .frame(width: Self.slot, height: Self.slot)
            Group {
                switch actions.stop {
                case .stopSeeding:
                    RowIconButton(systemImage: "stop.circle", title: settings.t(.rowStopSeeding),
                                  identifier: "descarcator.transfer.stop") { model.requestStop([transfer.id]) }
                case .cancel:
                    RowIconButton(systemImage: "stop.circle", title: settings.t(.rowStop),
                                  identifier: "descarcator.transfer.stop") { model.requestStop([transfer.id]) }
                case nil:
                    Color.clear
                }
            }
            .frame(width: Self.slot, height: Self.slot)
            RowIconButton(systemImage: "xmark.circle.fill", title: settings.t(actions.removeAsks ? .rowRemoveAsk : .menuRemove),
                          identifier: "descarcator.transfer.remove") { model.requestRemoveFromList([transfer.id]) }
                .frame(width: Self.slot, height: Self.slot)
        }
    }
}

/// Yalnızca simgeden oluşan küçük satır düğmesi; adı ipucu ve VoiceOver etiketi olur.
struct RowIconButton: View {
    let systemImage: String
    let title: String
    var prominent = false
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button {
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 17))
                .foregroundStyle(prominent ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: TransferRowButtons.slot, height: TransferRowButtons.slot)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }
}

/// Motor ve dosya türüne göre simge.
struct TransferIcon: View {
    let transfer: Transfer

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            // Madde 95: simge önbellekten (dosya değişince yeniden okunur); öğe yoksa genel veri simgesi.
            Image(nsImage: transfer.localPath.map { FileIconCache.icon(forFile: $0.path) } ?? FileIconCache.icon(for: .data))
                .resizable()
            Image(systemName: badge)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white, .tint)
                .symbolRenderingMode(.palette)
                .background(Circle().fill(.background).padding(-1))
                .offset(x: 3, y: 3)
        }
        .accessibilityHidden(true)
    }

    private var badge: String {
        if transfer.direction == .upload { return "arrow.up.circle.fill" }
        switch transfer.engine {
        case .aria2: return "arrow.down.circle.fill"
        case .transmission: return "point.3.filled.connected.trianglepath.dotted"
        case .rclone: return "icloud.circle.fill"
        }
    }
}

struct StatusBadge: View {
    let status: TransferStatus
    var isWarning = false
    let settings: AppSettings

    var body: some View {
        Text(settings.status(status))
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
    }

    private var color: Color {
        if isWarning, status != .failed { return .orange }
        switch status {
        case .queued, .stopped: return .secondary
        case .fetchingMetadata, .checking, .downloading, .uploading: return .accentColor
        case .seeding: return .teal
        case .paused, .waitingForDisk: return .orange
        case .completed: return .green
        case .failed: return .red
        }
    }
}
