// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// Yedeklere Göz At (madde 104; Copiator'ın anlık görüntü tarayıcısı örnek alındı): bir çiftin Mac'teki tarihli yedekleri
/// en yeni önce, bütün yedeklerde ada göre arama, bir dosyanın sürümleri (özgün yerine ya da başka bir klasöre geri
/// yükleme, Hızlı Bakış) ve iki yedeğin karşılaştırması (boyut ve tarihle). Klasörler arka planda okunur; listeler sınırlıdır.
/// Madde 501: Bu Mac / Sunucu seçicisi sunucudaki `.descarcator-sync-backups` klasörünü yalnızca okuyarak aynı biçimde
/// gösterir (tek bir rclone listesi); geri yükleme sürümü bu Mac'e indirir, Hızlı Bakış ve Finder'da göster sunulmaz.
struct SyncBackupsSheet: View {
    let request: SyncBackupsRequest
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.sheetScreenHeight) private var screenHeight

    @State private var backups: [SyncBackupBrowser.Backup]?
    @State private var listing: SyncBackupBrowser.Listing?
    @State private var results: SyncBackupBrowser.Results?
    @State private var versions: [SyncBackupBrowser.Version]?
    @State private var difference: SyncBackupBrowser.Difference?
    @State private var server: SyncBackupBrowser.ServerBackups?
    @State private var serverFailure: String?

    static let width: CGFloat = 720
    static let backupColumnWidth: CGFloat = 200
    /// Sayfada listelerin dışında kalan bölümler (başlık, kip seçici, not, düğmeler, boşluklar, pencere çerçevesi).
    static let chromeHeight: CGFloat = 290
    static let maxListHeight: CGFloat = 380
    /// Bildirim balonunun sayfanın altına uzaklığı: düğme satırının üstünde (madde 501).
    static let toastBottom: CGFloat = 60

    private var listHeight: CGFloat {
        min(Self.maxListHeight, SheetHeight.limit(screenHeight: screenHeight, chrome: Self.chromeHeight))
    }

    private var pair: SyncPair? { model.syncPair(request.pairID) }
    /// Modeldeki güncel durum (sayfa açılırken verilen istek yalnızca ilk değerdir).
    private var current: SyncBackupsRequest { model.syncBackupsRequest ?? request }
    private var isServer: Bool { current.source == .server }
    private var serverIndex: SyncBackupBrowser.ServerBackups? { current.preview?.server ?? server }
    private var serverError: String? { current.preview?.serverFailure ?? serverFailure }
    private var shownBackups: [SyncBackupBrowser.Backup]? { isServer ? serverIndex?.backups : current.preview?.backups ?? backups }

    /// Madde 502: FAT/exFAT'te benzer adlarla eşitlenen çiftin yolları sunucudaki adlarıyla gösterilir (`a：b.txt` →
    /// `a:b.txt`); geri yükleme, Quick Look ve sürümler diskteki yolla çalışır.
    private func shown(_ path: String) -> String {
        // Sunucudaki adlar zaten sunucudaki adlardır.
        OpenSafety.visibleName(isServer ? path : model.syncDisplayPath(path, pairID: request.pairID))
    }

    private var selected: SyncBackupBrowser.Backup? {
        guard let backups = shownBackups else { return nil }
        return backups.first { $0.name == current.selectedBackup } ?? backups.first
    }

    private func binding<T>(_ keyPath: WritableKeyPath<SyncBackupsRequest, T>) -> Binding<T> {
        Binding(get: { (model.syncBackupsRequest ?? request)[keyPath: keyPath] },
                set: { model.syncBackupsRequest?[keyPath: keyPath] = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(settings.t(.syncBackupsTitle)).font(.headline)
                    if let pair {
                        Text(model.syncRunName(pair))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 8)
                Picker(settings.t(.syncBackupsTitle), selection: Binding(get: { current.source }, set: { source in
                    model.syncBackupsRequest?.source = source
                    model.syncBackupsRequest?.selectedBackup = nil
                    model.syncBackupsRequest?.versionsPath = nil
                    model.syncBackupsRequest?.query = ""
                    model.syncBackupsRequest?.older = nil
                    model.syncBackupsRequest?.newer = nil
                })) {
                    Text(settings.t(.syncBackupsSourceMac)).tag(SyncBackupsRequest.Source.mac)
                    Text(settings.t(.syncBackupsSourceServer)).tag(SyncBackupsRequest.Source.server)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("descarcator.syncBackups.source")
                Picker(settings.t(.syncBackupsTitle), selection: binding(\.mode)) {
                    Text(settings.t(.syncBackupsBrowse)).tag(SyncBackupsRequest.Mode.browse)
                    Text(settings.t(.syncBackupsCompare)).tag(SyncBackupsRequest.Mode.compare)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("descarcator.syncBackups.mode")
            }
            content
                .frame(height: listHeight)
            // Sayfanın genişliği sabittir: sarılan notun yüksekliği genişliğe geri beslenemez.
            Text(settings.t(current.mode == .compare ? .syncBackupsCompareNote : isServer ? .syncBackupsServerNote : .syncBackupsNote))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if !isServer {
                    Button(settings.t(.syncShowBackups), systemImage: "folder") {
                        model.revealSyncBackup(selected?.url ?? model.syncBackups(request.pairID))
                    }
                }
                Spacer()
                Button(settings.t(.buttonClose), role: .cancel) { model.closeSyncBackups() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: Self.width)
        // Madde 501: sayfa açıkken ana pencerenin bildirim balonu sayfada gösterilir (ana pencerenin balonu sayfanın altında
        // kalır): Yerine Koy'un Geri Al düğmesine sayfa kapanmadan basılabilir.
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                ToastView(toast: toast, undo: toast.putBack.isEmpty ? nil : { model.undoTrash(toast) })
                    .padding(.horizontal, 20)
                    .padding(.bottom, Self.toastBottom)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35), value: model.toast)
        .task { backups = await model.syncBackupList(request.pairID) }
        // Madde 501: sunucudaki yedekler bir kez okunur (sayfa açıkken yeniden seçilince yeniden okunmaz).
        .task(id: current.source) {
            guard isServer, server == nil, serverFailure == nil, current.preview == nil else { return }
            do {
                server = try await model.serverSyncBackups(request.pairID)
            } catch is CancellationError {
                return
            } catch {
                serverFailure = error.localizedDescription
            }
        }
        .sheet(item: Binding(get: { model.syncBackupsRequest?.sameName },
                             set: { if $0 == nil { model.syncBackupsRequest?.sameName = nil } })) { SameNameSheet(request: $0) }
    }

    @ViewBuilder
    private var content: some View {
        if isServer, let failure = serverError {
            ContentUnavailableView(settings.t(.syncBackupsServerFailed), systemImage: "exclamationmark.icloud", description: Text(failure))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let backups = shownBackups {
            if backups.isEmpty {
                ContentUnavailableView(settings.t(.syncNoBackups), systemImage: "clock.arrow.circlepath")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if current.mode == .compare {
                compareView(backups)
            } else {
                HStack(alignment: .top, spacing: 12) {
                    backupList(backups)
                    VStack(alignment: .leading, spacing: 8) {
                        TextField(settings.t(.syncBackupsSearch), text: binding(\.query))
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("descarcator.syncBackups.search")
                        detail(backups)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Göz atma

    private func backupList(_ backups: [SyncBackupBrowser.Backup]) -> some View {
        List(selection: Binding(get: { selected?.name }, set: { name in
            model.syncBackupsRequest?.selectedBackup = name
            model.syncBackupsRequest?.versionsPath = nil
            model.syncBackupsRequest?.query = ""
        })) {
            ForEach(backups) { backup in
                Text(settings.date(backup.date))
                    .lineLimit(1)
                    .tag(backup.name)
            }
        }
        .frame(width: Self.backupColumnWidth)
        .accessibilityIdentifier("descarcator.syncBackups.list")
    }

    @ViewBuilder
    private func detail(_ backups: [SyncBackupBrowser.Backup]) -> some View {
        if let path = current.versionsPath {
            versionsView(path, backups: backups)
        } else if !current.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            searchView(backups)
        } else {
            filesView
        }
    }

    private var filesView: some View {
        Group {
            if let listing = current.preview?.listing ?? listing {
                if listing.files.isEmpty {
                    ContentUnavailableView(settings.t(.syncBackupsEmpty), systemImage: "doc")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(listing.files) { file in
                        row(file.relativePath, detail: [settings.bytes(file.size), settings.date(file.modified)], preview: isServer ? nil : file.url) {
                            model.syncBackupsRequest?.versionsPath = file.relativePath
                        }
                    }
                    .accessibilityIdentifier("descarcator.syncBackups.files")
                    truncationNote(listing.isTruncated, count: listing.files.count)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: [current.source.rawValue, selected?.name ?? ""]) {
            listing = nil
            guard let selected else { return }
            if isServer {
                listing = serverIndex?.files(in: selected)
            } else {
                listing = await model.syncBackupFiles(selected)
            }
        }
    }

    private func searchView(_ backups: [SyncBackupBrowser.Backup]) -> some View {
        Group {
            if let results = current.preview?.results ?? results {
                if results.hits.isEmpty {
                    ContentUnavailableView(settings.t(.syncBackupsSearchNone), systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(results.hits) { hit in
                        row(hit.relativePath, detail: [settings.t(.syncBackupsHit, hit.versions.count, settings.date(hit.versions.first?.backup.date))],
                            preview: isServer ? nil : hit.versions.first?.url) {
                            model.syncBackupsRequest?.versionsPath = hit.relativePath
                        }
                    }
                    .accessibilityIdentifier("descarcator.syncBackups.results")
                    truncationNote(results.isTruncated, count: results.hits.count)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: [current.source.rawValue, current.query]) {
            results = nil
            // Yazarken her tuşta bütün yedekler yürünmesin.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            if isServer {
                results = serverIndex?.search(current.query)
                return
            }
            let found = await model.searchSyncBackups(current.query, in: backups)
            if !Task.isCancelled { results = found }
        }
    }

    private func versionsView(_ path: String, backups: [SyncBackupBrowser.Backup]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button(settings.t(.syncBackupsBack), systemImage: "chevron.backward") {
                    model.syncBackupsRequest?.versionsPath = nil
                }
                .accessibilityIdentifier("descarcator.syncBackups.back")
                Text(settings.t(.syncBackupsVersionsTitle, shown((path as NSString).lastPathComponent)))
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let versions = current.preview?.versions ?? versions {
                List(versions) { version in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(settings.date(version.backup.date)).lineLimit(1)
                            Text([settings.bytes(version.size), settings.date(version.modified)].joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        quickLookButton(isServer ? nil : version.url)
                        Button(settings.t(.syncBackupsRestore)) { model.requestRestoreSyncBackup(version) }
                            .accessibilityIdentifier("descarcator.syncBackups.restore")
                        Button(settings.t(.syncBackupsRestoreTo)) { model.chooseRestoreFolderForSyncBackup(version) }
                    }
                    .controlSize(.small)
                }
                .accessibilityIdentifier("descarcator.syncBackups.versions")
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: [current.source.rawValue, path]) {
            versions = nil
            if isServer {
                versions = serverIndex?.versions(of: path) ?? []
            } else {
                versions = await model.syncBackupVersions(of: path, in: backups)
            }
        }
    }

    // MARK: Karşılaştırma

    private func compareView(_ backups: [SyncBackupBrowser.Backup]) -> some View {
        let newer = backups.first { $0.name == current.newer } ?? backups.first
        let older = backups.first { $0.name == current.older } ?? backups.dropFirst().first
        return VStack(alignment: .leading, spacing: 8) {
            if backups.count < 2 {
                ContentUnavailableView(settings.t(.syncBackupsNeedsTwo), systemImage: "square.split.2x1")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 12) {
                    picker(.syncBackupsOlder, backups: backups, selection: older?.name, keyPath: \.older)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
                    picker(.syncBackupsNewer, backups: backups, selection: newer?.name, keyPath: \.newer)
                }
                if let difference = current.preview?.difference ?? difference {
                    if difference.isEmpty {
                        ContentUnavailableView(settings.t(.syncBackupsSame), systemImage: "equal.circle")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List {
                            section(.syncBackupsAdded, difference.added, total: difference.addedCount, in: newer, symbol: "plus.circle", tint: .green)
                            section(.syncBackupsChanged, difference.changed, total: difference.changedCount, in: newer, symbol: "pencil.circle",
                                    tint: .orange)
                            section(.syncBackupsRemoved, difference.removed, total: difference.removedCount, in: older, symbol: "minus.circle",
                                    tint: .red)
                        }
                        .accessibilityIdentifier("descarcator.syncBackups.compare")
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task(id: [current.source.rawValue, older?.name ?? "", newer?.name ?? ""]) {
            difference = nil
            guard let older, let newer else { return }
            if isServer {
                difference = serverIndex?.compare(older, newer)
            } else {
                difference = await model.compareSyncBackups(older, newer)
            }
        }
    }

    private func picker(_ title: LKey, backups: [SyncBackupBrowser.Backup], selection: String?,
                        keyPath: WritableKeyPath<SyncBackupsRequest, String?>) -> some View {
        Picker(settings.t(title), selection: Binding(get: { selection }, set: { model.syncBackupsRequest?[keyPath: keyPath] = $0 })) {
            ForEach(backups) { backup in
                Text(settings.date(backup.date)).tag(Optional(backup.name))
            }
        }
        .frame(maxWidth: 300)
    }

    @ViewBuilder
    private func section(_ title: LKey, _ changes: [SyncBackupBrowser.Change], total: Int, in backup: SyncBackupBrowser.Backup?,
                         symbol: String, tint: Color) -> some View {
        if total > 0 {
            Section(settings.t(title, total)) {
                ForEach(changes) { change in
                    HStack(spacing: 6) {
                        Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
                        Text(shown(change.relativePath)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 6)
                        Text([settings.bytes(change.size), settings.date(change.modified)].joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        quickLookButton(isServer ? nil : backup?.url.appendingPathComponent(change.relativePath))
                    }
                }
                if total > changes.count {
                    Text(settings.t(.syncBackupsTruncated, changes.count)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Satırlar

    private func row(_ path: String, detail: [String], preview: URL?, open: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Button(action: open) {
                HStack(spacing: 6) {
                    Label(shown(path), systemImage: "doc")
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text(detail.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(settings.t(.syncBackupsShowVersions))
            quickLookButton(preview)
        }
    }

    @ViewBuilder
    private func quickLookButton(_ url: URL?) -> some View {
        if let url {
            Button(settings.t(.menuQuickLook), systemImage: "eye") { model.quickLookSyncBackup(url) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help(settings.t(.menuQuickLook))
        }
    }

    @ViewBuilder
    private func truncationNote(_ truncated: Bool, count: Int) -> some View {
        if truncated {
            Text(settings.t(.syncBackupsTruncated, count))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
