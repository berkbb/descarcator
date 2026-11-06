// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 71: Ayarlar › Aktarımlar › Klasör kuralları boş, birkaç kuralla (uzun klasör adları, uzun uzantı listesi, kapalı
/// kural, daha yeni bir sürümün türü) ve Aktarımlar sekmesinin tamamı; Bağlantı Ekle ve torrent ekleme sayfalarının
/// klasör satırındaki kural etiketi. Üç dilde, gruplu Form'a yükseklik verilerek (reflexion episode 45); her dil tek alt
/// süreçte.
@Suite struct FolderRuleLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func folderRulesEditorLaysOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(90)
            let code = await MainActor.run { WindowLayoutHarness.runFolderRules(language: language, widths: [460, 520, 600]) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    @Test(arguments: ["tr", "en", "ro"])
    func addSheetsShowTheRuleFolder(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(90)
            let code = await MainActor.run { WindowLayoutHarness.runFolderRuleHints(language: language) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }
}

extension WindowLayoutHarness {
    static let longRuleFolder = "/Users/someone/Library/Mobile Documents/A very long folder name for downloaded disk images that keeps going/Görüntüler"

    static func sampleFolderRules() -> [DownloadFolderRule] {
        var future = DownloadFolderRule(kind: nil, folder: "/Users/someone/Gelecek")
        future.kindName = "hologram"
        return [
            DownloadFolderRule(kind: .video, folder: "/Users/someone/Movies"),
            DownloadFolderRule(kind: .diskImage, folder: longRuleFolder),
            DownloadFolderRule(kind: nil, extensions: ["mkv", "mp4", "avi", "webm", "tar.gz", "flac", "opus", "heic", "epub", "torrent",
                                                       "sparsebundle", "appimage", "qcow2"], folder: "/Users/someone/Diğer/Uzantılar"),
            DownloadFolderRule(isEnabled: false, kind: .application, folder: "/Users/someone/Yükleyiciler"),
            future,
        ]
    }

    /// - Returns: 0 başarı; 6 genişliği aştı ya da boş.
    static func runFolderRules(language: String, widths: [Int]) -> Int32 {
        withLogModel(language: language) { model, settings in
            for state in ["empty", "rules"] {
                if state == "rules" {
                    settings.folderRulesEnabled = true
                    settings.folderRules = sampleFolderRules()
                }
                for width in widths {
                    let view = AnyView(Form { FolderRulesSection(model: model, settings: settings) }.formStyle(.grouped))
                    let code = fitsWidth(view, width: width, height: state == "empty" ? 400 : 900, minimumHeight: 200,
                                         name: "\(language)-settings-folder-rules-\(state)-\(width)")
                    if code != 0 { return code }
                }
            }
            // Aktarımlar sekmesinin tamamı Ayarlar penceresinin genişliğinde.
            let tab = AnyView(TransferSettings().environment(model).environment(settings))
            return fitsWidth(tab, width: 600, height: 2_400, minimumHeight: 200, name: "\(language)-settings-transfers-folder-rules-600")
        }
    }

    /// - Returns: 0 başarı; 50 etiket beklenen değil; 51 sayfa genişliğini aştı ya da yüksekliği beklenmedik.
    static func runFolderRuleHints(language: String) -> Int32 {
        withLogModel(language: language) { model, settings in
            settings.folderRulesEnabled = true
            settings.folderRules = sampleFolderRules()
            let downloads = URL(fileURLWithPath: "/Users/someone/Downloads/A very long folder name for downloads that keeps going on and on",
                                isDirectory: true)
            settings.downloadDirectory = downloads
            // Madde 83: uzun adlı, dolu bir disk; torrentin seçili dosyaları sığmaz (uyarı iki satır).
            let space = FolderSpace(volumeName: "A very long external disk name for the layout test",
                                    capacity: DiskCapacity(available: 1_500_000_000, total: 2_000_000_000_000))
            model.readFolderSpace = { _ in space }
            for folder in [downloads.path, longRuleFolder, "/Users/someone/Movies"] { model.folderSpaces[folder] = space }
            let film = "https://downloads.example-mirror-with-a-very-long-host-name.org/releases/2026/10/a-very-long-film-name-for-the-layout.mkv"
            let image = "https://example.org/pub/descarcator-1.0-universal-build-with-a-long-name.dmg"
            let magnet = "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=a.mkv"
            let cases: [(name: String, text: String, tag: String?)] = [
                ("one", film, settings.t(.addFolderRuleTag, settings.t(.folderRuleKindVideo))),
                ("some", film + "\n" + image + "\nhttps://example.org/notes.pdf", settings.t(.addFolderRuleTagSome, 2, 3)),
                ("later", magnet, settings.t(.addFolderRuleTagLater)),
                ("none", "https://example.org/notes.pdf", nil),
            ]
            for item in cases {
                let supported = LinkClassifier.classify(text: item.text).filter { $0.kind != .unsupported }
                let plan = model.folderRulePlan(for: supported, directory: downloads, followsRules: true)
                guard AddLinksSheet.folderRuleHint(plan, model: model, settings: settings)?.tag == item.tag else {
                    FileHandle.standardError.write(Data("\(item.name): tag\n".utf8))
                    return 50
                }
                let request = AddLinksRequest(text: item.text, directory: downloads, label: nil, followsRules: true)
                let code = render(AnyView(AddLinksSheet(request: request).environment(model).environment(settings)), width: 600,
                                  heights: 300..<640, name: "\(language)-addlinks-folder-rule-\(item.name)")
                if code != 0 { return code }
            }
            // Torrent ekleme penceresi: .torrent dosyasının kuralı ve magnetin "dosya listesi gelince"si.
            let long = "Un nume foarte lung pentru o colecție descărcată (ediție completă, octombrie 2026)"
            let files = (0..<6).map { TorrentMetainfo.File(path: "\(long)/Disc \($0).iso", length: 700_000_000) }
            var file = PendingTorrent(source: .file(URL(fileURLWithPath: "/tmp/x.torrent"), Data(), TorrentMetainfo(name: long, files: files, isPrivate: false)),
                                      destination: downloads, startNow: true)
            file.automaticFolder = downloads
            model.applyFolderRules(to: &file)
            guard file.folderRule?.kind == .diskImage, file.destination.path == longRuleFolder else { return 50 }
            var magnetItem = PendingTorrent(source: .magnet(magnet, MagnetInfo(magnet)), destination: downloads, startNow: true)
            magnetItem.automaticFolder = downloads
            for (name, item) in [("file", file), ("magnet", magnetItem)] {
                model.addTorrentRequest = AddTorrentRequest(items: [item])
                let view = AnyView(AddTorrentSheet().environment(model).environment(settings).environment(\.sheetScreenHeight, 900))
                let code = render(view, width: Int(AddTorrentSheet.width), heights: 200..<900, name: "\(language)-addtorrent-folder-rule-\(name)")
                if code != 0 { return code }
            }
            // Madde 139: açık ayrıntılar (uzun yorum, gizlenen anahtarlı izleyiciler, web kaynakları) sayfanın iç genişliğinde.
            var detailed = TorrentMetainfo(name: long, files: files, infoHash: String(repeating: "ab", count: 20), pieceLength: 4_194_304,
                                           pieceCount: 1_002, createdAt: Date(timeIntervalSince1970: 1_792_800_000),
                                           createdBy: "Transmission/4.1.4 (a very long creator string for the layout test)",
                                           comment: String(repeating: "\(long) ", count: 6),
                                           trackers: [["https://tracker.example-with-a-very-long-host-name.org:443/announce?passkey=0123456789abcdef"],
                                                      ["udp://tracker.example.org:1337/announce"]],
                                           webSeeds: ["https://mirror.example.org/pub/\(long)/"])
            detailed.moreTrackers = 3
            let details = AnyView(AddTorrentDetails(info: detailed, isExpanded: .constant(true), settings: settings)
                .frame(width: AddTorrentSheet.width - 40))
            return render(details, width: Int(AddTorrentSheet.width - 40), heights: 40..<AddTorrentSheet.detailsHeight + 1,
                          name: "\(language)-addtorrent-details")
        }
    }

    /// Sayfayı kendi boyutunda çizer; genişliği `width`'i aşarsa ya da yüksekliği aralığın dışındaysa 51.
    private static func render(_ view: AnyView, width: Int, heights: Range<CGFloat>, name: String) -> Int32 {
        let controller = NSHostingController(rootView: view)
        let window = OffscreenWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFrontRegardless()
        settle(window)
        window.setContentSize(controller.view.fittingSize)
        settle(window)
        snapshot(window, name: name)
        // Yükseklik sonsuz önerilmez: TextEditor (NSTextView) onunla düzenlenemez.
        let size = controller.view.fittingSize
        let frameWidth = window.frame.width
        window.close()
        guard frameWidth <= CGFloat(width) + 1, size.width <= CGFloat(width) + 0.5, heights.contains(size.height) else {
            FileHandle.standardError.write(Data("\(name): \(Int(frameWidth)) \(Int(size.width))x\(Int(size.height))\n".utf8))
            return 51
        }
        return 0
    }
}
