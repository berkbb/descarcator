// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import SwiftUI

/// Seçili aktarımın ayrıntıları (sağdaki denetçi). Torrentlerde sekmeler: Bilgi, Dosyalar (seçim ve öncelik), Eşler,
/// İzleyiciler. Her şey tek bir kaydırma görünümünün içindedir: denetçinin en küçük yüksekliği genişliğine bağlı olmaz
/// (bkz. ui_rules.md §6). En dar denetçi 270 nk'dir (`MainWindowLayout.inspector`).
struct TransferDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    /// Torrentlerde dört sekme; öbür motorlarda dosya listesi (klasör aktarımı, Metalink) varsa Bilgi ve Dosyalar.
    static func tabs(for transfer: Transfer, files: [TransferFile]) -> [InspectorTab] {
        if transfer.engine == .transmission { return InspectorTab.allCases }
        return files.count > 1 ? [.info, .files] : [.info]
    }

    var body: some View {
        if model.selection.count == 1, let id = model.selection.first, let transfer = model.transfer(id) {
            ScrollView {
                TransferDetailContent(transfer: transfer)
            }
        } else {
            ContentUnavailableView(settings.t(.detailNoSelection), systemImage: "sidebar.trailing")
        }
    }
}

/// Ayrıntıların kaydırılan içeriği (düzen testleri en dar denetçi genişliğinde ölçer).
struct TransferDetailContent: View {
    let transfer: Transfer
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let files = model.detailFiles[transfer.id] ?? transfer.files
        let tabs = TransferDetailView.tabs(for: transfer, files: files)
        let tab = tabs.contains(model.inspectorTab) ? model.inspectorTab : .info
        VStack(alignment: .leading, spacing: 14) {
            header(transfer)
            if tabs.count > 1 { tabPicker(tabs, selected: tab) }
            switch tab {
            case .info: InfoTab(transfer: transfer, model: model, settings: settings)
            case .files:
                TorrentFilesTab(transfer: transfer, files: files, detail: model.torrentDetails[transfer.id], model: model,
                                settings: settings)
            case .peers: TorrentPeersTab(peers: model.torrentDetails[transfer.id]?.peers ?? [], settings: settings)
            case .trackers: TorrentTrackersTab(trackers: model.torrentDetails[transfer.id]?.trackers ?? [], settings: settings)
            case .options:
                TorrentOptionsTab(id: transfer.id, options: model.torrentDetails[transfer.id]?.options, model: model, settings: settings)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func header(_ transfer: Transfer) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                TransferIcon(transfer: transfer)
                    .frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text(OpenSafety.visibleName(transfer.name))
                        .font(.headline)
                        .textSelection(.enabled)
                        .lineLimit(3)
                    StatusBadge(status: transfer.status, isWarning: transfer.isWarning, settings: settings)
                }
            }
            if let fraction = transfer.fraction {
                ProgressView(value: fraction)
            }
            if let warning = riskWarning(transfer) {
                Label(warning, systemImage: "exclamationmark.shield")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func tabPicker(_ tabs: [InspectorTab], selected: InspectorTab) -> some View {
        Picker(selection: Binding(get: { selected }, set: { model.inspectorTab = $0 })) {
            ForEach(tabs) { tab in
                Label(settings.t(tab.titleKey), systemImage: tab.systemImage)
                    .labelStyle(.iconOnly)
                    .help(settings.t(tab.titleKey))
                    .tag(tab)
            }
        } label: {
            Text(settings.t(.inspectorTabs))
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("descarcator.inspector.tabs")
    }

    /// Biten indirmede uygulama ya da betik varsa uyarı (açmadan önce kaynağına güvenin).
    private func riskWarning(_ transfer: Transfer) -> String? {
        guard transfer.direction == .download, transfer.status.isDone, let path = transfer.localPath else { return nil }
        guard let kind = OpenSafety.executableKind(of: path) else {
            if OpenSafety.hasDeceptiveCharacters(transfer.name) { return settings.t(.detailDeceptiveName) }
            return nil
        }
        return settings.t(.detailRiskyFile, kind)
    }
}

/// Bilgi sekmesi: boyut, hız, konum, kaynak, tarihler, hata ve notlar.
private struct InfoTab: View {
    let transfer: Transfer
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                row(.detailEngine, transfer.engine.displayName)
                row(.detailDirection, settings.t(transfer.direction == .upload ? .directionUpload : .directionDownload))
                if let total = transfer.totalBytes { row(.detailSize, settings.bytes(total)) }
                row(.detailDone, settings.bytes(transfer.completedBytes))
                if transfer.uploadedBytes > 0 { row(.detailUploaded, settings.bytes(transfer.uploadedBytes)) }
                if let ratio = transfer.ratio { row(.detailRatio, settings.ratio(ratio)) }
                if transfer.status.isActive || transfer.status == .seeding {
                    row(.detailSpeed, "↓ " + settings.speed(transfer.downloadSpeed) + "  ↑ " + settings.speed(transfer.uploadSpeed))
                }
                if let eta = transfer.etaSeconds { row(.detailRemaining, settings.duration(seconds: eta)) }
                // Aktarım başına hız sınırı (madde 112): değer düğmedir, "Hız Sınırı…" penceresini açar.
                if AppModel.supportsItemLimit(transfer), model.records[transfer.id]?.rclone?.sync == nil {
                    GridRow {
                        Text(settings.t(.detailSpeedLimit))
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                        Button(model.records[transfer.id]?.speedLimitKB.map { settings.speed(Int64($0) * 1000) } ?? settings.t(.itemLimitNone)) {
                            model.itemLimitRequest = ItemLimitRequest(ids: [transfer.id])
                        }
                        .buttonStyle(.link)
                        .help(settings.t(.menuItemSpeedLimit))
                        .accessibilityIdentifier("descarcator.detail.speedLimit")
                    }
                }
                if let peers = transfer.connections {
                    row(transfer.engine == .transmission ? .detailPeers : .detailConnections, String(peers))
                }
                if let seeders = transfer.seeders, transfer.engine == .transmission {
                    row(.detailSeeders, settings.t(.detailPeerCounts, seeders, transfer.leechers ?? 0))
                }
                if let directory = transfer.directory { row(.detailLocation, OpenSafety.visibleName(directory.path)) }
                // Yarım indirme klasöründeki torrent bitince bu klasöre taşınır (madde 22).
                if let final = model.records[transfer.id]?.finalDirectory { row(.detailFinalLocation, OpenSafety.visibleName(final)) }
                if let source = transfer.source { row(.detailSource, OpenSafety.visibleName(source), lineLimit: 4) }
                // Eklerken verilen özet (madde 69): aria2 dosyayı bununla karşılaştırır.
                if let expected = model.records[transfer.id]?.expectedChecksum {
                    row(.detailExpectedChecksum, expected.algorithm.displayName + " " + expected.digest, lineLimit: 4)
                }
                if let added = transfer.addedAt { row(.detailAdded, settings.date(added)) }
                if let finished = transfer.finishedAt, transfer.status.isDone { row(.detailFinished, settings.date(finished)) }
                if let message = transfer.errorMessage { row(.detailError, OpenSafety.visibleName(message), lineLimit: nil) }
                if let note = transfer.noteKey { row(.detailNote, settings.note(note), lineLimit: nil) }
                // Madde 410: öldürülen yüklemenin sunucuda kalan yarım dosyaları.
                if transfer.serverPartials > 0 { row(.detailNote, settings.t(.noteServerPartialsLeft, transfer.serverPartials), lineLimit: nil) }
                // Madde 456: aria2 aynı adlı bir dosya bulduğu için indirmeyi başka bir adla kaydetti (`auto-file-renaming`).
                if DuplicateLinks.autoRenamedOriginal(of: transfer) != nil {
                    row(.detailNote, settings.t(.detailAutoRenamed, OpenSafety.visibleName(transfer.name)), lineLimit: nil)
                }
                // Diski bekleyen aktarım (madde 67): neyi beklediği ve kendiliğinden süreceği.
                if transfer.status == .waitingForDisk, let wait = transfer.diskWait {
                    row(.detailNote, settings.diskWait(wait) + "\n" + settings.diskWaitHelp(wait), lineLimit: nil)
                }
                if let summary = transfer.syncSummary { row(.sidebarSync, model.summaryText(summary), lineLimit: nil) }
                // Dışarıda bırakılan korunan öğeler (madde 90–91): neden ve yolları.
                if !transfer.leftOut.isEmpty {
                    row(.detailLeftOut, ([settings.t(.leftOutProtectedHelp)] + transfer.leftOut.prefix(20).map(OpenSafety.visibleName))
                        .joined(separator: "\n"), lineLimit: 8)
                }
                // Yalnızca iCloud'da duran, dışarıda bırakılan öğeler (madde 449).
                if !transfer.leftOutICloud.isEmpty {
                    row(.detailLeftOut, ([settings.t(.leftOutICloudHelp)] + transfer.leftOutICloud.prefix(20).map(OpenSafety.visibleName))
                        .joined(separator: "\n"), lineLimit: 8)
                }
                if let verification = transfer.verification { row(.detailVerification, model.verificationText(verification), lineLimit: 4) }
                if !transfer.labels.isEmpty {
                    row(.sidebarLabels, transfer.labels.map(OpenSafety.visibleName).joined(separator: ", "), lineLimit: 3)
                }
            }
            .font(.callout)

            // Parçalar ve bulunabilirlik (madde 26): seçili torrentin ayrıntısı `availability`'yi de okur.
            if let pieces = model.torrentDetails[transfer.id]?.pieces, !transfer.status.isDone {
                VStack(alignment: .leading, spacing: 4) {
                    Text(settings.t(.detailPieces, pieces.pieceCount))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    PieceBar(pieces: pieces, settings: settings)
                        .frame(height: PieceBar.detailHeight)
                    if pieces.unavailable != nil {
                        Text(settings.t(pieces.hasUnavailablePieces ? .detailPiecesUnavailable : .detailPiecesAvailable))
                            .font(.caption)
                            .foregroundStyle(pieces.hasUnavailablePieces ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                            .lineLimit(3)
                    }
                }
                .accessibilityIdentifier("descarcator.detail.pieces")
            }

            // Zaman çizelgesi (madde 107): eklenme ve kayıttaki olaylar, en yenisi altta. Madde 500: olayı olmayan eski
            // kayıt, tarihi varsa tek bir "Eklendi" satırıyla başlar.
            if let record = model.records[transfer.id] {
                let events = record.timeline ?? []
                if let added = record.timelineAdded(engine: transfer.addedAt) {
                    TimelineSection(added: added, events: events, settings: settings)
                } else if !events.isEmpty {
                    TimelineSection(added: nil, events: events, settings: settings)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button(settings.t(.menuReveal), systemImage: "folder") { model.reveal(transfer.id) }
                    if transfer.source != nil {
                        Button(settings.t(.menuCopySource), systemImage: "doc.on.clipboard") { model.copySource(transfer.id) }
                    }
                }
                // Madde 500: biten sunucu indirmesi sunucuyla yeniden karşılaştırılır (sağ tık menüsündeki gibi; madde 109).
                // Kendi satırında: en dar denetçide (270 nk) üç düğme yan yana sığmaz.
                if transfer.engine == .rclone, transfer.direction == .download, transfer.status == .completed,
                   model.records[transfer.id]?.rclone?.sync == nil {
                    Button(settings.t(.menuVerifyAgain), systemImage: "checkmark.shield") { model.verifyAgain(transfer.id) }
                        .disabled(!model.canVerifyAgain(transfer))
                        .accessibilityIdentifier("descarcator.detail.verifyAgain")
                }
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
    }

    private func row(_ key: LKey, _ value: String, lineLimit: Int? = 2) -> some View {
        GridRow {
            Text(settings.t(key))
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            Text(value)
                .textSelection(.enabled)
                .lineLimit(lineLimit)
                .truncationMode(.middle)
        }
    }
}

/// Ayrıntıların zaman çizelgesi bölümü (madde 107): tarih ve olay; metinler olay türünden çevrilir (kayıtta metin yok).
struct TimelineSection: View {
    let added: Date?
    let events: [TransferEvent]
    let settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(settings.t(.detailTimeline))
                .font(.callout)
                .foregroundStyle(.secondary)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
                if let added { line(added, .timelineAdded) }
                ForEach(Array(events.enumerated()), id: \.offset) { _, event in line(event.date, event.kind.titleKey) }
            }
            .font(.caption)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("descarcator.detail.timeline")
    }

