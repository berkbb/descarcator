// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 72: Aktarım Geçmişi penceresi boşken, 10 000 kayıtla (uzun adlar, her sonuç, bilinmeyen bir sonuç, çok büyük
/// sayılar), aramayla, eşleşmesiz aramayla, süzgeçle ve geçmiş kapalıyken en küçük boyutundan büyük ekranlara istisnasız
/// düzenlenir; tablo görünen kayıtları tutar ve düzen kısa sürer. Her dil tek alt süreçte (reflexion episode 45).
@Suite struct TransferHistoryLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func transferHistoryWindowLaysOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.runTransferHistory(language: language) }
            exit(code)
        }
        NetworkLayoutTests.report(result)
    }
}

extension WindowLayoutHarness {
    static func historyEntries(count: Int) -> [TransferHistoryEntry] {
        let results: [HistoryResult] = [.completed, .failed, .stopped, .removed, HistoryResult(rawValue: "archivedInTheFuture")]
        let kinds: [HistoryKind] = [.link, .torrent, .server, .folderSync, HistoryKind(rawValue: "ipfs")]
        let base = Date(timeIntervalSince1970: 1_792_000_000)
        return (0..<count).map { index in
            let long = index % 40 == 0
            let name = long ? "Çok uzun bir torrent adı \(index) — Ünlü Şarkılar Koleksiyonu (1970–2026) [FLAC 24-bit] "
                + String(repeating: "gerçekten uzun ", count: 12) + "\u{202E}kcap.app" : "indirme-\(index).iso"
            return TransferHistoryEntry(
                transferID: "aria2:\(index)", name: name, kind: kinds[index % kinds.count], direction: index % 7 == 0 ? .upload : .download,
                result: results[index % results.count], failure: index % 5 == 1 ? [.checksumMismatch, .diskFull, .engineError][index % 3] : nil,
                totalBytes: index % 11 == 0 ? Int64.max / 4 : Int64(index) * 1_048_576, completedBytes: Int64(index) * 524_288,
                startedAt: base, endedAt: base.addingTimeInterval(Double(index) * 37), activeSeconds: index % 3 == 0 ? nil : Double(index % 90_000 + 1),
                host: long ? "a-very-long-host-name-for-a-mirror-\(index).cdn.downloads.example.com" : "mirror\(index % 9).example.org",
                folder: "/tmp/d", path: "/tmp/d/\(index)", dataTrashed: index % 13 == 0,
                removedAt: index % 4 == 0 ? base.addingTimeInterval(Double(index) * 40) : nil)
        }
    }

    /// 0 boş, 1 çok kayıt, 2 arama, 3 eşleşmesiz arama, 4 süzgeç, 5 geçmiş kapalı.
    static func runTransferHistory(language: String) -> Int32 {
        withLogModel(language: language) { model, settings in
            let many = historyEntries(count: TransferHistory.capacity)
            let cases: [(String, [TransferHistoryEntry], String, TransferHistoryFilter, Bool)] = [
                ("empty", [], "", .all, true), ("many", many, "", .all, true), ("search", many, "mirror3.example", .all, true),
                ("none", many, "no such name anywhere", .all, true), ("failed", many, "", .failed, true), ("off", many, "", .all, false),
            ]
            for (name, entries, query, filter, keeps) in cases {
                model.transferHistory = entries
                settings.keepTransferHistory = keeps
                let expected = TransferHistoryView.visibleEntries(entries, query: query, filter: filter,
                                                                  sortOrder: [KeyPathComparator(\.endedAt, order: .reverse)]).count
                let started = Date()
                let view = AnyView(TransferHistoryView(model: model, searchText: query, filter: filter).environment(settings))
                let code = runResizableWindow(view, minimum: CGSize(width: TransferHistoryView.minWidth, height: TransferHistoryView.minHeight),
                                              name: "\(language)-history-\(name)") { window in
                    guard let content = window.contentView else { return 9 }
                    let rows = tables(in: content).map(\.numberOfRows).max() ?? -1
                    if rows != expected {
                        FileHandle.standardError.write(Data("\(name): \(rows) rows, expected \(expected)\n".utf8))
                        return 10
                    }
                    return 0
                }
                if code != 0 { return code }
                let elapsed = Date().timeIntervalSince(started)
                if elapsed > 20 {
                    FileHandle.standardError.write(Data("\(name): layout took \(Int(elapsed)) s\n".utf8))
                    return 12
                }
            }
            return runPutBackRows(model: model, settings: settings, language: language)
        }
    }

    /// Madde 454: Geri Koy sunan satırlar (öğeleri sahte bir Çöp Sepeti klasöründe) seçiliyken pencere her boyutta düzenlenir
    /// ve araç çubuğunda adlı Geri Koy düğmesi görünür.
    static func runPutBackRows(model: AppModel, settings: AppSettings, language: String) -> Int32 {
        let trash = FileManager.default.temporaryDirectory.appendingPathComponent("DescarcatorPutBackLayout-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: trash) }
        var entries = historyEntries(count: 40)
        for index in entries.indices where index % 2 == 0 {
            let trashed = trash.appendingPathComponent("\(index).bin")
            FileManager.default.createFile(atPath: trashed.path, contents: Data([1]))
            entries[index].result = .removed
            entries[index].dataTrashed = true
            entries[index].trashedItems = [TrashedItem(original: "/tmp/d/\(index).bin", trashed: trashed.path)]
        }
        model.transferHistory = entries
        settings.keepTransferHistory = true
        // SwiftUI erişilebilirlik ağacını yalnızca bu anahtar açıkken kurar (`AccessibilityAudit.run`); bu alt süreç sonra kapanır.
        NSApp.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        let view = AnyView(TransferHistoryView(model: model, selection: [entries[0].id]).environment(settings))
        let putBack = settings.t(.transferHistoryPutBack)
        return runResizableWindow(view, minimum: CGSize(width: TransferHistoryView.minWidth, height: TransferHistoryView.minHeight),
                                  name: "\(language)-history-putBack") { window in
            guard let content = window.contentView else { return 9 }
            let rows = tables(in: content).map(\.numberOfRows).max() ?? -1
            if rows != entries.count {
                FileHandle.standardError.write(Data("putBack: \(rows) rows, expected \(entries.count)\n".utf8))
                return 10
            }
            let controls = AccessibilityAudit.audit(window).controls
            guard controls.contains(where: { $0.name == putBack }) else {
                let names = controls.map { "\($0.role):\($0.name):\($0.identifier)" }.joined(separator: ", ")
                FileHandle.standardError.write(Data("putBack: no button named \(putBack) among \(names)\n".utf8))
                return 13
            }
            return 0
        }
    }
}
