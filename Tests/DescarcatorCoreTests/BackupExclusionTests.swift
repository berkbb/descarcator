// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 458: Time Machine'in yapışkan dışlama işareti yalnızca geçici klasörlerde yazılır ve geri okunur; hangi klasöre
/// dokunulacağına `BackupExclusion.verdict` karar verir.
@Suite struct BackupExclusionTests {
    /// İşaret klasörün kendisine yapışkan öznitelik olarak yazılır, kaldırılabilir; üst klasör işaretlenmez, var olmayan
    /// klasör işaretlenemez.
    @Test func theStickyMarkIsWrittenReadBackAndRemoved() throws {
        let workspace = try Workspace("backup-exclusion")
        let folder = try workspace.mkdir("Yarım/Torrentler")
        #expect(!BackupExclusion.isExcluded(folder))
        #expect(BackupExclusion.set(true, on: folder))
        #expect(BackupExclusion.isExcluded(folder))
        #expect(getxattr(folder.path, "com.apple.metadata:com_apple_backup_excludeItem", nil, 0, 0, XATTR_NOFOLLOW) > 0)
        #expect(!BackupExclusion.isExcluded(workspace.url("Yarım")), "üst klasör işaretlenmez")
        #expect(BackupExclusion.set(false, on: folder))
        #expect(!BackupExclusion.isExcluded(folder))
        #expect(getxattr(folder.path, "com.apple.metadata:com_apple_backup_excludeItem", nil, 0, 0, XATTR_NOFOLLOW) < 0)
        #expect(!BackupExclusion.set(true, on: workspace.url("Yok/Klasör")), "var olmayan klasör işaretlenemez")
    }

    /// Kullanıcının klasörlerine hiç dokunulmaz; indirmelerin saklandığı bir klasör yarım klasörün kendisi ya da içindeyse
    /// işaret kaldırılır; yalnızca uygulamanın klasörü işaretlenir.
    @Test func onlyTheAppsOwnFolderIsMarked() throws {
        let workspace = try Workspace("backup-verdict")
        let home = try workspace.mkdir("home")
        for name in ["Desktop", "Documents", "Downloads", "Movies"] { try workspace.mkdir("home/\(name)") }
        let downloads = try workspace.mkdir("home/Downloads")
        let incomplete = try workspace.mkdir("home/Downloads/Yarım")
        let other = try workspace.mkdir("Torrentler")
        let ruleFolder = try workspace.mkdir("Torrentler/Filmler")
        let transferFolder = try workspace.mkdir("Aktarım")
        func verdict(_ folder: URL) -> BackupExclusion.Verdict {
            BackupExclusion.verdict(for: folder, userFolders: [downloads], dataFolders: [ruleFolder, transferFolder], home: home)
        }
        #expect(verdict(incomplete) == .exclude)
        #expect(verdict(try workspace.mkdir("Ayrı")) == .exclude)
        #expect(verdict(downloads) == .leave, "varsayılan indirme klasörünün kendisi")
        #expect(verdict(home) == .leave)
        #expect(verdict(workspace.root) == .leave, "ev klasörünü içeren klasör")
        #expect(verdict(home.appendingPathComponent("Documents")) == .leave)
        #expect(verdict(home.appendingPathComponent("Desktop")) == .leave)
        #expect(verdict(URL(fileURLWithPath: "/")) == .leave)
        #expect(verdict(workspace.url("Yok")) == .leave, "var olmayan klasör")
        #expect(verdict(other) == .include, "bir kuralın klasörünü içeriyor")
        #expect(verdict(ruleFolder) == .include)
        #expect(verdict(transferFolder) == .include)
        // Bir sembolik bağ kendi hedefi gibi değerlendirilir.
        let link = workspace.url("bag")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: downloads)
        #expect(verdict(link) == .leave)
    }
}
