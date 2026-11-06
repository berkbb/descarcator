// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 124 (bitmiş dosyanın özeti), 117 (kural klasöründe {year}/{month}) ve 83 (ekleme sayfalarında boş alan).
@Suite @MainActor struct DownloadInfoAppTests {
    @Test func checksumWindowOpensOnlyForAFinishedFileAndCopies() async throws {
        let fixture = try ArchiveFixture()
        let (model, settings, cleanUp) = try ArchiveFixture.makeModel()
        defer { cleanUp() }
        final class Copied: @unchecked Sendable { var value: [String] = [] }
        let copied = Copied()
        model.copyText = { copied.value.append($0) }
        model.injectForPreview(fixture.transfers)
        #expect(model.canComputeChecksum(fixture.zip) && !model.canComputeChecksum(fixture.running))
        model.requestFileChecksum(fixture.zip.id)
        let request = try #require(model.fileChecksumRequest)
        #expect(request.url == fixture.url(fixture.zip))
        let state = await AppModel.computeChecksum(request.url, algorithm: .sha256)
        let expected = try FileChecksum.digest(of: fixture.url(fixture.zip))
        #expect(state == .done(expected))
        model.copyChecksum(expected)
        #expect(copied.value == [expected] && model.shownToasts.last == settings.t(.checksumCopied))
        // Klasör (torrent) ve yerinde olmayan dosya: pencere açılmaz, söylenir.
        model.fileChecksumRequest = nil
        model.requestFileChecksum(fixture.folder.id)
        #expect(model.fileChecksumRequest == nil && model.shownToasts.last == settings.t(.checksumNotAFile))
        model.requestFileChecksum(fixture.gone.id)
        #expect(model.fileChecksumRequest == nil && model.shownToasts.last == settings.t(.checksumFileMissing))
    }

    @Test func datedRuleFoldersAndFreeSpaceReachTheAddSheets() async throws {
        let (model, settings, cleanUp) = try ArchiveFixture.makeModel()
        defer { cleanUp() }
        model.clock = { Date(timeIntervalSince1970: 1_796_081_400) }
        let downloads = URL(fileURLWithPath: "/Users/someone/Downloads", isDirectory: true)
        settings.folderRulesEnabled = true
        settings.folderRules = [DownloadFolderRule(kind: .video, folder: "/Users/someone/Movies", dateSubfolders: true)]
        let expected = settings.folderRules[0].targetURL(at: model.clock())
        #expect(expected.deletingLastPathComponent().deletingLastPathComponent().path == "/Users/someone/Movies")
        let links = LinkClassifier.classify(text: "https://example.org/a.mkv")
        let plan = model.folderRulePlan(for: links, directory: downloads, followsRules: true)
        #expect(plan.folder == expected && plan.rule != nil)
        var item = PendingTorrent(source: .file(URL(fileURLWithPath: "/tmp/x.torrent"), Data(),
                                                TorrentMetainfo(name: "f", files: [.init(path: "f/a.mkv", length: 10)], isPrivate: false)),
                                  destination: downloads, startNow: true)
        item.automaticFolder = downloads
        model.applyFolderRules(to: &item)
        #expect(item.destination == expected)

        // Madde 83: disk ana aktörün dışında okunur (burada sahtesi); 1 GiB pay boş bırakılır.
        let space = FolderSpace(volumeName: "Disk", capacity: DiskCapacity(available: 5_000_000_000, total: 500_000_000_000))
        model.readFolderSpace = { _ in space }
        await model.refreshFolderSpace(for: expected.path)
        #expect(model.folderSpace(for: expected.path) == space)
        #expect(space.fits(nil) && space.fits(3_000_000_000) && !space.fits(4_500_000_000))
    }
}
