// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import SwiftUI

/// Karşılama ekranı: hiç aktarım yokken "Tümü"nde ve kenar çubuğundaki Ana Sayfa'da gösterilir.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 112, height: 112)
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text(settings.t(.welcomeTitle))
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                Text(settings.t(.welcomeSubtitle))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button(settings.t(.toolbarAddLinks), systemImage: "link.badge.plus") { model.beginAddLinks() }
                        .buttonStyle(.glassProminent)
                    Button(settings.t(.toolbarOpenTorrent), systemImage: "doc.badge.plus") {
                        TorrentPanels.chooseTorrents(model: model, settings: settings)
                    }
                    .buttonStyle(.glass)
                    Button(settings.t(.toolbarNewConnection), systemImage: "server.rack") { model.beginNewConnection() }
                        .buttonStyle(.glass)
                        .disabled(model.engineStates[.rclone]?.isRunning != true)
                }
                .controlSize(.large)
            }
            Text(settings.t(.welcomeDropHint))
                .font(.callout)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                ForEach(EngineKind.allCases) { kind in
                    HStack(spacing: 8) {
                        Image(systemName: kind.systemImage)
                            .foregroundStyle(.tint)
                            .frame(width: 20)
                            .accessibilityHidden(true)
                        Text(kind.displayName).font(.callout.weight(.semibold))
                        Text(settings.t(kind.roleKey))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        EngineDot(kind: kind, state: model.engineStates[kind] ?? .stopped, settings: settings, showsName: false)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: 520)
            .glassEffect(.regular, in: .rect(cornerRadius: 16))
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if model.isDropTargeted {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    .padding(16)
            }
        }
    }
}
