// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

// MARK: - Listenin görünümü (madde 26)

/// Listenin üstündeki şerit: sıralama menüsü ve sık satır düğmesi. Tek satırdır (`lineLimit(1)`), en dar içerik
/// genişliğinde (290 nk, ui_rules §6) kısalır, yüksekliği genişliğe bağlı değildir.
struct TransferListHeader: View {
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                SortMenuContent(model: model, settings: settings)
            } label: {
                Label(settings.t(.sortByValue, settings.t(settings.transferSortKey.titleKey)),
                      systemImage: settings.transferSortAscending ? "arrow.up" : "arrow.down")
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .help(settings.t(.menuSortBy))
            .accessibilityIdentifier("descarcator.transfers.sort")
            Spacer(minLength: 4)
            Button {
                settings.compactRows.toggle()
            } label: {
                Image(systemName: settings.compactRows ? "list.bullet" : "rectangle.grid.1x2")
            }
            .buttonStyle(.borderless)
            .help(settings.t(settings.compactRows ? .menuRegularRows : .menuCompactRows))
            .accessibilityLabel(settings.t(settings.compactRows ? .menuRegularRows : .menuCompactRows))
            .accessibilityIdentifier("descarcator.transfers.compact")
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(.bar)
    }
}

/// Sıralama seçenekleri (listenin şeridinde ve Görüntü menüsünde).
struct SortMenuContent: View {
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        Picker(settings.t(.menuSortBy), selection: Binding(get: { settings.transferSortKey }, set: { model.setSortKey($0) })) {
            ForEach(TransferSortKey.allCases) { key in
                Text(settings.t(key.titleKey)).tag(key)
            }
        }
        .pickerStyle(.inline)
        Divider()
        Picker(settings.t(.sortDirection), selection: Binding(get: { settings.transferSortAscending }, set: { model.setSortAscending($0) })) {
            Text(settings.t(.sortAscending)).tag(true)
            Text(settings.t(.sortDescending)).tag(false)
        }
        .pickerStyle(.inline)
        Divider()
        Toggle(settings.t(.menuCompactRows), isOn: Binding(get: { settings.compactRows }, set: { settings.compactRows = $0 }))
        Toggle(settings.t(.menuShowPieceBar), isOn: Binding(get: { settings.showPieceBar }, set: { settings.showPieceBar = $0 }))
            .disabled(settings.compactRows)
    }
}

extension TransferSortKey {
    var titleKey: LKey {
        switch self {
        case .queue: .sortQueue
        case .name: .sortName
        case .progress: .sortProgress
        case .dateAdded: .sortDateAdded
        case .speed: .sortSpeed
        case .ratio: .sortRatio
        }
    }
}

