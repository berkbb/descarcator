// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// macOS güvenlik duvarı (madde 452): socketfilterfw çıktılarının çözümü, kopyalanan komut ve sınırlı okuma. Gerçek
/// socketfilterfw yalnızca son denemede ve yalnızca okuma sorgularıyla çalışır; öbürleri sahte yürütülebilirle.
@Suite struct ApplicationFirewallTests {
    /// Ölçülen çıktılar (macOS 27.0.1) ve ikilideki biçimler; boş, çelişkili ya da tanınmayan çıktı bilinmiyordur.
    @Test func parsesEveryQuery() {
        typealias F = ApplicationFirewall
        #expect(F.parseGlobalState("Firewall is enabled. (State = 1)\n") == .on)
        #expect(F.parseGlobalState("Firewall is enabled. (State = 2) ") == .on)
        #expect(F.parseGlobalState("Firewall is disabled. (State = 0)\n") == .off)
        #expect(F.parseBlockAll("Firewall has block all state set to disabled.\n") == .off)
        #expect(F.parseBlockAll("Firewall is blocking all non-essential incoming connections.\n") == .on)
        #expect(F.parseBlockAll("Firewall is set to block all non-essential incoming connections\n") == .on)
        #expect(F.parseStealthMode("Firewall stealth mode is off\n") == .off)
        #expect(F.parseStealthMode("Firewall stealth mode is on.") == .on)
        let path = "/Applications/My Apps/Descarcator.app/Contents/MacOS/transmission-daemon"
        #expect(F.parseAppBlocked("Incoming connection to \(path) is blocked.\n", path: path) == .blocked)
        #expect(F.parseAppBlocked("Incoming connection to \(path) is permitted.\n", path: path) == .permitted)
        let garbage = ["", "\n \n", "usage: socketfilterfw [-h]", "Firewall has unknown block all state",
                       "Firewall is in undefined block all state", "Error: must be root", "Firewall is enabled. (State = 1)\nFirewall is disabled. (State = 0)"]
        for output in garbage {
            #expect(F.parseGlobalState(output) == .unknown, "\(output.debugDescription)")
            #expect(F.parseBlockAll(output) == .unknown, "\(output.debugDescription)")
            #expect(F.parseStealthMode(output) == .unknown, "\(output.debugDescription)")
            #expect(F.parseAppBlocked(output, path: path) == .unknown, "\(output.debugDescription)")
        }
        // Başka bir yolun satırı, çelişkili satırlar ve bilinmeyen sözcük sayılmaz.
        #expect(F.parseAppBlocked("Incoming connection to /usr/bin/other is blocked.", path: path) == .unknown)
        #expect(F.parseAppBlocked("Incoming connection to \(path) is blocked.\nIncoming connection to \(path) is permitted.", path: path) == .unknown)
        #expect(F.parseAppBlocked("Incoming connection to \(path) is maybe.", path: path) == .unknown)
    }

    /// Neden: kapalı duvar hiçbir şey söylemez; "tümünü engelle" uygulama iznine üstün gelir; "izin verildi" kanıt değildir.
    @Test func causeFollowsTheSnapshot() {
        func cause(_ enabled: ApplicationFirewall.Switch, _ blockAll: ApplicationFirewall.Switch, _ app: ApplicationFirewall.AppState)
            -> ApplicationFirewall.Cause {
            ApplicationFirewall.Snapshot(enabled: enabled, blockAll: blockAll, stealth: .on, app: app).cause
        }
        #expect(cause(.off, .unknown, .unknown) == .none)
        #expect(cause(.on, .on, .permitted) == .blocksAll)
        #expect(cause(.on, .on, .blocked) == .blocksAll)
        #expect(cause(.on, .off, .blocked) == .blocksApp)
        #expect(cause(.on, .unknown, .blocked) == .blocksApp)
        #expect(cause(.on, .off, .permitted) == .unknown)
        #expect(cause(.unknown, .off, .permitted) == .unknown)
        #expect(ApplicationFirewall.Snapshot.unknown.cause == .unknown)
    }

