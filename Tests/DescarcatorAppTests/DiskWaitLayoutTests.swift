// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 67: diski bekleyen satırlar ("“<ad>” diski bekleniyor", "Boş alan bekleniyor (gereken …, boş …)", madde 270'in
/// "… daha gerekiyor" metni), kenar çubuğundaki "Disk Bekleyenler" süzgeci ve Ayrıntılar'daki bekleme satırı; uzun birim ve
/// aktarım adlarıyla, normal ve sık satırlarda, Ayrıntılar açık ve kapalı, 860 noktalık en dar pencereden geniş pencerelere.
/// Her dil tek alt süreçte.
@Suite struct DiskWaitLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func waitingRowsSidebarAndDetailsLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runDiskWaitRows(language: language) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }
}

extension WindowLayoutHarness {
    /// Diski bekleyen satırlar: diski takılı olmayan (uzun adlı birim), yeri yetmeyen (boyutu bilinen ve bilinmeyen) ve
    /// beklerken duraklatılan aktarımlar, her motordan.
    static func diskWaitTransfers() -> [Transfer] {
        let long = "Un nume foarte lung pentru o arhivă descărcată de pe un server îndepărtat (copie de rezervă, octombrie 2026).tar.gz"
        let usb = DiskVolume(mountPath: "/Volumes/Disc extern pentru copii de rezervă și filme 2026", name: "Disc extern pentru copii de rezervă și filme 2026",
                             uuid: "A1B2")
        let small = DiskVolume(mountPath: "/Volumes/USB", name: "USB", uuid: "C3D4")
        let waits: [(EngineKind, DiskWait?)] = [
            (.aria2, DiskWait(reason: .diskMissing, volume: usb)),
            (.transmission, DiskWait(reason: .diskMissing, volume: small)),
            (.rclone, DiskWait(reason: .notEnoughSpace, volume: small, needed: 3_650_000_000_000, available: 1_250_000_000_000)),
            (.aria2, DiskWait(reason: .notEnoughSpace, volume: usb, needed: nil, available: 412_000_000)),
            // Madde 270: birim yer bildirdiği hâlde yazmadı; satır beklenen artışı, ipucu ve Ayrıntılar nedenini söyler.
            (.transmission, DiskWait(reason: .notEnoughSpace, volume: usb, needed: 2_000_000_000, available: 50_000_000_000,
                                     freeAtFailure: 50_000_000_000, freeToResume: 52_000_000_000)),
            (.transmission, nil),
        ]
        return waits.enumerated().map { index, item in
            var transfer = Transfer(id: TransferID(engine: item.0, native: "w\(index)"), name: index.isMultiple(of: 2) ? long : "disc-\(index).iso",
                                    status: item.1 == nil ? .paused : .waitingForDisk, totalBytes: 6_100_000_000, completedBytes: 2_450_000_000,
                                    addedAt: Date(timeIntervalSince1970: 1_792_800_000 + Double(index)), diskWait: item.1)
            if item.1 == nil { transfer.noteKey = .pausedWhileWaitingForDisk }
            return transfer
        }
    }

    /// - Returns: 0 başarı; 7–9 satırlar (`transferRowsFit`); 20, 21 sık satırlar; 30 kenar çubuğunda "Disk Bekleyenler"
    ///   yok; 31 bekleme metni satırda yok; 32 Ayrıntılar sığmıyor.
    static func runDiskWaitRows(language: String) -> Int32 {
        let transfers = diskWaitTransfers()
        return withMainWindow(language: language) { model, _ in
            model.injectForPreview(transfers)
            model.sidebarSelection = .filter(.waitingForDisk)
            model.selection = [transfers[0].id]
        } body: { window, model, settings in
            settle(window)
            // Kenar çubuğu: altı süzgeç ve "Disk Bekleyenler" (bekleyen aktarım varken).
            guard model.sidebarFilters == TransferFilter.allCases, let sidebar = sidebarTable(in: window),
                  sidebar.numberOfRows >= 1 + TransferFilter.allCases.count else {
                FileHandle.standardError.write(Data("sidebar rows: \(sidebarTable(in: window)?.numberOfRows ?? -1)\n".utf8))
                return 30
            }
            let visible = transfers.filter { $0.status == .waitingForDisk }
            guard model.visibleTransfers.map(\.id) == visible.map(\.id) else { return 30 }
            // Her bekleme metni dilin kendi metnidir ve birimin adını (ya da boyutları) taşır.
            for transfer in visible {
                let text = settings.diskWait(transfer.diskWait!)
                guard !text.isEmpty, text.contains(transfer.diskWait!.reason == .diskMissing ? OpenSafety.visibleName(transfer.diskWait!.volume.name)
                                                   : settings.bytes(transfer.diskWait!.available ?? 0)) else {
                    FileHandle.standardError.write(Data("wait text \(text)\n".utf8))
                    return 31
                }
                if let more = transfer.diskWait!.growthStillNeeded,
                   !text.contains(settings.bytes(more)) || settings.diskWaitHelp(transfer.diskWait!) == settings.t(.diskWaitHelp) {
                    FileHandle.standardError.write(Data("growth text \(text)\n".utf8))
                    return 31
                }
            }
            model.sidebarSelection = .filter(.all)
            for inspector in [false, true] {
                model.isInspectorVisible = inspector
                for compact in [false, true] {
                    settings.compactRows = compact
                    for width in [860, 900, 1000, 1120, 1400, 1800] {
                        layOut(window, width: width)
                        layOut(window, width: width)
                        let code = compact ? compactRowsFit(window, transfers: transfers, model: model, settings: settings, width: width)
                            : transferRowsFit(window, transfers: transfers, model: model, settings: settings, width: width)
                        if let code { return code }
                    }
                    snapshot(window, name: "\(language)-diskwait-rows\(compact ? "-compact" : "")\(inspector ? "-inspector" : "")")
                }
            }
            settings.compactRows = false
            // Ayrıntılar: bekleme satırı, en dar ayrıntı genişliğinde.
            for transfer in visible {
                model.selection = [transfer.id]
                let detail = AnyView(TransferDetailContent(transfer: transfer).environment(model).environment(settings))
                if fitsWidth(detail, width: Int(MainWindowLayout.inspector.min), minimumHeight: 100,
                             name: "\(language)-diskwait-detail-\(transfer.id.native)") != 0 { return 32 }
            }
            return 0
        }
    }
}
