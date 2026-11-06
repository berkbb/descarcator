// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import SwiftUI

/// Tarayıcıda Ayrıntılar (madde 30): seçili uzak öğenin bilgisi. Her şey tek bir kaydırma görünümünün içindedir:
/// denetçinin en küçük yüksekliği genişliğine bağlı olmaz (ui_rules.md §6). En dar denetçi 270 nk'dir.
struct RemoteInfoView: View {
    /// Bilgisi gösterilen tarayıcı (madde 37: ana pencerenin ya da tarayıcı penceresinin oturumu).
    let session: BrowserSession
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let selected = session.selectedEntries
        if selected.count == 1, let entry = selected.first, let remote = session.browser?.remote {
            ScrollView {
                RemoteInfoContent(entry: entry, remote: remote, session: session)
            }
            // Seçim değişince önceki okuma (ve rclone'daki işi) iptal edilir.
            .task(id: "\(remote.name)\u{0}\(entry.path)") { await model.loadRemoteInfo(entry, in: session) }
            .onDisappear { model.clearRemoteInfo(in: session) }
        } else if selected.count > 1 {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text(settings.t(.infoItemsSelected, selected.count))
                        .font(.headline)
                    let files = selected.compactMap(\.size)
                    if !files.isEmpty {
                        Text(settings.t(.infoTotalSize, settings.bytes(files.saturatingSum())))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            ContentUnavailableView(settings.t(.infoNoSelection), systemImage: "info.circle")
        }
    }
}

