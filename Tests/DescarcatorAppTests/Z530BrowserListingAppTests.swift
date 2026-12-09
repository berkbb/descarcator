// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 530: tarayıcının gösterilen ve sıralanan öğeleri oturumda saklanır. Seçim değişince (girdiler aynı) liste yeniden
/// süzülmez ve sıralanmaz (aynı bellek döner); klasör, öğeler, sorgu, alt klasörlerde arama ve sonuçları, gizli öğe ayarı
/// ya da sıralama değişince sonuç önbelleksiz hesaplamayla aynıdır. Aktarım Geçmişi penceresinin listesi de aynı kuralla.
@Suite @MainActor struct Z530BrowserListingTests {
    @Test func z530DisplayedEntriesAreKeptUntilAnInputChanges() throws {
        let (model, settings, cleanUp) = try DisplayRefreshTests.makeModel()
        defer { cleanUp() }
        let session = model.mainBrowser
        func entry(_ name: String, folder: Bool = false, in path: String = "site") -> RemoteEntry {
            RemoteEntry(path: "\(path)/\(name)", name: name, size: folder ? nil : 1, modified: nil, isDirectory: folder)
        }
        let byName = [KeyPathComparator(\RemoteEntry.name, comparator: .localizedStandard)]
        let byNameDown = [KeyPathComparator(\RemoteEntry.name, comparator: .localizedStandard, order: .reverse)]
        func expected(_ order: [KeyPathComparator<RemoteEntry>]) -> [RemoteEntry] {
            let shown = session.browser.map {
                RemoteEntryFilter.visible($0.entries, query: session.trimmedQuery, showsHidden: settings.browserShowsHiddenFiles, below: $0.path)
            } ?? []
            return shown.filter(\.isDirectory).sorted(using: order) + shown.filter { !$0.isDirectory }.sorted(using: order)
        }
        func address(_ entries: [RemoteEntry]) -> UnsafeRawPointer? { entries.withUnsafeBufferPointer { UnsafeRawPointer($0.baseAddress) } }

        settings.browserShowsHiddenFiles = true
        session.browser = RemoteBrowserState(remote: RemoteConnection(name: "ev-nas", type: "sftp"), path: "site", entries: [
            entry("rapor-10.pdf"), entry("Belgeler", folder: true), entry(".htaccess"), entry("rapor-9.pdf"), entry("arşiv", folder: true),
        ])
        let first = session.sortedDisplayedEntries(using: byName)
        #expect(first.prefix(2).map(\.name) == ["arşiv", "Belgeler"] && first.count == 5)
        #expect(first.filter { $0.name.hasPrefix("rapor") }.map(\.name) == ["rapor-9.pdf", "rapor-10.pdf"])
        #expect(first == expected(byName))
        // Seçim girdilerden değildir: aynı liste döner (yeniden süzülmez, sıralanmaz).
        session.selection = ["site/rapor-9.pdf"]
        #expect(address(session.sortedDisplayedEntries(using: byName)) == address(first))
        #expect(address(session.displayedEntries) == address(session.displayedEntries))

        // Her girdi listeyi yeniler.
        #expect(session.sortedDisplayedEntries(using: byNameDown) == expected(byNameDown))
        settings.browserShowsHiddenFiles = false
        #expect(session.sortedDisplayedEntries(using: byName) == expected(byName) && !session.displayedEntries.contains { $0.name == ".htaccess" })
        session.query = "rapor"
        #expect(session.sortedDisplayedEntries(using: byName).map(\.name) == ["rapor-9.pdf", "rapor-10.pdf"])
        session.browser?.entries.append(entry("rapor-1.pdf"))
        #expect(session.sortedDisplayedEntries(using: byName).map(\.name) == ["rapor-1.pdf", "rapor-9.pdf", "rapor-10.pdf"])
        #expect(session.emptyState == nil)
        session.query = "yok"
        #expect(session.displayedEntries.isEmpty && session.emptyState == .noMatches("yok"))
        session.query = ""
        session.browser?.path = "başka"
        #expect(session.sortedDisplayedEntries(using: byName) == expected(byName))

        // Alt klasörlerde arama: sonuçlar gelince gösterilir, sonuçlar değişince yenilenir.
        session.browser?.path = "site"
        session.searchesSubfolders = true
        session.query = "logo"
        #expect(session.displayedEntries.isEmpty)
        let nested = entry("logo.svg", in: "site/assets")
        session.search = .done(path: "site", query: "logo", results: [nested], truncated: false)
        #expect(session.displayedEntries == [nested])
        let deeper = entry("logo.png", in: "site/assets/eski")
        session.search = .done(path: "site", query: "logo", results: [nested, deeper], truncated: false)
        #expect(session.sortedDisplayedEntries(using: byName).map(\.name) == ["logo.png", "logo.svg"])
        session.searchesSubfolders = false
        #expect(session.displayedEntries.isEmpty, "the folder itself has no logo")
        session.browser = nil
        #expect(session.displayedEntries.isEmpty && session.sortedDisplayedEntries(using: byName).isEmpty)
    }

