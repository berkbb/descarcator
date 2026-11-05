// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Kapalı kapının güvenlik duvarı nedeni (madde 452) ve şifrelenmemiş disk notu (madde 453): model, motor olmadan.
/// socketfilterfw hiç çalışmaz, disk okunmaz (okuyucular sahtedir); pano `copyText` ile kaydedilir.
@Suite @MainActor struct FirewallDiskNoteModelTests {
    static let daemon = "/Applications/My Apps/Descarcator.app/Contents/MacOS/transmission-daemon"

    private final class Seams {
        var asked: [String] = []
        var copied: [String] = []
        var reads: [String] = []
    }

    private static func model(language: String = "tr") throws -> (AppModel, AppSettings, () -> Void) {
        let store = try TestDefaults("DescarcatorFirewall")
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        model.engineInfos[.transmission] = EngineInfo(kind: .transmission, url: URL(fileURLWithPath: daemon), version: "4.1.4", isBundled: true)
        model.readFirewall = { _ in .unknown }
        model.readVolumeEncryption = { _ in nil }
        return (model, settings, {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        })
    }

    /// Kapalı kapıda okunan neden gösterilir, günlüğe yolsuz bir satır yazılır; "Komutu Kopyala" yalnızca panoya yazar.
    @Test(arguments: ["tr", "en", "ro"])
    func closedPortReadsTheFirewallAndCopiesTheCommand(language: String) async throws {
        let (model, settings, cleanUp) = try Self.model(language: language)
        defer { cleanUp() }
        let seams = Seams()
        model.copyText = { seams.copied.append($0) }
        model.readFirewall = { url in
            seams.asked.append(url.path)
            return ApplicationFirewall.Snapshot(enabled: .on, blockAll: .off, stealth: .on, app: .blocked)
        }
        model.portCheck = .closed(51_413)
        await model.readPortFirewallCause(port: 51_413)
        #expect(model.portFirewallCause == .blocksApp && seams.asked == [Self.daemon])
        let lines = model.appLog.entries.map(\.message).filter { $0.hasPrefix("Firewall: ") }
        #expect(lines.count == 1 && !lines[0].contains("/"))
        model.copyFirewallCommand()
        #expect(seams.copied == ["sudo /usr/libexec/ApplicationFirewall/socketfilterfw --unblockapp \"\(Self.daemon)\""])
        #expect(model.toast?.message == settings.t(.toastFirewallCommandCopied))
        #expect(!settings.t(.settingsFirewallBlocksApp).contains("settingsFirewall"))

        // Okuma sürerken sınama yeniden başlarsa eski neden yazılmaz.
        model.readFirewall = { [weak model] _ in
            model?.portCheck = .checking
            return ApplicationFirewall.Snapshot(enabled: .on, blockAll: .on, stealth: .off, app: .permitted)
        }
        await model.readPortFirewallCause(port: 51_413)
        #expect(model.portFirewallCause == nil)
    }

    /// Not okuyucunun söylediğini izler: Finder'ın şifreleyebildiği disk, Mac biçimli olmayan disk, iç disk; boş klasör
    /// okunmaz.
    @Test func diskNoteFollowsTheReader() async throws {
        let (model, _, cleanUp) = try Self.model()
        defer { cleanUp() }
        let seams = Seams()
        model.readVolumeEncryption = { path in
            seams.reads.append(path)
            if path.hasPrefix("/Volumes/USB") { return VolumeEncryption(isEncrypted: false, isRemovable: true, isInternal: false, isLocal: true, typeName: "apfs") }
            if path.hasPrefix("/Volumes/Stick") { return VolumeEncryption(isEncrypted: false, isRemovable: true, isInternal: false, isLocal: true, typeName: "msdos") }
            if path.hasPrefix("/Volumes/Safe") { return VolumeEncryption(isEncrypted: true, isRemovable: true, isInternal: false, isLocal: true, typeName: "apfs") }
            return VolumeEncryption(isEncrypted: false, isRemovable: false, isInternal: true, isLocal: true, typeName: "apfs")
        }
        let cases: [(String, AppModel.DiskEncryptionNote)] = [("/Volumes/USB/İndirilenler", .encryptInFinder), ("/Volumes/Stick/a b", .notMacFormatted),
                                                              ("/Volumes/Safe/x", .none), ("/Users/someone/Downloads", .none)]
        for (path, expected) in cases {
            #expect(model.diskEncryptionNote(for: path) == .none)
            await model.refreshDiskEncryption(for: path)
            #expect(model.diskEncryptionNote(for: path) == expected, "\(path)")
        }
        await model.refreshDiskEncryption(for: "")
        #expect(seams.reads == cases.map(\.0) && model.diskEncryptionNote(for: "") == .none)
        // Disk sonradan şifrelenince not kalkar.
        model.readVolumeEncryption = { _ in VolumeEncryption(isEncrypted: true, isRemovable: true, isInternal: false, isLocal: true, typeName: "apfs") }
        await model.refreshDiskEncryption(for: "/Volumes/USB/İndirilenler")
        #expect(model.diskEncryptionNote(for: "/Volumes/USB/İndirilenler") == .none)
    }
}

