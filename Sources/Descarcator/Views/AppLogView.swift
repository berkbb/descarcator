// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import SwiftUI

/// Konsol benzeri Uygulama Günlüğü penceresi (Pencere › Uygulama Günlüğü; Arhivar'ın Günlük penceresinden uyarlandı):
/// Descarcator'ın kendi olayları, zaman, tür, kategori, süreç ve iletiyle; önceki oturumların kayıtları (günlük
/// dosyasından) soluk görünür, ayrıntı alttaki bölmededir. Motorların çıktısı ayrı penceredir (İleti Günlüğü,
/// `MessageLogView`): biri uygulamanın ne yaptığını, öteki motorların ne yazdığını gösterir. Kayıtlar yazılırken
/// arındırılmıştır.
struct AppLogView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.openWindow) private var openWindow
    let store: AppLogStore
    @State private var selection: Set<AppLog.Entry.ID>
    @State private var sortOrder = [KeyPathComparator(\AppLog.Entry.id, order: .reverse)]

    /// - Parameter initialSelection: Başlangıçta seçili kayıtlar (testler ayrıntı bölmesini dener).
    init(store: AppLogStore, initialSelection: Set<AppLog.Entry.ID> = []) {
        self.store = store
        _selection = State(initialValue: initialSelection)
    }

    static let minWidth: CGFloat = 640
    static let minHeight: CGFloat = 400
    static let defaultSize = CGSize(width: 900, height: 600)
    private static let currentProcess = getpid()

    var body: some View {
        @Bindable var store = store
        let visible = store.visibleEntries.sorted(using: sortOrder)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker(settings.t(.menuAppLog), selection: $store.scope) {
                    Text(settings.t(.appLogAllMessages)).tag(AppLogStore.Scope.all)
                    Text(settings.t(.appLogProblems)).tag(AppLogStore.Scope.problems)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("descarcator.appLog.scope")
                TextField(settings.t(.appLogSearchPrompt), text: $store.searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 120)
                    .accessibilityIdentifier("descarcator.appLog.search")
                iconButton(.appLogCopy, systemImage: "doc.on.doc", id: "copy") {
                    Self.copy(selection.isEmpty ? visible : visible.filter { selection.contains($0.id) }, settings: settings)
                }
                .disabled(visible.isEmpty)
                iconButton(.appLogClear, systemImage: "trash", id: "clear") {
                    selection = []
                    store.clear()
                }
                .disabled(store.entries.isEmpty)
                iconButton(.appLogShowInFinder, systemImage: "folder", id: "showInFinder") { store.revealFile() }
                    .disabled(!store.hasFile)
                iconButton(.appLogOpenInConsole, systemImage: "terminal", id: "openInConsole") { store.openInConsole() }
                    .disabled(!store.hasFile)
            }
            .padding(10)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                let note = settings.t(.appLogNote)
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .help(note)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(settings.t(.settingsOpenMessageLog)) { openWindow(id: WindowID.messageLog) }
                    .buttonStyle(.link)
                    .font(.caption)
                    .lineLimit(1)
                    .accessibilityIdentifier("descarcator.appLog.openMessageLog")
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            Divider()
            VSplitView {
                table(visible)
                    .frame(minHeight: 160)
                ScrollView {
                    Text(detailText)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(selectedEntries.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(minHeight: 70, idealHeight: 140)
                .accessibilityIdentifier("descarcator.appLog.detail")
            }
        }
        .navigationSubtitle(settings.t(.appLogMessageCount, visible.count))
        // Kök kimlik bir kapsayıcı öğededir: öğe olmayan bir yığına konunca SwiftUI onu her alt denetime yayıyor ve düğmelerin
        // kendi kimliklerini (`descarcator.appLog.copy`…) gölgeliyordu (madde 144).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("descarcator.appLog")
    }

    private func table(_ visible: [AppLog.Entry]) -> some View {
        Table(visible, selection: $selection, sortOrder: $sortOrder) {
            TableColumn(settings.t(.appLogColumnTime), value: \.id) { entry in
                Text(Self.time(entry.date, settings: settings))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .width(min: 150, ideal: 185)

            TableColumn(settings.t(.appLogColumnType)) { entry in
                Label(settings.t(entry.level.titleKey), systemImage: entry.level.systemImage)
                    .foregroundStyle(entry.level.tint)
                    .lineLimit(1)
            }
            .width(min: 70, ideal: 95)

            TableColumn(settings.t(.appLogColumnCategory)) { entry in
                Text(settings.t(entry.category.titleKey))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .width(min: 80, ideal: 110)

            // Önceki oturumların kayıtları soluk: süreç kimliği farklıdır.
            TableColumn(settings.t(.appLogColumnProcess)) { entry in
                Text(String(entry.process))
                    .monospacedDigit()
                    .foregroundStyle(entry.process == Self.currentProcess ? .secondary : .tertiary)
                    .lineLimit(1)
            }
            .width(min: 50, ideal: 65)

            TableColumn(settings.t(.appLogColumnMessage), value: \.message) { entry in
                Text(entry.message)
                    .foregroundStyle(entry.process == Self.currentProcess ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(String(entry.message.prefix(1_000)))
            }
        }
        .contextMenu(forSelectionType: AppLog.Entry.ID.self) { ids in
            Button(settings.t(.appLogCopy)) { Self.copy(store.entries.filter { ids.contains($0.id) }, settings: settings) }
        }
        .overlay {
            if visible.isEmpty {
                ContentUnavailableView {
                    Label(settings.t(store.entries.isEmpty ? .appLogEmptyTitle : .appLogNoMatches), systemImage: "text.page.badge.magnifyingglass")
                } description: {
                    Text(settings.t(.appLogEmptyMessage, AppLog.subsystem))
                }
            }
        }
        .accessibilityIdentifier("descarcator.appLog.table")
    }

    private func iconButton(_ key: LKey, systemImage: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
        }
        .help(settings.t(key))
        .accessibilityLabel(settings.t(key))
        .accessibilityIdentifier("descarcator.appLog.\(id)")
    }

    private var selectedEntries: [AppLog.Entry] {
        store.entries.filter { selection.contains($0.id) }
    }

    /// Seçili kayıtların tamamı (çoklu seçimde hepsi); seçim yoksa ipucu.
    private var detailText: String {
        let entries = selectedEntries
        return entries.isEmpty ? settings.t(.appLogSelectHint) : Self.text(for: entries, settings: settings)
    }

    static func time(_ date: Date, settings: AppSettings) -> String {
        date.formatted(
            .dateTime.day(.twoDigits).month(.twoDigits).year()
                .hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits).second(.twoDigits).secondFraction(.fractional(3))
                .locale(settings.locale)
        )
    }

    /// Panoya ve ayrıntı bölmesine giden metin: her kayıt bir başlık satırı ve (varsa) girintili ayrıntı. Kayıtlar
    /// arındırılmıştır; görünmez ve yanıltıcı karakterler `OpenSafety` ile gösterilir.
    static func text(for entries: [AppLog.Entry], settings: AppSettings) -> String {
        entries.map { entry in
            let header = [time(entry.date, settings: settings), settings.t(entry.level.titleKey), settings.t(entry.category.titleKey),
                          "[\(entry.process)]", entry.message].joined(separator: "  ")
            guard let detail = entry.detail else { return header }
            // Satır satır: `visibleName` satır sonlarını da görünür kılardı.
            return header + "\n" + detail.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .map { "    " + OpenSafety.visibleName(String($0)) }.joined(separator: "\n")
        }
        .joined(separator: "\n")
    }

    static func copy(_ entries: [AppLog.Entry], settings: AppSettings) {
        guard !entries.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text(for: entries.sorted { $0.id < $1.id }, settings: settings), forType: .string)
    }
}

extension AppLog.Level {
    var titleKey: LKey {
        switch self {
        case .info: .appLogLevelInfo
        case .warning: .appLogLevelWarning
        case .error: .appLogLevelError
        }
    }

    var systemImage: String {
        switch self {
        case .info: "info.circle"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }

    var tint: Color {
        switch self {
        case .info: .secondary
        case .warning: .orange
        case .error: .red
        }
    }
}

extension AppLog.Category {
    var titleKey: LKey {
        switch self {
        case .app: .appLogCategoryApp
        case .engine: .appLogCategoryEngine
        case .transfer: .appLogCategoryTransfer
        case .torrent: .appLogCategoryTorrent
        case .remote: .appLogCategoryRemote
        case .volume: .appLogCategoryVolume
        case .network: .appLogCategoryNetwork
        case .sandbox: .appLogCategorySandbox
        case .update: .appLogCategoryUpdate
        }
    }
}
