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
}