/// Bilgi panelinin kaydırılan içeriği (düzen testleri en dar denetçi genişliğinde ölçer).
struct RemoteInfoContent: View {
    let entry: RemoteEntry
    let remote: RemoteConnection
    let session: BrowserSession
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let state = session.remoteInfo.flatMap { $0.remote == remote.name && $0.path == entry.path ? $0 : nil }
        let info = state?.info ?? RemoteItemInfo(entry: entry)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 42, height: 42)
                    .accessibilityHidden(true)
                Text(OpenSafety.visibleName(entry.name))
                    .font(.headline)
                    .textSelection(.enabled)
                    .lineLimit(3)
                if state?.isLoading == true { ProgressView().controlSize(.small) }
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                row(.infoKind, settings.t(entry.isDirectory ? .infoKindFolder : .infoKindFile))
                if let size = info.entry.size {
                    row(.detailSize, settings.t(.infoBytes, settings.bytes(size), size.formatted(.number.locale(settings.locale))), lineLimit: nil)
                }
                if let modified = info.entry.modified { row(.browserModified, settings.date(modified)) }
                if let created = info.created { row(.infoCreated, settings.date(created)) }
                if let mime = info.entry.mimeType ?? entry.mimeType, !mime.isEmpty, mime != "inode/directory" {
                    row(.infoMimeType, OpenSafety.visibleName(mime))
                }
                row(.infoPath, OpenSafety.visibleName(remote.fs + entry.path), lineLimit: 4)
                if let permissions = info.permissions { row(.infoPermissions, permissions, monospaced: true) }
                if let owner = info.owner { row(.infoOwner, owner) }
                if let group = info.group { row(.infoGroup, group) }
            }
            .font(.callout)
            if info.permissions != nil || info.owner != nil {
                Text(settings.t(.infoReadOnlyNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let error = state?.error {
                Label(OpenSafety.visibleName(error), systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .lineLimit(6)
            }
            if !entry.isDirectory { checksums(info: info, state: state) }
            if entry.isDirectory, state?.isLoading == false { folderSize(state: state) }
            if let space = model.remoteSpaces[remote.name]?.space { serverSpace(space) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Klasörün toplam boyutu ve dosya sayısı (madde 102): bütün ağaç listelenir, yalnızca istenince.
    @ViewBuilder
    private func folderSize(state: RemoteInfoState?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(settings.t(.infoFolderSize))
                .font(.subheadline.weight(.semibold))
            switch state?.folderSize ?? .notRequested {
            case .notRequested:
                Text(settings.t(.infoFolderSizeNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button(settings.t(.infoComputeFolderSize), systemImage: "sum") { model.computeFolderSize(in: session) }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(model.engineStates[.rclone]?.isRunning != true)
                    .accessibilityIdentifier("descarcator.info.computeFolderSize")
            case .computing:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(settings.t(.infoComputing)).foregroundStyle(.secondary)
                }
                .font(.callout)
            case .shown(let size):
                Text(settings.t(.infoFolderSizeValue, size.count.formatted(.number.locale(settings.locale)), settings.bytes(size.bytes)))
                    .font(.callout)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("descarcator.info.folderSize")
                if size.sizeless > 0 {
                    Text(settings.t(.infoFolderSizeless, size.sizeless.formatted(.number.locale(settings.locale))))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .failed(let message):
                Label(OpenSafety.visibleName(message), systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .lineLimit(6)
            }
        }
    }

    /// Bağlantının kullanılan ve boş alanı (madde 102, `operations/about`; arka uç bildirmiyorsa gösterilmez).
    private func serverSpace(_ space: RemoteSpace) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(settings.t(.infoServerSpace))
                .font(.subheadline.weight(.semibold))
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                if let used = space.used { row(.infoSpaceUsed, settings.bytes(used)) }
                if let free = space.free { row(.infoSpaceFree, settings.bytes(free)) }
                if let total = space.total { row(.infoSpaceCapacity, settings.bytes(total)) }
            }
            .font(.callout)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("descarcator.info.serverSpace")
    }

    private var icon: NSImage {
        if entry.isDirectory { return NSWorkspace.shared.icon(for: .folder) }
        return NSWorkspace.shared.icon(for: UTType(filenameExtension: (entry.name as NSString).pathExtension) ?? .data)
    }

    /// Özetler: sunucuda hazırsa gösterilir; yoksa "Özetleri Hesapla" (dosyayı okur) ya da özetsiz sunucularda indirerek
    /// SHA-256 (bütün dosya aktarılır). Hiçbiri kendiliğinden başlamaz.
    @ViewBuilder
    private func checksums(info: RemoteItemInfo, state: RemoteInfoState?) -> some View {
        let support = model.remoteHashSupport[remote.name]
        VStack(alignment: .leading, spacing: 8) {
            Text(settings.t(.infoChecksums))
                .font(.subheadline.weight(.semibold))
            if !info.hashes.isEmpty {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                    ForEach(info.orderedHashes, id: \.type) { hash in
                        GridRow {
                            Text(hash.type.uppercased())
                                .foregroundStyle(.secondary)
                                .gridColumnAlignment(.trailing)
                            Text(hash.value)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .lineLimit(4)
                                .truncationMode(.middle)
                        }
                    }
                }
                .font(.callout)
            }
            switch state?.checksums ?? .notRequested {
            case .computing:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(settings.t(.infoComputing)).foregroundStyle(.secondary)
                }
                .font(.callout)
            case .failed(let message):
                Label(OpenSafety.visibleName(message), systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .lineLimit(6)
            case .shown:
                if info.hashes.isEmpty {
                    Text(settings.t(.infoNoChecksums)).font(.callout).foregroundStyle(.secondary)
                }
            case .notRequested:
                if let support, state?.isLoading == false {
                    Text(settings.t(support.types.isEmpty ? .infoChecksumsDownloadNote : .infoChecksumsSlowNote))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(settings.t(support.types.isEmpty ? .infoComputeByDownloading : .infoComputeChecksums), systemImage: "number") {
                        model.computeChecksums(in: session)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(model.engineStates[.rclone]?.isRunning != true)
                    .accessibilityIdentifier("descarcator.info.computeChecksums")
                }
            }
        }
    }

    private func row(_ key: LKey, _ value: String, lineLimit: Int? = 2, monospaced: Bool = false) -> some View {
        GridRow {
            Text(settings.t(key))
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            Text(value)
                .font(monospaced ? .callout.monospaced() : .callout)
                .textSelection(.enabled)
                .lineLimit(lineLimit)
                .truncationMode(.middle)
        }
    }
}

import UniformTypeIdentifiers
