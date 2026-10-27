// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import SwiftUI

/// İstatistikler penceresi (madde 25): her motorun gerçekten bildirdiği sayılar ve uygulamanın aria2 ile rclone için
/// kendisi tuttuğu toplamlar. Pencere açıkken motorlar `statisticsPollInterval`'da bir sorulur.
struct StatisticsView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        StatisticsContent(model: model, settings: settings)
            .frame(minWidth: Self.minWidth, minHeight: Self.minHeight)
            .task {
                while !Task.isCancelled {
                    await model.refreshEngineStatistics()
                    try? await Task.sleep(for: AppModel.statisticsPollInterval)
                }
            }
    }

    static let minWidth: CGFloat = 460
    static let minHeight: CGFloat = 400
    static let defaultSize = CGSize(width: 560, height: 680)
}

/// Pencerenin içeriği (testler modeli doğrudan verir).
struct StatisticsContent: View {
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        Form {
            transmissionSection
            countedSection(.aria2) {
                if let stat = model.engineStatistics?.aria2 {
                    StatisticsLine(text: settings.t(.statsDownloads, stat.numActive, stat.numWaiting, stat.numStoppedTotal))
                    StatisticsLine(text: settings.t(.statsSpeeds, settings.speed(stat.downloadSpeed), settings.speed(stat.uploadSpeed)))
                }
            }
            countedSection(.rclone) {
                if let stat = model.engineStatistics?.rclone {
                    StatisticsGrid(columns: [settings.t(.statsSinceStart, EngineKind.rclone.displayName)], rows: [
                        (settings.t(.statsTransferred), [settings.bytes(stat.bytes)]),
                        (settings.t(.statsFilesTransferred), [count(stat.transfers)]),
                        (settings.t(.statsChecks), [count(stat.checks)]),
                        (settings.t(.statsDeletes), [count(stat.deletes)]),
                        (settings.t(.statsErrors), [count(stat.errors)]),
                        (settings.t(.statsElapsed), [settings.duration(seconds: Int(stat.elapsedTime))]),
                    ])
                }
            }
            Section {
                Text(settings.t(.statsNote, settings.date(model.appStatistics.since)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .accessibilityIdentifier("descarcator.statistics")
    }

    private func count(_ value: Int) -> String { value.formatted(.number.locale(settings.locale)) }

    private var transmissionSection: some View {
        Section {
            if let stat = model.engineStatistics?.transmission {
                StatisticsGrid(columns: [settings.t(.statsThisSession), settings.t(.statsAllTime)], rows: [
                    (settings.t(.statsDownloaded), [settings.bytes(stat.current.downloadedBytes), settings.bytes(stat.cumulative.downloadedBytes)]),
                    (settings.t(.statsUploaded), [settings.bytes(stat.current.uploadedBytes), settings.bytes(stat.cumulative.uploadedBytes)]),
                    (settings.t(.statsFilesAdded), [count(stat.current.filesAdded), count(stat.cumulative.filesAdded)]),
                    (settings.t(.statsTimeActive), [settings.duration(seconds: stat.current.secondsActive),
                                                    settings.duration(seconds: stat.cumulative.secondsActive)]),
                    (settings.t(.statsSessions), ["", count(stat.cumulative.sessionCount)]),
                ])
                StatisticsLine(text: settings.t(.statsTorrents, stat.torrentCount, stat.activeTorrentCount, stat.pausedTorrentCount))
                StatisticsLine(text: settings.t(.statsSpeeds, settings.speed(stat.downloadSpeed), settings.speed(stat.uploadSpeed)))
                StatisticsLine(text: settings.t(.statsReportedBy, EngineKind.transmission.displayName), secondary: true)
            } else {
                StatisticsLine(text: settings.t(.statsNotRunning, EngineKind.transmission.displayName), secondary: true)
            }
        } header: {
            EngineHeader(kind: .transmission, settings: settings)
        }
    }

    /// aria2 ve rclone: uygulamanın saydığı toplamlar, sonra motorun kendi bildirdikleri.
    private func countedSection(_ kind: EngineKind, @ViewBuilder reported: () -> some View) -> some View {
        Section {
            let session = model.sessionStatistics[kind] ?? ByteTotals()
            let total = model.appStatistics.total(kind)
            StatisticsGrid(columns: [settings.t(.statsThisSession), settings.t(.statsAllTime)], rows: [
                (settings.t(.statsDownloaded), [settings.bytes(session.downloaded), settings.bytes(total.downloaded)]),
                (settings.t(.statsUploaded), [settings.bytes(session.uploaded), settings.bytes(total.uploaded)]),
            ])
            StatisticsLine(text: settings.t(.statsCountedByApp, settings.date(model.appStatistics.since)), secondary: true)
            if model.engineStates[kind]?.isRunning == true {
                reported()
                StatisticsLine(text: settings.t(.statsReportedBy, kind.displayName), secondary: true)
            } else {
                StatisticsLine(text: settings.t(.statsNotRunning, kind.displayName), secondary: true)
            }
        } header: {
            EngineHeader(kind: kind, settings: settings)
        }
    }
}

/// Bölüm başlığı: motorun adı ve görevi.
private struct EngineHeader: View {
    let kind: EngineKind
    let settings: AppSettings

    var body: some View {
        Label {
            Text(kind.displayName)
            Text(settings.t(kind.roleKey))
        } icon: {
            Image(systemName: kind.systemImage)
        }
    }
}

/// Tek satırlık bilgi; uzun metin kesilir, tamamı ipucundadır (pencere genişliğine bağlı yükseklik yok).
private struct StatisticsLine: View {
    let text: String
    var secondary = false

    var body: some View {
        Text(text)
            .font(secondary ? .caption : .body)
            .foregroundStyle(secondary ? .secondary : .primary)
            .lineLimit(1)
            .truncationMode(.tail)
            .help(text)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Başlık satırı ve değerler: ad sütunu esner, değerler sağa yaslanır; her hücre tek satırdır.
private struct StatisticsGrid: View {
    let columns: [String]
    let rows: [(String, [String])]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            GridRow {
                Color.clear.frame(height: 1).gridCellUnsizedAxes([.horizontal, .vertical])
                ForEach(Array(columns.enumerated()), id: \.offset) { _, title in
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(title)
                        .gridColumnAlignment(.trailing)
                }
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    Text(row.0)
                        .lineLimit(1)
                        .help(row.0)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(Array(row.1.enumerated()), id: \.offset) { _, value in
                        Text(value)
                            .monospacedDigit()
                            .lineLimit(1)
                            .help(value)
                    }
                }
            }
        }
    }
}
