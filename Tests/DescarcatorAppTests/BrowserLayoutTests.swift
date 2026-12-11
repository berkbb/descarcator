// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Uzak tarayıcının grup 8 durumları (arama, gizli öğeler, alt klasörlerde arama, bilgi paneli, geri/ileri) gerçek bir
/// AppKit penceresinde, araç çubuğuyla, her pencere genişliğinde istisnasız düzenlenir. Her dil tek alt süreçte bütün
/// durumları dener ve `LayoutProcessSlots`'tan yer alır (reflexion episode 45).
extension WindowLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func browserNavigationStatesLayOut(language: String) async {
        let widths = Self.widths
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String, widths = widths as [Int]] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run {
                WindowLayoutHarness.firstFailure(WindowLayoutHarness.BrowserState.allCases.map { state in
                    ("\(state)", { WindowLayoutHarness.runBrowserState(language: language, state: state, widths: widths) })
                })
            }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    /// Sunucu işi bitince liste canlandırılmaz (madde 534'ün düzeltmesi): ilerleme kartının canlandırması listeyi de kapsayınca
    /// silinen satırlar canlandırılarak kalkıyor ve tablonun şeritli arka planı bozuluyordu (1.2.5'in ilk derlemesi; ölçüldü: tablonun
    /// katmanlarında 7 canlandırma, düzeltmeyle 0).
    @Test func theListIsNotAnimatedWhenAServerJobEnds() async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) {
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runRowsRemovedWhenAJobEnds() }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }
}

extension WindowLayoutTests {
    /// Ayarlar › Aktarımlar'daki atlanan dosyalar (madde 40): uzun ve geçersiz desenlerle, Ayarlar penceresinin genişliğinde
    /// (600 nk) ve çevresinde istisnasız düzenlenir ve genişliği aşmaz. Her dil tek alt süreçte.
    @Test(arguments: ["tr", "en", "ro"])
    func transferSettingsWithExclusionsLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runTransferSettings(language: language, widths: [520, 600, 760]) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }
}

