// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Grup 10 (madde 51, 25) düzenleri: Ayarlar › Motorlar'ın Günlükler bölümü Ayarlar penceresinin genişliğinde (600 nk) ve
/// çevresinde istisnasız düzenlenir ve genişliği aşmaz. Her dil tek alt süreçte bütün durumları dener (reflexion episode 45).
@Suite struct LogLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func logSettingsLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runLogSettings(language: language, widths: [520, 600, 760]) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    /// İstatistikler penceresi: motorlar çalışırken (büyük sayılar, uzun süreler) ve çalışmazken, en küçük boyutunda ve
    /// birkaç genişlik ve ekran yüksekliğinde istisnasız düzenlenir; içerik en küçük boyuttan fazlasını istemez (küçük
    /// ekranlara sığar).
    @Test(arguments: ["tr", "en", "ro"])
    func statisticsWindowLaysOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runStatisticsWindow(language: language) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    /// İleti Günlüğü: her motordan binlerce uzun satır (biri 60 KB), süzgeçli ve aramalı, ayrıntılı günlük açık ve kapalı;
    /// tembel liste en çok `lineCap` satır tutar, düzen kısa sürer ve pencere küçük ekranlara sığar.
    @Test(arguments: ["tr", "en", "ro"])
    func messageLogStaysResponsiveWithLongLogs(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runMessageLog(language: language) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    /// Uygulama Günlüğü: dolu bir günlük (önceki oturumlardan kayıtlar, her düzey ve kategori, 16 KB'lık ayrıntılar), tüm
    /// iletiler, yalnızca sorunlar, arama ve eşleşmesiz arama, uzun ayrıntı seçiliyken; en küçük boyuttan büyük ekranlara
    /// istisnasız düzenlenir, tablo görünen kayıtları tutar ve düzen kısa sürer.
    @Test(arguments: ["tr", "en", "ro"])
    func appLogWindowLaysOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runAppLog(language: language) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }
}

extension WindowLayoutHarness {
    /// Uygulama Günlüğü: 0 tümü (uzun ayrıntı seçili), 1 sorunlar, 2 arama, 3 eşleşmesiz arama.
    static func runAppLog(language: String) -> Int32 {
        withLogModel(language: language) { model, settings in
            let folder = model.logDirectory
            // Önceki bir oturumun kayıtları (başka süreç kimliği) dosyadan okunur.
            let earlier = (0..<300).map { index in
                AppLog.line(for: AppLog.Entry(id: 0, date: Date(timeIntervalSince1970: 1_792_900_000 + Double(index)), level: index % 7 == 0 ? .error : .info,
                                              category: AppLog.Category.allCases[index % AppLog.Category.allCases.count], process: 4_242,
                                              message: "Earlier session event \(index)", detail: nil))
            }.joined()
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? Data(earlier.utf8).write(to: folder.appendingPathComponent(AppLog.fileName))
            let log = AppLog(directory: folder)
            let long = String(repeating: "aria2 exited unexpectedly: errorCode=1 [AbstractCommand.cc:351] CUID#7 - Download aborted. URI=https://files.example.com/<redacted> ",
                              count: 200)
            for index in 0..<1_800 {
                let level = AppLog.Level.allCases[index % 3]
                let category = AppLog.Category.allCases[index % AppLog.Category.allCases.count]
                log.log(level, category, index % 50 == 0 ? "A very long summary line for transfer \(index) " + String(repeating: "that keeps going ", count: 40)
                        : "Transfer added: aria2 download \(index)", detail: index % 25 == 0 ? long : "id: aria2:\(index)\nname: film-\(index).bin")
            }
            let store = AppLogStore(log: log)
            let longID = log.entries.first { ($0.detail?.count ?? 0) > 10_000 }?.id ?? 0
            let cases: [(String, AppLogStore.Scope, String, Set<Int>)] = [("all", .all, "", [longID]), ("problems", .problems, "", []),
                                                                         ("search", .all, "film-42.bin", []), ("none", .all, "no such text anywhere", [])]
            for (name, scope, query, selection) in cases {
                store.scope = scope
                store.searchText = query
                let expected = store.visibleEntries.count
                let started = Date()
                let view = AnyView(AppLogView(store: store, initialSelection: selection).environment(settings))
                let code = runResizableWindow(view, minimum: CGSize(width: AppLogView.minWidth, height: AppLogView.minHeight),
                                              name: "\(language)-applog-\(name)") { window in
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
                if name == "all", expected != AppLog.defaultCapacity {
                    FileHandle.standardError.write(Data("all: \(expected) entries\n".utf8))
                    return 13
                }
            }
            return 0
        }
    }
}

extension WindowLayoutHarness {
    /// Pencere boyutları (genişlik, ekran yüksekliğine göre içerik yüksekliği): en küçükten geniş ekranlara.
    static func windowSizes(minWidth: CGFloat, minHeight: CGFloat) -> [(CGFloat, CGFloat)] {
        [(minWidth, minHeight), (minWidth, 560 - 60), (640, 640 - 60), (860, 760 - 60), (1_200, 1_000)]
    }

