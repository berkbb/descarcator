// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Grup 11 düzenleri: kenar çubuğundaki etiketler (uzun adlarla), listenin sıralama şeridi, sık satırlar ve parça
/// çubukları ana pencerenin en küçük boyutunda ve daha geniş pencerelerde, Ayrıntılar açık ve kapalı; Ayarlar › Aktarımlar
/// (etiket grupları) ve Ayarlar › Torrentler (izleme klasörü, torrent dosyaları, bitiş işleri); Ayrıntılar'daki parça
/// çubuğu; etiket seçicili ekleme sayfaları. Her dil tek alt süreçte bütün durumları dener (reflexion episode 45).
@Suite struct TransferListLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func mainWindowWithLabelsSortingAndCompactRows(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runTransferListPresentation(language: language) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    /// 2 000 aktarım (ada göre sıralı, normal ve sık satırlar): tembel liste düzeni kısa sürer.
    @Test(arguments: ["tr", "en", "ro"])
    func manyTransfersStaySmooth(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runManyTransfers(language: language) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    @Test(arguments: ["tr", "en", "ro"])
    func settingsDetailsAndSheetsLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runTransferListPanels(language: language) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }
}

extension WindowLayoutHarness {
    static let longLabel = "Un nume de etichetă foarte lung pentru filmele din arhivă 2026"

    /// Satır örnekleri, etiketli (uzun etiket dahil) ve bitmemiş torrentte parça çubuğuyla.
    static func labelledTransfers() -> [Transfer] {
        var transfers = sampleRowTransfers()
        var bits = Data(repeating: 0, count: 50)
        for index in stride(from: 0, to: 50, by: 3) { bits[index] = 0xFF }
        let pieces = PieceSummary(pieces: bits.base64EncodedString(), pieceCount: 400)
        for index in transfers.indices {
            transfers[index].labels = index.isMultiple(of: 2) ? [longLabel, "Seriale"] : ["Muzică"]
            if transfers[index].engine == .transmission || index == 0 { transfers[index].pieces = pieces }
        }
        // Bitmemiş bir torrent (parça çubuğu görünür).
        var torrent = Transfer(id: TransferID(engine: .transmission, native: "parca"), name: "torrent-cu-bucăți.mkv",
                               status: .downloading, totalBytes: 6_553_600, completedBytes: 2_000_000, downloadSpeed: 1_000_000,
                               connections: 3, addedAt: Date(timeIntervalSince1970: 1_792_800_100), labels: [longLabel])
        torrent.pieces = pieces
        transfers.append(torrent)
        return transfers
    }

    /// Sık satırların her biri hücresine sığar (normal satırlar `transferRowsFit` ile ölçülür).
    static func compactRowsFit(_ window: NSWindow, transfers: [Transfer], model: AppModel, settings: AppSettings, width: Int) -> Int32? {
        guard let table = transferTable(in: window), table.numberOfRows == transfers.count,
              let cell = table.view(atColumn: 0, row: 0, makeIfNecessary: false) else {
            FileHandle.standardError.write(Data("no compact list at \(width)\n".utf8))
            return 20
        }
        for transfer in transfers {
            let row = NSHostingController(rootView: TransferCompactRow(transfer: transfer, model: model, settings: settings))
            let size = row.sizeThatFits(in: CGSize(width: cell.frame.width, height: .greatestFiniteMagnitude))
            guard size.width <= cell.frame.width + 0.5, size.height < 40 else {
                FileHandle.standardError.write(Data("compact \(transfer.status) needs \(size) in \(cell.frame.width) at \(width)\n".utf8))
                return 21
            }
        }
        return nil
    }

