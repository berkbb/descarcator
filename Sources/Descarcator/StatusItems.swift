// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import DescarcatorCore
import SwiftUI

/// Menü çubuğu penceresi: toplam hızlar, etkin aktarımlar, tümünü duraklat/sürdür, pencereyi aç, çık.
struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Label(settings.speed(model.totalDownloadSpeed), systemImage: "arrow.down")
                Label(settings.speed(model.totalUploadSpeed), systemImage: "arrow.up")
            }
            .font(.callout.monospacedDigit())

            let active = model.transfers.filter { $0.status.isActive }
            if active.isEmpty {
                Label(settings.t(.menuBarIdle), systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(active.prefix(5)) { transfer in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(OpenSafety.visibleName(transfer.name))
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let fraction = transfer.fraction {
                            ProgressView(value: fraction).controlSize(.small)
                        } else {
                            ProgressView().progressViewStyle(.linear).controlSize(.small)
                        }
                    }
                }
                if active.count > 5 {
                    Text(settings.t(.menuBarMore, active.count - 5))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            let seeding = model.count(for: .seeding)
            if seeding > 0 {
                Text(settings.t(.menuBarSeeding, seeding))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button(settings.t(.menuPauseAll), systemImage: "pause.fill") { model.pauseAll() }
                Button(settings.t(.menuResumeAll), systemImage: "play.fill") { model.resumeAll() }
            }
            // Alternatif hız sınırları (madde 14).
            Toggle(isOn: Binding(get: { settings.altSpeedEnabled }, set: { model.setAlternativeSpeed($0) })) {
                Label(settings.t(.menuAltSpeed), systemImage: settings.altSpeedEnabled ? "tortoise.fill" : "tortoise")
                    .lineLimit(1)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityIdentifier("descarcator.menuBar.altSpeed")
            Button(settings.t(.menuAddLinks), systemImage: "link.badge.plus") { model.beginAddLinks() }
                .buttonStyle(.borderless)
            volumeSection
            recentSection
            Divider()
            HStack {
                Button(settings.t(.menuBarOpen)) { model.presentMainWindow() }
                Spacer()
                Button(settings.t(.menuBarQuit)) { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    /// Finder'da bağlı birimler (Finder'da göster, kaldır) ve bağlanabilecek bağlantılar (madde 44).
    @ViewBuilder
    private var volumeSection: some View {
        let mountable = model.remotes.filter { model.canMount($0.name) && model.volume($0.name) == nil }
        if !model.volumes.isEmpty || !mountable.isEmpty {
            Divider()
            Text(settings.t(.sidebarVolumes))
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(model.volumes) { volume in
                HStack(spacing: 8) {
                    Label(OpenSafety.visibleName(volume.name), systemImage: volume.isFailed ? "externaldrive.badge.exclamationmark" : "externaldrive.fill")
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if volume.pendingUploads > 0 {
                        Text(settings.t(.volumeWaiting, volume.pendingUploads))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if volume.isMounted {
                        Button {
                            model.showVolume(volume.name)
                        } label: {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(.borderless)
                        .help(settings.t(.buttonShowInFinder))
                        .accessibilityLabel(settings.t(.buttonShowInFinder))
                        Button {
                            model.requestUnmount(volume.name)
                        } label: {
                            Image(systemName: "eject")
                        }
                        .buttonStyle(.borderless)
                        .help(settings.t(.volumeUnmount))
                        .accessibilityLabel(settings.t(.volumeUnmount))
                    } else if volume.isFailed {
                        Button {
                            model.mount(volume.name)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .help(settings.t(.volumeMountAgain))
                        .accessibilityLabel(settings.t(.volumeMountAgain))
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .font(.callout)
            }
            if !mountable.isEmpty {
                Menu(settings.t(.volumeMount)) {
                    ForEach(mountable) { remote in
                        Button(OpenSafety.visibleName(remote.name)) { model.mount(remote.name) }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
    }

    /// Son açılan bağlantılar ve klasörler (madde 52).
    @ViewBuilder
    private var recentSection: some View {
        let recent = model.recentConnections.prefix(5)
        if !recent.isEmpty {
            Divider()
            HStack {
                Text(settings.t(.sidebarRecent))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(settings.t(.historyClear)) { model.clearHistory() }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
            ForEach(recent) { entry in
                Button {
                    model.openHistoryEntry(entry)
                } label: {
                    Label(HistoryRow.title(entry), systemImage: "clock")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.borderless)
                .help(OpenSafety.visibleName(entry.remote + ":" + entry.path))
                .disabled(model.engineStates[.rclone]?.isRunning != true)
            }
        }
    }
}

/// Menü çubuğu simgesi: aktarım sürerken dolu ok.
struct MenuBarLabel: View {
    let isActive: Bool
    let title: String

    var body: some View {
        Image(systemName: isActive ? "arrow.down.circle.fill" : "arrow.down.circle")
            .accessibilityLabel(title)
    }
}

/// Dock simgesinde toplam ilerleme çubuğu ve etkin aktarım sayısı (rozet).
final class DockProgress {
    private let progress = NSProgressIndicator()
    private var tileView: NSView?
    private var lastState: (percent: Int?, badge: Int, active: Bool)?

    func update(fraction: Double?, active: Bool, badge: Int, enabled: Bool) {
        let tile = NSApp.dockTile
        let percent = fraction.map { Int(($0 * 100).rounded()) }
        let state = (percent: enabled ? percent : nil, badge: enabled ? badge : 0, active: enabled && active)
        // Dock simgesi yalnızca görünen bir şey değişince yeniden çizilir.
        if let lastState, lastState.percent == state.percent, lastState.badge == state.badge, lastState.active == state.active { return }
        lastState = state
        tile.badgeLabel = state.badge > 0 ? String(state.badge) : nil
        if state.active {
            let view = tileView ?? makeTileView(size: tile.size)
            tileView = view
            progress.isIndeterminate = state.percent == nil
            progress.doubleValue = Double(state.percent ?? 0)
            tile.contentView = view
        } else {
            tile.contentView = nil
        }
        tile.display()
    }

    private func makeTileView(size: NSSize) -> NSView {
        let view = NSView(frame: NSRect(origin: .zero, size: size))
        let icon = NSImageView(frame: view.bounds)
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        view.addSubview(icon)
        progress.style = .bar
        progress.minValue = 0
        progress.maxValue = 100
        progress.controlSize = .small
        progress.frame = NSRect(x: size.width * 0.12, y: size.height * 0.08, width: size.width * 0.76, height: size.height * 0.12)
        view.addSubview(progress)
        return view
    }
}