    private func line(_ date: Date, _ key: LKey) -> some View {
        GridRow {
            Text(settings.date(date))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
            Text(settings.t(key))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension TransferEvent.Kind {
    var titleKey: LKey {
        switch self {
        case .started: .timelineStarted
        case .paused: .timelinePaused
        case .interrupted: .timelineInterrupted
        case .waitingForDisk: .timelineWaitingForDisk
        case .completed: .timelineCompleted
        case .failed: .timelineFailed
        case .stopped: .timelineStopped
        case .verified: .timelineVerified
        case .verificationDamaged: .timelineVerificationDamaged
        case .verificationFailed: .timelineVerificationFailed
        case .restarted: .timelineRestarted
        case .resumedAtLaunch: .timelineResumedAtLaunch
        }
    }
}

extension TorrentPriority {
    var titleKey: LKey {
        switch self {
        case .high: .priorityHigh
        case .normal: .priorityNormal
        case .low: .priorityLow
        }
    }

    var systemImage: String {
        switch self {
        case .high: "arrow.up"
        case .normal: "minus"
        case .low: "arrow.down"
        }
    }

    /// Menülerde yüksekten düşüğe.
    static let menuOrder: [TorrentPriority] = [.high, .normal, .low]
}

/// Dosyalar sekmesi: torrentlerde her dosya seçilebilir (indirme sürerken de) ve önceliği değiştirilebilir.
struct TorrentFilesTab: View {
    let transfer: Transfer
    let files: [TransferFile]
    let detail: TorrentDetail?
    let model: AppModel
    let settings: AppSettings

    /// Bir seferde gösterilen en çok dosya (büyük torrentlerde denetçi akıcı kalsın).
    static let shownLimit = 500

    private var isEditable: Bool { transfer.engine == .transmission && detail != nil && transfer.status != .stopped }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if transfer.engine == .transmission, detail?.hasMetadata == false || transfer.status == .fetchingMetadata, files.isEmpty {
                Text(settings.t(.filesWaitingForMetadata))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if files.isEmpty {
                Text(settings.t(.filesNone))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                summary
                // Bir kez sayılır: her satır bütün dosyaları yeniden saysaydı 50 000 dosyalı torrentte her yenileme
                // (saniyede bir) görünen satır başına 50 000 karşılaştırma yapardı.
                let wantedCount = files.lazy.filter(\.isWanted).count
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(files.prefix(Self.shownLimit).enumerated()), id: \.offset) { index, file in
                        fileRow(file, index: index, wantedCount: wantedCount)
                    }
                    if files.count > Self.shownLimit {
                        Text(settings.t(.detailMoreFiles, files.count - Self.shownLimit))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var summary: some View {
        let wanted = files.filter(\.isWanted)
        return VStack(alignment: .leading, spacing: 6) {
            Text(settings.t(.filesSelectedSummary, wanted.count, files.count, settings.bytes(wanted.map(\.length).saturatingSum())))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            if isEditable, wanted.count < files.count {
                Button(settings.t(.filesSelectAll)) {
                    model.setFiles(Array(files.indices), wanted: true, of: transfer.id)
                }
                .controlSize(.small)
                .accessibilityIdentifier("descarcator.files.selectAll")
            }
        }
    }

    private func fileRow(_ file: TransferFile, index: Int, wantedCount: Int) -> some View {
        let isLastWanted = file.isWanted && wantedCount == 1
        return HStack(alignment: .top, spacing: 6) {
            if isEditable {
                Toggle(settings.t(.fileDownloadToggle), isOn: Binding(
                    get: { file.isWanted },
                    set: { model.setFiles([index], wanted: $0, of: transfer.id) }
                ))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(isLastWanted)
                .help(isLastWanted ? settings.t(.fileLastWanted) : settings.t(.fileDownloadToggle))
                .accessibilityIdentifier("descarcator.files.wanted")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(OpenSafety.visibleName(file.path))
                    .font(.caption)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .foregroundStyle(file.isWanted ? .primary : .tertiary)
                    .help(OpenSafety.visibleName(file.path))
                ProgressView(value: file.fraction)
                    .controlSize(.mini)
                Text(settings.t(.progressOf, settings.bytes(file.completed), settings.bytes(file.length)))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isEditable {
                Menu {
                    Picker(selection: Binding(get: { file.priority }, set: { model.setPriority($0, of: [index], in: transfer.id) })) {
                        ForEach(TorrentPriority.menuOrder, id: \.self) { priority in
                            Label(settings.t(priority.titleKey), systemImage: priority.systemImage).tag(priority)
                        }
                    } label: {
                        Text(settings.t(.filePriority))
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: file.priority.systemImage)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 26)
                .help(settings.t(.filePriorityHelp, settings.t(file.priority.titleKey)))
                .accessibilityLabel(settings.t(.filePriorityHelp, settings.t(file.priority.titleKey)))
                .accessibilityIdentifier("descarcator.files.priority")
            }
        }
    }
}

/// Eşler sekmesi: adres, istemci, eşin elindeki oran, hızlar ve bağlantı türü.
struct TorrentPeersTab: View {
    let peers: [TorrentPeer]
    let settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if peers.isEmpty {
                Text(settings.t(.peersNone))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Text(settings.t(.peersSummary, peers.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(peers, id: \.self) { peer in row(peer) }
                }
            }
        }
    }

    private func row(_ peer: TorrentPeer) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(peer.endpoint)
                    .font(.caption.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                if peer.isEncrypted { flag("lock.fill", .peerEncrypted) }
                if peer.isIncoming { flag("arrow.down.left", .peerIncoming) }
                if peer.isUTP { flag("bolt.horizontal", .peerUTP) }
            }
            if !peer.clientName.isEmpty {
                Text(OpenSafety.visibleName(peer.clientName))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(peer.flags.isEmpty ? "" : settings.t(.peerFlags, OpenSafety.visibleName(peer.flags)))
            }
            ProgressView(value: peer.progress)
                .controlSize(.mini)
            Text("↓ " + settings.speed(peer.downloadSpeed) + "  ↑ " + settings.speed(peer.uploadSpeed) + "  "
                 + settings.t(.peerHas, settings.percent(peer.progress)))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private func flag(_ systemImage: String, _ key: LKey) -> some View {
        Image(systemName: systemImage)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .help(settings.t(key))
            .accessibilityLabel(settings.t(key))
    }
}

/// İzleyiciler sekmesi: her izleyicinin son duyurusu, sayıları ve sonraki duyuru zamanı.
struct TorrentTrackersTab: View {
    let trackers: [TorrentTracker]
    let settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if trackers.isEmpty {
                Text(settings.t(.trackersNone))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(trackers, id: \.self) { tracker in row(tracker) }
            }
        }
    }

    private func row(_ tracker: TorrentTracker) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(OpenSafety.visibleName(tracker.host))
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(OpenSafety.visibleName(tracker.announce))
                Spacer(minLength: 4)
                Text(settings.t(.trackerTier, tracker.tier + 1))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            status(tracker)
            if tracker.seeders != nil || tracker.leechers != nil {
                Text(settings.t(.detailPeerCounts, tracker.seeders ?? 0, tracker.leechers ?? 0))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let last = tracker.lastAnnounceTime {
                Text(settings.t(.trackerLastAnnounce, settings.date(last)))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let next = tracker.nextAnnounceTime, tracker.state != .inactive {
                Text(settings.t(.trackerNextAnnounce, settings.date(next)))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if tracker.isBackup {
                Text(settings.t(.trackerBackup))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func status(_ tracker: TorrentTracker) -> some View {
        if tracker.state == .active {
            Label(settings.t(.trackerAnnouncing), systemImage: "antenna.radiowaves.left.and.right")
                .font(.caption)
                .lineLimit(1)
        } else if !tracker.hasAnnounced {
            Label(settings.t(.trackerNotAnnounced), systemImage: "clock")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else if tracker.lastAnnounceSucceeded {
            Label(settings.t(.trackerSucceeded, tracker.lastAnnouncePeerCount), systemImage: "checkmark.circle")
                .font(.caption)
                .foregroundStyle(.green)
                .lineLimit(2)
        } else {
            Label(settings.t(.trackerFailed, OpenSafety.visibleName(tracker.lastAnnounceResult)), systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
                .lineLimit(3)
                .textSelection(.enabled)
        }
    }
}