extension WindowLayoutTests {
    /// Klasör eşitleme sayfası (madde 31): her yön, uzun bir karşılaştırma listesi, uzun hata ve karşılaştırılıyor hâli;
    /// kenar çubuğunda her durumda eşitleme çiftleri. Her dilde küçük ekran yüksekliklerinde ve birkaç pencere genişliğinde
    /// istisnasız düzenlenir, ekrana sığar ve sabit genişliğini aşmaz. Her dil tek alt süreçte (reflexion episode 45).
    @Test(arguments: ["tr", "en", "ro"])
    func syncSheetFitsSmallScreens(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run {
                WindowLayoutHarness.firstFailure([560, 640, 760].flatMap { height in
                    WindowLayoutHarness.SyncSheetCase.allCases.map { state in
                        ("\(height) \(state)", {
                            WindowLayoutHarness.runSyncSheet(language: language, state: state, screenHeight: CGFloat(height),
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
    enum SyncSheetCase: String, CaseIterable, Sendable {
        /// Yeni iki yönlü çift (taban çizgisi notu), uzun bir karşılaştırma listesiyle.
        case twoWayPlan
        /// Mac'ten sunucuya, uzun bir hata.
        case uploadFailed
        /// Sunucudan Mac'e, karşılaştırılıyor.
        case downloadComparing
    }

    /// Eşitleme sayfası açık ana pencere. - Returns: 0 başarı; 3 sayfa açılmadı; 4 sayfa ekrandan yüksek; 6 sayfa sabit
    /// genişliğinden geniş; 7 "Bu disk takılınca eşitle" (madde 99) sayfada yok ya da sayfadan geniş; 8 "Yeniden Sor" (madde 478)
    /// hatırlanan yanıtta yok, sayfadan geniş ya da hatırlanmayan yanıtta var.
    static func runSyncSheet(language: String, state: SyncSheetCase, screenHeight: CGFloat, widths: [Int]) -> Int32 {
        // Madde 99'un seçeneği erişilebilirlik ağacında aranır (ağaç yalnızca bu anahtar açıkken kurulur; alt süreç biter).
        _ = NSApplication.shared
        NSApp.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        let remote = RemoteConnection(name: "a server connection with a rather long name", type: "sftp")
        let long = "/Users/someone/Library/Mobile Documents/com~apple~CloudDocs/Projects/A very long project folder name that keeps going"
        return withMainWindow(language: language, sheetScreenHeight: screenHeight) { model, _ in
            model.remotesForPreview([remote])
            let modes: [SyncMode] = [.upload, .download, .twoWay]
            model.syncPairs = modes.enumerated().map { index, mode in
                var pair = SyncPair(localPath: long + " \(index)", remote: remote.name, remotePath: "public_html/wp-content/uploads/2026", mode: mode)
                pair.confirmed = index != 2
                pair.lastRun = Date(timeIntervalSince1970: 1_792_950_000)
                pair.lastSummary = SyncSummary(copied: 1_234, backedUp: 56, conflicts: 7)
                if index == 1 { pair.lastError = "a long error message from rclone that explains why the sync stopped and what to do" }
                return pair
            }
            model.sidebarSelection = .filter(.all)
        } body: { window, model, settings in
            var draft = SyncPair(localPath: long, remote: remote.name, remotePath: "public_html/wp-content/themes/a theme with a long name",
                                 mode: state == .twoWayPlan ? .twoWay : state == .uploadFailed ? .upload : .download, intervalMinutes: 360)
            draft.maxDeletePercent = 50
            // Madde 478: düzenlenen kayıtlı çiftte "Dışarıda Bırak" hatırlanmış ("Yeniden Sor" satırı).
            if state == .uploadFailed {
                model.syncPairs[0].iCloudOnly = .leaveOut
                draft.id = model.syncPairs[0].id
            }
            var request = SyncPairRequest(draft: draft, isNew: state == .twoWayPlan)
            switch state {
            case .twoWayPlan:
                let actions = SyncPlan.Action.allCases
                let items = (0..<300).map { index in
                    SyncPlan.Item(action: actions[index % actions.count],
                                  path: "wp-content/uploads/2026/10/a rather long file name for the comparison list \(index).jpg")
                }
                request.plan = .done(SyncPlan(items: items))
                request.comparedDraft = draft
            case .uploadFailed:
                request.plan = .failed(settings.t(.syncErrorTooManyDeletes, 50) + "\n" + String(repeating: "ERROR : a long rclone line ", count: 8))
            case .downloadComparing:
                request.plan = .comparing
            }
            model.syncPairRequest = request
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            guard let sheet = window.attachedSheet else { return 3 }
            for width in widths { layOut(window, width: width) }
            guard sheet.frame.height <= screenHeight else {
                FileHandle.standardError.write(Data("sync sheet \(Int(sheet.frame.height)) > screen \(Int(screenHeight))\n".utf8))
                return 4
            }
            let host = NSHostingController(rootView: SyncPairSheet().environment(model).environment(settings)
                .environment(\.sheetScreenHeight, screenHeight))
            let size = host.sizeThatFits(in: CGSize(width: SyncPairSheet.width, height: .greatestFiniteMagnitude))
            guard sheet.frame.width <= SyncPairSheet.width + 1, size.width <= SyncPairSheet.width + 0.5 else {
                FileHandle.standardError.write(Data("sync sheet \(sheet.frame.width), content \(size.width)\n".utf8))
                return 6
            }
            if screenHeight >= 760 {
                var toggle: AccessibilityAudit.Control?
                var askAgain: AccessibilityAudit.Control?
                for _ in 0..<12 where toggle == nil || (state == .uploadFailed && askAgain == nil) {
                    sheet.layoutIfNeeded()
                    sheet.displayIfNeeded()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
                    let audit = AccessibilityAudit.Audit()
                    AccessibilityAudit.walk(sheet.contentView as Any, depth: 0, into: audit)
                    toggle = audit.controls.first { $0.identifier == "descarcator.sync.runOnDiskConnect" }
                    askAgain = audit.controls.first { $0.identifier == "descarcator.sync.iCloudAskAgain" }
                }
                guard let toggle, toggle.width <= Double(SyncPairSheet.width), toggle.name.contains(settings.t(.syncRunOnDiskConnect)) else {
                    FileHandle.standardError.write(Data("sync sheet toggle \(String(describing: toggle))\n".utf8))
                    return 7
                }
                // Madde 478: "Yeniden Sor" yalnızca hatırlanan yanıtta, sayfanın içinde.
                if (state == .uploadFailed) != (askAgain != nil)
                    || askAgain.map({ $0.width <= Double(SyncPairSheet.width) && $0.name.contains(settings.t(.syncICloudAskAgain)) }) == false {
                    FileHandle.standardError.write(Data("sync sheet ask again \(String(describing: askAgain))\n".utf8))
                    return 8
                }
            }
            snapshot(window, name: "\(language)-sync-sheet-\(state.rawValue)-\(Int(screenHeight))")
            if let directory = ProcessInfo.processInfo.environment["DESCARCATOR_SNAPSHOT_DIR"], let view = sheet.contentView,
               let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory)
                    .appendingPathComponent("\(language)-sync-sheet-only-\(state.rawValue)-\(Int(screenHeight)).png"))
            }
            return 0
        }
    }

    /// Ayarlar › Aktarımlar, atlanan dosyalar bölümüyle (uzun desenler, iki geçersiz satır). - Returns: 0 başarı; 2 ayarlar;
    /// 6 genişliği aştı.
    static func runTransferSettings(language: String, widths: [Int]) -> Int32 {
        guard let store = try? TestDefaults("DescarcatorLayout") else { return 2 }
        let defaults = store.defaults
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        settings.downloadDirectory = URL(fileURLWithPath: "/Users/someone/Library/Mobile Documents/a very long download folder name/Downloads")
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")))
        let extra = ["a/very/long/path/pattern/that/goes/on/and/on/and/on/and/on/*.tmp", "{broken",
                     "[also broken with a long name that keeps going and going"]
        let text = (TransferExclusions.defaultPatterns + extra).joined(separator: "\n")
        _ = NSApplication.shared
        for width in widths {
            let controller = NSHostingController(rootView: VStack(spacing: 0) {
                TransferSettings()
                Form { ExclusionsSection(settings: settings, previewText: text) }.formStyle(.grouped)
            }
            .environment(model).environment(settings).frame(width: CGFloat(width)))
            let window = OffscreenWindow(contentViewController: controller)
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
            window.setContentSize(NSSize(width: width, height: 1_000))
            window.orderFrontRegardless()
            for _ in 0..<3 {
                window.layoutIfNeeded()
                window.displayIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            }
            let fits = window.frame.width <= CGFloat(width) + 1 && controller.view.fittingSize.height > 300
            if let directory = ProcessInfo.processInfo.environment["DESCARCATOR_SNAPSHOT_DIR"], let content = window.contentView,
               let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                content.cacheDisplay(in: content.bounds, to: rep)
                try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory)
                    .appendingPathComponent("\(language)-transfer-settings-\(width).png"))
            }
            window.close()
            guard fits else {
                FileHandle.standardError.write(Data("transfer settings \(Int(window.frame.width)) for \(width)\n".utf8))
                return 6
            }
        }
        return 0
    }

    /// Tarayıcının grup 8 durumları.
    enum BrowserState: String, CaseIterable, Sendable {
        /// Arama klasörü süzüyor (uzun bir sorgu).
        case filtered
        /// Arama hiçbir öğeyle eşleşmedi ("Aramayı Temizle").
        case noMatches
        /// Klasörde yalnızca gizli öğeler var.
        case onlyHidden
        /// Alt klasörlerde arama sürüyor.
        case searchingSubfolders
        /// Alt klasörlerde aramanın sınırlı sonuçları (uzun yollar ve "ilk … sonuç" notu).
        case subfolderResults
        /// Geri ve İleri etkin (madde 34), ayrıntılar açık değil.
        case history
        /// Ayrıntılar açık: tek dosyanın bilgisi (izinler, sahip, uzun MIME türü, bütün özetler).
        case infoFile
        /// Ayrıntılar açık: özetler hesaplanıyor; hata notu.
        case infoComputing
        /// Ayrıntılar açık: özetsiz sunucu ("İndirerek SHA-256 Hesapla") ve uzun bir hata.
        case infoDownloadHash
        /// Ayrıntılar açık: birden çok öğe ve hiç seçim yok.
        case infoMultiple
        case infoNoSelection
        /// Sunucu işleri sürüyor (madde 534): ilerleme kartında uzun adlı bir silme (kaçıncı öğe, silinen dosyalar) ve bir taşıma.
        case working

        var showsInspector: Bool { rawValue.hasPrefix("info") }
    }

    static let longFolder = "public_html/wp-content/uploads/2026/10/an extremely long folder name that keeps going and going"

    /// Tarayıcı bu durumdayken pencere her genişlikte düzenlenir. - Returns: 0 başarı; 5 tarayıcı tablosu bulunamadı;
    /// 20 pencere istenen genişlikte kalmadı.
    static func runBrowserState(language: String, state: BrowserState, widths: [Int]) -> Int32 {
        let remote = RemoteConnection(name: "a connection with a rather long name for the toolbar", type: "sftp")
        return withMainWindow(language: language) { model, settings in
            model.remotesForPreview([remote])
            var entries = (0..<12).map { index in
                RemoteEntry(path: "\(longFolder)/Belge \(index).pdf", name: "Belge \(index).pdf", size: 1_000_000,
                            modified: Date(timeIntervalSince1970: 1_792_900_000), isDirectory: false, mimeType: "application/pdf")
            }
            entries.append(RemoteEntry(path: "\(longFolder)/.htaccess", name: ".htaccess", size: 120, modified: nil, isDirectory: false))
            model.mainBrowser.browser = RemoteBrowserState(remote: remote, path: longFolder, entries: entries)
            model.sidebarSelection = .remote(remote.name)
            model.isInspectorVisible = state.showsInspector
            switch state {
            case .infoFile, .infoComputing, .infoDownloadHash: model.mainBrowser.selection = [entries[3].id]
            case .infoMultiple: model.mainBrowser.selection = Set(entries.prefix(5).map(\.id))
            default: break
            }
            switch state {
            case .filtered:
                model.mainBrowser.query = "Belge 1"
            case .noMatches:
                model.mainBrowser.query = "a search that matches nothing at all in this folder, written out at length"
            case .onlyHidden:
                model.mainBrowser.browser?.entries = [entries.last!]
                settings.browserShowsHiddenFiles = false
            case .searchingSubfolders:
                model.mainBrowser.searchesSubfolders = true
                model.mainBrowser.query = "logo"
                model.mainBrowser.search = .searching(path: longFolder, query: "logo")
            case .subfolderResults:
                model.mainBrowser.searchesSubfolders = true
                model.mainBrowser.query = "logo"
                let results = (0..<40).map { index in
                    RemoteEntry(path: "\(longFolder)/themes/a theme with a long name/assets/images/\(index)/logo-\(index).png",
                                name: "logo-\(index).png", size: 2_048, modified: nil, isDirectory: false)
                }
                model.mainBrowser.search = .done(path: longFolder, query: "logo", results: results, truncated: true)
            case .working:
                let deleting = BrowserActivity(kind: .deleting, total: 12, item: "an extremely long folder name that keeps going and going and going")
                deleting.done = 3
                deleting.files = 123_456
                model.mainBrowser.activities = [deleting, BrowserActivity(kind: .moving, total: 1, item: "Belge 4.pdf")]
            case .history:
                model.mainBrowser.browser?.back = ["", "public_html", "public_html/wp-content"]
                model.mainBrowser.browser?.forward = ["public_html/wp-content/uploads/2026/10/an extremely long folder name/deeper"]
            default:
                break
            }
        } body: { window, model, settings in
            settle(window)
            guard let content = window.contentView,
                  RemoteDragOut.browserTable(in: content, columnTitles: RemoteDragOut.columnTitles(settings)) != nil else { return 5 }
            // Görünümün okuması (rclone yok) bittikten sonra panelin durumu örnek verilerle kurulur.
            if let entry = model.mainBrowser.selectedEntries.first, model.mainBrowser.selection.count == 1 {
                model.mainBrowser.remoteInfo = sampleInfo(state, entry: entry, remote: remote)
                model.remoteHashSupport[remote.name] = RemoteHashSupport(types: state == .infoDownloadHash ? [] : ["md5", "sha1", "sha256"],
                                                                         isSlow: true)
                settle(window)
            }
            for width in widths {
                layOut(window, width: width)
                guard Int(window.frame.width) == width else {
                    FileHandle.standardError.write(Data("window \(window.frame.width) != \(width)\n".utf8))
                    return 20
                }
                if state.showsInspector, let code = inspectorShown(window, width: width) { return code }
            }
            snapshot(window, name: "\(language)-browser-\(state.rawValue)")
            // Panelin içeriği en dar denetçiye sığar.
            if state.showsInspector {
                let host = NSHostingController(rootView: RemoteInfoView(session: model.mainBrowser).environment(model).environment(settings))
                let minimum = host.sizeThatFits(in: CGSize(width: 1, height: 10_000)).width
                guard minimum <= MainWindowLayout.inspector.min else {
                    FileHandle.standardError.write(Data("info panel needs \(minimum)\n".utf8))
                    return 21
                }
                if let directory = ProcessInfo.processInfo.environment["DESCARCATOR_SNAPSHOT_DIR"], let entry = model.mainBrowser.selectedEntries.first,
                   model.mainBrowser.selection.count == 1 {
                    let renderer = ImageRenderer(content: RemoteInfoContent(entry: entry, remote: remote, session: model.mainBrowser)
                        .frame(width: MainWindowLayout.inspector.min).environment(model).environment(settings))
                    renderer.scale = 2
                    if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                       let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(language)-info-panel-\(state.rawValue).png"))
                    }
                }
            }
            return 0
        }
    }

    /// Silme biter: seçim temizlenir, liste kısalır ve ilerleme kartı kalkar (aynı turda, uygulamadaki gibi). Hemen ardından
    /// tablonun katmanlarında süren canlandırma olmamalı. - Returns: 0 başarı; 5 tablo bulunamadı; 30 liste canlandırılıyor; 31 liste klavye odağını almadı.
    static func runRowsRemovedWhenAJobEnds() -> Int32 {
        let remote = RemoteConnection(name: "sunucu", type: "ftp")
        return withMainWindow(language: "tr") { model, _ in
            model.remotesForPreview([remote])
            let entries = (0..<14).map { index in
                RemoteEntry(path: "Belge \(index).pdf", name: "Belge \(index).pdf", size: 1_000_000,
                            modified: Date(timeIntervalSince1970: 1_792_900_000), isDirectory: index < 3)
            }
            model.mainBrowser.browser = RemoteBrowserState(remote: remote, path: "", entries: entries)
            model.sidebarSelection = .remote(remote.name)
        } body: { window, model, settings in
            settle(window)
            layOut(window, width: 1_000)
            guard let content = window.contentView,
                  let table = RemoteDragOut.browserTable(in: content, columnTitles: RemoteDragOut.columnTitles(settings)) else { return 5 }
            // Açılan klasörün listesi klavye odağını alır (ok tuşları listede gezer).
            guard window.firstResponder === table else { return 31 }
            let entries = model.mainBrowser.browser?.entries ?? []
            model.mainBrowser.selection = Set(entries[2...8].map(\.id))
            model.mainBrowser.activities = [BrowserActivity(kind: .deleting, total: 7, item: "Belge 2.pdf")]
            settle(window)
            model.mainBrowser.selection = []
            model.mainBrowser.browser?.entries.removeSubrange(2...8)
            model.mainBrowser.activities = []
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            window.displayIfNeeded()
            func animations(_ layer: CALayer) -> [String] {
                (layer.animationKeys() ?? []) + (layer.sublayers ?? []).flatMap(animations)
            }
            let running = ((table.enclosingScrollView ?? table).layer).map(animations) ?? []
            guard running.isEmpty else {
                FileHandle.standardError.write(Data("the list is animated: \(running.count) animations, \(Array(Set(running)).sorted())\n".utf8))
                return 30
            }
            snapshot(window, name: "tr-browser-after-delete")
            return 0
        }
    }

    /// Bilgi panelinin örnek durumu: uzun MIME türü, izinler, bütün özetler (ya da hesaplanıyor, hata).
    static func sampleInfo(_ state: BrowserState, entry: RemoteEntry, remote: RemoteConnection) -> RemoteInfoState {
        let hashes: [String: String] = state == .infoFile ? [
            "md5": "8a8bb7cd343aa2ad99b7d762030857a2", "sha1": "f29bc91bbdab169fc0c0a326965953d11c7dff83",
            "sha256": "f55ff16f66f43360266b95db6f8fec01d76031054306ae4a4b380598f6cfd114",
            "sha512": String(repeating: "4f2430a7ae267fd4", count: 8), "quickxor": "6188010000000000000000000200000000000000",
        ] : [:]
        let entry = RemoteEntry(path: entry.path, name: "Un nume foarte lung pentru un document descărcat de pe server (copie).pdf",
                                size: 123_456_789, modified: Date(timeIntervalSince1970: 1_792_900_000), isDirectory: false,
                                mimeType: "application/vnd.openxmlformats-officedocument.wordprocessingml.document; charset=binary")
        let info = RemoteItemInfo(entry: entry, hashes: hashes, metadata: ["mode": "100644", "uid": "501", "gid": "20",
                                                                            "btime": "2026-10-26T17:33:25.374343364+03:00"])
        var result = RemoteInfoState(remote: remote.name, path: entry.path, info: info, isLoading: false)
        switch state {
        case .infoFile: result.checksums = .shown
        case .infoComputing:
            result.checksums = .computing
            result.error = "a rather long error message from the server that explains why the item could not be read in full"
        case .infoDownloadHash:
            result.checksums = .failed("couldn't hash: read tcp 127.0.0.1:50000->127.0.0.1:21: connection reset by peer (a long message)")
        default: break
        }
        return result
    }
}
