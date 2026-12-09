// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import SwiftUI

/// Menü çubuğu penceresi: toplam hızlar, etkin aktarımlar, tümünü duraklat/sürdür, pencereyi aç, çık.
struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Label(settings.speed(model.totalDownloadSpeed), systemImage: "arrow.down")
                Label(settings.speed(model.totalUploadSpeed), systemImage: "arrow.up")
            }
            .font(.callout.monospacedDigit())
            if let status = model.sleepStatus {
                MenuBarSleepSection(status: status, advice: model.powerAdvice, snapshot: model.powerSnapshot, settings: settings)
            }
            // Pil kritik seviyede (madde 445).
            if model.batteryHold {
                Label(settings.t(.batteryHoldNotice), systemImage: "battery.0percent")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .help(settings.t(.batteryHoldNotice))
                    .accessibilityIdentifier("descarcator.menuBar.batteryHold")
            }
            // Eşitlenmeyen elle çalışan çiftler (madde 116).
            if let overdue = model.overdueSyncText {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Label(overdue, systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .help(overdue)
                    Spacer(minLength: 4)
                    Button(settings.t(.syncNow)) { model.syncOverduePairs(model.overdueSyncPairs) }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .fixedSize()
                }
                .accessibilityIdentifier("descarcator.menuBar.syncReminder")
            }

            let active = model.transfers.filter { $0.status.isActive }
            if active.isEmpty {
                Label(settings.t(.menuBarIdle), systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(active.prefix(5)) { transfer in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(OpenSafety.visibleName(transfer.name))
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let fraction = transfer.fraction {
                            ProgressView(value: fraction).controlSize(.small)
                        } else {
                            ProgressView().progressViewStyle(.linear).controlSize(.small)
                        }
                    }
                }
                if active.count > 5 {
                    Text(settings.t(.menuBarMore, active.count - 5))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            let seeding = model.count(for: .seeding)
            if seeding > 0 {
                Text(settings.t(.menuBarSeeding, seeding))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button(settings.t(.menuPauseAll), systemImage: "pause.fill") { model.pauseAll() }
                Button(settings.t(.menuResumeAll), systemImage: "play.fill") { model.resumeAll() }
            }
            // Alternatif hız sınırları (madde 14).
            Toggle(isOn: Binding(get: { settings.altSpeedEnabled }, set: { model.setAlternativeSpeed($0) })) {
                Label(settings.t(.menuAltSpeed), systemImage: settings.altSpeedEnabled ? "tortoise.fill" : "tortoise")
                    .lineLimit(1)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityIdentifier("descarcator.menuBar.altSpeed")
            Button(settings.t(.menuAddLinks), systemImage: "link.badge.plus") { model.beginAddLinks() }
                .buttonStyle(.borderless)
            syncNowMenu
            volumeSection
            recentSection
            Divider()
            HStack {
                Button(settings.t(.menuBarOpen)) { model.presentMainWindow() }
                Spacer()
                Button(settings.t(.menuBarQuit)) { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    /// Şimdi Eşitle (madde 98): her çift için Eşitleme listesindeki düğmenin yolu (`syncNow`: süren çalışma, karşılaştırılmamış
    /// çift ve disk denetimleri). Süren çifti yeniden başlatmaz; rclone çalışmıyorsa kapalıdır.
    @ViewBuilder
    private var syncNowMenu: some View {
        if !model.syncPairs.isEmpty {
            Menu {
                ForEach(model.syncPairs) { pair in
                    Button(OpenSafety.visibleName(model.syncRunName(pair))) { model.syncNow(pair.id) }
                        // Madde 527: duraklatılmış çalışmayı Şimdi Eşitle sürdürür.
                        .disabled(model.activeSyncRun(pair.id) != nil && model.pausedSyncRun(pair.id) == nil)
                }
            } label: {
                Label(settings.t(.syncNow), systemImage: "arrow.triangle.2.circlepath")
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(model.engineStates[.rclone]?.isRunning != true)
            .accessibilityIdentifier("descarcator.menuBar.syncNow")
        }
    }

    /// Finder'da bağlı birimler (Finder'da göster, kaldır) ve bağlanabilecek bağlantılar (madde 44).
    @ViewBuilder
    private var volumeSection: some View {
        let mountable = model.remotes.filter { model.canMount($0.name) && model.volume($0.name) == nil }
        if !model.volumes.isEmpty || !mountable.isEmpty {
            Divider()
            Text(settings.t(.sidebarVolumes))
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(model.volumes) { volume in
                HStack(spacing: 8) {
                    Label(OpenSafety.visibleName(volume.name), systemImage: volume.isFailed ? "externaldrive.badge.exclamationmark" : "externaldrive.fill")
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if volume.pendingUploads > 0 {
                        Text(settings.t(.volumeWaiting, volume.pendingUploads))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if volume.isMounted {
                        Button {
                            model.showVolume(volume.name)
                        } label: {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(.borderless)
                        .help(settings.t(.buttonShowInFinder))
                        .accessibilityLabel(settings.t(.buttonShowInFinder))
                        Button {
                            model.requestUnmount(volume.name)
                        } label: {
                            Image(systemName: "eject")
                        }
                        .buttonStyle(.borderless)
                        .help(settings.t(.volumeUnmount))
                        .accessibilityLabel(settings.t(.volumeUnmount))
                    } else if volume.isFailed {
                        Button {
                            model.mount(volume.name)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .help(settings.t(.volumeMountAgain))
                        .accessibilityLabel(settings.t(.volumeMountAgain))
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .font(.callout)
            }
            if !mountable.isEmpty {
                Menu(settings.t(.volumeMount)) {
                    ForEach(mountable) { remote in
                        Button(OpenSafety.visibleName(remote.name)) { model.mount(remote.name) }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
    }

    /// Son açılan bağlantılar ve klasörler (madde 52).
    @ViewBuilder
    private var recentSection: some View {
        let recent = model.recentConnections.prefix(5)
        if !recent.isEmpty {
            Divider()
            HStack {
                Text(settings.t(.sidebarRecent))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(settings.t(.historyClear)) { model.clearHistory() }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
            ForEach(recent) { entry in
                Button {
                    model.openHistoryEntry(entry)
                } label: {
                    Label(HistoryRow.title(entry), systemImage: "clock")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.borderless)
                .help(OpenSafety.visibleName(entry.remote + ":" + entry.path))
                .disabled(model.engineStates[.rclone]?.isRunning != true)
            }
        }
    }
}

/// Menü çubuğu simgesi: aktarım sürerken dolu ok; ayar açıksa yanında canlı indirme/yükleme hızı.
struct MenuBarLabel: View {
    let isActive: Bool
    let title: String
    var speeds: (download: String?, upload: String?) = (nil, nil)

    var body: some View {
        let text = [speeds.download, speeds.upload].compactMap(\.self).joined(separator: "  ")
        if text.isEmpty {
            symbol.accessibilityLabel(title)
        } else if let image = Self.render(symbol: symbol, text: text) {
            // Menü çubuğu etiketinde simgeyle metin yan yana çizilmez (metne gömülen simge düşer, 2026-10-27 elle
            // denemesi): ikisi tek bir şablon resim olarak çizilir, menü çubuğunun rengini ve koyu/açık görünümünü alır.
            Image(nsImage: image).accessibilityLabel("\(title), \(text)")
        } else {
            Text(text).accessibilityLabel("\(title), \(text)")
        }
    }

    private var symbol: Image { Image(systemName: isActive ? "arrow.down.circle.fill" : "arrow.down.circle") }

    /// Simge ve hızlar menü çubuğu yazı tipinde, rakamlar eşit genişlikte (metin her saniye kaymaz).
    @MainActor static func render(symbol: Image, text: String) -> NSImage? {
        let font = Font(NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular))
        let content = HStack(spacing: 4) {
            symbol
            Text(text).font(font)
        }
        .foregroundStyle(.black)
        let renderer = ImageRenderer(content: content)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        guard let image = renderer.nsImage else { return nil }
        image.isTemplate = true
        return image
    }
}

/// Dock simgesinin yüzeyi (`NSDockTile`); testlerde sahtesi verilir.
protocol DockTileSurface: AnyObject {
    var size: NSSize { get }
    var badgeLabel: String? { get set }
    var contentView: NSView? { get set }
    func display()
}

extension NSDockTile: DockTileSurface {}

/// Dock simgesinde gösterilenler: toplam ilerleme (nil: belirsiz) ve isteğe bağlı hızlar. Sayı rozeti yoktur
/// (2026-10-27, kullanıcıyla: kırmızı rozet "bakılacak bir şey var" der ve simgeyi kalabalıklaştırır; etkin aktarım
/// sayısı menü çubuğu penceresinde ve ana pencerenin başlığındadır). Simgeye çizilen içerik yalnızca bildirim
/// ayarlarında simge göstergesi açıkken görünür (bkz. `AppModel.notificationOptions`).
struct DockTileState: Equatable {
    var showsBar = false
    var percent: Int?
    var downloadSpeed: String?
    var uploadSpeed: String?

    var isEmpty: Bool { !showsBar && downloadSpeed == nil && uploadSpeed == nil }
}

/// Dock simgesinde toplam ilerleme çubuğu ve indirme/yükleme hızı.
final class DockProgress {
    /// Uygulama temsilcisi NSApp hazır olmadan kurulur; gerçek Dock simgesi ilk güncellemede alınır.
    private let injectedTile: DockTileSurface?
    private var tileView: DockTileView?
    private(set) var lastState: DockTileState?

    init(tile: DockTileSurface? = nil) {
        injectedTile = tile
    }

    /// - Parameters:
    ///   - downloadSpeed, uploadSpeed: biçimlendirilmiş hız; nil ise o hız gösterilmez.
    func update(fraction: Double?, active: Bool, enabled: Bool, downloadSpeed: String? = nil, uploadSpeed: String? = nil) {
        let tile = injectedTile ?? NSApplication.shared.dockTile
        let state = enabled
            ? DockTileState(showsBar: active, percent: active ? fraction.map { Int(($0 * 100).rounded()) } : nil,
                            downloadSpeed: downloadSpeed, uploadSpeed: uploadSpeed)
            : DockTileState()
        // Dock simgesi yalnızca görünen bir şey değişince yeniden çizilir.
        if state == lastState { return }
        lastState = state
        tile.badgeLabel = nil
        if state.isEmpty {
            tile.contentView = nil
        } else {
            let view = tileView ?? DockTileView(frame: NSRect(origin: .zero, size: tile.size))
            tileView = view
            view.state = state
            tile.contentView = view
        }
        tile.display()
    }
}

/// Dock simgesinin içeriği: uygulama simgesi, üstünde hız kutucukları ve altta parlak, kalın bir ilerleme çubuğu.
/// Koyu zemin ve beyaz kenar, simgenin mavi-mor renkleri üstünde de seçilir; ölçüler 128 pt'lik simgeye göredir.
final class DockTileView: NSView {
    var state = DockTileState() { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let unit = bounds.width / 128
        NSApplication.shared.applicationIconImage.draw(in: bounds)
        // Her şey simgenin alt üçte ikisinde kalır (en üst kutucuk 85 pt'de biter): simgenin kendisi seçilir kalır.
        var nextPillY = 34 * unit
        if state.showsBar {
            drawBar(NSRect(x: 8 * unit, y: 8 * unit, width: 112 * unit, height: 22 * unit))
        } else {
            nextPillY = 8 * unit
        }
        // Aşağıdan yukarı: önce yükleme, üstünde indirme (okurken ↓ üstte, ↑ altta).
        for (text, color) in [(state.uploadSpeed, Self.uploadColor), (state.downloadSpeed, Self.downloadColor)] {
            guard let text else { continue }
            drawPill(text, color: color, frame: NSRect(x: 4 * unit, y: nextPillY, width: 120 * unit, height: 24 * unit))
            nextPillY += 27 * unit
        }
    }

    static let fillStart = NSColor(srgbRed: 0.20, green: 0.90, blue: 0.40, alpha: 1)
    static let fillEnd = NSColor(srgbRed: 0.65, green: 1.00, blue: 0.40, alpha: 1)
    static let downloadColor = NSColor(srgbRed: 0.40, green: 1.00, blue: 0.50, alpha: 1)
    static let uploadColor = NSColor(srgbRed: 1.00, green: 0.75, blue: 0.30, alpha: 1)

    private func drawBar(_ frame: NSRect) {
        let radius = frame.height / 2
        let track = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
        NSColor.black.withAlphaComponent(0.75).setFill()
        track.fill()
        NSColor.white.setStroke()
        track.lineWidth = max(1, frame.height / 10)
        track.stroke()
        let inner = frame.insetBy(dx: frame.height * 0.18, dy: frame.height * 0.18)
        // Toplamı bilinmeyen aktarım: çubuk soluk ve tam boy; %0'da bile dolgunun yuvarlak ucu görünür.
        let fraction = state.percent.map { min(1, max(0, Double($0) / 100)) }
        var fill = inner
        fill.size.width = fraction.map { max(inner.height, inner.width * $0) } ?? inner.width
        let fillPath = NSBezierPath(roundedRect: fill, xRadius: inner.height / 2, yRadius: inner.height / 2)
        let alpha: CGFloat = fraction == nil ? 0.45 : 1
        NSGradient(starting: Self.fillStart.withAlphaComponent(alpha), ending: Self.fillEnd.withAlphaComponent(alpha))?
            .draw(in: fillPath, angle: 0)
    }

    private func drawPill(_ text: String, color: NSColor, frame: NSRect) {
        let radius = frame.height / 2
        let pill = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
        NSColor.black.withAlphaComponent(0.8).setFill()
        pill.fill()
        color.setStroke()
        pill.lineWidth = max(1, frame.height / 14)
        pill.stroke()
        // Uzun hızlar ("↓ 11,29 MB/sn") kutucuğa sığana kadar küçültülür.
        var size = frame.height * 0.72
        var attributes: [NSAttributedString.Key: Any] = [:]
        var measured = NSSize.zero
        repeat {
            attributes = [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .bold), .foregroundColor: NSColor.white]
            measured = (text as NSString).size(withAttributes: attributes)
            size -= 1
        } while measured.width > frame.width - frame.height * 0.6 && size > 6
        let origin = NSPoint(x: frame.midX - measured.width / 2, y: frame.midY - measured.height / 2)
        (text as NSString).draw(at: origin, withAttributes: attributes)
    }
}