    /// Ana pencere: etiketli kenar çubuğu, sıralama şeridi, normal ve sık satırlar, Ayrıntılar açık ve kapalı, en küçük
    /// yükseklikte de. - Returns: 0 başarı; 7–9 satırlar (`transferRowsFit`); 20, 21 sık satırlar; 22 etiket kenar
    /// çubuğunda yok; 23 etiket seçimi listeyi süzmedi; 24 en küçük boyutta pencere büyüdü.
    static func runTransferListPresentation(language: String) -> Int32 {
        let transfers = labelledTransfers()
        return withMainWindow(language: language) { model, settings in
            model.injectForPreview(transfers)
            settings.labelGroups = [LabelGroup(name: longLabel, downloadFolder: "/Users/someone/Movies/a very long folder for films"),
                                    LabelGroup(name: "Gol")]
            settings.transferSort = TransferSort(key: .name, ascending: false)
            model.sidebarSelection = .filter(.all)
            model.selection = [transfers[0].id]
        } body: { window, model, settings in
            guard model.allLabels == ["Gol", "Muzică", "Seriale", longLabel] else { return 22 }
            // Kenar çubuğunda süzgeçlerin ardından Etiketler bölümü (başlık ve dört etiket) ve öbür bölümler.
            settle(window)
            guard let sidebar = sidebarTable(in: window),
                  sidebar.numberOfRows >= 1 + TransferFilter.alwaysShown.count + 1 + model.allLabels.count else {
                FileHandle.standardError.write(Data("sidebar rows: \(sidebarTable(in: window)?.numberOfRows ?? -1)\n".utf8))
                return 22
            }
            for inspector in [false, true] {
                model.isInspectorVisible = inspector
                for compact in [false, true] {
                    settings.compactRows = compact
                    for width in [860, 960, 1120, 1400] {
                        layOut(window, width: width)
                        layOut(window, width: width)
                        let code = compact ? compactRowsFit(window, transfers: transfers, model: model, settings: settings, width: width)
                            : transferRowsFit(window, transfers: transfers, model: model, settings: settings, width: width)
                        if let code { return code }
                    }
                    snapshot(window, name: "\(language)-group11-window-\(compact ? "compact" : "regular")\(inspector ? "-inspector" : "")")
                }
            }
            // En küçük pencere (860 × 520): içerik pencereyi büyütmez.
            settings.compactRows = false
            model.isInspectorVisible = true
            window.setContentSize(NSSize(width: MainWindowLayout.minWidth, height: MainWindowLayout.minHeight))
            settle(window)
            let size = window.contentLayoutRect.size
            guard size.width <= MainWindowLayout.minWidth + 1, size.height <= MainWindowLayout.minHeight + 1 else {
                FileHandle.standardError.write(Data("minimum window grew to \(size)\n".utf8))
                return 24
            }
            snapshot(window, name: "\(language)-group11-window-minimum")
            // Uzun adlı etiket seçilince yalnızca onun aktarımları; boşsa kendi boş hâli.
            model.sidebarSelection = .label(longLabel)
            layOut(window, width: 860)
            guard model.visibleTransfers.allSatisfy({ $0.labels.contains(longLabel) }), !model.visibleTransfers.isEmpty,
                  transferTable(in: window)?.numberOfRows == model.visibleTransfers.count else { return 23 }
            snapshot(window, name: "\(language)-group11-window-label")
            model.sidebarSelection = .label("Gol")
            layOut(window, width: 860)
            guard model.transferListEmptyState == .label("Gol") else { return 23 }
            snapshot(window, name: "\(language)-group11-window-label-empty")
            return 0
        }
    }

    /// 2 000 aktarım ada göre sıralı; düzen 20 saniyeden kısa sürer ve tablo bütün satırları bilir.
    static func runManyTransfers(language: String) -> Int32 {
        let base = labelledTransfers()
        let many = (0..<2_000).map { index -> Transfer in
            var transfer = base[index % base.count]
            transfer.id = TransferID(engine: transfer.engine, native: "many\(index)")
            transfer.name = "\(index % 97) \(transfer.name)"
            return transfer
        }
        return withMainWindow(language: language) { model, settings in
            model.injectForPreview(many)
            settings.transferSort = TransferSort(key: .name)
            model.sidebarSelection = .filter(.all)
        } body: { window, _, settings in
            for compact in [false, true] {
                settings.compactRows = compact
                let started = Date()
                for width in [860, 1120] { layOut(window, width: width) }
                let elapsed = Date().timeIntervalSince(started)
                guard transferTable(in: window)?.numberOfRows == many.count else { return 30 }
                guard elapsed < 20 else {
                    FileHandle.standardError.write(Data("layout of \(many.count) rows took \(Int(elapsed)) s\n".utf8))
                    return 31
                }
            }
            return 0
        }
    }

