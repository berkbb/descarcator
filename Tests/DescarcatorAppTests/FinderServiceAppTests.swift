// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Finder hizmeti (madde 6) paketteki gerçek motorlarla. Sıralı `TransferActionsAppTests` içinde çalışır (bkz. yansıma 75).
extension TransferActionsAppTests {
    /// Finder hizmeti "Descarcator ile İndir": panodaki `.torrent` dosyası Finder'dan açılmış gibi eklenir (ekleme
    /// penceresi açıkken pencereye; kapalıyken Transmission'a, "Çöp Sepeti'ne taşı" seçeneğiyle), başka dosyalar reddedilir
    /// ve bir hata iletisi döner.
    @Test func finderServiceAddsOnlyTorrentFiles() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        settings.showAddTorrentWindow = false
        settings.startAddedTorrents = false
        settings.trashAddedTorrentFiles = true
        let trash = AppModelTests.FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = { try trash.move($0) }
        try bindAppTransmissionToLoopback(fixture)
        await model.launch()
        let provider = FinderServiceProvider(model: { model })
        #expect(provider.responds(to: NSSelectorFromString("\(FinderServiceProvider.message):userData:error:")))
        let info = try #require(NSDictionary(contentsOf: packageRoot.appendingPathComponent("Support/Info.plist")))
        #expect(((info["NSServices"] as? [[String: Any]])?.first?["NSMessage"] as? String) == FinderServiceProvider.message)

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.babadogantech.descarcator.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let put = { (urls: [URL]) in
            pasteboard.clearContents()
            #expect(pasteboard.writeObjects(urls as [NSURL]))
        }

        // Torrent olmayanlar: metin dosyası, adı .torrent olan klasör, .torrent'e simgesel bağ.
        let text = fixture.root.appendingPathComponent("not.txt")
        try Data("merhaba".utf8).write(to: text)
        let folder = fixture.root.appendingPathComponent("klasör.torrent", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let torrent = fixture.root.appendingPathComponent("hizmet.torrent")
        let data = makeTorrent(name: "hizmet.bin", data: Data(repeating: 3, count: 120_000))
        try data.write(to: torrent)
        let link = fixture.root.appendingPathComponent("bag.torrent")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: torrent)
        put([text, folder, link])
        var error: NSString?
        provider.downloadTorrentFiles(pasteboard, userData: nil, error: &error)
        #expect(error as String? == settings.t(.serviceNoTorrentFiles))
        try await Task.sleep(for: .milliseconds(300))
        await model.refresh()
        #expect(!model.transfers.contains { $0.engine == .transmission } && trash.items.isEmpty)

        // .torrent ile bir metin dosyası: yalnızca torrent eklenir; seçenek açık olduğu için dosyası (testin) Çöp Sepeti'ne.
        put([text, torrent])
        error = nil
        provider.downloadTorrentFiles(pasteboard, userData: nil, error: &error)
        #expect(error == nil)
        #expect(await waitUntil(model) { model.transfers.contains { $0.engine == .transmission && $0.name == "hizmet.bin" } })
        let added = try #require(model.transfers.first { $0.name == "hizmet.bin" })
        #expect(await Self.engineHas(model, added.id))
        #expect(await waitUntil(model) { trash.items.map(\.lastPathComponent) == ["hizmet.torrent"] })
        #expect(FileManager.default.fileExists(atPath: text.path), "öbür dosyaya dokunulmaz")

        // Ekleme penceresi açıkken: Finder'daki çift tıklama gibi pencereye gelir.
        settings.showAddTorrentWindow = true
        let second = fixture.root.appendingPathComponent("pencere.torrent")
        try makeTorrent(name: "pencere.bin", data: Data(repeating: 8, count: 60_000)).write(to: second)
        put([second])
        #expect(provider.handle(pasteboard) == nil)
        #expect(model.addTorrentRequest?.items.map(\.displayName) == ["pencere.bin"])
    }
}
