// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 456, motorsuz: Bağlantı Ekle sayfası listede duraklatılmış bir aktarımın bağlantısını (büyük harfli sunucu ve
/// parçayla yazılmış) "listede", geçmişte biten ve dosyası yerinde duran indirmeyi "indirildi" işaretler; yeni bağlantı
/// işaretlenmez. Yinelenenleri Atla ikisini metinden çıkarır; dosyası taşınan indirme işaretlenmez. Hiçbir sunucuya bağlanılmaz,
/// hiçbir aktarım eklenmez.
@Suite @MainActor struct DuplicateLinksModelTests {
    @Test func addLinksMarksListedAndDownloadedLinksAndSkipDuplicatesRemovesThem() async throws {
        let store = try TestDefaults("DescarcatorDuplicates")
        let root = DownloadTrash.resolved(FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true))
        defer {
            store.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
        settings.downloadDirectory = downloads
        let model = AppModel(settings: settings, supportDirectory: root.appendingPathComponent("support", isDirectory: true),
                             keychain: RcloneKeychain(keychain: root.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        model.markLaunchedForPreview()

        let file = downloads.appendingPathComponent("app-1.0.dmg")
        try Data("dmg".utf8).write(to: file)
        model.injectForPreview([Transfer(id: TransferID(engine: .aria2, native: "a1"), name: "running.iso", status: .paused,
                                         source: "https://downloads.example.org/releases/running.iso")])
        model.transferHistory = [TransferHistoryEntry(transferID: "aria2:b2", name: "app-1.0.dmg", kind: .link, result: .completed,
                                                      totalBytes: 3, completedBytes: 3, startedAt: Date(), endedAt: Date(),
                                                      host: "mirror.example.org", folder: downloads.path, path: file.path)]

        let fresh = "https://mirror.example.org/pub/fresh.zip"
        let request = AddLinksRequest(text: "HTTPS://Downloads.Example.org/releases/running.iso#top\n"
                                      + "https://mirror.example.org/pub/app-1.0.dmg\n" + fresh, directory: downloads)
        model.addLinksRequest = request
        await model.refreshDuplicateMarks(request.draft)
        #expect(request.draft.currentDuplicates == [1: .inList, 2: .downloaded])

        // Metin değişince eski işaretler gösterilmez; Yinelenenleri Atla bu metinde hiçbir şey yapmaz.
        request.text += "\n"
        #expect(request.draft.currentDuplicates.isEmpty)
        model.skipDuplicates(request.draft)
        #expect(request.text.hasPrefix("HTTPS://"))
        await model.refreshDuplicateMarks(request.draft)
        #expect(request.draft.currentDuplicates.count == 2)

        model.skipDuplicates(request.draft)
        #expect(request.text == fresh + "\n")
        #expect(request.draft.currentDuplicates.isEmpty)
        #expect(model.addLinksRequest?.id == request.id && model.transfers.count == 1)

        // Dosya taşındı: aynı bağlantı artık işaretlenmez.
        try FileManager.default.removeItem(at: file)
        request.text = "https://mirror.example.org/pub/app-1.0.dmg"
        await model.refreshDuplicateMarks(request.draft)
        #expect(request.draft.currentDuplicates.isEmpty && request.draft.duplicatesText == request.text)
    }
}

/// Madde 456: işaretli bağlantılarla Bağlantı Ekle sayfası (30 uzun bağlantı, iki işaret ve özet satırı) üç dilde 600
/// noktada kalır ve küçük ve orta ekranlara sığar. Her dil tek alt süreçte.
@Suite struct DuplicateLinksLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func addLinksSheetWithDuplicateMarksFits(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.runDuplicateMarks(language: language) }
            exit(code)
        }
        NetworkLayoutTests.report(result)
    }
}

extension WindowLayoutHarness {
    /// - Returns: 0 başarı; 3 sayfa açılmadı; 4 sayfa ekrandan yüksek; 6 içerik 600 noktadan geniş; 42 işaretler ya da metinleri
    ///   beklenen değil.
    static func runDuplicateMarks(language: String) -> Int32 {
        withLogModel(language: language) { model, settings in
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("DescarcatorDuplicates-\(UUID().uuidString)/A very long folder name for downloads that keeps going on and on",
                                        isDirectory: true)
            defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
            let host = "downloads.example-mirror-with-a-very-long-host-name.org"
            let name = "descarcator-1.0-universal-build-with-a-long-name.dmg"
            guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
                  FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data("x".utf8)) else { return 42 }
            let listed = "https://\(host)/releases/2026/10/a-very-long-film-name-for-the-layout-that-keeps-going.mkv"
            model.injectForPreview([Transfer(id: TransferID(engine: .aria2, native: "l1"), name: "film.mkv", status: .downloading, source: listed)])
            model.transferHistory = [TransferHistoryEntry(transferID: "aria2:h1", name: name, kind: .link, result: .completed, completedBytes: 1,
                                                          startedAt: Date(), endedAt: Date(), host: host, folder: folder.path,
                                                          path: folder.appendingPathComponent(name).path)]
            let links = [listed, "https://\(host)/releases/2026/10/\(name)"]
                + (0..<28).map { "https://\(host)/releases/2026/10/\($0)/build-\($0).dmg" }
            let text = links.joined(separator: "\n")
            let marks = DuplicateLinks.marks(for: LinkClassifier.classify(text: text), index: model.duplicateIndex())
            let strings = [settings.t(.addLinksDuplicates, 2), settings.t(.addLinksSkipDuplicates), settings.t(.addLinksMarkInList),
                           settings.t(.addLinksMarkDownloaded)]
            guard marks == [1: .inList, 2: .downloaded], strings.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("addLinks") }) else { return 42 }
            let request = {
                let request = AddLinksRequest(text: text, directory: folder, followsRules: false)
                request.draft.duplicates = marks
                request.draft.duplicatesText = text
                return request
            }
            let measuring = NSHostingController(rootView: AddLinksSheet(request: request(), fixedWidth: false).environment(model).environment(settings))
            let natural = measuring.sizeThatFits(in: CGSize(width: AddLinksSheet.width, height: 10_000))
            guard natural.width <= AddLinksSheet.width + 0.5 else {
                FileHandle.standardError.write(Data("\(language) duplicates: content wants \(Int(natural.width)) pt\n".utf8))
                return 6
            }
            for screenHeight in [560, 760] {
                let code = presentAddLinksSheet(request(), model: model, settings: settings, screenHeight: CGFloat(screenHeight),
                                                name: "\(language)-addlinks-duplicates-\(screenHeight)")
                if code != 0 { return code }
            }
            return 0
        }
    }
}
