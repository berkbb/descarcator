// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import DescarcatorCore
import SwiftUI

/// Seçili aktarımın ayrıntıları (sağdaki denetçi).
struct TransferDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        if model.selection.count == 1, let id = model.selection.first, let transfer = model.transfer(id) {
            ScrollView {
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
                        if let peers = transfer.connections {
                            row(transfer.engine == .transmission ? .detailPeers : .detailConnections, String(peers))
                        }
                        if let seeders = transfer.seeders, transfer.engine == .transmission {
                            row(.detailSeeders, settings.t(.detailPeerCounts, seeders, transfer.leechers ?? 0))
                        }
                        if let directory = transfer.directory { row(.detailLocation, OpenSafety.visibleName(directory.path)) }
                        if let source = transfer.source { row(.detailSource, OpenSafety.visibleName(source), lineLimit: 4) }
                        if let added = transfer.addedAt { row(.detailAdded, settings.date(added)) }
                        if let finished = transfer.finishedAt, transfer.status.isDone { row(.detailFinished, settings.date(finished)) }
                        if let message = transfer.errorMessage { row(.detailError, OpenSafety.visibleName(message), lineLimit: nil) }
                        if let note = transfer.noteKey { row(.detailNote, settings.note(note), lineLimit: nil) }
                    }
                    .font(.callout)

                    HStack {
                        Button(settings.t(.menuReveal), systemImage: "folder") { model.reveal(transfer.id) }
                        if transfer.source != nil {
                            Button(settings.t(.menuCopySource), systemImage: "doc.on.clipboard") { model.copySource(transfer.id) }
                        }
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)

                    let files = model.detailFiles[transfer.id] ?? transfer.files
                    if files.count > 1 || transfer.engine == .transmission && !files.isEmpty {
                        Divider()
                        Text(settings.t(.detailFiles, files.count)).font(.headline)
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(files.prefix(500).enumerated()), id: \.offset) { _, file in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(OpenSafety.visibleName(file.path))
                                        .font(.caption)
                                        .lineLimit(2)
                                        .truncationMode(.middle)
                                        .foregroundStyle(file.isWanted ? .primary : .tertiary)
                                    ProgressView(value: file.fraction)
                                        .controlSize(.mini)
                                    Text(settings.t(.progressOf, settings.bytes(file.completed), settings.bytes(file.length)))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                            if files.count > 500 {
                                Text(settings.t(.detailMoreFiles, files.count - 500))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            ContentUnavailableView(settings.t(.detailNoSelection), systemImage: "sidebar.trailing")
        }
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
