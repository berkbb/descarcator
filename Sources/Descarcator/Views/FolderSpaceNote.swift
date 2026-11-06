// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// Ekleme sayfalarının klasör satırının altındaki disk satırı (madde 83): diskin adı ve boş alanı; seçilenler madde 67'nin
/// payıyla sığmıyorsa turuncu uyarı (eklemeyi engellemez). `needed` nil: boyut bilinmiyor, yalnızca boş alan.
struct FolderSpaceNote: View {
    let space: FolderSpace
    let needed: Int64?
    let settings: AppSettings
    let identifier: String

    /// En çok iki satır ve boşluğu (sayfaların yükseklik hesabı).
    static let height: CGFloat = 46

    var body: some View {
        let name = OpenSafety.visibleName(space.volumeName)
        let fits = space.fits(needed)
        let text = fits
            ? settings.t(.addFreeSpace, name, settings.bytes(space.capacity.available))
            : settings.t(.addFreeSpaceTooSmall, settings.bytes(needed ?? 0), name, settings.bytes(space.capacity.available),
                         settings.bytes(space.reserve))
        Label(text, systemImage: fits ? "internaldrive" : "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(fits ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .help(text)
            .accessibilityIdentifier(identifier)
    }
}
