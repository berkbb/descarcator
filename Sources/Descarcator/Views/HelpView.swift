// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// Yardım sayfası (madde 133, Arhivar'ın çevrimdışı kılavuzu gibi): Yardım menüsünden açılan kısa bir pencere. Metinler
/// `LKey` tablolarındadır (üç dilde birebir); sayfa hiçbir şey yüklemez ve hiçbir yere bağlanmaz.
struct HelpView: View {
    @Environment(AppSettings.self) private var settings

    static let minWidth: CGFloat = 420
    static let minHeight: CGFloat = 320
    static let defaultSize = CGSize(width: 560, height: 620)

    /// Bölümler, sayfadaki sırayla: başlık, metin ve simge.
    static let sections: [(title: LKey, body: LKey, systemImage: String)] = [
        (.helpAddTitle, .helpAddBody, "link.badge.plus"),
        (.helpTorrentsTitle, .helpTorrentsBody, "point.3.connected.trianglepath.dotted"),
        (.helpServersTitle, .helpServersBody, "server.rack"),
        (.helpOtherAppsTitle, .helpOtherAppsBody, "safari"),
        (.helpShortcutsTitle, .helpShortcutsBody, "command"),
        (.helpSafetyTitle, .helpSafetyBody, "lock.shield"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(settings.t(.helpIntro))
                    .accessibilityIdentifier("descarcator.help.intro")
                ForEach(Self.sections, id: \.title) { section in
                    VStack(alignment: .leading, spacing: 6) {
                        Label(settings.t(section.title), systemImage: section.systemImage)
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        Text(settings.t(section.body))
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("descarcator.help.\(section.title.rawValue)")
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .accessibilityIdentifier("descarcator.help")
    }
}