    /// Madde 530: Aktarım Geçmişi penceresinin listesi kayıtlar, arama, süzgeç ve sıralama aynı kaldıkça yeniden süzülüp
    /// sıralanmaz; biri değişince (bir kaydın alanı da) `TransferHistoryView.visibleEntries` ile aynıdır.
    @Test func z530HistoryListIsKeptUntilAnInputChanges() {
        var entries = (0..<20).map { index in
            TransferHistoryEntry(transferID: "aria2:\(index)", name: "İndirme \(index)", kind: .link,
                                 result: [.completed, .failed, .stopped, .removed][index % 4], totalBytes: Int64(index),
                                 completedBytes: Int64(index), startedAt: Date(timeIntervalSince1970: 1_792_000_000),
                                 endedAt: Date(timeIntervalSince1970: 1_792_000_000 + Double(index * 7 % 20)), host: "h\(index % 3).example")
        }
        let newest = [KeyPathComparator(\TransferHistoryEntry.endedAt, order: .reverse)]
        let byName = [KeyPathComparator(\TransferHistoryEntry.sortName)]
        let memo = TransferHistoryView.VisibleMemo()
        func check(_ query: String, _ filter: TransferHistoryFilter, _ order: [KeyPathComparator<TransferHistoryEntry>]) -> Bool {
            memo.visible(entries, query: query, filter: filter, sortOrder: order)
                == TransferHistoryView.visibleEntries(entries, query: query, filter: filter, sortOrder: order)
        }
        func address(_ list: [TransferHistoryEntry]) -> UnsafeRawPointer? { list.withUnsafeBufferPointer { UnsafeRawPointer($0.baseAddress) } }

        let first = memo.visible(entries, query: "", filter: .all, sortOrder: newest)
        #expect(first.count == 20 && first == TransferHistoryView.visibleEntries(entries, query: "", filter: .all, sortOrder: newest))
        #expect(address(memo.visible(entries, query: "", filter: .all, sortOrder: newest)) == address(first), "same inputs: kept")
        #expect(check("", .all, byName) && check("h1.example", .all, byName) && check("h1.example", .failed, byName))
        #expect(check(" h1.example ", .failed, byName) && check("", .removed, newest))
        entries.append(TransferHistoryEntry(transferID: "aria2:yeni", name: "Yeni", kind: .link, result: .removed, totalBytes: 1,
                                            completedBytes: 0, startedAt: Date(timeIntervalSince1970: 1_792_000_000),
                                            endedAt: Date(timeIntervalSince1970: 1_792_000_100), host: nil))
        #expect(check("", .removed, newest) && memo.visible(entries, query: "", filter: .removed, sortOrder: newest).first?.name == "Yeni")
        entries[0].name = "Yeniden adlandı"
        #expect(check("", .removed, newest) && check("yeniden", .all, newest))
        entries.removeAll()
        #expect(check("yeniden", .all, newest) && memo.visible(entries, query: "yeniden", filter: .all, sortOrder: newest).isEmpty)
    }
}
