// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 505: çalışmanın önceki klasör hâli diske yazılıp okunur (0600, klasör 0700), biten kayıtlarınki silinir; bir
/// klasör indirmesinin getirdikleri önceden duran dosyaları içermez.
@Suite struct RunBeforeStatesTests {
    @Test func beforeStatesRoundTripPruneAndNameOnlyWhatTheRunBrought() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RunBeforeStates-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("album", isDirectory: true)
        func write(_ path: String) throws {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: url)
        }
        // Klasör yoktu: getirilen, klasörün tamamıdır.
        let missing = LocalFolderSnapshot.take(folder)
        try write("a.txt")
        #expect(missing.receivedItems(in: .take(folder)) == [folder])

        try write("old/keep.txt")
        let before = LocalFolderSnapshot.take(folder)
        try write("new.txt")
        try write("old/inner.txt")
        try write("fresh/deep/x.txt")
        try write("fresh/y.txt")
        #expect(before.receivedItems(in: .take(folder)).map { $0.path.replacingOccurrences(of: folder.path + "/", with: "") }
                == ["fresh", "new.txt", "old/inner.txt"])

        let store = RunBeforeStates(directory: root.appendingPathComponent("states", isDirectory: true))
        let kept = TransferID(engine: .rclone, native: UUID().uuidString)
        let finished = TransferID(engine: .rclone, native: UUID().uuidString)
        #expect(store.url(for: TransferID(engine: .rclone, native: "../x")) == nil)
        #expect(store.url(for: TransferID(engine: .aria2, native: UUID().uuidString)) == nil)
        #expect(store.save(before, for: kept) && store.save(missing, for: finished))
        #expect(store.load(for: kept) == before)
        let mode = try FileManager.default.attributesOfItem(atPath: try #require(store.url(for: kept)).path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(store.prune(keeping: [kept]) == 1)
        #expect(store.load(for: finished) == nil && store.load(for: kept) == before)
        try Data("not json".utf8).write(to: try #require(store.url(for: kept)))
        #expect(store.load(for: kept) == nil)
        store.remove(for: kept)
        #expect(DirectoryEntries.names(atPath: store.directory.path) == [])
    }
}
