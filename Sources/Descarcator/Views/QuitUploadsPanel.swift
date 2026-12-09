// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import SwiftUI

/// Çıkarken Finder birimlerinin önbelleğinde yüklenmeyi bekleyen dosyalar varsa gösterilir (madde 44): ilerleme, yükleme
/// hatası, "Şimdi Çık" (değişiklikler önbellekte kalır, bir sonraki bağlamada yüklenir) ve "Vazgeç". Pencerenin genişliği
/// sabittir (440): sarılan metinlerin yüksekliği genişliğe geri beslenemez.
struct QuitUploadsView: View {
    let model: AppModel
    let settings: AppSettings
    let quitNow: () -> Void
    let cancel: () -> Void

    static let width: CGFloat = 440

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "externaldrive.badge.icloud")
                    .font(.largeTitle)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(settings.t(.quitUploadsTitle))
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(settings.t(.quitUploadsMessage, model.quitPendingUploads))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ProgressView()
                .progressViewStyle(.linear)
            if let problem = model.quitUploadProblem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
            Text(settings.t(.quitUploadsNote))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(settings.t(.buttonCancel), action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(settings.t(.quitUploadsQuitNow), action: quitNow)
                    .accessibilityIdentifier("descarcator.quit.now")
            }
        }
        .padding(20)
        .frame(width: Self.width)
    }
}

/// Çıkış bekleme penceresi: yüklemeler bitince kendiliğinden kapanır.
///
/// Kalıcı oturum (`runModal`) bir görevin içinden değil, bir çalışma döngüsü bloğundan açılır: GCD'nin ana kuyruğu iç
/// içe boşaltılmaz; ana aktördeki bir görevin içinden açılan kalıcı oturumda başka hiçbir ana aktör görevi (yoklama dahil)
/// çalışmaz ve pencere hiç kapanmazdı (2026-10-25'te denendi). Çalışma döngüsü bloğu GCD'nin dışında çalışır; çıkış
/// beklenirken (`.terminateLater`) döngü kalıcı panel kipindedir, blok bu kipte de çalışır.
@MainActor
enum QuitUploadsPanel {
    /// - Returns: true: çıkılır (yüklemeler bitti ya da "Şimdi Çık"); false: vazgeçildi.
    static func run(model: AppModel, settings: AppSettings) async -> Bool {
        await withCheckedContinuation { continuation in
            RunLoop.main.perform(inModes: [.default, .modalPanel]) {
                MainActor.assumeIsolated {
                    continuation.resume(returning: runModal(model: model, settings: settings))
                }
            }
        }
    }

    private static func runModal(model: AppModel, settings: AppSettings) -> Bool {
        let host = NSHostingView(rootView: QuitUploadsView(
            model: model, settings: settings,
            quitNow: { NSApp.stopModal(withCode: .alertSecondButtonReturn) },
            cancel: { NSApp.stopModal(withCode: .cancel) }))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = settings.t(.appName)
        panel.contentView = host
        panel.isReleasedWhenClosed = false
        panel.center()
        // Bekleyenler hemen yüklemeye alınır; kuyruk boşalınca pencere kapanır ve çıkılır.
        let poll = Task { @MainActor in
            while !Task.isCancelled {
                if await model.pendingMountUploads(flush: true) == 0 {
                    NSApp.stopModal(withCode: .OK)
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        NSApp.activate()
        let response = NSApp.runModal(for: panel)
        poll.cancel()
        panel.orderOut(nil)
        return response != .cancel
    }
}

/// Çıkarken verisi taşınan aktarım varsa gösterilir (madde 523; "Verileri Taşı…" ve yarım indirme klasöründen hedefe
/// taşıma): motorlar durdurulursa başka diske kopyalama yarıda kalırdı. Yüklemelerin penceresiyle aynı düzen ve aynı
/// çıkışlar: taşımalar bitince kendiliğinden kapanır, "Şimdi Çık" (taşıma yarıda kalır; hedefi kayıttadır) ve "Vazgeç".
struct QuitMovesView: View {
    let model: AppModel
    let settings: AppSettings
    let quitNow: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "folder.badge.gearshape")
                    .font(.largeTitle)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(settings.t(.quitMovesTitle))
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(settings.t(.quitMovesMessage, model.movingTransfers.count))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ProgressView()
                .progressViewStyle(.linear)
            Text(settings.t(.quitMovesNote))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(settings.t(.buttonCancel), action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(settings.t(.quitUploadsQuitNow), action: quitNow)
                    .accessibilityIdentifier("descarcator.quit.moves.now")
            }
        }
        .padding(20)
        .frame(width: QuitUploadsView.width)
    }
}

/// Taşımaların çıkış bekleme penceresi (madde 523): `QuitUploadsPanel` ile aynı yoldan açılır (çalışma döngüsü bloğu).
@MainActor
enum QuitMovesPanel {
    /// - Returns: true: çıkılır (taşımalar bitti ya da "Şimdi Çık"); false: vazgeçildi.
    static func run(model: AppModel, settings: AppSettings) async -> Bool {
        await withCheckedContinuation { continuation in
            RunLoop.main.perform(inModes: [.default, .modalPanel]) {
                MainActor.assumeIsolated {
                    continuation.resume(returning: runModal(model: model, settings: settings))
                }
            }
        }
    }

    private static func runModal(model: AppModel, settings: AppSettings) -> Bool {
        let host = NSHostingView(rootView: QuitMovesView(
            model: model, settings: settings,
            quitNow: { NSApp.stopModal(withCode: .alertSecondButtonReturn) },
            cancel: { NSApp.stopModal(withCode: .cancel) }))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = settings.t(.appName)
        panel.contentView = host
        panel.isReleasedWhenClosed = false
        panel.center()
        // Taşımalar bitince pencere kapanır ve çıkılır.
        let poll = Task { @MainActor in
            while !Task.isCancelled {
                if model.movingTransfers.isEmpty {
                    NSApp.stopModal(withCode: .OK)
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        NSApp.activate()
        let response = NSApp.runModal(for: panel)
        poll.cancel()
        panel.orderOut(nil)
        return response != .cancel
    }
}