    /// Yeniden boyutlanan, başlıklı bir pencerede görünüm: önce en küçük boyutta (küçük ekranlar), sonra daha büyük
    /// boyutlarda istisnasız düzenlenir ve her boyutta kalır (içerik pencereyi büyütmez, 8). - Returns: 0 başarı.
    static func runResizableWindow(_ view: AnyView, minimum: CGSize, name: String, check: ((NSWindow) -> Int32)? = nil) -> Int32 {
        let controller = NSHostingController(rootView: view.frame(minWidth: minimum.width, minHeight: minimum.height))
        let window = OffscreenWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFrontRegardless()
        defer { window.close() }
        settle(window)
        for (width, height) in windowSizes(minWidth: minimum.width, minHeight: minimum.height) {
            window.setContentSize(NSSize(width: width, height: height))
            settle(window)
            let size = window.contentLayoutRect.size
            guard abs(size.width - width) <= 1, abs(size.height - height) <= 1 else {
                FileHandle.standardError.write(Data("\(name): \(Int(size.width))x\(Int(size.height)) for \(Int(width))x\(Int(height))\n".utf8))
                return 8
            }
            if let check {
                let code = check(window)
                if code != 0 { return code }
            }
            snapshot(window, name: "\(name)-\(Int(width))x\(Int(height))")
        }
        return 0
    }

    /// İstatistikler: 0 motorlar çalışıyor ve sayılar büyük; 1 motorlar çalışmıyor.
    static func runStatisticsWindow(language: String) -> Int32 {
        withLogModel(language: language) { model, settings in
            for variant in 0..<2 {
                if variant == 0 {
                    let big: Int64 = 9_876_543_210_123
                    model.engineStatistics = EngineStatisticsSnapshot(
                        transmission: TransmissionSessionStats(
                            current: .init(downloadedBytes: big, uploadedBytes: big / 3, filesAdded: 12_345, sessionCount: 1, secondsActive: 3_599),
                            cumulative: .init(downloadedBytes: big * 90, uploadedBytes: big * 40, filesAdded: 987_654, sessionCount: 4_321,
                                              secondsActive: 31_536_000),
                            torrentCount: 12_345, activeTorrentCount: 1_234, pausedTorrentCount: 11_111, downloadSpeed: 987_654_321,
                            uploadSpeed: 123_456_789),
                        aria2: Aria2GlobalStat(downloadSpeed: 987_654_321, uploadSpeed: 12, numActive: 16, numWaiting: 12_345, numStopped: 1_000,
                                               numStoppedTotal: 99_999),
                        rclone: RcloneCoreStats(bytes: big, transfers: 123_456, checks: 654_321, errors: 4_242, deletes: 777, elapsedTime: 987_654),
                        updatedAt: Date())
                    model.sessionStatistics = [.aria2: ByteTotals(downloaded: big, uploaded: big), .rclone: ByteTotals(downloaded: big, uploaded: big / 7)]
                    model.appStatistics = AppStatistics(since: Date(timeIntervalSince1970: 1_790_000_000),
                                                        totals: [.aria2: ByteTotals(downloaded: big * 50, uploaded: big),
                                                                 .rclone: ByteTotals(downloaded: big * 9, uploaded: big * 8)])
                } else {
                    model.engineStates = [.aria2: .stopped, .transmission: .failed(message: "x"), .rclone: .starting]
                    model.engineStatistics = nil
                }
                let view = AnyView(StatisticsContent(model: model, settings: settings))
                let code = runResizableWindow(view, minimum: CGSize(width: StatisticsView.minWidth, height: StatisticsView.minHeight),
                                              name: "\(language)-statistics-\(variant)")
                if code != 0 { return code }
            }
            return 0
        }
    }

