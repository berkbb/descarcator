// SPDX-License-Identifier: GPL-3.0-only
@testable import Descarcator
import DescarcatorCore
import Foundation
import Testing

/// Madde 487: madde 461'in tanımlayıcı sızıntı denetimi `AppModel.quickLook`'un gerçek yolunu da kapsar (önbellek klasörü,
/// indirme görevi, karantina, panel kapanınca silme; yarıda kesilen önizlemenin `catch`'i). İndirme `quickLookFetch`
/// deliğinden gelir: rclone ve gerçek Hızlı Bakış paneli yoktur. Sayım alt süreçte yapılır (paralel testler sayıyı
/// oynatır); çocuk sayıları yazıp 0 ile çıkar, karar burada verilir (başarısız bir çıkış testi çocuğun çıktısını kaybeder).
/// Finder birimleri gerçek bir NFS bağlaması ister; bu denetimde yoktur.
@Suite struct QuickLookDescriptorAppTests {
    @Test func quickLookRoundsLeaveTheDescriptorCountFlat() async {
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            ChildWatchdog.arm(120)
            let report = await QuickLookDescriptorProbe.run()
            print(report)
            fflush(stdout)
            exit(0)
        }
        let report = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        let line = report.split(whereSeparator: \.isNewline).first { $0.hasPrefix("descriptors before ") }
        let words = line?.split(separator: " ") ?? []
        let counts = words.count >= 5 ? (Int(words[2]), Int(words[4])) : (nil, nil)
        #expect(counts.0 != nil && counts.1 != nil, "\(report)")
        if let before = counts.0, let after = counts.1 { #expect(after - before <= QuickLookDescriptorProbe.tolerance, "\(report)") }
        if ProcessInfo.processInfo.environment["DESCARCATOR_FD_REPORT"] == "1" { print(report) }
    }
}

@MainActor
enum QuickLookDescriptorProbe {
    nonisolated static let rounds = 30
    /// Sistem çerçevelerinin tembel açtıkları için küçük bir pay (madde 461 ile aynı).
    nonisolated static let tolerance = 3

    static func run() async -> String {
        guard let fixture = try? await Fixture() else { return "no fixture" }
        let model = fixture.model
        model.mainBrowser.browser = RemoteBrowserState(remote: RemoteConnection(name: "ev-nas", type: "sftp"), path: "", entries: [])
        model.quickLookFetch = { entry, file in
            try await Task.sleep(for: .milliseconds(2))
            try Data("Descarcator \(entry.name)\n".utf8).write(to: file)
        }
        // Çift turlar önizlemeyi gösterip paneli kapatır, tek turlar indirme sürerken durdurur.
        func round(_ index: Int) async -> Bool {
            let entry = RemoteEntry(path: "belgeler/önizleme \(index).txt", name: "önizleme \(index).txt", size: 32, modified: nil,
                                    isDirectory: false)
            model.quickLook(entry)
            let task = model.mainBrowser.quickLookTask
            if index.isMultiple(of: 2) {
                await task?.value
                guard let file = model.mainBrowser.quickLookURL else { return false }
                model.quickLookClosed(file)
                model.endQuickLook()
            } else {
                model.endQuickLook()
                await task?.value
            }
            let left = (try? FileManager.default.contentsOfDirectory(atPath: model.quickLookDirectory.path)) ?? []
            return left.isEmpty
        }
        guard await round(0), await round(1) else { await fixture.cleanUp(); return "warm-up preview failed" }
        let before = openDescriptors()
        for index in 2..<(rounds + 2) {
            guard await round(index) else { await fixture.cleanUp(); return "preview \(index) failed or left its cache" }
        }
        let after = openDescriptors()
        await fixture.cleanUp()
        return "descriptors before \(before.count) after \(after.count) previews \(rounds)"
    }

    /// Açık tanımlayıcılar: `/dev/fd` girdileri, listelemenin kendi tanımlayıcısı hariç.
    nonisolated static func openDescriptors() -> Set<Int32> {
        guard let directory = opendir("/dev/fd") else { return [] }
        defer { closedir(directory) }
        let own = dirfd(directory)
        var result: Set<Int32> = []
        while let entry = readdir(directory) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                String(decoding: raw.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if let fd = Int32(name), fd != own { result.insert(fd) }
        }
        return result
    }
}