/// Sık satır: simge, ad, kısa durum ve ince ilerleme çubuğu, sağda aynı düğmeler. Model açıkça verilir (ui_rules §2).
struct TransferCompactRow: View {
    let transfer: Transfer
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        HStack(spacing: 8) {
            TransferIcon(transfer: transfer)
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    // Kısa durum hep okunur kalır; uzun ad ortasından kısalır.
                    Text(OpenSafety.visibleName(transfer.name))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text(shortStatus)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(transfer.status == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                        .layoutPriority(1)
                }
                ThinProgress(fraction: transfer.status.isDone ? 1 : transfer.fraction, tint: tint,
                             isIndeterminate: [.fetchingMetadata, .checking].contains(transfer.status)
                                 || (transfer.status.isActive && transfer.fraction == nil))
                    .frame(height: 3)
            }
            TransferRowButtons(transfer: transfer, model: model, settings: settings)
        }
        .padding(.vertical, 1)
        .help(help)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("descarcator.transfer")
    }

    /// İpucu: ad; hatalıysa hata, diski bekliyorsa ne beklediği (madde 67).
    private var help: String {
        if transfer.status == .failed {
            // Hata metni yoksa uygulamanın notu (ör. özet uymadı, madde 69); yer bildiren birimde yine "yer yok" (madde 137)
            // önce not, sonra motorun iletisi.
            let error = transfer.errorMessage.map(OpenSafety.visibleName)
            if let note = transfer.noteKey, [.noSpaceDespiteFreeSpace, .folderNotCreated, .folderNotWritable].contains(note) {
                return [OpenSafety.visibleName(transfer.name), settings.note(note), error].compactMap { $0 }.joined(separator: "\n")
            }
            // macOS klasöre yazdırmadı (madde 447): not, ne yapılacağı, sonra motorun iletisi.
            if transfer.noteKey == .blockedByMacOS {
                return [OpenSafety.visibleName(transfer.name), settings.note(.blockedByMacOS), settings.t(.blockedByMacOSHelp), error]
                    .compactMap { $0 }.joined(separator: "\n")
            }
            let reason = error ?? transfer.noteKey.map(settings.note) ?? ""
            return [OpenSafety.visibleName(transfer.name), reason].joined(separator: "\n")
        }
        if transfer.status == .waitingForDisk, let wait = transfer.diskWait {
            return [OpenSafety.visibleName(transfer.name), settings.diskWait(wait), settings.diskWaitHelp(wait)].joined(separator: "\n")
        }
        // Madde 410: öldürülen yüklemenin sunucuda kalan yarım dosyaları (sayısıyla).
        if transfer.serverPartials > 0 {
            return [OpenSafety.visibleName(transfer.name), settings.t(.noteServerPartialsLeft, transfer.serverPartials)].joined(separator: "\n")
        }
        return OpenSafety.visibleName(transfer.name)
    }

    private var tint: Color {
        switch transfer.status {
        case .seeding, .completed: .green
        case .failed: .red
        case .waitingForDisk: .orange
        case .paused, .queued, .stopped: .gray
        default: .accentColor
        }
    }

    private var shortStatus: String {
        switch transfer.status {
        case .failed:
            // Hatanın metni ipucundadır: sık satırda adı itmesin.
            return settings.status(.failed)
        case .downloading, .uploading:
            var parts: [String] = []
            if let fraction = transfer.fraction { parts.append(settings.percent(fraction)) }
            let speed = transfer.direction == .upload ? transfer.uploadSpeed : transfer.downloadSpeed
            if speed > 0 { parts.append((transfer.direction == .upload ? "↑ " : "↓ ") + settings.speed(speed)) }
            return parts.isEmpty ? settings.status(transfer.status) : parts.joined(separator: " · ")
        case .seeding:
            return transfer.uploadSpeed > 0 ? "↑ " + settings.speed(transfer.uploadSpeed) : settings.status(.seeding)
        case .paused, .queued, .stopped, .checking, .fetchingMetadata:
            if let fraction = transfer.fraction { return settings.status(transfer.status) + " · " + settings.percent(fraction) }
            return settings.status(transfer.status)
        case .completed:
            return transfer.totalBytes.map(settings.bytes) ?? settings.status(.completed)
        case .waitingForDisk:
            // Neyi beklediği ipucundadır (madde 67): sık satırda kısa durum.
            return settings.status(.waitingForDisk)
        }
    }
}

/// İnce ilerleme çizgisi (sık satırlar): bilinmeyen toplamda soluk, tam çizgi.
struct ThinProgress: View {
    let fraction: Double?
    let tint: Color
    var isIndeterminate = false

    var body: some View {
        Canvas { context, size in
            let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2)
            context.fill(track, with: .color(.secondary.opacity(0.2)))
            let value = isIndeterminate ? 1 : min(1, max(0, fraction ?? 0))
            let bar = Path(roundedRect: CGRect(x: 0, y: 0, width: size.width * value, height: size.height), cornerRadius: size.height / 2)
            context.fill(bar, with: .color(tint.opacity(isIndeterminate ? 0.35 : 1)))
        }
        .accessibilityHidden(true)
    }
}

/// Torrentin parça çubuğu: koyu dilimler elde olan parçalar, kırmızımsı dilimler bağlı hiçbir eşte bulunmayan eksik
/// parçalar (yalnızca ayrıntılarda, `availability` ile). Dilim sayısı sabittir (`PieceSummary.bucketCount`).
struct PieceBar: View {
    let pieces: PieceSummary
    let settings: AppSettings

    static let rowHeight: CGFloat = 4
    static let detailHeight: CGFloat = 10

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.secondary.opacity(0.18)))
            let count = pieces.have.count
            guard count > 0 else { return }
            let width = size.width / CGFloat(count)
            for index in 0..<count {
                // Komşu dilimler arasında saç teli boşluğu kalmasın diye yarım nokta taşar.
                let rect = CGRect(x: CGFloat(index) * width, y: 0, width: width + 0.5, height: size.height)
                let have = Double(pieces.have[index]) / 255
                if have > 0 { context.fill(Path(rect), with: .color(Color.accentColor.opacity(0.25 + 0.75 * have))) }
                if let unavailable = pieces.unavailable?[index], unavailable > 0 {
                    context.fill(Path(rect), with: .color(Color.red.opacity(0.7 * Double(unavailable) / 255)))
                }
            }
        }
        .clipShape(.rect(cornerRadius: 2))
        .accessibilityElement()
        .accessibilityLabel(settings.t(.pieceBarLabel, settings.percent(pieces.haveFraction)))
    }
}
