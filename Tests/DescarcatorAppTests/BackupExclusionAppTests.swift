// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 458: yarım indirme klasörü seçilince Time Machine dışında tutulur, bırakılınca işareti kaldırılır; varsayılan
/// indirme klasörü seçilse de işaretlenmez; eşitleme yedekleri Ayarlar'daki seçeneği izler. Yalnızca geçici klasörler.
@Suite @MainActor struct BackupExclusionAppTests {
    @Test func incompleteFolderAndSyncBackupsFollowTheirSettings() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let first = fixture.root.appendingPathComponent("Yarım", isDirectory: true)
        let second = fixture.root.appendingPathComponent("Yarım 2", isDirectory: true)
        for folder in [first, second] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

        await model.setIncompleteFolder(first).value
        #expect(BackupExclusion.isExcluded(first))
        #expect(!BackupExclusion.isExcluded(fixture.downloads), "indirme klasörüne dokunulmaz")

        await model.setIncompleteFolder(second).value
        #expect(BackupExclusion.isExcluded(second))
        #expect(!BackupExclusion.isExcluded(first), "bırakılan klasörün işareti kaldırılır")

        // Varsayılan indirme klasörünün kendisi yarım klasör seçilirse işaretlenmez.
        await model.setIncompleteFolder(fixture.downloads).value
        #expect(!BackupExclusion.isExcluded(fixture.downloads))
        #expect(!BackupExclusion.isExcluded(second))

        // Bir aktarımın klasörü yarım klasörün içindeyse işaret kaldırılır (bitmiş veri yedeklenir).
        await model.setIncompleteFolder(first).value
        #expect(BackupExclusion.isExcluded(first))
        let kept = first.appendingPathComponent("Bitmiş", isDirectory: true)
        model.insertRecord(TransferRecord(id: TransferID(engine: .aria2, native: "0123456789abcdef"), name: "kept.bin",
                                          status: .completed, directory: kept.path))
        await model.applyBackupExclusions()
        #expect(!BackupExclusion.isExcluded(first))

        await model.setIncompleteFolder(nil).value
        #expect(!BackupExclusion.isExcluded(first))

        // Eşitleme yedekleri: seçenek kapalıyken (varsayılan) işaret yok; açılınca yazılır, kapatılınca kaldırılır.
        try FileManager.default.createDirectory(at: model.syncBackupsDirectory, withIntermediateDirectories: true)
        #expect(!fixture.settings.syncBackupsOutOfTimeMachine)
        await model.applyBackupExclusions()
        #expect(!BackupExclusion.isExcluded(model.syncBackupsDirectory))
        await model.setSyncBackupsOutOfTimeMachine(true).value
        #expect(BackupExclusion.isExcluded(model.syncBackupsDirectory))
        await model.setSyncBackupsOutOfTimeMachine(false).value
        #expect(!BackupExclusion.isExcluded(model.syncBackupsDirectory))
    }

    /// Madde 487: bir torrentin klasörü sonradan (ad denetiminde indirme klasörü kuralıyla) yarım klasörün içine düşerse
    /// işaret açılışı ya da sonraki eklemeyi beklemeden kaldırılır. Eski kodda işaret açılışa kadar kalırdı.
    @Test func aTransferFolderPlacedInsideTheIncompleteFolderLaterLiftsTheMarkAtOnce() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let incomplete = fixture.root.appendingPathComponent("Yarım", isDirectory: true)
        let inside = incomplete.appendingPathComponent("Filme", isDirectory: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        await model.setIncompleteFolder(incomplete).value
        #expect(BackupExclusion.isExcluded(incomplete))

        fixture.settings.folderRulesEnabled = true
        _ = try #require(model.addFolderRule(kind: nil, extensions: ["mkv"], folder: inside))
        let id = TransferID(engine: .transmission, native: String(repeating: "4a", count: 20))
        var record = TransferRecord(id: id, name: "film", status: .paused, directory: incomplete.path)
        record.finalDirectory = fixture.downloads.path
        record.nameCheck = TorrentNameCheck(choice: .keepBoth, starts: false, staging: fixture.root.path, followsFolderRules: true)
        model.insertRecord(record)
        #expect(model.applyFolderRule(toStaged: id, files: [TransferFile(path: "film/film.mkv", length: 4, completed: 0)]) != nil)
        #expect(model.records[id]?.finalDirectory == inside.standardizedFileURL.path)
        #expect(await waitUntil(model, timeout: 30) { !BackupExclusion.isExcluded(incomplete) }, "the mark is lifted without a launch or add")
    }
}