    /// Tek satırlık komut: boşluklu yol çift tırnakta; kabuğun çift tırnakta yorumladığı karakterler tek tırnakta.
    @Test func buildsTheUnblockCommand() {
        let tool = "/usr/libexec/ApplicationFirewall/socketfilterfw"
        #expect(ApplicationFirewall.unblockCommand(for: "/Applications/Descarcator.app/Contents/MacOS/transmission-daemon")
            == "sudo \(tool) --unblockapp \"/Applications/Descarcator.app/Contents/MacOS/transmission-daemon\"")
        #expect(ApplicationFirewall.unblockCommand(for: "/Volumes/My Disk/Apps (Old)/Descarcator.app/Contents/MacOS/transmission-daemon")
            == "sudo \(tool) --unblockapp \"/Volumes/My Disk/Apps (Old)/Descarcator.app/Contents/MacOS/transmission-daemon\"")
        #expect(ApplicationFirewall.unblockCommand(for: "/Users/a/$HOME `x` it's!/d")
            == "sudo \(tool) --unblockapp '/Users/a/$HOME `x` it'\\''s!/d'")
        #expect(ApplicationFirewall.unblockCommand(for: "relative/transmission-daemon") == nil)
        #expect(ApplicationFirewall.unblockCommand(for: "") == nil)
        #expect(ApplicationFirewall.unblockCommand(for: "/a\nrm -rf ~") == nil)
    }

    /// Okuma yalnızca `--get…` sorgularını verir; duvar kapalıysa başka sorgu çalışmaz; zaman aşımı ve eksik program
    /// bilinmiyordur.
    @Test func readsOnlyWithQueries() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DescarcatorFirewall-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appendingPathComponent("arguments.log")
        func script(_ name: String, global: String) throws -> URL {
            let url = folder.appendingPathComponent(name)
            let body = """
            #!/bin/sh
            echo "$1" >> '\(log.path)'
            case "$1" in
            --getglobalstate) echo "\(global)" ;;
            --getblockall) echo "Firewall has block all state set to disabled." ;;
            --getstealthmode) echo "Firewall stealth mode is on" ;;
            --getappblocked) echo "Incoming connection to $2 is blocked." ;;
            *) echo unexpected; exit 64 ;;
            esac
            """
            try Data((body + "\n").utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            return url
        }
        let daemon = URL(fileURLWithPath: "/Applications/My Apps/Descarcator.app/Contents/MacOS/transmission-daemon")
        let on = try script("on", global: "Firewall is enabled. (State = 1)")
        let snapshot = await ApplicationFirewall.read(app: daemon, executable: on, timeout: 5)
        #expect(snapshot == ApplicationFirewall.Snapshot(enabled: .on, blockAll: .off, stealth: .on, app: .blocked))
        #expect(snapshot.cause == .blocksApp)
        let off = try script("off", global: "Firewall is disabled. (State = 0)")
        #expect(await ApplicationFirewall.read(app: daemon, executable: off, timeout: 5).cause == .none)
        let calls = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        #expect(calls == ["--getglobalstate", "--getblockall", "--getstealthmode", "--getappblocked", "--getglobalstate"])
        let slow = folder.appendingPathComponent("slow")
        try Data("#!/bin/sh\nsleep 5\n".utf8).write(to: slow)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: slow.path)
        #expect(await ApplicationFirewall.read(app: daemon, executable: slow, timeout: 0.3) == .unknown)
        #expect(await ApplicationFirewall.read(app: daemon, executable: folder.appendingPathComponent("missing"), timeout: 1) == .unknown)
    }

    /// Bu Mac'in gerçek yanıtı (yalnızca okuma sorguları, yönetici yetkisi olmadan): duvarın durumu tanınır.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: ApplicationFirewall.socketfilterfw.path)))
    func readsThisMacsRealState() async {
        let snapshot = await ApplicationFirewall.read(app: URL(fileURLWithPath: "/nonexistent/transmission-daemon"))
        #expect(snapshot.enabled != .unknown)
        if snapshot.enabled == .on { #expect(snapshot.blockAll != .unknown && snapshot.app != .unknown) }
    }
}

/// Disk şifrelemesi (madde 453): not yalnızca yerel, şifrelenmemiş ve çıkarılabilir ya da harici diskte. Gerçek okuma
/// yalnızca geçici bir klasörün diskinde (diske dokunulmaz).
@Suite struct VolumeEncryptionTests {
    @Test func noteOnlyForLocalUnencryptedRemovableDisks() {
        func volume(_ encrypted: Bool?, removable: Bool?, internal inside: Bool?, local: Bool? = true, type: String? = "apfs") -> VolumeEncryption {
            VolumeEncryption(isEncrypted: encrypted, isRemovable: removable, isInternal: inside, isLocal: local, typeName: type)
        }
        #expect(volume(false, removable: true, internal: false).needsNote)
        #expect(volume(false, removable: false, internal: false).needsNote)
        #expect(volume(false, removable: true, internal: true).needsNote)
        #expect(!volume(true, removable: true, internal: false).needsNote)
        #expect(!volume(false, removable: false, internal: true).needsNote)
        #expect(!volume(nil, removable: true, internal: false).needsNote)
        #expect(!volume(false, removable: nil, internal: nil).needsNote)
        #expect(!volume(false, removable: true, internal: false, local: false).needsNote)
        #expect(!volume(false, removable: true, internal: false, local: nil).needsNote)
        #expect(volume(false, removable: true, internal: false).finderCanEncrypt)
        #expect(volume(false, removable: true, internal: false, type: "hfs").finderCanEncrypt)
        #expect(!volume(false, removable: true, internal: false, type: "msdos").finderCanEncrypt)
        #expect(!volume(false, removable: true, internal: false, type: "exfat").finderCanEncrypt)
    }

    @Test func readsTheNearestExistingFolder() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DescarcatorVolume-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let missing = folder.appendingPathComponent("not yet/created")
        #expect(VolumeEncryption.nearestExistingFolder(missing.path).resolvingSymlinksInPath() == folder.resolvingSymlinksInPath())
        #expect(VolumeEncryption.nearestExistingFolder("").path == "/")
        let volume = try #require(await VolumeEncryption.read(folder: missing.path))
        // Geçici klasör başlangıç diskindedir: iç disk, not yok.
        #expect(volume.isInternal == true && volume.isLocal == true && !volume.needsNote)
    }
}
