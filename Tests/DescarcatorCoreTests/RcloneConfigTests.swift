// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// rclone yapılandırma şifrelemesi (anahtar zinciri).
@Suite struct RcloneConfigTests {
    @Test func detectsConfigStateLikeRclone() throws {
        let workspace = try Workspace("rclone-state")
        let url = workspace.url("rclone.conf")
        #expect(RcloneConfigFile.state(of: url) == .missing)
        try workspace.write("rclone.conf", Data("# açıklama\n\n; başka\n".utf8))
        #expect(RcloneConfigFile.state(of: url) == .empty)
        try workspace.write("rclone.conf", Data("\n[nas]\ntype = sftp\n".utf8))
        #expect(RcloneConfigFile.state(of: url) == .plain)
        try workspace.write("rclone.conf", Data("# Encrypted rclone configuration File\n\nRCLONE_ENCRYPT_V0:\nZm9v\n".utf8))
        #expect(RcloneConfigFile.state(of: url) == .encrypted)
    }

    @Test func backupIsAPrivateCopyThatNeverOverwrites() throws {
        let workspace = try Workspace("rclone-backup")
        let config = try workspace.write("rclone.conf", Data("[nas]\ntype = sftp\npass = gizli\n".utf8))
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        let first = try RcloneConfigFile.backup(config, into: workspace.url("backups"), date: date)
        let second = try RcloneConfigFile.backup(config, into: workspace.url("backups"), date: date)
        #expect(first != second)
        #expect(try Data(contentsOf: first) == Data(contentsOf: config))
        #expect(try Data(contentsOf: second) == Data(contentsOf: config))
        #expect(first.lastPathComponent.hasPrefix("rclone ") && first.pathExtension == "conf")
        #expect(posixPermissions(first) == 0o600)
        #expect(posixPermissions(workspace.url("backups")) == 0o700)
    }

