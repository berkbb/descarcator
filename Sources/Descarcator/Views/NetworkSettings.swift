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
