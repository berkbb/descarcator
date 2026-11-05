// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 447: macOS'un engellediği klasöre yazamayan satırlar ("macOS bu klasöre erişimi engelledi." ve Gizlilik Ayarlarını
/// Aç bağlantısı), uzun adlarla, normal ve sık satırlarda, Ayrıntılar açık ve kapalı, 860 noktalık en dar pencereden geniş
/// pencerelere. Her dil tek alt süreçte.
@Suite struct FolderPrivacyLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func blockedFolderRowsLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.runBlockedFolderRows(language: language) }
            exit(code)
        }
        NetworkLayoutTests.report(result)
    }
}

extension WindowLayoutHarness {
    /// Her motordan engellenen birer aktarım ve karşılaştırma için genel bir yazma hatası.
    static func blockedFolderTransfers() -> [Transfer] {
        let long = "Un nume foarte lung pentru o arhivă descărcată de pe un server îndepărtat (copie de rezervă, octombrie 2026).tar.gz"
        let items: [(EngineKind, String, TransferNote?)] = [
            (.aria2, "Failed to open the file /Users/test/Desktop/\(long), cause: Operation not permitted", .blockedByMacOS),
            (.transmission, "Couldn't get 'disc.iso': Permission denied (13)", .blockedByMacOS),
            (.rclone, "open /Volumes/Arhiva/Filme/film.mkv.1a2b3c4d.partial: operation not permitted", .blockedByMacOS),
            (.aria2, "Failed to open the file /Users/test/Kilitli/a.bin, cause: Permission denied", nil),
        ]
        return items.enumerated().map { index, item in
            Transfer(id: TransferID(engine: item.0, native: "p\(index)"), name: index.isMultiple(of: 2) ? long : "disc-\(index).iso",
                     status: .failed, totalBytes: 6_100_000_000, completedBytes: 2_450_000_000, errorMessage: item.1, noteKey: item.2,
                     addedAt: Date(timeIntervalSince1970: 1_792_800_000 + Double(index)), diskProblem: .writeFailed)
        }
    }

    /// - Returns: 0 başarı; 7–9 satırlar (`transferRowsFit`); 20, 21 sık satırlar; 40 metinler eksik; 41 bağlantı satırda
    ///   kısalır; 42 bağlantı satırı yok ya da genel hatada var.
    static func runBlockedFolderRows(language: String) -> Int32 {
        let transfers = blockedFolderTransfers()
        return withMainWindow(language: language) { model, _ in
            model.injectForPreview(transfers)
            model.selection = [transfers[0].id]
        } body: { window, model, settings in
            settle(window)
            let link = settings.t(.openPrivacySettings)
            let note = settings.note(.blockedByMacOS)
            let help = settings.t(.blockedByMacOSHelp)
            guard ![link, note, help].contains(where: { $0.isEmpty || $0.hasPrefix("open") || $0.hasPrefix("note") || $0.hasPrefix("blocked") }) else {
                FileHandle.standardError.write(Data("strings: \(link) / \(note) / \(help)\n".utf8))
                return 40
            }
            let linkWidth = NSHostingController(rootView: Text(link).font(.caption).fixedSize())
                .sizeThatFits(in: CGSize(width: 10_000, height: 100)).width
            for inspector in [false, true] {
                model.isInspectorVisible = inspector
                for compact in [false, true] {
                    settings.compactRows = compact
                    for width in [860, 1000, 1400] {
                        layOut(window, width: width)
                        layOut(window, width: width)
                        let code = compact ? compactRowsFit(window, transfers: transfers, model: model, settings: settings, width: width)
                            : transferRowsFit(window, transfers: transfers, model: model, settings: settings, width: width)
                        if let code { return code }
                        guard !compact, let cell = transferTable(in: window)?.view(atColumn: 0, row: 0, makeIfNecessary: false) else { continue }
                        // Bağlantı satırın metin sütununa tam sığar: simge (34 + 12) ve üç düğme (3 × 22 + 2 × 2, 12 aralık) dışında.
                        let column = cell.frame.width - 46 - 70 - 12
                        guard linkWidth <= column else {
                            FileHandle.standardError.write(Data("link \(linkWidth) > \(column) at \(width)\n".utf8))
                            return 41
                        }
                        // Engellenen satırda not motorun iletisinin yerindedir ve altında bir bağlantı satırı vardır: aynı metni
                        // ileti olarak gösteren genel hata satırından bir satır uzundur (bağlantı yoksa ya da not sarılırsa değil).
                        for transfer in transfers where transfer.noteKey == .blockedByMacOS {
                            var plain = transfer
                            plain.noteKey = nil
                            plain.errorMessage = note
                            let blocked = rowHeight(transfer, model: model, settings: settings, width: cell.frame.width)
                            let generic = rowHeight(plain, model: model, settings: settings, width: cell.frame.width)
                            guard blocked >= generic + 8, blocked <= generic + 24 else {
                                FileHandle.standardError.write(Data("blocked row \(blocked) vs generic \(generic) at \(width)\n".utf8))
                                return 42
                            }
                        }
                    }
                    snapshot(window, name: "\(language)-blocked-folder-rows\(compact ? "-compact" : "")\(inspector ? "-inspector" : "")")
                }
            }
            settings.compactRows = false
            return 0
        }
    }

    private static func rowHeight(_ transfer: Transfer, model: AppModel, settings: AppSettings, width: CGFloat) -> CGFloat {
        NSHostingController(rootView: TransferRow(transfer: transfer, model: model, settings: settings))
            .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }
}