// MARK: - Düzen

/// Ayarlar › Torrentler'in güvenlik duvarı satırı (üç neden), Ayarlar › Aktarımlar'ın, Bağlantı Ekle sayfasının (FAT32 notuyla
/// birlikte, küçük ekranda) ve eşitleme sayfasının disk notu: her dilde. Her dil tek alt süreçte (reflexion episode 45).
@Suite struct FirewallDiskNoteLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func firewallAndDiskNotesLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 90) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.runFirewallDiskNotes(language: language, widths: [460, 520, 600]) }
            exit(code)
        }
        NetworkLayoutTests.report(result)
    }
}

extension WindowLayoutHarness {
    /// - Returns: 0 başarı; 3 sayfa açılmadı; 4 sayfa ekrandan yüksek; 6 içerik genişliği aşıyor; 42 bir metin eksik.
    static func runFirewallDiskNotes(language: String, widths: [Int]) -> Int32 {
        withLogModel(language: language) { model, settings in
            for key in [LKey.settingsFirewallBlocksApp, .settingsFirewallBlocksAll, .settingsFirewallUnknown, .diskUnencryptedNote,
                        .diskUnencryptedNoteNotMac] where settings.t(key) == key.rawValue { return 42 }
            model.engineStates = [.transmission: .running(version: "4.1.4")]
            model.engineInfos[.transmission] = EngineInfo(kind: .transmission, url: URL(fileURLWithPath: FirewallDiskNoteModelTests.daemon),
                                                          version: "4.1.4", isBundled: true)
            model.readFirewall = { _ in .unknown }
            model.portCheck = .closed(65_535)
            for cause in [ApplicationFirewall.Cause.blocksApp, .blocksAll, .unknown] {
                model.portFirewallCause = cause
                for width in widths {
                    let view = AnyView(TorrentSettings().environment(model).environment(settings))
                    let code = fitsWidth(view, width: width, height: 1_600, name: "\(language)-settings-firewall-\(cause.rawValue)-\(width)")
                    if code != 0 { return code }
                }
            }

            // Disk notu: sahte okuyucu FAT biçimli, şifrelenmemiş çıkarılabilir bir disk söyler (disk okunmaz).
            let usb = "/Volumes/DescUSB-\(UUID().uuidString.prefix(6))"
            let probe = FakeDiskProbe()
            probe.attach(usb, name: "USB", uuid: "USB-UUID", type: "msdos")
            model.diskProbe = probe
            let unencrypted = VolumeEncryption(isEncrypted: false, isRemovable: true, isInternal: false, isLocal: true, typeName: "msdos")
            model.readVolumeEncryption = { $0.hasPrefix(usb) ? unencrypted : nil }
            let folder = URL(fileURLWithPath: usb + "/A very long folder name for downloads that keeps going on and on", isDirectory: true)
            model.unencryptedDiskNotes[folder.path] = .notMacFormatted
            settings.downloadDirectory = folder
            for width in widths {
                let view = AnyView(TransferSettings().environment(model).environment(settings))
                let code = fitsWidth(view, width: width, height: 1_600, name: "\(language)-settings-disk-note-\(width)")
                if code != 0 { return code }
            }
            let links = (0..<30).map { "https://downloads.example-mirror-with-a-very-long-host-name.org/releases/2026/11/\($0)/build-\($0).dmg" }
            for screenHeight in [560, 760] {
                let request = AddLinksRequest(text: links.joined(separator: "\n"), directory: folder, followsRules: false)
                let code = presentAddLinksSheet(request, model: model, settings: settings, screenHeight: CGFloat(screenHeight),
                                                name: "\(language)-addlinks-disk-note-\(screenHeight)")
                if code != 0 { return code }
            }
            model.syncPairRequest = SyncPairRequest(draft: SyncPair(localPath: folder.path, remote: "server", remotePath: "backup", mode: .upload),
                                                    isNew: true)
            let sheet = NSHostingController(rootView: SyncPairSheet().environment(model).environment(settings)
                .environment(\.sheetScreenHeight, 700))
            let size = sheet.sizeThatFits(in: CGSize(width: SyncPairSheet.width, height: .greatestFiniteMagnitude))
            guard size.width <= SyncPairSheet.width + 0.5 else {
                FileHandle.standardError.write(Data("\(language) sync disk note: \(Int(size.width)) wide\n".utf8))
                return 6
            }
            model.syncPairRequest = nil
            return 0
        }
    }
}
