// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// Tarayıcının ilerleme kartı (madde 534): bu tarayıcıda süren sunucu işleri (silme, taşıma, çoğaltma, ad değiştirme,
/// oluşturma) ve bu bağlantıda süren aktarımlar, her biri dairesel bir ilerleme göstergesiyle. Kart listenin üstünde durur ve
/// pencereyi kilitlemez; gösterecek iş yokken yoktur.
struct BrowserActivityCard: View {
    let session: BrowserSession
    let remote: String
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    static let identifier = "descarcator.browser.activity"
    static let maxWidth: CGFloat = 340

    var body: some View {
        let transfers = model.browserTransferProgress(on: remote)
        if !session.activities.isEmpty || transfers != nil {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(session.activities) { activity in
                    row(fraction: activity.fraction, title: Self.title(activity, settings: settings),
                        detail: Self.detail(activity, settings: settings))
                }
                if let transfers {
                    row(fraction: transfers.fraction, title: settings.t(.activityTransfers, transfers.count),
                        detail: transfers.fraction.map(settings.percent))
                }
            }
            .frame(maxWidth: Self.maxWidth, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .rect(cornerRadius: 12))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(Self.identifier)
            .transition(.opacity)
        }
    }

    private func row(fraction: Double?, title: String, detail: String?) -> some View {
        HStack(spacing: 10) {
            Group {
                if let fraction {
                    ProgressView(value: fraction).progressViewStyle(.circular)
                } else {
                    ProgressView()
                }
            }
            .controlSize(.small)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
        }
    }

    /// "Siliniyor: ad": işlenen öğenin adıyla.
    static func title(_ activity: BrowserActivity, settings: AppSettings) -> String {
        let key: LKey = switch activity.kind {
        case .deleting: .activityDeleting
        case .moving: .activityMoving
        case .duplicating: .activityDuplicating
        case .renaming: .activityRenaming
        case .creating: .activityCreating
        }
        return settings.t(key, OpenSafety.visibleName(activity.item ?? ""))
    }

    /// İkinci satır: çok öğeli işte kaçıncı öğe, klasör silinirken silinen dosya sayısı; ikisi de yoksa nil.
    static func detail(_ activity: BrowserActivity, settings: AppSettings) -> String? {
        var parts: [String] = []
        if activity.total > 1 { parts.append(settings.t(.activityItems, min(activity.done + 1, activity.total), activity.total)) }
        if activity.files > 0 { parts.append(settings.t(.activityDeletedFiles, activity.files)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
