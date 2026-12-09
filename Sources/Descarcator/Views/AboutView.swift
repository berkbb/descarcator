// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import SwiftUI

struct AboutView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.openURL) private var openURL
    @State private var license: LicenseViewerItem?

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 116, height: 116)
                .shadow(color: .black.opacity(0.2), radius: 12, y: 5)
                .accessibilityHidden(true)

            VStack(spacing: 5) {
                Text(settings.t(.appName))
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                Text(settings.t(.aboutVersion, AppInfo.version, AppInfo.build))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text(settings.t(.appTagline))
                    .font(.callout)
            }

            Divider().padding(.horizontal, 50)

            VStack(spacing: 6) {
                Text(settings.t(.aboutPoweredBy))
                    .font(.callout.weight(.medium))
                ForEach(EngineKind.allCases) { kind in
                    HStack(spacing: 6) {
                        Image(systemName: kind.systemImage)
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                        Text(kind.displayName).fontWeight(.semibold)
                        Text(version(kind)).foregroundStyle(.secondary)
                        Text("·").foregroundStyle(.tertiary)
                        Text(settings.t(kind.roleKey)).foregroundStyle(.secondary)
                    }
                    .font(.caption)
                }
                Text(settings.t(.aboutEngineCredit))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }

            GlassEffectContainer(spacing: 8) {
                // Düğmeler kendi genişliklerindedir: beş lisans düğmesi Türkçe ve Rumencede tek satıra sığmaz, başlıkları
                // kısaltılmak yerine alt satıra geçer.
                VStack(spacing: 8) {
                    CenteredRows(spacing: 8) {
                        Button(settings.t(.aboutRepository), systemImage: "chevron.left.forwardslash.chevron.right") { openURL(AppLinks.repository) }
                        ForEach(EngineKind.allCases) { kind in
                            Button(kind.displayName, systemImage: "globe") { openURL(AppLinks.website(kind)) }
                        }
                    }
                    CenteredRows(spacing: 8) {
                        ForEach(LicenseDocument.allCases) { document in
                            Button(settings.t(document.title), systemImage: document.systemImage) { showLicense(document) }
                                .accessibilityIdentifier("descarcator.about.license.\(document.rawValue)")
                        }
                    }
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }

            Text(settings.t(.aboutCopyright, AppInfo.currentYear))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 30)
        .padding(.top, 34)
        .padding(.bottom, 24)
        .frame(width: 600)
        .containerBackground(.thickMaterial, for: .window)
        .windowMinimizeBehavior(.disabled)
        .sheet(item: $license) { LicenseViewerSheet(item: $0) }
    }

    private func version(_ kind: EngineKind) -> String {
        if case .running(let version) = model.engineStates[kind] { return version }
        return model.engineInfos[kind]?.version ?? settings.t(.unknown)
    }

    /// Lisans uygulama içinde salt okunur açılır; dosya bulunamazsa motorun kaynak deposu açılır.
    private func showLicense(_ document: LicenseDocument) {
        if let text = document.text() {
            license = LicenseViewerItem(document: document, text: text)
        } else if let url = document.fallbackURL {
            openURL(url)
        }
    }
}

/// Öğeleri kendi genişliklerinde yan yana dizer; satıra sığmayan öğe alt satıra geçer ve her satır ortalanır.
struct CenteredRows: Layout {
    var spacing: CGFloat = 8

    private func rows(_ subviews: Subviews, width: CGFloat) -> [[(index: Int, size: CGSize)]] {
        var rows: [[(index: Int, size: CGSize)]] = []
        var used: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if let last = rows.indices.last, used + spacing + size.width <= width {
                rows[last].append((index, size))
                used += spacing + size.width
            } else {
                rows.append([(index, size)])
                used = size.width
            }
        }
        return rows
    }

    private func width(of row: [(index: Int, size: CGSize)]) -> CGFloat {
        row.reduce(0) { $0 + $1.size.width } + spacing * CGFloat(row.count - 1)
    }

    private func height(of row: [(index: Int, size: CGSize)]) -> CGFloat { row.map(\.size.height).max() ?? 0 }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: rows.map(width).max() ?? 0,
                      height: rows.reduce(0) { $0 + height(of: $1) } + spacing * CGFloat(max(rows.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            let rowHeight = height(of: row)
            var x = bounds.midX - width(of: row) / 2
            for item in row {
                subviews[item.index].place(at: CGPoint(x: x, y: y + (rowHeight - item.size.height) / 2), proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += rowHeight + spacing
        }
    }
}
