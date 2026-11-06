// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// İleti Günlüğü penceresi (madde 25): motorların arındırılmış çıktısı (son satırlar; ayrıntılı günlük açıkken hata
/// ayıklama satırları da), motor süzgeci, arama, Kopyala ve Finder'da Göster. Kaynak motorların defterleridir: diske yazılan,
/// son çıktıda tutulan ve burada gösterilen satırlar aynıdır ve arındırılmıştır. Uzun günlüklerde akıcı kalır: liste
/// tembeldir (`List`), en yeni `lineCap` satır gösterilir, satırlar en çok üç satıra sarılır ve tamamı ipucundadır;
/// defterler saniyede bir, yalnızca değiştiyse okunur.
struct MessageLogView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        MessageLogContent(model: model, settings: settings, polls: true)
            .frame(minWidth: Self.minWidth, minHeight: Self.minHeight)
    }

    static let minWidth: CGFloat = 640
    static let minHeight: CGFloat = 360
    static let defaultSize = CGSize(width: 860, height: 560)
}

struct MessageLogContent: View {
    let model: AppModel
    let settings: AppSettings
    /// Defterler düzenli okunur (testler bir kez okur).
    let polls: Bool
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    /// - Parameters:
    ///   - engine: Başlangıçtaki motor süzgeci (nil: hepsi; testler).
    ///   - query: Başlangıçtaki arama (testler).
    init(model: AppModel, settings: AppSettings, polls: Bool = false, engine: EngineKind? = nil, query: String = "") {
        self.model = model
        self.settings = settings
        self.polls = polls
        _engine = State(initialValue: engine)
        _query = State(initialValue: query)
    }

    /// Gösterilen en çok satır (en yeniler).
    static let lineCap = 2_000
    static let pollInterval: Duration = .seconds(1)

    @State private var engine: EngineKind?
    @State private var query: String
    @State private var lines: [EngineLogLine] = []
    @State private var versions: [EngineKind: Int] = [:]

    /// Süzgeçten ve aramadan geçen satırlar, en yeni üstte, en çok `lineCap`.
    private var matching: [EngineLogLine] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        var result: [EngineLogLine] = []
        for line in lines.reversed() {
            if let engine, line.engine != engine { continue }
            if !trimmed.isEmpty, !line.text.localizedStandardContains(trimmed) { continue }
            result.append(line)
            if result.count == Self.lineCap + 1 { break }
        }
        return result
    }

    var body: some View {
        let shown = matching
        let capped = shown.count > Self.lineCap
        let visible = capped ? Array(shown.prefix(Self.lineCap)) : shown
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker(settings.t(.logEngineFilter), selection: $engine) {
                    Text(settings.t(.logAllEngines)).tag(EngineKind?.none)
                    ForEach(EngineKind.allCases) { kind in
                        Text(kind.displayName).tag(EngineKind?.some(kind))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 200)
                .accessibilityIdentifier("descarcator.log.engine")
                TextField(settings.t(.logSearchPrompt), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 120)
                    .accessibilityIdentifier("descarcator.log.search")
                Button(settings.t(.logCopy)) { copy(visible) }
                    .disabled(visible.isEmpty)
                    .accessibilityIdentifier("descarcator.log.copy")
                Button(settings.t(.buttonShowInFinder)) { model.revealLogFolder() }
                    .accessibilityIdentifier("descarcator.log.showInFinder")
            }
            .padding(10)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                let note = settings.t(settings.verboseEngineLogs ? .logVerboseOn : .logVerboseOff)
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .help(note)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // Ayrıntılı motor günlükleri Ayarlar › Motorlar'da (madde 130).
                if !settings.verboseEngineLogs {
                    Button(settings.t(.buttonOpenSettings)) {
                        SettingsNavigation.shared.pane = .engines
                        openSettings()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .lineLimit(1)
                    .accessibilityIdentifier("descarcator.log.openSettings")
                }
                // Uygulamanın kendi olayları ayrı penceredir.
                Button(settings.t(.appLogOpen)) { openWindow(id: WindowID.appLog) }
                    .buttonStyle(.link)
                    .font(.caption)
                    .lineLimit(1)
                    .accessibilityIdentifier("descarcator.log.openAppLog")
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            Divider()
            if visible.isEmpty {
                Text(settings.t(lines.isEmpty ? .logEmpty : .logNoMatches))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("descarcator.log.empty")
            } else {
                List(visible) { line in
                    MessageLogRow(line: line, settings: settings)
                }
                .listStyle(.plain)
                .accessibilityIdentifier("descarcator.log.lines")
            }
            if capped {
                Divider()
                Text(settings.t(.logShowingNewest, Self.lineCap))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }
        }
        // Kapsayıcı öğede: alt denetimler kendi kimliklerini (`descarcator.log.copy`…) taşır (madde 144).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("descarcator.log")
        .task {
            reload()
            guard polls else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pollInterval)
                reload()
            }
        }
    }

    /// Defterler değiştiyse satırlar yeniden okunur (motorların satırları zamana göre birleşir).
    private func reload() {
        let current = Dictionary(uniqueKeysWithValues: EngineKind.allCases.map { ($0, model.engineLogs[$0]?.lastID ?? 0) })
        guard current != versions || lines.isEmpty else { return }
        versions = current
        lines = EngineKind.allCases.flatMap { model.engineLogs[$0]?.snapshot() ?? [] }
            .sorted { ($0.date, $0.engine.rawValue, $0.sequence) < ($1.date, $1.engine.rawValue, $1.sequence) }
    }

    /// Gösterilen satırlar eskiden yeniye, motor adıyla. Satırlar defterdekidir, yani arındırılmıştır.
    private func copy(_ shown: [EngineLogLine]) {
        model.copyText(MessageLogContent.text(of: shown.reversed()))
    }

    static func text(of lines: [EngineLogLine]) -> String {
        lines.map { "[\($0.engine.displayName)] \($0.text)" }.joined(separator: "\n") + "\n"
    }
}

/// Bir satır: motor, saat ve metin (en çok üç satır; tamamı ipucunda ve seçilebilir).
private struct MessageLogRow: View {
    let line: EngineLogLine
    let settings: AppSettings
    static let helpLimit = 4_000

    var body: some View {
        let text = OpenSafety.visibleName(line.text)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(line.engine.displayName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 84, alignment: .leading)
            Text(line.date.formatted(Date.FormatStyle(date: .omitted, time: .standard).locale(settings.locale)))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(text)
                .font(.system(.caption, design: .monospaced))
                .lineLimit(3)
                .truncationMode(.tail)
                .textSelection(.enabled)
                // İpucu çok uzun satırlarda kısaltılır (tamamı Kopyala ile alınır).
                .help(String(text.prefix(Self.helpLimit)))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
