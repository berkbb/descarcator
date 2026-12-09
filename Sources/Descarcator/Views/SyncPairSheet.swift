// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import SwiftUI

/// Klasör eşitleme sayfası (madde 31): yerel klasör, bağlantı ve uzak klasör, yön, kendiliğinden eşitleme aralığı ve
/// (iki yönlüde) silme sınırı; "Karşılaştır" denemeyi gösterir, eşitleme ancak bu taslak karşılaştırıldıktan sonra başlar.
/// Sabit genişlikli bir sayfadır; alanlar ve karşılaştırmanın listesi ekran yüksekliğine göre sınırlı bir kaydırma
/// görünümündedir.
struct SyncPairSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.sheetScreenHeight) private var screenHeight

    static let width: CGFloat = 560
    /// Kaydırılan bölümün dışında kalanlar (başlık, düğmeler, boşluklar, pencere çerçevesi).
    static let chromeHeight: CGFloat = 200
    static let scrollHeight: CGFloat = 420
    /// Kaydırma çubuğuna bırakılan boşluk.
    static let scrollerGutter: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let request = model.syncPairRequest {
                header
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        fields(request.draft)
                        notes(request)
                        plan(request.plan)
                        excluded(request)
                        leftovers(request)
                    }
                    // Sabit genişlik: uzun etiketler ve yollar kısalır, içerik sayfanın genişliğini aşmaz.
                    .frame(width: Self.width - 40 - Self.scrollerGutter, alignment: .leading)
                }
                .frame(height: min(Self.scrollHeight, SheetHeight.limit(screenHeight: screenHeight, chrome: Self.chromeHeight, minimum: 160)))
                buttons(request)
            }
        }
        .padding(20)
        .frame(width: Self.width)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.title2)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(settings.t(.sidebarSync)).font(.headline)
                Text(settings.t(.syncSubtitle))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func fields(_ draft: SyncPair) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                label(.syncLocalFolder)
                let diskNote = model.diskEncryptionNote(for: draft.localPath)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(draft.localPath.isEmpty ? settings.t(.syncNoLocalFolder) : OpenSafety.visibleName(draft.localPath))
                            .foregroundStyle(draft.localPath.isEmpty ? .tertiary : .primary)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .help(OpenSafety.visibleName(draft.localPath))
                        Spacer(minLength: 4)
                        Button(settings.t(.buttonChoose)) {
                            if let url = Self.chooseFolder(settings: settings, current: draft.localPath) {
                                model.updateSyncDraft { $0.localPath = url.path }
                            }
                        }
                        .accessibilityIdentifier("descarcator.sync.chooseLocal")
                    }
                    // Madde 453: klasörün diski ana aktörün dışında okunur.
                    .task(id: draft.localPath) { await model.refreshDiskEncryption(for: draft.localPath) }
                    if diskNote != .none {
                        DiskEncryptionNoteView(note: diskNote, settings: settings, identifier: "descarcator.sync.diskEncryption")
                    }
                }
            }
            GridRow {
                label(.syncConnection)
                Picker(settings.t(.syncConnection), selection: Binding(get: { draft.remote }, set: { name in model.updateSyncDraft { $0.remote = name } })) {
                    ForEach(model.remotes) { remote in
                        Text(OpenSafety.visibleName(remote.name)).tag(remote.name)
                    }
                    if !model.remotes.contains(where: { $0.name == draft.remote }) {
                        Text(OpenSafety.visibleName(draft.remote)).tag(draft.remote)
                    }
                }
                .labelsHidden()
            }
            GridRow {
                label(.syncRemoteFolder)
                TextField(settings.t(.syncRemoteFolder), text: Binding(get: { draft.remotePath },
                                                                        set: { path in model.updateSyncDraft { $0.remotePath = path } }))
                    .labelsHidden()
                    .accessibilityIdentifier("descarcator.sync.remotePath")
            }
            GridRow {
                label(.syncMode)
                Picker(settings.t(.syncMode), selection: Binding(get: { draft.mode }, set: { mode in model.updateSyncDraft { $0.mode = mode } })) {
                    ForEach(SyncMode.allCases) { mode in
                        Text(settings.t(Self.titleKey(mode))).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("descarcator.sync.mode")
            }
            GridRow {
                label(.syncInterval)
                Picker(settings.t(.syncInterval), selection: Binding(get: { draft.intervalMinutes },
                                                                     set: { minutes in model.updateSyncDraft { $0.intervalMinutes = minutes } })) {
                    Text(settings.t(.syncIntervalManual)).tag(Int?.none)
                    ForEach(FolderSync.intervalChoices, id: \.self) { minutes in
                        Text(intervalTitle(minutes)).tag(Int?.some(minutes))
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            // Madde 99: yerel klasörün diski takılınca bir kez eşitle (ayrıntı `.help`'te).
            GridRow {
                Color.clear.frame(width: 1, height: 1)
                Toggle(settings.t(.syncRunOnDiskConnect), isOn: Binding(get: { draft.runWhenDiskConnected },
                                                                        set: { on in model.updateSyncDraft { $0.runWhenDiskConnected = on } }))
                    .lineLimit(2)
                    .help(settings.t(.syncRunOnDiskConnectHelp))
                    .accessibilityIdentifier("descarcator.sync.runOnDiskConnect")
            }
            // Madde 478: hatırlanan "Dışarıda Bırak" (yalnızca iCloud'da duran dosyalar); "Yeniden Sor" çifte hemen yazar.
            if model.syncPair(draft.id)?.iCloudOnly == .leaveOut {
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(settings.t(.syncICloudLeftOut))
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button(settings.t(.syncICloudAskAgain)) { model.askAgainAboutICloudOnly(draft.id) }
                            .fixedSize()
                            .accessibilityIdentifier("descarcator.sync.iCloudAskAgain")
                    }
                }
            }
            if draft.mode == .twoWay {
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    Stepper(value: Binding(get: { draft.maxDeletePercent }, set: { value in model.updateSyncDraft { $0.maxDeletePercent = value } }),
                            in: FolderSync.maxDeleteRange, step: 5) {
                        Text(settings.t(.syncMaxDelete, draft.maxDeletePercent))
                            .lineLimit(2)
                    }
                }
            }
            // Madde 113: boyut sınırları (boş: sınır yok).
            GridRow {
                label(.syncMinSize)
                sizeField(.syncMinSize, bytes: draft.minSizeBytes, unit: 1024, identifier: "minSize") { $0.minSizeBytes = $1 }
            }
            GridRow {
                label(.syncMaxSize)
                sizeField(.syncMaxSize, bytes: draft.maxSizeBytes, unit: 1024 * 1024, identifier: "maxSize") { $0.maxSizeBytes = $1 }
            }
            // Madde 113: yalnızca bu türler ya da uzantılar (ikisi de boşsa her dosya; öteki dosyalara dokunulmaz).
            GridRow {
                label(.syncIncludeKinds)
                Menu {
                    ForEach(FileKind.allCases) { kind in
                        Toggle(settings.t(kind.titleKey), isOn: Binding(
                            get: { draft.includeKinds.contains(kind.rawValue) },
                            set: { on in
                                model.updateSyncDraft { pair in
                                    pair.includeKinds.removeAll { $0 == kind.rawValue }
                                    if on { pair.includeKinds.append(kind.rawValue) }
                                }
                            }))
                    }
                } label: {
                    Text(includeKindsSummary(draft))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: 300, alignment: .leading)
                .help(settings.t(.syncIncludeHelp))
                .accessibilityLabel(settings.t(.syncIncludeKinds))
                .accessibilityIdentifier("descarcator.sync.includeKinds")
            }
            GridRow {
                label(.syncIncludeExtensions)
                SyncIncludeExtensionsField(draft: draft)
                    .id(draft.id)
            }
            // Madde 103: yerel sembolik bağlar (yalnızca Mac'ten sunucuya; öbür yönlerde atlanır ve sayılır).
            if draft.mode == .upload {
                GridRow {
                    label(.syncSymlinks)
                    Picker(settings.t(.syncSymlinks), selection: Binding(get: { draft.symlinks }, set: { mode in model.updateSyncDraft { $0.symlinks = mode } })) {
                        ForEach(SymlinkMode.allCases) { mode in
                            Text(settings.t(mode.titleKey)).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityIdentifier("descarcator.sync.symlinks")
                }
            }
            // Madde 113: iki yönlü çakışmalar (kural seçilirse kaybeden kendi tarafının yedeklerine taşınır).
            if draft.mode == .twoWay {
                GridRow {
                    label(.syncConflicts)
                    Picker(settings.t(.syncConflicts), selection: Binding(get: { draft.conflictPolicy },
                                                                          set: { policy in model.updateSyncDraft { $0.conflictPolicy = policy } })) {
                        ForEach(ConflictPolicy.allCases) { policy in
                            Text(settings.t(policy.titleKey)).tag(policy)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityIdentifier("descarcator.sync.conflicts")
                }
            }
        }
        .font(.callout)
    }

    /// Boyut alanı: KB ya da MB olarak yazılır, bayt olarak saklanır; boş ya da 0 sınır yok demektir.
    /// Madde 113: seçilen türlerin adları; seçim yoksa "Tüm dosyalar" (bilinmeyen türler adsız sayılır).
    private func includeKindsSummary(_ draft: SyncPair) -> String {
        let names = FileKind.allCases.filter { draft.includeKinds.contains($0.rawValue) }.map { settings.t($0.titleKey) }
        return names.isEmpty ? settings.t(.syncIncludeAll) : names.joined(separator: ", ")
    }

    private func sizeField(_ key: LKey, bytes: Int64?, unit: Int64, identifier: String,
                           set: @escaping (inout SyncPair, Int64?) -> Void) -> some View {
        TextField(settings.t(.syncSizeNoLimit), value: Binding<Int?>(
            get: { bytes.map { Int($0 / unit) } },
            set: { value in model.updateSyncDraft { set(&$0, value.flatMap { $0 > 0 ? Int64($0).multipliedReportingOverflow(by: unit).partialValue : nil }) } }
        ), format: .number)
        .frame(width: 120)
        .accessibilityLabel(settings.t(key))
        .accessibilityIdentifier("descarcator.sync.\(identifier)")
    }

    /// Madde 81: karşılaştırma ayarlardaki listeyle atlanan adları gösterir.
    @ViewBuilder
    private func excluded(_ request: SyncPairRequest) -> some View {
        let patterns = settings.activeTransferExclusions
        if case .done = request.plan, !patterns.isEmpty {
            Label(settings.t(.syncExcludedNote, patterns.map(OpenSafety.visibleName).joined(separator: ", ")), systemImage: "line.3.horizontal.decrease.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
                .help(patterns.joined(separator: "\n"))
                .accessibilityIdentifier("descarcator.sync.excluded")
        }
    }

    private func label(_ key: LKey) -> some View {
        Text(settings.t(key))
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.trailing)
            .lineLimit(1)
    }

    private func notes(_ request: SyncPairRequest) -> some View {
        let draft = request.draft
        return VStack(alignment: .leading, spacing: 6) {
            Text(settings.t(Self.noteKey(draft.mode)))
            if draft.mode != .download { Text(settings.t(.syncWebNote)) }
            if draft.needsBaseline { Text(settings.t(.syncBaselineNote)) }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func plan(_ state: SyncPairRequest.PlanState) -> some View {
        switch state {
        case .none:
            Label(settings.t(.syncCompareHint), systemImage: "info.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .comparing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(settings.t(.syncComparing)).foregroundStyle(.secondary)
            }
            .font(.callout)
        case .failed(let message):
            Label(OpenSafety.visibleName(message), systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("descarcator.sync.error")
        case .done(let plan):
            if plan.isEmpty {
                Label(settings.t(.syncPlanEmpty), systemImage: "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(.green)
            } else {
                planList(plan)
            }
        }
    }

    private func planList(_ plan: SyncPlan) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(SyncPlan.Action.allCases, id: \.self) { action in
                if plan.count(action) > 0 {
                    Label(settings.t(Self.countKey(action), plan.count(action)), systemImage: Self.systemImage(action))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(action == .conflict ? .orange : .primary)
                }
            }
            Divider()
            LazyVStack(alignment: .leading, spacing: 3) {
                ForEach(Array(plan.items.enumerated()), id: \.offset) { _, item in
                    Label {
                        Text(OpenSafety.visibleName(item.path))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } icon: {
                        Image(systemName: Self.systemImage(item.action))
                            .foregroundStyle(item.action == .conflict ? .orange : .secondary)
                            .help(settings.t(Self.countKey(item.action), plan.count(item.action)))
                    }
                    .font(.caption)
                }
            }
            if plan.isTruncated {
                Text(settings.t(.syncPlanTruncated, plan.items.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("descarcator.sync.plan")
    }

    /// Madde 370: karşılaştırmanın dışında tuttuğu rclone yarım dosyaları ve onaylı Çöp Sepeti'ne taşıma. Adı `‛` (U+201B)
    /// içeren ve eşitlemenin dışında kalan yerel öğeler de burada adıyla söylenir (2026-11-07).
    @ViewBuilder
    private func leftovers(_ request: SyncPairRequest) -> some View {
        if case .done = request.plan, let first = request.quoteNames.first {
            Label(settings.t(.syncQuoteNameNote, OpenSafety.visibleName(first.path), request.quoteNames.count),
                  systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .help(request.quoteNames.prefix(20).map { OpenSafety.visibleName($0.path) }.joined(separator: "\n"))
                .accessibilityIdentifier("descarcator.sync.quoteNames")
        }
        if case .done = request.plan, !request.leftoverPartials.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Label(settings.t(.syncLeftoversNote, request.leftoverPartials.count), systemImage: "doc.badge.ellipsis")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(request.leftoverPartials.prefix(20).map { path in
                        // Madde 502: kodlamalı çiftte sunucudaki adıyla.
                        OpenSafety.visibleName(request.draft.portableNames ? PortableEncoding.standardPath(path) : path)
                    }.joined(separator: "\n"))
                Button(settings.t(.syncLeftoversTrash), systemImage: "trash") { model.requestTrashSyncLeftovers() }
                    .controlSize(.small)
                    .accessibilityIdentifier("descarcator.sync.leftovers.trash")
            }
            .accessibilityIdentifier("descarcator.sync.leftovers")
        }
    }

    private func buttons(_ request: SyncPairRequest) -> some View {
        let problem = model.syncDraftProblem(request.draft)
        let comparing = request.plan == .comparing
        let rcloneRunning = model.engineStates[.rclone]?.isRunning == true
        return HStack {
            Button(settings.t(.buttonCancel), role: .cancel) { model.closeSyncPairSheet() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(settings.t(.syncCompare)) { model.compareSyncDraft() }
                .disabled(problem != nil || comparing || !rcloneRunning)
                .accessibilityIdentifier("descarcator.sync.compare")
            Button(settings.t(.syncSave)) { model.saveSyncDraft(runNow: false) }
                .disabled(problem != nil || comparing)
                .accessibilityIdentifier("descarcator.sync.save")
            Button(settings.t(request.draft.needsBaseline ? .syncStartBaseline : .syncNow)) { model.saveSyncDraft(runNow: true) }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
                .disabled(problem != nil || !request.isCompared || !rcloneRunning)
                .accessibilityIdentifier("descarcator.sync.run")
        }
    }

    private func intervalTitle(_ minutes: Int) -> String {
        if minutes >= 1440 { return settings.t(.syncIntervalDay) }
        if minutes >= 120 { return settings.t(.syncIntervalHours, minutes / 60) }
        return settings.t(.syncIntervalMinutes, minutes)
    }

    static func titleKey(_ mode: SyncMode) -> LKey {
        switch mode {
        case .upload: .syncModeUpload
        case .download: .syncModeDownload
        case .twoWay: .syncModeTwoWay
        }
    }

    static func noteKey(_ mode: SyncMode) -> LKey {
        switch mode {
        case .upload: .syncModeUploadNote
        case .download: .syncModeDownloadNote
        case .twoWay: .syncModeTwoWayNote
        }
    }

    static func countKey(_ action: SyncPlan.Action) -> LKey {
        switch action {
        case .copyToRemote: .syncPlanCopyToRemote
        case .copyToLocal: .syncPlanCopyToLocal
        case .replaceRemote: .syncPlanReplaceRemote
        case .replaceLocal: .syncPlanReplaceLocal
        case .removeRemote: .syncPlanRemoveRemote
        case .removeLocal: .syncPlanRemoveLocal
        case .conflict: .syncPlanConflict
        }
    }

    static func systemImage(_ action: SyncPlan.Action) -> String {
        switch action {
        case .copyToRemote: "arrow.up.circle"
        case .copyToLocal: "arrow.down.circle"
        case .replaceRemote: "arrow.up.doc"
        case .replaceLocal: "arrow.down.doc"
        case .removeRemote, .removeLocal: "archivebox"
        case .conflict: "doc.on.doc"
        }
    }

    static func systemImage(_ mode: SyncMode) -> String {
        switch mode {
        case .upload: "arrow.up.circle"
        case .download: "arrow.down.circle"
        case .twoWay: "arrow.triangle.2.circlepath"
        }
    }

    static func chooseFolder(settings: AppSettings, current: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if !current.isEmpty { panel.directoryURL = URL(fileURLWithPath: current, isDirectory: true) }
        panel.prompt = settings.t(.buttonChoose)
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// Kenar çubuğunda bir eşitleme çifti: tıklanınca sayfası açılır, menüden eşitlenir, karşılaştırılır ve kaldırılır.
struct SyncPairRow: View {
    let pair: SyncPair
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        let busy = model.activeSyncRun(pair.id) != nil
        // Madde 527: duraklatılmış çalışmanın çifti süren sayılmaz: Şimdi Eşitle onu sürdürür, Kaldır nedenini söyler.
        let paused = model.pausedSyncRun(pair.id) != nil
        let running = busy && !paused
        Button {
            model.beginEditSyncPair(pair.id)
        } label: {
            HStack(spacing: 6) {
                Label(model.syncRunName(pair), systemImage: SyncPairSheet.systemImage(pair.mode))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if running {
                    ProgressView().controlSize(.mini)
                } else if paused {
                    Image(systemName: "pause.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(model.syncStatusText(pair))
                } else if pair.lastError != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .accessibilityLabel(model.syncStatusText(pair))
                } else if !pair.isReady {
                    Image(systemName: "questionmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(model.syncStatusText(pair))
                }
            }
        }
        .buttonStyle(.borderless)
        .help(model.syncStatusText(pair))
        .accessibilityIdentifier("descarcator.sidebar.sync")
        // Finder'dan bırakılan öğeler çiftin sunucudaki klasörüne yüklenir (madde 97; `requestUpload`'ın soruları ve
        // denetimleriyle, çift çalışırken alınmaz).
        .dropDestination(for: URL.self) { urls, _ in
            _ = model.uploadDropped(urls, onSyncPair: pair.id)
        }
        .contextMenu {
            Button(settings.t(.syncNow), systemImage: "arrow.triangle.2.circlepath") { model.syncNow(pair.id) }
                .disabled(running || model.engineStates[.rclone]?.isRunning != true)
            // Duraklatılmış çalışma varken yeni bir çalışma başlamaz: karşılaştırma onu sürdürmeyi ya da kaldırmayı bekler.
            Button(settings.t(.syncCompare), systemImage: "list.bullet.rectangle") { model.beginEditSyncPair(pair.id, compare: true) }
                .disabled(busy || model.engineStates[.rclone]?.isRunning != true)
            Button(settings.t(.syncEdit), systemImage: "pencil") { model.beginEditSyncPair(pair.id) }
            // Madde 111: aynı klasörler ve seçeneklerle yeni bir çift, sayfada değiştirilip kaydedilir.
            Button(settings.t(.syncDuplicate), systemImage: "plus.square.on.square") { model.beginDuplicateSyncPair(pair.id) }
                .accessibilityIdentifier("descarcator.sidebar.syncDuplicate")
            Divider()
            Button(settings.t(.syncShowLocal), systemImage: "folder") { model.showSyncLocalFolder(pair.id) }
            Button(settings.t(.syncBrowseBackups), systemImage: "clock.arrow.circlepath") { model.beginBrowseSyncBackups(pair.id) }
            Button(settings.t(.syncShowBackups), systemImage: "folder") { model.showSyncBackups(pair.id) }
            Button(settings.t(.syncTrashBackups), systemImage: "trash") { model.requestTrashSyncBackups(pair.id) }
            // Madde 455: yalnızca son çalışma başarılıysa ve oluşturduğu öğeler biliniyorsa sunulur.
            if model.canUndoLastSyncRun(pair) {
                Button(settings.t(.syncUndoLastRun), systemImage: "arrow.uturn.backward") { model.requestUndoLastSyncRun(pair.id) }
            }
            // Madde 501: son yükleme ya da iki yönlü çalışmanın sunucudaki yedek klasörü biliniyorsa.
            if model.canUndoLastSyncRunOnServer(pair) {
                Button(settings.t(.syncUndoServerRun), systemImage: "arrow.uturn.backward.circle") {
                    model.requestUndoLastSyncRunOnServer(pair.id)
                }
            }
            Divider()
            Button(settings.t(.syncRemove), systemImage: "minus.circle", role: .destructive) { model.requestRemoveSyncPair(pair.id) }
                .disabled(running)
        }
    }
}

extension ConflictPolicy {
    var titleKey: LKey {
        switch self {
        case .keepBoth: .syncConflictKeepBoth
        case .newer: .syncConflictNewer
        case .mac: .syncConflictMac
        case .server: .syncConflictServer
        }
    }
}

/// Madde 113: dahil kuralının uzantı alanı. Yazılan metin burada tutulur (her tuşta ayrıştırılıp yeniden yazılsaydı virgül
/// ve boşluk silinirdi); ayrıştırılan uzantılar taslağa yazılır (İndirme klasörü kurallarının alanı gibi).
private struct SyncIncludeExtensionsField: View {
    let draft: SyncPair
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var text: String

    init(draft: SyncPair) {
        self.draft = draft
        _text = State(initialValue: draft.includeExtensions.joined(separator: ", "))
    }

    var body: some View {
        TextField(settings.t(.syncIncludeExtensions), text: $text, prompt: Text(settings.t(.folderRuleExtensionsPrompt)))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            .lineLimit(1)
            .help(settings.t(.syncIncludeHelp))
            .accessibilityIdentifier("descarcator.sync.includeExtensions")
            .onChange(of: text) { _, newText in
                let parsed = DownloadFolderRules.parseExtensions(newText)
                model.updateSyncDraft { $0.includeExtensions = parsed.extensions }
            }
    }
}
