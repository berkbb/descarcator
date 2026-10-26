// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import SwiftUI

/// Ayrıntılar › Ayarlar (madde 13): torrentin kendi hız sınırları, bant genişliği önceliği, genel sınırlara uyması, oran
/// ve boşta kalma sınırı. Her değişiklik hemen `torrent-set` ile gönderilir. Denetçinin en dar hâline (270 nk) sığsın diye
/// her ayar alt alta durur.
struct TorrentOptionsTab: View {
    let id: TransferID
    let options: TorrentOptions?
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        if let options {
            VStack(alignment: .leading, spacing: 14) {
                section(.torrentOptionsSpeed) {
                    speedLimit(.torrentLimitDownload, isOn: options.downloadLimited, value: options.downloadLimitKB,
                               identifier: "descarcator.options.downloadLimit") { on, value in
                        var changed = options
                        changed.downloadLimited = on
                        changed.downloadLimitKB = value
                        return changed
                    }
                    speedLimit(.torrentLimitUpload, isOn: options.uploadLimited, value: options.uploadLimitKB,
                               identifier: "descarcator.options.uploadLimit") { on, value in
                        var changed = options
                        changed.uploadLimited = on
                        changed.uploadLimitKB = value
                        return changed
                    }
                    Toggle(isOn: binding(options, \.honorsSessionLimits)) {
                        Text(settings.t(.torrentHonorsGlobal)).lineLimit(2)
                    }
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("descarcator.options.honorsGlobal")
                    labeled(.torrentBandwidthPriority) {
                        Picker(settings.t(.torrentBandwidthPriority), selection: binding(options, \.bandwidthPriority)) {
                            ForEach(TorrentPriority.menuOrder, id: \.self) { Text(settings.t($0.titleKey)).tag($0) }
                        }
                        .labelsHidden()
                        .accessibilityIdentifier("descarcator.options.bandwidthPriority")
                    }
                }
                section(.torrentOptionsSeeding) {
                    labeled(.torrentSeedRatio) {
                        modePicker(.torrentSeedRatio, binding(options, \.ratioMode))
                        if options.ratioMode == .custom {
                            TextField(settings.t(.settingsSeedRatioValue), value: binding(options, \.ratioLimit),
                                      format: .number.precision(.fractionLength(0...2)).locale(settings.locale))
                                .labelsHidden()
                                .multilineTextAlignment(.trailing)
                                .frame(width: 80)
                                .accessibilityLabel(settings.t(.settingsSeedRatioValue))
                        }
                    }
                    labeled(.torrentSeedIdle) {
                        modePicker(.torrentSeedIdle, binding(options, \.idleMode))
                        if options.idleMode == .custom {
                            HStack(spacing: 6) {
                                TextField(settings.t(.torrentIdleMinutes), value: binding(options, \.idleMinutes), format: .number.grouping(.never))
                                    .labelsHidden()
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 80)
                                    .accessibilityLabel(settings.t(.torrentIdleMinutes))
                                Text(settings.t(.torrentIdleMinutes))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                section(.torrentOptionsPeers) {
                    labeled(.torrentPeerLimit) {
                        TextField(settings.t(.torrentPeerLimit), value: binding(options, \.peerLimit), format: .number.grouping(.never))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                            .accessibilityLabel(settings.t(.torrentPeerLimit))
                            .accessibilityIdentifier("descarcator.options.peerLimit")
                    }
                }
                Text(settings.t(.torrentOptionsNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            }
            .font(.callout)
        } else {
            Text(settings.t(.torrentOptionsUnavailable))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func binding<Value: Equatable>(_ options: TorrentOptions, _ keyPath: WritableKeyPath<TorrentOptions, Value>) -> Binding<Value> {
        Binding(get: { options[keyPath: keyPath] }, set: { value in
            var changed = options
            changed[keyPath: keyPath] = value
            model.setTorrentOptions(changed, for: id)
        })
    }

    private func section<Content: View>(_ title: LKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(settings.t(title))
                .font(.headline)
            content()
        }
    }

    private func labeled<Content: View>(_ title: LKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(settings.t(title))
                .foregroundStyle(.secondary)
                .lineLimit(2)
            content()
        }
    }

    private func modePicker(_ title: LKey, _ selection: Binding<TorrentOptions.LimitMode>) -> some View {
        Picker(settings.t(title), selection: selection) {
            Text(settings.t(.seedLimitGlobal)).tag(TorrentOptions.LimitMode.global)
            Text(settings.t(.seedLimitCustom)).tag(TorrentOptions.LimitMode.custom)
            Text(settings.t(.seedLimitUnlimited)).tag(TorrentOptions.LimitMode.unlimited)
        }
        .labelsHidden()
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Sınır onay kutusu ve KB/sn alanı (kutu kapalıyken alan pasif; değer korunur).
    private func speedLimit(_ title: LKey, isOn: Bool, value: Int, identifier: String,
                            change: @escaping (Bool, Int) -> TorrentOptions) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { isOn }, set: { on in
                model.setTorrentOptions(change(on, on ? TorrentOptions.limitWhenEnabling(value) : value), for: id)
            })) {
                Text(settings.t(title)).lineLimit(2)
            }
            .toggleStyle(.checkbox)
            .accessibilityIdentifier(identifier)
            HStack(spacing: 6) {
                TextField(settings.t(title), value: Binding(get: { value }, set: { model.setTorrentOptions(change(isOn, $0), for: id) }),
                          format: .number.grouping(.never))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 80)
                    .disabled(!isOn)
                    .accessibilityLabel(settings.t(title))
                Text(settings.t(.unitKBps))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.leading, 20)
        }
    }
}