    /// Ayarlar › Aktarımlar (etiket grupları), Ayrıntılar'daki parça çubuğu ve etiket seçicili Bağlantı Ekle sayfası.
    static func runTransferListPanels(language: String) -> Int32 {
        withLogModel(language: language) { model, settings in
            settings.labelGroups = [LabelGroup(name: longLabel, downloadFolder: "/Users/someone/Library/Mobile Documents/a long folder/Films 2026"),
                                    LabelGroup(name: "Seriale"), LabelGroup(name: "Muzică", downloadFolder: "/Volumes/Arhivă/Muzică")]
            for width in [520, 600, 760] {
                let view = AnyView(TransferSettings().environment(model).environment(settings))
                let code = fitsWidth(view, width: width, name: "\(language)-settings-transfers-labels-\(width)")
                if code != 0 { return code }
            }
            // Ayarlar › Torrentler: uzun yollu izleme klasörü, izlenemiyor uyarısı, Çöp Sepeti seçeneği.
            settings.watchFolderPath = "/Users/someone/Library/Mobile Documents/com~apple~CloudDocs/a very long folder name/Torrent files to add"
            settings.trashAddedTorrentFiles = true
            for unavailable in [false, true] {
                model.watchFolderUnavailable = unavailable
                for width in [520, 600, 760] {
                    let view = AnyView(TorrentSettings().environment(model).environment(settings))
                    let code = fitsWidth(view, width: width, name: "\(language)-settings-torrent-files-\(unavailable)-\(width)")
                    if code != 0 { return code }
                }
            }
            // Ayrıntılar: parçalar ve bulunabilirlik, en dar ve en geniş denetçide.
            let transfer = labelledTransfers().last!
            var bits = Data(repeating: 0xF0, count: 50)
            bits[0] = 0
            let availability = (0..<400).map { $0 % 8 < 4 ? -1 : ($0 < 200 ? 0 : 3) }
            model.torrentDetails = [transfer.id: TorrentDetail(pieces: PieceSummary(pieces: bits.base64EncodedString(), pieceCount: 400,
                                                                                     availability: availability))]
            model.injectForPreview([transfer])
            model.selection = [transfer.id]
            for width in [Int(MainWindowLayout.inspector.min), Int(MainWindowLayout.inspector.max)] {
                let view = AnyView(TransferDetailContent(transfer: transfer).environment(model).environment(settings))
                let code = fitsWidth(view, width: width, minimumHeight: 200, name: "\(language)-detail-pieces-\(width)")
                if code != 0 { return code }
            }
            // Zaman çizelgesi (madde 107): her olay bir kez, en dar ve en geniş denetçide.
            var record = TransferRecord(id: transfer.id, name: transfer.name, status: transfer.status)
            record.timeline = TransferEvent.Kind.allCases.enumerated().map { index, kind in
                TransferEvent(kind, at: Date(timeIntervalSince1970: 1_792_800_000 + Double(index) * 3_700))
            }
            model.records[transfer.id] = record
            for width in [Int(MainWindowLayout.inspector.min), Int(MainWindowLayout.inspector.max)] {
                let view = AnyView(TransferDetailContent(transfer: transfer).environment(model).environment(settings))
                let code = fitsWidth(view, width: width, minimumHeight: 200, name: "\(language)-detail-timeline-\(width)")
                if code != 0 { return code }
            }
            model.records[transfer.id] = nil
            // Bağlantı Ekle: uzun adlı etiket seçili.
            let request = AddLinksRequest(text: "https://example.invalid/a.iso", directory: URL(fileURLWithPath: "/Users/someone/Downloads"),
                                          label: longLabel)
            let sheet = AnyView(AddLinksSheet(request: request).environment(model).environment(settings))
            return fitsWidth(sheet, width: 600, minimumHeight: 200, name: "\(language)-add-links-label")
        }
    }
}
