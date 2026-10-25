// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import DescarcatorCore
import SwiftUI

/// Küçük ekranlara sığan sayfaların liste yüksekliği: sayfanın geri kalanı (`chrome`) için yer bırakılır.
enum SheetHeight {
    static func limit(screenHeight: CGFloat?, chrome: CGFloat, minimum: CGFloat = 120) -> CGFloat {
        let visible = screenHeight ?? NSScreen.main?.visibleFrame.height ?? 800
        return max(minimum, visible - chrome)
    }
}

/// Bir uzak dosyanın önceki sürümleri: Descarcator'ın ".descarcator-versions" klasöründe sakladıkları ve (S3, B2) sunucunun
/// tuttukları. Bir sürüm onaydan sonra geri yüklenir (şimdiki dosya önceki sürüm olarak saklanır) ya da indirilir.
struct PreviousVersionsSheet: View {
    let request: VersionsRequest
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sheetScreenHeight) private var screenHeight
    @State private var versions: [RemoteVersion]?
    @State private var error: String?
    @State private var isWorking = false
    @State private var restoring: RemoteVersion?

    /// Sayfada listenin dışında kalan bölümler için ayrılan yükseklik (başlık, not, düğmeler, boşluklar, pencere çerçevesi).
    static let chromeHeight: CGFloat = 300
    static let rowHeight: CGFloat = 46

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(settings.t(.versionsTitle)).font(.headline)
                    Text(OpenSafety.visibleName(request.entry.name))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            // Sayfanın genişliği sabittir (520): sarılan notun yüksekliği genişliğe geri beslenemez.
            Text(settings.t(.versionsNote))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            content
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .lineLimit(4)
            }
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button(settings.t(.buttonClose), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .task { await load() }
        .alert(settings.t(.versionsRestoreTitle),
               isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }),
               presenting: restoring) { version in
            Button(settings.t(.versionsRestoreButton), role: .destructive) { restore(version) }
            Button(settings.t(.buttonCancel), role: .cancel) {}
        } message: { _ in
            Text(settings.t(settings.keepRemoteVersions ? .versionsRestoreMessage : .versionsRestoreMessageUnkept,
                            OpenSafety.visibleName(request.entry.name)))
        }
    }

    @ViewBuilder
    private var content: some View {
        if let versions {
            if versions.isEmpty {
                Text(settings.t(.versionsEmpty))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                let limit = SheetHeight.limit(screenHeight: screenHeight, chrome: Self.chromeHeight)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(versions) { version in
                            row(version)
                            Divider()
                        }
                    }
                }
                .frame(height: min(CGFloat(versions.count) * Self.rowHeight, limit))
                .accessibilityIdentifier("descarcator.versions.list")
            }
        } else if error == nil {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 60)
        }
    }

    private func row(_ version: RemoteVersion) -> some View {
        HStack(spacing: 10) {
            Image(systemName: version.source == .server ? "server.rack" : "clock")
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(settings.date(version.date))
                    .lineLimit(1)
                Text([version.size.map(settings.bytes), settings.t(version.source == .server ? .versionsSourceServer : .versionsSourceDescarcator)]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button(settings.t(.browserDownload)) { model.download(version, for: request) }
                .disabled(isWorking || model.engineStates[.rclone]?.isRunning != true)
            Button(settings.t(.versionsRestore)) { restoring = version }
                .disabled(isWorking || model.engineStates[.rclone]?.isRunning != true)
                .accessibilityIdentifier("descarcator.versions.restore")
        }
        .controlSize(.small)
        .frame(height: Self.rowHeight)
    }

    private func load() async {
        do {
            versions = try await model.versions(for: request)
            error = nil
        } catch {
            versions = nil
            self.error = settings.engineError(error)
        }
    }

    private func restore(_ version: RemoteVersion) {
        isWorking = true
        error = nil
        Task {
            do {
                try await model.restore(version, for: request)
                await load()
            } catch {
                self.error = settings.engineError(error)
            }
            isWorking = false
        }
    }
}