    /// İleti Günlüğü: her motorun defterinde dolu bir geçmiş; süzgeçsiz, motor süzgeçli, aramalı ve eşleşmesiz.
    static func runMessageLog(language: String) -> Int32 {
        withLogModel(language: language) { model, settings in
            let long = String(repeating: "GET /very/long/path/segment?token=<redacted>&a=b ", count: 1_300)
            for kind in EngineKind.allCases {
                var lines: [String] = []
                for index in 0..<EngineLogBook.lineLimit {
                    lines.append(index == 10 ? long : "2026-10-27 08:38:30.\(index) [DEBUG] [AbstractCommand.cc:184] CUID#\(index) - socket: read:0, "
                                 + "write:1, hup:0 \(kind.rawValue) with a long tail of text that wraps onto more lines in narrow windows")
                }
                model.engineLogs[kind]?.append(lines)
            }
            let cases: [(String, EngineKind?, String, Bool)] = [("all", nil, "", true), ("rclone", .rclone, "", false),
                                                                ("search", nil, "CUID#42", true), ("none", .aria2, "no such text anywhere", false)]
            for (name, engine, query, verbose) in cases {
                settings.verboseEngineLogs = verbose
                let started = Date()
                let view = AnyView(MessageLogContent(model: model, settings: settings, engine: engine, query: query))
                let code = runResizableWindow(view, minimum: CGSize(width: MessageLogView.minWidth, height: MessageLogView.minHeight),
                                              name: "\(language)-messagelog-\(name)") { window in
                    guard let content = window.contentView else { return 9 }
                    let rows = tables(in: content).map(\.numberOfRows).max() ?? 0
                    if rows > MessageLogContent.lineCap {
                        FileHandle.standardError.write(Data("\(name): \(rows) rows > \(MessageLogContent.lineCap)\n".utf8))
                        return 10
                    }
                    if name == "all", rows < MessageLogContent.lineCap {
                        FileHandle.standardError.write(Data("\(name): only \(rows) rows\n".utf8))
                        return 11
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
            return 0
        }
    }
}

extension WindowLayoutHarness {
    /// Ayrı bir ayar ve model (dil, uzun günlük klasörü); `body` modeli kullanır. - Returns: `body`'nin kodu (2: ayarlar
    /// açılamadı).
    static func withLogModel(language: String, body: (AppModel, AppSettings) -> Int32) -> Int32 {
        guard let store = try? TestDefaults("DescarcatorLayout") else { return 2 }
        let defaults = store.defaults
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        let logs = support.appendingPathComponent("A very long folder name for the log files of Descarcator on this Mac/Logs", isDirectory: true)
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), logDirectory: logs)
        model.engineStates = [.aria2: .running(version: "1.37.0"), .transmission: .running(version: "4.1.4"),
                              .rclone: .running(version: "v1.75.2")]
        _ = NSApplication.shared
        return body(model, settings)
    }

    /// Görünümü sabit genişlikte bir pencerede düzenler; genişliği aşarsa, boşsa ya da pencere istenen yükseklikte
    /// çizilmediyse 6. Yükseklik verilmezse içeriğin sığma yüksekliği kullanılır (madde 64): yalnızca genişlik verilince gruplu
    /// bir `Form` (her Ayarlar sekmesi) 0 nk yüksekliğinde bir pencereye konuyordu; sığma yüksekliği ölçülüyor ama hiçbir satır
    /// çizilmiyordu (anlık görüntü boş, erişilebilirlik ağacı çocuksuz).
    static func fitsWidth(_ view: AnyView, width: Int, height: Int? = nil, minimumHeight: CGFloat = 300, name: String) -> Int32 {
        let height = height ?? Int(min(NSHostingController(rootView: view.frame(width: CGFloat(width))).view.fittingSize.height, 4_000).rounded(.up))
        let controller = NSHostingController(rootView: AnyView(view.frame(width: CGFloat(width), height: CGFloat(height))))
        let window = OffscreenWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFrontRegardless()
        for _ in 0..<3 {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        let drawn = controller.view.frame.height
        let fits = window.frame.width <= CGFloat(width) + 1 && controller.view.fittingSize.height > minimumHeight && drawn + 1 >= CGFloat(height)
        snapshot(window, name: name)
        window.close()
        guard fits else {
            FileHandle.standardError.write(Data("\(name): \(Int(window.frame.width))x\(Int(controller.view.fittingSize.height)) for \(width), drawn \(Int(drawn)) of \(height) pt tall\n".utf8))
            return 6
        }
        return 0
    }

    /// Ayarlar › Motorlar: Günlükler bölümü kapalıyken ve açık, bekleyen yeniden başlatmayla, uzun günlük klasörüyle.
    static func runLogSettings(language: String, widths: [Int]) -> Int32 {
        withLogModel(language: language) { model, settings in
            for verbose in [false, true] {
                settings.verboseEngineLogs = verbose
                model.networkRestartsPending = verbose ? Set(EngineKind.allCases) : []
                for width in widths {
                    let view = AnyView(EngineSettings().environment(model).environment(settings))
                    let code = fitsWidth(view, width: width, name: "\(language)-settings-logs-\(verbose)-\(width)")
                    if code != 0 { return code }
                }
            }
            return 0
        }
    }
}
