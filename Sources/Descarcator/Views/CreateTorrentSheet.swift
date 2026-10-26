// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import DescarcatorCore
import SwiftUI

/// Torrent oluşturma penceresi (madde 5): kaynak dosya ya da klasör, izleyiciler, yorum, özel torrent, parça boyutu ve
/// "Oluşturunca göndermeye başla". Sabit genişlikli bir sayfadır; izleyici alanı ekran yüksekliğine göre sınırlanır.
struct CreateTorrentSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.sheetScreenHeight) private var screenHeight

    static let width: CGFloat = 560
    /// İzleyici alanının dışında kalan bölümler için ayrılan yükseklik (başlık, kaynak, alanlar, seçenekler, düğmeler,
    /// boşluklar, pencere çerçevesi).
    static let chromeHeight: CGFloat = 520
    static let trackersHeight: CGFloat = 90

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let request = model.createTorrentRequest {
                header
                source(request)
                trackers(request)
                comment(request)
                options(request)
                if request.isCreating { progress(request) }
                buttons(request)
            }
        }
        .padding(20)
        .frame(width: Self.width)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "doc.badge.gearshape")
                .font(.title2)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(settings.t(.createTorrentTitle)).font(.headline)
                Text(settings.t(.createTorrentSubtitle))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func source(_ request: CreateTorrentRequest) -> some View {
        HStack {
            Text(settings.t(.createTorrentSource))
                .foregroundStyle(.secondary)
            if let url = request.source {
                Text(OpenSafety.visibleName(url.path))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(OpenSafety.visibleName(url.path))
            } else {
                Text(settings.t(.createTorrentNoSource))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer()
            Button(settings.t(.buttonChoose)) {
                if let chosen = Self.chooseSource(settings: settings, current: request.source) {
                    model.updateCreateTorrent { $0.source = chosen }
                }
            }
            .disabled(request.isCreating)
            .accessibilityIdentifier("descarcator.createTorrent.chooseSource")
        }
        .font(.callout)
    }

    private func trackers(_ request: CreateTorrentRequest) -> some View {
        let height = min(Self.trackersHeight, SheetHeight.limit(screenHeight: screenHeight, chrome: Self.chromeHeight, minimum: 44))
        return VStack(alignment: .leading, spacing: 6) {
            Text(settings.t(.createTorrentTrackers))
                .font(.callout)
                .lineLimit(1)
            TextEditor(text: Binding(get: { request.trackersText }, set: { value in model.updateCreateTorrent { $0.trackersText = value } }))
                .font(.system(.callout, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(4)
                .frame(height: height)
                .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                .disabled(request.isCreating)
                .accessibilityLabel(settings.t(.createTorrentTrackers))
                .accessibilityIdentifier("descarcator.createTorrent.trackers")
            Text(settings.t(.createTorrentTrackersNote))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func comment(_ request: CreateTorrentRequest) -> some View {
        HStack {
            Text(settings.t(.createTorrentComment))
                .font(.callout)
                .lineLimit(1)
            TextField(settings.t(.createTorrentComment),
                      text: Binding(get: { request.comment }, set: { value in model.updateCreateTorrent { $0.comment = value } }))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .disabled(request.isCreating)
                .accessibilityIdentifier("descarcator.createTorrent.comment")
        }
    }

    private func options(_ request: CreateTorrentRequest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(settings.t(.createTorrentPrivate),
                   isOn: Binding(get: { request.isPrivate }, set: { value in model.updateCreateTorrent { $0.isPrivate = value } }))
                .accessibilityIdentifier("descarcator.createTorrent.private")
            if request.needsTracker {
                Label(settings.t(.createTorrentPrivateNeedsTracker), systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }
            Picker(settings.t(.createTorrentPieceSize), selection: Binding(
                get: { request.pieceSizeKiB ?? 0 },
                set: { value in model.updateCreateTorrent { $0.pieceSizeKiB = value == 0 ? nil : value } }
            )) {
                Text(settings.t(.createTorrentPieceAuto)).tag(0)
                ForEach(TorrentCreation.pieceSizesKiB, id: \.self) { size in
                    Text(settings.bytes(Int64(size) * 1024)).tag(size)
                }
            }
            .frame(maxWidth: 300, alignment: .leading)
            .accessibilityIdentifier("descarcator.createTorrent.pieceSize")
            Toggle(settings.t(.createTorrentSeed),
                   isOn: Binding(get: { request.seed }, set: { value in model.updateCreateTorrent { $0.seed = value } }))
                .accessibilityIdentifier("descarcator.createTorrent.seed")
            if request.seed {
                Text(settings.t(.createTorrentSeedNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(request.isCreating)
    }

    private func progress(_ request: CreateTorrentRequest) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if request.progressTotal > 0 {
                ProgressView(value: Double(request.progressDone), total: Double(request.progressTotal))
                Text(settings.t(.createTorrentProgress, request.progressDone, request.progressTotal))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            } else {
                ProgressView().progressViewStyle(.linear)
                Text(settings.t(.createTorrentHashing))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func buttons(_ request: CreateTorrentRequest) -> some View {
        HStack {
            Spacer()
            Button(settings.t(.buttonCancel), role: .cancel) { model.cancelCreateTorrent() }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("descarcator.createTorrent.cancel")
            Button(settings.t(.createTorrentCreate)) {
                if let target = Self.chooseTarget(settings: settings, request: request) { model.startCreateTorrent(saveTo: target) }
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.glassProminent)
            .disabled(!request.canCreate)
            .accessibilityIdentifier("descarcator.createTorrent.create")
        }
    }

    /// Kaynak: tek bir dosya ya da klasör.
    static func chooseSource(settings: AppSettings, current: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = current?.deletingLastPathComponent()
        panel.prompt = settings.t(.buttonChoose)
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Hedef .torrent dosyası; panel aynı adlı dosyanın değiştirilmesini sorar (uygulama eskisini Çöp Sepeti'ne taşır).
    static func chooseTarget(settings: AppSettings, request: CreateTorrentRequest) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "torrent")].compactMap { $0 }
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = request.suggestedName
        panel.directoryURL = request.source?.deletingLastPathComponent()
        panel.prompt = settings.t(.panelSaveTorrent)
        return panel.runModal() == .OK ? panel.url : nil
    }
}
