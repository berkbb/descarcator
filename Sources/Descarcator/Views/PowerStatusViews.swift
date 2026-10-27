// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import SwiftUI

/// Durum çubuğundaki uyku engeli rozeti: engel tutulurken bir fincan (doğrulanmadıysa turuncu bir uyarı), varsa en önemli
/// güç uyarısının simgesi. Yalnızca simgedir (durum çubuğu tek satırdır ve en dar pencerede 290 nk'ye sığar); ne anlama
/// geldiği, nasıl doğrulandığı ve bütün güç önerileri ipucundadır.
struct SleepStatusBadge: View {
    let status: SleepGuard.Status
    let advice: [PowerAdvice]
    let snapshot: PowerSnapshot?
    let settings: AppSettings

    var body: some View {
        let help = SleepBadgeText.help(status, advice: advice, snapshot: snapshot, settings)
        HStack(spacing: 6) {
            Image(systemName: status.systemSleepPrevented ? "cup.and.saucer.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(status.systemSleepPrevented ? Color.green : Color.orange)
                .help(help)
                .accessibilityLabel(SleepBadgeText.title(status, settings))
                .accessibilityHint(help)
                .accessibilityIdentifier("descarcator.statusBar.sleep")
            if let warning = SleepBadgeText.topWarning(advice) {
                let text = warning.text(snapshot, settings)
                Image(systemName: warning.systemImage)
                    .foregroundStyle(.orange)
                    .help(text)
                    .accessibilityLabel(text)
                    .accessibilityIdentifier("descarcator.statusBar.power")
            }
        }
    }
}

/// Menü çubuğu penceresinde uyku engeli satırı ve güç uyarıları (bilgi niteliğindeki öneriler yalnızca ipucundadır).
/// Pencere sabit genişliktedir (320 nk); uyarılar en çok iki satıra sarılır, tamamı ipucundadır.
struct MenuBarSleepSection: View {
    let status: SleepGuard.Status
    let advice: [PowerAdvice]
    let snapshot: PowerSnapshot?
    let settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(SleepBadgeText.title(status, settings),
                  systemImage: status.systemSleepPrevented ? "cup.and.saucer.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(status.systemSleepPrevented ? Color.green : Color.orange)
                .lineLimit(1)
                .help(SleepBadgeText.help(status, advice: advice, snapshot: snapshot, settings))
            ForEach(advice.filter(\.isWarning), id: \.self) { warning in
                let text = warning.text(snapshot, settings)
                Label(text, systemImage: warning.systemImage)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .help(text)
            }
        }
        .font(.caption)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("descarcator.menuBar.sleep")
    }
}
