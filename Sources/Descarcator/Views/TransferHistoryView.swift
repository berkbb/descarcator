// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import SwiftUI

/// Geçmişin sonuç süzgeci.
enum TransferHistoryFilter: String, CaseIterable, Identifiable {
    case all, completed, failed, stopped, removed

    var id: String { rawValue }

    /// Bilinmeyen sonuçlar (daha yeni bir sürüm) yalnızca "Tüm Sonuçlar"da görünür.
    func matches(_ entry: TransferHistoryEntry) -> Bool {
        switch self {
        case .all: true
        case .completed: entry.result == .completed
        case .failed: entry.result == .failed
        case .stopped: entry.result == .stopped
        case .removed: entry.result == .removed
        }
    }

    var titleKey: LKey {
        switch self {
        case .all: .transferHistoryFilterAll
        case .completed: .transferHistoryResultCompleted
        case .failed: .transferHistoryResultFailed
        case .stopped: .transferHistoryResultStopped
        case .removed: .transferHistoryResultRemoved
        }
    }
}

/// Pencere › Aktarım Geçmişi (madde 72): biten, hata veren, durdurulan ve bitmeden kaldırılan aktarımlar; sıralanan
/// sütunlar, ad ve sunucu araması, sonuç süzgeci, Finder'da Göster, Geri Koy (madde 454: Descarcator'ın Çöp Sepeti'ne
/// taşıdığı veri), Geçmişten Kaldır ve Geçmişi Temizle… (yalnızca kayıtlar; dosyalara hiç dokunulmaz). Satırlar ucuzdur:
/// biçimlendirme dışında iş yapmaz; dosyaya yalnızca düğmeyle, seçim değişince ve bağlam menüsü açılınca bakılır.
struct TransferHistoryView: View {
    @Environment(AppSettings.self) private var settings
    let model: AppModel
    @State private var selection: Set<TransferHistoryEntry.ID> = []
    @State private var sortOrder = [KeyPathComparator(\TransferHistoryEntry.endedAt, order: .reverse)]
    @State private var searchText: String
    @State private var filter: TransferHistoryFilter
    @State private var confirmsClear = false
    /// Finder'da Göster'in (taşınmış ya da silinmiş öğe) ve Geri Koy'un sonucu.
    @State private var notice: String?
    /// Alt satırdaki sonuç bir uyarı mı (turuncu); Geri Koy başarılıysa ikincil renkte.
    @State private var noticeIsWarning = true
    /// Seçili kayıtlardan öğeleri hâlâ Çöp Sepeti'nde olanlar (seçim değişince ve Geri Koy'dan sonra bakılır).
    @State private var restorable: Set<TransferHistoryEntry.ID> = []
    /// Madde 530: son süzülen ve sıralanan liste (seçim tıklaması gövdeyi yeniden hesaplatır, listeyi değil).
    @State private var visibleMemo = VisibleMemo()

    /// Süzülmüş ve sıralanmış son liste ve girdilerinin hepsi: kayıtlar, arama, süzgeç ve sıralama. Biri değişince yeniden
    /// hesaplanır; kayıtların dizisi değişmedikçe (aynı bellek) karşılaştırma kayıtları gezmez.
    @MainActor final class VisibleMemo {
        private var entries: [TransferHistoryEntry] = []
        private var query = ""
        private var filter: TransferHistoryFilter?
        private var sortOrder: [KeyPathComparator<TransferHistoryEntry>] = []
        private var visible: [TransferHistoryEntry] = []

        func visible(_ entries: [TransferHistoryEntry], query: String, filter: TransferHistoryFilter,
                     sortOrder: [KeyPathComparator<TransferHistoryEntry>]) -> [TransferHistoryEntry] {
            if filter == self.filter, query == self.query, sortOrder == self.sortOrder, entries == self.entries { return visible }
            visible = TransferHistoryView.visibleEntries(entries, query: query, filter: filter, sortOrder: sortOrder)
            self.entries = entries
            self.query = query
            self.filter = filter
            self.sortOrder = sortOrder
            return visible
        }
    }

