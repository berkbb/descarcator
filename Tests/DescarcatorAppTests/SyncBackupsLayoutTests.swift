// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

extension WindowLayoutTests {
    /// Yedeklere Göz At sayfası (madde 104): yedeğin uzun dosya listesi, arama sonuçları, bir dosyanın sürümleri ve iki
    /// yedeğin karşılaştırması gerçek yedek klasörlerinden okunur. Her dilde eşitleme sayfasının ekran yüksekliklerinde ve
    /// pencere genişliklerinde istisnasız düzenlenir, ekrana sığar, sabit genişliğini aşmaz ve okunan satırlar görünür.
    /// Her dil tek alt süreçte (reflexion episode 45).
    @Test(arguments: ["tr", "en", "ro"])
    func syncBackupsSheetFitsSmallScreens(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(90)
            let code = await MainActor.run {
                WindowLayoutHarness.firstFailure([560, 640, 760].flatMap { height in
                    WindowLayoutHarness.SyncBackupsCase.allCases.map { state in
                        ("\(height) \(state)", {
                            WindowLayoutHarness.runSyncBackupsSheet(language: language, state: state, screenHeight: CGFloat(height),
                                                                    widths: [860, 1120])
                        })
                    }
                })
            }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }
}

extension WindowLayoutHarness {
    enum SyncBackupsCase: String, CaseIterable, Sendable {
        case browse
        case search
        case versions
        case compare
        /// Madde 501: sunucudaki yedekler (Bu Mac / Sunucu seçicisi).
        case serverBrowse
    }

