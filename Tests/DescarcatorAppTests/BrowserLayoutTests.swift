// SPDX-License-Identifier: GPL-3.0-or-later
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
        await #expect(processExitsWith: .success) { [language, widths = widths as [Int]] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run {
                WindowLayoutHarness.firstFailure(WindowLayoutHarness.BrowserState.allCases.map { state in
                    ("\(state)", { WindowLayoutHarness.runBrowserState(language: language, state: state, widths: widths) })
                })
            }
            exit(code)
        }
    }
}

extension WindowLayoutHarness {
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
            model.browser = RemoteBrowserState(remote: remote, path: longFolder, entries: entries)
            model.sidebarSelection = .remote(remote.name)
            switch state {
            case .filtered:
                model.browserQuery = "Belge 1"
            case .noMatches:
                model.browserQuery = "a search that matches nothing at all in this folder, written out at length"
            case .onlyHidden:
                model.browser?.entries = [entries.last!]
                settings.browserShowsHiddenFiles = false
            case .searchingSubfolders:
                model.browserSearchesSubfolders = true
                model.browserQuery = "logo"
                model.browserSearch = .searching(path: longFolder, query: "logo")
            case .subfolderResults:
                model.browserSearchesSubfolders = true
                model.browserQuery = "logo"
                let results = (0..<40).map { index in
                    RemoteEntry(path: "\(longFolder)/themes/a theme with a long name/assets/images/\(index)/logo-\(index).png",
                                name: "logo-\(index).png", size: 2_048, modified: nil, isDirectory: false)
                }
                model.browserSearch = .done(path: longFolder, query: "logo", results: results, truncated: true)
            }
        } body: { window, _, settings in
            settle(window)
            guard let content = window.contentView,
                  RemoteDragOut.browserTable(in: content, columnTitles: RemoteDragOut.columnTitles(settings)) != nil else { return 5 }
            for width in widths {
                layOut(window, width: width)
                guard Int(window.frame.width) == width else {
                    FileHandle.standardError.write(Data("window \(window.frame.width) != \(width)\n".utf8))
                    return 20
                }
            }
            snapshot(window, name: "\(language)-browser-\(state.rawValue)")
            return 0
        }
    }
}