    /// - Parameters: Başlangıçtaki arama, süzgeç ve seçim (düzen testleri).
    init(model: AppModel, searchText: String = "", filter: TransferHistoryFilter = .all, selection: Set<TransferHistoryEntry.ID> = []) {
        self.model = model
        _searchText = State(initialValue: searchText)
        _filter = State(initialValue: filter)
        _selection = State(initialValue: selection)
    }

    static let minWidth: CGFloat = 640
    static let minHeight: CGFloat = 420
    static let defaultSize = CGSize(width: 1_000, height: 620)

    /// Süzgece ve aramaya uyan kayıtlar, istenen sırayla.
    static func visibleEntries(_ entries: [TransferHistoryEntry], query: String, filter: TransferHistoryFilter,
                               sortOrder: [KeyPathComparator<TransferHistoryEntry>]) -> [TransferHistoryEntry] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = entries.filter { filter.matches($0) && TransferHistory.matches($0, query: query) }
        return matching.sorted(using: sortOrder)
    }

    var body: some View {
        @Bindable var settings = settings
        let entries = model.transferHistory
        let visible = visibleMemo.visible(entries, query: searchText, filter: filter, sortOrder: sortOrder)
        let selected = entries.filter { selection.contains($0.id) }
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker(settings.t(.transferHistoryColumnResult), selection: $filter) {
                    ForEach(TransferHistoryFilter.allCases) { Text(settings.t($0.titleKey)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("descarcator.history.filter")
                TextField(settings.t(.transferHistorySearchPrompt), text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 140)
                    .accessibilityIdentifier("descarcator.history.search")
                iconButton(.transferHistoryShowInFinder, systemImage: "folder", id: "showInFinder") { reveal(selected) }
                    .disabled(!selected.contains { $0.path != nil })
                iconButton(.transferHistoryPutBack, systemImage: "arrow.uturn.backward", id: "putBack") { putBack(selected) }
                    .disabled(!selected.contains { restorable.contains($0.id) })
                iconButton(.transferHistoryRemoveEntry, systemImage: "minus.circle", id: "remove") { remove(selected.map(\.id)) }
                    .disabled(selected.isEmpty)
                iconButton(.transferHistoryClear, systemImage: "trash", id: "clear") { confirmsClear = true }
                    .disabled(entries.isEmpty)
            }
            .padding(10)
            Divider()
            table(visible, total: entries.count)
            Divider()
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Toggle(settings.t(.transferHistoryKeep), isOn: $settings.keepTransferHistory)
                    .toggleStyle(.checkbox)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityIdentifier("descarcator.history.keep")
                let note = notice ?? settings.t(settings.keepTransferHistory ? .transferHistoryNote : .transferHistoryOffNote,
                                                model.historyCapacity)
                Text(note)
                    .font(.caption)
                    .foregroundStyle(notice != nil && noticeIsWarning ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .lineLimit(2)
                    .help(note)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("descarcator.history.note")
            }
            .padding(10)
        }
        .navigationSubtitle(settings.t(.transferHistoryEntryCount, visible.count, entries.count))
        // Kapsayıcı öğede: alt denetimler kendi kimliklerini (`descarcator.history.clear`…) taşır (madde 144).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("descarcator.history")
        .onChange(of: selection, initial: true) {
            notice = nil
            refreshRestorable()
        }
        .alert(settings.t(.transferHistoryClearTitle), isPresented: $confirmsClear) {
            Button(settings.t(.transferHistoryClearButton), role: .destructive) {
                selection = []
                notice = nil
                model.clearTransferHistory()
            }
            Button(settings.t(.buttonCancel), role: .cancel) {}
        } message: {
            Text(settings.t(.transferHistoryClearMessage, entries.count))
        }
    }

    private func table(_ visible: [TransferHistoryEntry], total: Int) -> some View {
        Table(visible, selection: $selection, sortOrder: $sortOrder) {
            TableColumn(settings.t(.transferHistoryColumnName), value: \.sortName) { entry in
                HStack(spacing: 6) {
                    Image(systemName: entry.kind.systemImage)
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                    Text(OpenSafety.visibleName(entry.name))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .help(nameHelp(entry))
            }
            .width(min: 120, ideal: 160)

            TableColumn(settings.t(.transferHistoryColumnResult), value: \.sortResult) { entry in
                HStack(spacing: 4) {
                    Label(settings.t(entry.result.titleKey), systemImage: entry.result.systemImage)
                        .foregroundStyle(entry.result.tint)
                        .lineLimit(1)
                    if entry.dataTrashed {
                        Image(systemName: "trash")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(settings.t(.transferHistoryDataTrashed))
                    }
                }
                .help(resultHelp(entry))
            }
            .width(min: 80, ideal: 96)

            TableColumn(settings.t(.transferHistoryColumnSize), value: \.size) { entry in
                Text(settings.bytes(entry.size))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .width(min: 56, ideal: 62)

            TableColumn(settings.t(.transferHistoryColumnDuration), value: \.duration) { entry in
                let duration = settings.duration(seconds: Int(entry.duration.rounded()))
                Text(duration)
                    .monospacedDigit()
                    .lineLimit(1)
                    .help(duration)
            }
            .width(min: 56, ideal: 62)

            TableColumn(settings.t(.transferHistoryColumnSpeed), value: \.sortSpeed) { entry in
                Text(entry.averageSpeed.map(settings.speed) ?? "—")
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .width(min: 60, ideal: 70)

            TableColumn(settings.t(.transferHistoryColumnSource), value: \.sortHost) { entry in
                Text(entry.host.map(OpenSafety.visibleName) ?? "—")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(entry.host.map(OpenSafety.visibleName) ?? "")
            }
            .width(min: 60, ideal: 76)

            TableColumn(settings.t(.transferHistoryColumnEnded), value: \.endedAt) { entry in
                Text(settings.date(entry.endedAt))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(settings.t(.transferHistoryStartedOn, settings.date(entry.startedAt)))
            }
            .width(min: 96, ideal: 110)
        }
        .contextMenu(forSelectionType: TransferHistoryEntry.ID.self) { ids in
            let chosen = model.transferHistory.filter { ids.contains($0.id) }
            Button(settings.t(.transferHistoryShowInFinder)) { reveal(chosen) }
                .disabled(!chosen.contains { $0.path != nil })
            // Geri Koy yalnızca öğeleri hâlâ Çöp Sepeti'ndeki yerinde olan kayıtlarda görünür (madde 454).
            if chosen.contains(where: model.canPutBack) {
                Button(settings.t(.transferHistoryPutBack)) { putBack(chosen) }
            }
            Button(settings.t(.transferHistoryRemoveEntry)) { remove(chosen.map(\.id)) }
        }
        .overlay {
            if visible.isEmpty {
                let empty = total == 0
                ContentUnavailableView {
                    Label(settings.t(empty ? .transferHistoryEmptyTitle : .transferHistoryNoMatchesTitle),
                          systemImage: empty ? "clock.arrow.circlepath" : "magnifyingglass")
                } description: {
                    Text(settings.t(empty ? .transferHistoryEmptyMessage : .transferHistoryNoMatchesMessage))
                }
                .accessibilityIdentifier("descarcator.history.empty")
            }
        }
        .accessibilityIdentifier("descarcator.history.table")
        .onDeleteCommand { if !selection.isEmpty { remove(Array(selection)) } }
    }

    private func iconButton(_ key: LKey, systemImage: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
        }
        .help(settings.t(key))
        .accessibilityLabel(settings.t(key))
        .accessibilityIdentifier("descarcator.history.\(id)")
    }

    /// Adın ipucu: tam ad, tür ve (yüklemelerde) yön.
    private func nameHelp(_ entry: TransferHistoryEntry) -> String {
        var lines = [OpenSafety.visibleName(entry.name), settings.t(entry.kind.titleKey)]
        if entry.direction == .upload { lines.append(settings.t(.transferHistoryUpload)) }
        return lines.joined(separator: "\n")
    }

    /// Sonucun ipucu: hatanın türü, kaldırılma zamanı, Çöp Sepeti.
    private func resultHelp(_ entry: TransferHistoryEntry) -> String {
        var lines = [settings.t(entry.result.titleKey)]
        if let failure = entry.failure { lines.append(settings.t(failure.titleKey)) }
        if let removed = entry.removedAt, entry.result != .removed { lines.append(settings.t(.transferHistoryRemovedOn, settings.date(removed))) }
        if entry.dataTrashed { lines.append(settings.t(.transferHistoryDataTrashed)) }
        if entry.trashedItems != nil { lines.append(settings.t(.transferHistoryPutBackHelp)) }
        return lines.joined(separator: "\n")
    }

    /// Biten indirmelerin öğeleri Finder'da; yerinde olmayanlar alttaki satırda söylenir (ad, yol değil).
    private func reveal(_ chosen: [TransferHistoryEntry]) {
        let withPath = chosen.filter { $0.path != nil }
        let missing = withPath.filter { !model.revealTransferHistoryEntry($0) }
        noticeIsWarning = true
        // Diski takılı değilse diskin adı (madde 400).
        notice = model.missingItemsMessage(missing.map(\.name), disks: missing.map { model.disconnectedDisk(of: $0) })
    }

    /// Geri Koy (madde 454): sonuç alttaki satırda; öğeleri Çöp Sepeti'nde olmayan kayıtlar da söylenir.
    private func putBack(_ chosen: [TransferHistoryEntry]) {
        let result = model.putBackTransferHistoryEntries(Set(chosen.map(\.id)))
        notice = result.message
        noticeIsWarning = !result.succeeded
        refreshRestorable()
    }

    private func refreshRestorable() {
        restorable = Set(model.transferHistory.filter { selection.contains($0.id) && model.canPutBack($0) }.map(\.id))
    }

    private func remove(_ ids: [TransferHistoryEntry.ID]) {
        guard !ids.isEmpty else { return }
        selection.subtract(ids)
        model.removeTransferHistoryEntries(Set(ids))
    }
}

extension HistoryResult {
    var titleKey: LKey {
        switch self {
        case .completed: .transferHistoryResultCompleted
        case .failed: .transferHistoryResultFailed
        case .stopped: .transferHistoryResultStopped
        case .removed: .transferHistoryResultRemoved
        default: .transferHistoryResultOther
        }
    }

    var systemImage: String {
        switch self {
        case .completed: "checkmark.circle.fill"
        case .failed: "xmark.octagon.fill"
        case .stopped: "stop.circle"
        case .removed: "minus.circle"
        default: "questionmark.circle"
        }
    }

    var tint: Color {
        switch self {
        case .completed: .green
        case .failed: .red
        default: .secondary
        }
    }
}

extension HistoryKind {
    var titleKey: LKey {
        switch self {
        case .link: .transferHistoryKindLink
        case .torrent: .transferHistoryKindTorrent
        case .server: .transferHistoryKindServer
        case .folderSync: .transferHistoryKindSync
        default: .transferHistoryResultOther
        }
    }

    var systemImage: String {
        switch self {
        case .link: "link"
        case .torrent: "point.3.connected.trianglepath.dotted"
        case .server: "server.rack"
        case .folderSync: "arrow.triangle.2.circlepath"
        default: "questionmark.circle"
        }
    }
}

extension HistoryFailure {
    var titleKey: LKey {
        switch self {
        case .checksumMismatch: .transferHistoryFailureChecksum
        case .diskFull: .transferHistoryFailureDiskFull
        case .diskWrite: .transferHistoryFailureDiskWrite
        case .missingInEngine: .transferHistoryFailureMissing
        default: .transferHistoryFailureEngine
        }
    }
}
