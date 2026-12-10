// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Ana penceredeki güncelleme bandı en dar içerik genişliğine (290 nk) sığar ve yüksekliği genişliğe bağlı değildir
/// (UI kuralları §6): uygulamanın ve her motorun kendi satırı, süren indirme ve kurulum, üç dilde. Her dil tek alt süreçte.
@Suite struct UpdateBannerLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func bannerLaysOutAtEveryWidth(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await WindowLayoutHarness.runUpdateBanner(language: language)
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }
}

extension WindowLayoutHarness {
    /// - Returns: 0 başarı; 6 görünüm genişliği aşıyor ya da boş; 53 bant görünmüyor; 54 bant en dar içeriğe sığmıyor;
    ///   55 bandın yüksekliği genişlikle değişiyor; 56 satırlar aynı yükseklikte değil.
    static func runUpdateBanner(language: String) async -> Int32 {
        guard let store = try? TestDefaults("DescarcatorUpdateBannerLayout") else { return 2 }
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        _ = NSApplication.shared
        let page = URL(string: "https://example.invalid/release")!
        func release(_ kind: EngineKind, _ version: String) -> EngineRelease { EngineRelease(kind: kind, version: version, pageURL: page) }
        func all() {
            model.appUpdateState = .available(AppRelease(version: "10.20.30", pageURL: page, downloadURL: page, signatureURL: page))
            model.engineUpdateOutcomes[.aria2] = .available(release(.aria2, "1.38.0"), installed: "1.37.0")
            model.engineUpdateOutcomes[.transmission] = .available(release(.transmission, "4.1.6"), installed: "4.1.5 (004527f8d1)")
            model.engineUpdateOutcomes[.rclone] = .available(release(.rclone, "1.76.1"), installed: "v1.76.0")
        }
        let states: [(String, Int, @MainActor () -> Void)] = [
            ("app", 1, { model.appUpdateState = .available(AppRelease(version: "10.20.30", pageURL: page, downloadURL: nil)) }),
            ("rclone", 1, { model.engineUpdateOutcomes[.rclone] = .available(release(.rclone, "1.76.1"), installed: "v1.76.0") }),
            ("all", 4, { all() }),
            ("downloading", 4, { all(); model.updateDownloadState = .downloading }),
            ("download-failed", 4, { all(); model.updateDownloadState = .failed("The Ed25519 signature of the release file could not be verified.") }),
            ("building", 4, { all(); model.engineInstallState = .installing(.transmission, version: "4.1.6") }),
            ("installing-alone", 1, { model.engineInstallState = .installing(.rclone, version: "1.76.1") }),
        ]
        var rowHeight: CGFloat = 0
        for (name, rows, apply) in states {
            model.appUpdateState = .idle
            model.updateDownloadState = .idle
            model.engineUpdateOutcomes = [:]
            model.engineInstallState = .idle
            apply()
            guard !model.updateBannerItems.isEmpty || model.isInstallingEngineUpdate else { return 53 }
            let banner = AnyView(UpdateBanner(model: model, settings: settings))
            let host = NSHostingController(rootView: banner)
            let minimum = host.sizeThatFits(in: CGSize(width: 1, height: 10_000)).width
            guard minimum <= MainWindowLayout.narrowestContentWidth else {
                FileHandle.standardError.write(Data("\(language) update banner \(name) needs \(minimum)\n".utf8))
                return 54
            }
            let heights = [MainWindowLayout.narrowestContentWidth, 600, 1200].map {
                host.sizeThatFits(in: CGSize(width: $0, height: 10_000)).height
            }
            guard Set(heights).count == 1, heights[0] > 20 else {
                FileHandle.standardError.write(Data("\(language) update banner \(name) heights \(heights)\n".utf8))
                return 55
            }
            // Her satır aynı yükseklikte: dört satırlık bant tek satırlığın dört katıdır (ayraç dışında).
            if rows == 1, rowHeight == 0 { rowHeight = heights[0] - 1 }
            guard abs(heights[0] - 1 - rowHeight * CGFloat(rows)) <= 2 else {
                FileHandle.standardError.write(Data("\(language) update banner \(name) height \(heights[0]) for \(rows) rows of \(rowHeight)\n".utf8))
                return 56
            }
            for width in [Int(MainWindowLayout.narrowestContentWidth), 600] {
                let code = fitsWidth(banner, width: width, height: Int(heights[0]), minimumHeight: 20,
                                     name: "\(language)-update-banner-\(name)-\(width)")
                if code != 0 { return code }
            }
        }
        return 0
    }
}