    @Test func passwordCommandIsQuotedForRcloneAndForTheShell() async throws {
        let keychain = RcloneKeychain()
        let config = URL(fileURLWithPath: "/Users/x/My \"Configs\"/it's rclone.conf")
        #expect(keychain.passwordCommand(for: config) == [
            "/usr/bin/security", "find-generic-password", "-s", RcloneKeychain.service, "-a", config.path, "-w",
        ])
        // rclone listeyi CSV kuralıyla böler: boşluklu öğe tırnaklanır, içteki tırnak ikilenir.
        #expect(keychain.passwordCommandValue(for: config)
            == "/usr/bin/security find-generic-password -s \(RcloneKeychain.service) -a \"/Users/x/My \"\"Configs\"\"/it's rclone.conf\" -w")
        #expect(RcloneKeychain(keychain: URL(fileURLWithPath: "/tmp/k.keychain")).passwordCommand(for: config).last == "/tmp/k.keychain")
        #expect(RcloneKeychain.interactiveQuoted("a\"b\\c d") == "\"a\\\"b\\\\c d\"")

        // Ayarlar'da gösterilen satırlar kabukta aynı değerleri verir.
        let setup = keychain.terminalSetup(for: config, includeConfigPath: true)
        let shell = try await OneShot.run(URL(fileURLWithPath: "/bin/zsh"), arguments: [
            "-f", "-c", setup + "\nprintf '%s\\n%s' \"$RCLONE_CONFIG\" \"$RCLONE_PASSWORD_COMMAND\"",
        ], timeout: 10)
        #expect(shell.text == config.path + "\n" + keychain.passwordCommandValue(for: config))
        #expect(!keychain.terminalSetup(for: config, includeConfigPath: false).contains("RCLONE_CONFIG="))
    }

    @Test func rcdArgumentsCarryThePasswordCommandButNoSecret() {
        let command = RcloneKeychain().passwordCommandValue(for: URL(fileURLWithPath: "/tmp/rclone.conf"))
        let arguments = RcloneService.arguments(port: 5572, configFile: URL(fileURLWithPath: "/tmp/rclone.conf"),
                                                stateDirectory: URL(fileURLWithPath: "/tmp/state"), passwordCommand: command)
        #expect(Array(arguments.suffix(2)) == ["--password-command", command])
        #expect(!arguments.contains { $0.contains("RCLONE_RC_PASS") || $0.contains("--rc-pass") })
        let plain = RcloneService.arguments(port: 5572, configFile: URL(fileURLWithPath: "/tmp/rclone.conf"),
                                            stateDirectory: URL(fileURLWithPath: "/tmp/state"), passwordCommand: nil)
        #expect(!plain.contains("--password-command"))
    }

    /// Gerçek rclone ve geçici bir anahtar zinciri: şifreleme, yedek, `--password-command` ile rcd, Terminal satırları,
    /// dışarıdan eklenen bağlantı ve şifrenin kaldırılması.
    @Test(.enabled(if: vendoredEngine(.rclone) != nil))
    func encryptsWithAKeychainPasswordAndEverythingStillReadsIt() async throws {
        let workspace = try Workspace("rclone-vault")
        let keychainFile = try TemporaryKeychain(in: workspace.root)
        defer { keychainFile.delete() }
        let keychain = RcloneKeychain(keychain: keychainFile.url)
        let rclone = try #require(vendoredEngine(.rclone))
        let remoteRoot = try workspace.mkdir("remote")
        let config = try workspace.write("config/rclone.conf", Data("[eski]\ntype = alias\nremote = \(remoteRoot.path)\n".utf8))
        #expect(await keychain.hasPassword(for: config) == false)

        let vault = RcloneConfigVault(executable: rclone, config: config, keychain: keychain)
        let backup = try #require(try await vault.encrypt(backupDirectory: workspace.url("backups")))
        #expect(RcloneConfigFile.state(of: config) == .encrypted)
        #expect(try String(contentsOf: config, encoding: .utf8).contains("eski") == false)
        #expect(try String(contentsOf: backup, encoding: .utf8).contains("[eski]"))
        #expect(await keychain.hasPassword(for: config))
        // Zaten şifreliyse bir şey yapılmaz, yeni yedek alınmaz.
        #expect(try await vault.encrypt(backupDirectory: workspace.url("backups")) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: workspace.url("backups").path).count == 1)

        let service = RcloneService(stateDirectory: workspace.url("state"))
        _ = try await service.start(executable: rclone, configFile: config, passwordCommand: keychain.passwordCommandValue(for: config),
                                    onExit: { _ in })
        let client = try #require(await service.client)
        #expect(try await client.remotes().map(\.name) == ["eski"])
        try await client.createRemote(name: "yeni", type: "alias", parameters: ["remote": remoteRoot.path])
        #expect(RcloneConfigFile.state(of: config) == .encrypted)

        // Terminal: Ayarlar'daki satırlarla aynı yapılandırma okunur ve değiştirilir; çalışan rcd değişikliği görür.
        let script = keychain.terminalSetup(for: config, includeConfigPath: true)
            + "\n\"$1\" config create terminal alias remote \"$2\" >/dev/null && \"$1\" listremotes"
        let terminal = try await OneShot.run(URL(fileURLWithPath: "/bin/zsh"), arguments: [
            "-f", "-c", script, "zsh", rclone.path, remoteRoot.path,
        ], timeout: 60)
        #expect(terminal.exitCode == 0, "\(terminal.text)")
        #expect(terminal.text.contains("yeni:") && terminal.text.contains("terminal:"))
        #expect(RcloneConfigFile.state(of: config) == .encrypted)
        #expect(await eventually(timeout: 10) { (try? await client.remotes().map(\.name)) == ["eski", "terminal", "yeni"] })
        await service.stop()

        // Parolası anahtar zincirinde olmayan şifreli dosya açılamaz.
        let copy = workspace.url("copy/rclone.conf")
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: config, to: copy)
        await #expect(throws: RcloneConfigError.passwordMissing) {
            try await RcloneConfigVault(executable: rclone, config: copy, keychain: keychain).decrypt()
        }
        // Kullanıcının girdiği parola (boşluk, tırnak, ters bölü) aynen saklanır; ASCII dışı harfler reddedilir
        // (`security -w` onları onaltılık yazar, rclone yanlış parola okurdu).
        await #expect(throws: RcloneConfigError.unsupportedPassword) { try await keychain.store("çğış", for: copy) }
        #expect(await keychain.hasPassword(for: copy) == false)
        let typed = "eski \"parola\" \\ son "
        try await keychain.store(typed, for: copy)
        let readBack = try await OneShot.run(RcloneKeychain.tool, arguments: Array(keychain.passwordCommand(for: copy).dropFirst()), timeout: 30)
        #expect(readBack.text.trimmingCharacters(in: .newlines) == typed)

        // Şifre kaldırılınca dosya yeniden düz metin olur; parola anahtar zincirinde kalır.
        try await vault.decrypt()
        #expect(RcloneConfigFile.state(of: config) == .plain)
        #expect(try String(contentsOf: config, encoding: .utf8).contains("[terminal]"))
        #expect(await keychain.hasPassword(for: config))
    }
}