    /// Yedeklere Göz At sayfası açık ana pencere. - Returns: 0 başarı; 3 sayfa açılmadı; 4 sayfa ekrandan yüksek; 5 yedekler okunmadı; 6 sayfa
    /// sabit genişliğinden geniş; 7 okunan liste görünmedi ya da sayfadan geniş; 8 Yerine Koy balonunun Geri Al düğmesi sayfada
    /// değil (madde 501).
    static func runSyncBackupsSheet(language: String, state: SyncBackupsCase, screenHeight: CGFloat, widths: [Int]) -> Int32 {
        _ = NSApplication.shared
        NSApp.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        let long = "/Users/someone/Library/Mobile Documents/com~apple~CloudDocs/Projects/A very long project folder name that keeps going"
        let pair = SyncPair(localPath: long, remote: "a server connection with a rather long name",
                            remotePath: "public_html/wp-content/uploads/2026", mode: .twoWay)
        let name = "wp-content/uploads/2026/10/a rather long file name for the backup browser that keeps going"
        return withMainWindow(language: language, sheetScreenHeight: screenHeight) { model, _ in
            model.syncPairs = [pair]
            model.sidebarSelection = .filter(.all)
            let backups = model.syncBackups(pair.id)
            for (index, stamp) in ["2026-10-25 08.00.00.000", "2026-10-26 17.33.00.123", "2026-10-27 09.00.00.000"].enumerated() {
                for file in 0..<(index == 2 ? 300 : 40) {
                    let url = backups.appendingPathComponent(stamp).appendingPathComponent("\(name) \(file + index).jpg")
                    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? Data(repeating: 1, count: file + index).write(to: url)
                }
            }
        } body: { window, model, settings in
            // Yedekler gerçek klasörlerden okunur; düzen testi ana iş parçacığını tuttuğu için okunanlar sayfaya önceden verilir.
            let backups = SyncBackupBrowser.backups(in: model.syncBackups(pair.id))
            guard backups.count == 3 else { return 5 }
            var request = SyncBackupsRequest(pairID: pair.id)
            var preview = SyncBackupsPreview(backups: backups)
            switch state {
            case .browse:
                preview.listing = SyncBackupBrowser.files(in: backups[0])
                // Madde 501: Yerine Koy'un Geri Al düğmeli balonu sayfanın içinde gösterilir.
                model.toast = Toast(message: settings.t(.versionsRestored, "\(name) 20.jpg"), systemImage: "clock.arrow.circlepath",
                                    revealURL: URL(fileURLWithPath: long), putBack: [TrashedItem(original: long + "/a", trashed: "/t/a")])
            case .search:
                request.query = "GOİNG 4"
                preview.results = SyncBackupBrowser.search(request.query, in: backups)
            case .versions:
                request.versionsPath = "\(name) 20.jpg"
                preview.versions = SyncBackupBrowser.versions(of: "\(name) 20.jpg", in: backups)
            case .compare:
                request.mode = .compare
                preview.difference = SyncBackupBrowser.compare(backups[1], backups[0])
            case .serverBrowse:
                // Sunucudaki yedekler: tarayıcının özyinelemeli listesinin biçimi (yollar bağlantının köküne göre).
                let folder = RemotePath.join(pair.remotePath, FolderSync.backupFolderName)
                let entries = backups.map { RemoteEntry(path: folder + "/" + $0.name, name: $0.name, size: nil, modified: nil, isDirectory: true) }
                    + (0..<200).map { RemoteEntry(path: "\(folder)/\(backups[0].name)/\(name) \($0).jpg", name: "\(name) \($0).jpg",
                                                  size: Int64($0), modified: Date(timeIntervalSince1970: 1_790_000_000), isDirectory: false) }
                let server = SyncBackupBrowser.ServerBackups(entries: entries, folder: folder)
                request.source = .server
                preview.server = server
                preview.listing = server.files(in: server.backups[0])
            }
            guard preview.listing?.files.count ?? preview.results?.hits.count ?? preview.versions?.count
                    ?? preview.difference?.addedCount ?? 0 > 0 else { return 5 }
            request.preview = preview
            model.syncBackupsRequest = request
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))
            guard let sheet = window.attachedSheet else { return 3 }
            for width in widths { layOut(window, width: width) }
            guard sheet.frame.height <= screenHeight else {
                FileHandle.standardError.write(Data("backups sheet \(Int(sheet.frame.height)) > screen \(Int(screenHeight))\n".utf8))
                return 4
            }
            let host = NSHostingController(rootView: SyncBackupsSheet(request: request).environment(model).environment(settings)
                .environment(\.sheetScreenHeight, screenHeight))
            let size = host.sizeThatFits(in: CGSize(width: SyncBackupsSheet.width, height: .greatestFiniteMagnitude))
            guard sheet.frame.width <= SyncBackupsSheet.width + 1, size.width <= SyncBackupsSheet.width + 0.5 else {
                FileHandle.standardError.write(Data("backups sheet \(sheet.frame.width), content \(size.width)\n".utf8))
                return 6
            }
            // Okunan liste sayfanın içinde (tablolar `AccessibilityAudit.walk`'ta atlanır: liste kimliğiyle aranır).
            let identifier = switch state {
            case .browse, .serverBrowse: "descarcator.syncBackups.files"
            case .search: "descarcator.syncBackups.results"
            case .versions: "descarcator.syncBackups.versions"
            case .compare: "descarcator.syncBackups.compare"
            }
            var list: NSObject?
            for _ in 0..<40 where list == nil {
                sheet.layoutIfNeeded()
                sheet.displayIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                list = accessibilityElement(identifier, in: sheet.contentView as Any)
            }
            if let directory = ProcessInfo.processInfo.environment["DESCARCATOR_SNAPSHOT_DIR"], let view = sheet.contentView,
               let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory)
                    .appendingPathComponent("\(language)-sync-backups-\(state.rawValue)-\(Int(screenHeight)).png"))
            }
            let listWidth = (list?.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue.width ?? .infinity
            guard list != nil, listWidth <= SyncBackupsSheet.width else {
                FileHandle.standardError.write(Data("backups sheet list \(state): \(list != nil), \(listWidth)\n".utf8))
                return 7
            }
            if state == .browse {
                let undo = accessibilityElement("descarcator.toast.undo", in: sheet.contentView as Any)
                let frame = (undo?.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue ?? .null
                guard !frame.isNull, sheet.frame.insetBy(dx: -0.5, dy: -0.5).contains(frame) else {
                    FileHandle.standardError.write(Data("backups sheet toast undo \(frame) outside \(sheet.frame)\n".utf8))
                    return 8
                }
                model.toast = nil
            }
            model.closeSyncBackups()
            return 0
        }
    }

    /// Kimliği verilen erişilebilirlik öğesi (tablolar da aranır).
    static func accessibilityElement(_ identifier: String, in element: Any, depth: Int = 0) -> NSObject? {
        guard depth < 60, let object = element as? NSObject, object.responds(to: NSSelectorFromString("accessibilityChildren")) else { return nil }
        if object.responds(to: NSSelectorFromString("accessibilityIdentifier")),
           object.value(forKey: "accessibilityIdentifier") as? String == identifier { return object }
        for child in (object.value(forKey: "accessibilityChildren") as? [Any]) ?? [] {
            if let found = accessibilityElement(identifier, in: child, depth: depth + 1) { return found }
        }
        return nil
    }
}
