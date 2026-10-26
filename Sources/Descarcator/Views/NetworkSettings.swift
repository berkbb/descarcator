// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import SwiftUI

/// Ayarlar › Ağ: macOS'in vekil sunucusu (madde 48).
struct NetworkSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        Form {
            ProxySection(model: model, settings: settings)
            TimeoutSections(model: model, settings: settings)
            if !model.networkRestartsPending.isEmpty {
                Section {
                    Label(settings.t(.settingsNetworkRestartPending,
                                     EngineKind.allCases.filter(model.networkRestartsPending.contains).map(\.displayName).joined(separator: ", ")),
                          systemImage: "clock.arrow.circlepath")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("descarcator.settings.networkPending")
                }
            }
        }
        .formStyle(.grouped)
        .task { await model.refreshSystemProxy() }
    }
}

/// Zaman aşımları ve yeniden denemeler (madde 49): aria2 ve rclone ayrı (varsayılanları farklıdır), sınırlara oturtulur.
struct TimeoutSections: View {
    let model: AppModel
    @Bindable var settings: AppSettings

    var body: some View {
        Section(settings.t(.settingsTimeoutsLinks)) {
            BoundedNumberField(title: settings.t(.settingsConnectTimeout), value: $settings.aria2ConnectTimeout,
                               range: Aria2Timeouts.connectTimeoutRange, settings: settings, showsDuration: true)
            BoundedNumberField(title: settings.t(.settingsIdleTimeout), value: $settings.aria2Timeout,
                               range: Aria2Timeouts.timeoutRange, settings: settings, showsDuration: true)
            BoundedNumberField(title: settings.t(.settingsTries), value: $settings.aria2MaxTries,
                               range: Aria2Timeouts.maxTriesRange, settings: settings)
            BoundedNumberField(title: settings.t(.settingsRetryWait), value: $settings.aria2RetryWait,
                               range: Aria2Timeouts.retryWaitRange, settings: settings, showsDuration: true)
        }
        Section(settings.t(.settingsTimeoutsServers)) {
            BoundedNumberField(title: settings.t(.settingsConnectTimeout), value: $settings.rcloneConnectTimeout,
                               range: RcloneTimeouts.connectTimeoutRange, settings: settings, showsDuration: true)
            BoundedNumberField(title: settings.t(.settingsIdleTimeout), value: $settings.rcloneTimeout,
                               range: RcloneTimeouts.timeoutRange, settings: settings, showsDuration: true)
            BoundedNumberField(title: settings.t(.settingsLowLevelRetries), value: $settings.rcloneLowLevelRetries,
                               range: RcloneTimeouts.lowLevelRetriesRange, settings: settings)
            BoundedNumberField(title: settings.t(.settingsRetries), value: $settings.rcloneRetries,
                               range: RcloneTimeouts.retriesRange, settings: settings)
            BoundedNumberField(title: settings.t(.settingsRetrySleep), value: $settings.rcloneRetrySleep,
                               range: RcloneTimeouts.retrySleepRange, settings: settings, showsDuration: true)
            Text(settings.t(.settingsTimeoutsNote))
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(settings.t(.settingsTimeoutsReset)) { settings.resetTimeouts() }
                .disabled(settings.aria2Timeouts == .standard && settings.rcloneTimeouts == .standard)
                .accessibilityIdentifier("descarcator.settings.timeoutsReset")
        }
        .onChange(of: settings.aria2Timeouts) { model.timeoutsChanged() }
        .onChange(of: settings.rcloneTimeouts) { model.timeoutsChanged() }
    }
}

/// Sınırlara oturtulan sayı alanı; süreyse yanında dilin biçimiyle ("1 dk 30 sn").
private struct BoundedNumberField: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let settings: AppSettings
    var showsDuration = false

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, value: $value, format: .number.grouping(.never))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 70)
                    .onChange(of: value) { _, new in
                        let clamped = min(max(new, range.lowerBound), range.upperBound)
                        if clamped != new { value = clamped }
                    }
                // Sayı alanları alt alta hizalı kalsın diye süresiz satırlar da aynı yeri ayırır.
                Text(showsDuration ? settings.duration(seconds: value) : "")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(minWidth: 90, alignment: .leading)
            }
        }
    }
}

/// Sistem vekil sunucusu: anahtar, macOS'te ayarlı sunucular, istisnalar, parolanın durumu ve desteklenmeyenler.
struct ProxySection: View {
    let model: AppModel
    @Bindable var settings: AppSettings

    var body: some View {
        let system = model.systemProxy
        Section(settings.t(.settingsProxy)) {
            Toggle(isOn: $settings.useSystemProxy) {
                Text(settings.t(.settingsProxyUseSystem))
                Text(settings.t(.settingsProxyUseSystemNote))
            }
            .accessibilityIdentifier("descarcator.settings.systemProxy")
            .onChange(of: settings.useSystemProxy) { model.systemProxySettingChanged() }
            serverRow(settings.t(.settingsProxyHTTP), system.http)
            serverRow(settings.t(.settingsProxyHTTPS), system.https)
            LabeledContent(settings.t(.settingsProxyExceptions)) {
                let exceptions = system.exceptions.map(OpenSafety.visibleName).joined(separator: ", ")
                Text(exceptions.isEmpty ? settings.t(.settingsProxyNoExceptions) : exceptions)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.secondary)
                    .help(exceptions)
            }
            if settings.useSystemProxy, system.needsPassword {
                LabeledContent(settings.t(.settingsProxyPassword)) {
                    switch model.proxyPassword {
                    case .found:
                        Label(settings.t(.settingsProxyPasswordFound), systemImage: "key.fill")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    case .missing, .notNeeded:
                        Label(settings.t(.settingsProxyPasswordMissing), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .lineLimit(2)
                    }
                }
                .accessibilityIdentifier("descarcator.settings.proxyPassword")
                Text(settings.t(.settingsProxyPasswordNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if system.usesAutomaticConfiguration || system.usesSOCKS {
                Label(settings.t(.settingsProxyUnsupported), systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if system.excludesSimpleHostnames {
                Label(settings.t(.settingsProxySimpleHostnames), systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(settings.t(.settingsProxyScope))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func serverRow(_ title: String, _ server: ProxyServer?) -> some View {
        LabeledContent(title) {
            Text(server.map { OpenSafety.visibleName($0.authority) } ?? settings.t(.settingsProxyOff))
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(.secondary)
                .help(server?.authority ?? "")
        }
    }
}
