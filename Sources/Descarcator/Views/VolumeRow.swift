// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import SwiftUI

/// Kenar çubuğunda Finder'da bağlı bir bağlantı (madde 44): tıklanınca birim Finder'da açılır; durum (bağlanıyor,
/// yüklenmeyi bekleyen dosyalar, yükleme hatası, bağlanamadı) satırın sonunda gösterilir. Model açıkça verilir (liste
/// satırları ortamdaki modele güvenmez, bkz. ui_rules §2); satır tek satırdır, yüksekliği genişliğe bağlı değildir.
struct VolumeRow: View {
    let volume: FinderVolume
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        Button {
            if volume.isMounted { model.showVolume(volume.name) } else if volume.isFailed { model.mount(volume.name) }
        } label: {
            HStack(spacing: 6) {
                Label(OpenSafety.visibleName(volume.name), systemImage: volume.isFailed ? "externaldrive.badge.exclamationmark" : "externaldrive.fill")
                    .lineLimit(1)
                Spacer(minLength: 0)
                status
            }
        }
        .buttonStyle(.borderless)
        .help(help)
        .accessibilityIdentifier("descarcator.sidebar.volume")
        .contextMenu {
            if volume.isMounted {
                Button(settings.t(.buttonShowInFinder), systemImage: "folder") { model.showVolume(volume.name) }
                if volume.state == .waitingForUploads {
                    Button(settings.t(.unmountNowButton), systemImage: "eject") { Task { await model.unmount(volume.name, force: false) } }
                } else {
                    Button(settings.t(.volumeUnmount), systemImage: "eject") { model.requestUnmount(volume.name) }
                }
            } else if volume.isFailed {
                Button(settings.t(.volumeMountAgain), systemImage: "arrow.clockwise") { model.mount(volume.name) }
                    .disabled(!model.canMount(volume.name))
                Button(settings.t(.volumeForget), systemImage: "minus.circle") { model.requestUnmount(volume.name) }
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch volume.state {
        case .mounting, .unmounting:
            ProgressView().controlSize(.small)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
                .accessibilityLabel(help)
        case .mounted, .waitingForUploads:
            if volume.failingUploads > 0 {
                Image(systemName: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
                    .accessibilityLabel(settings.t(.volumeFailingHelp, volume.failingUploads))
            }
            if volume.pendingUploads > 0 {
                HStack(spacing: 2) {
                    Image(systemName: "arrow.up.circle")
                        .accessibilityHidden(true)
                    Text(String(volume.pendingUploads))
                        .monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(settings.t(.volumePendingHelp, volume.pendingUploads))
            }
        }
    }

    private var help: String {
        switch volume.state {
        case .mounting: settings.t(.volumeMounting)
        case .unmounting: settings.t(.volumeUnmounting)
        case .failed(let message): message
        case .waitingForUploads: settings.t(.volumeWaiting, volume.pendingUploads)
        case .mounted:
            [settings.t(.volumeMountedHelp, OpenSafety.visibleName(volume.mountPoint.path)),
             volume.pendingUploads > 0 ? settings.t(.volumePendingHelp, volume.pendingUploads) : nil,
             volume.failingUploads > 0 ? settings.t(.volumeFailingHelp, volume.failingUploads) : nil]
                .compactMap { $0 }.joined(separator: "\n")
        }
    }
}
