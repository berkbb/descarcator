// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// rclone yapılandırma şifrelemesi (anahtar zinciri), adım adım yapılandırma ve dosya izleme.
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

    @Test func parsesConfigSteps() throws {
        let question: JSONValue = [
            "State": "teamdrive_ok", "Error": "", "Result": "",
            "Option": [
                "Name": "config_change_team_drive", "Help": "Configure this as a Shared Drive (Team Drive)?\n", "Type": "bool",
                "Default": false, "DefaultStr": "false", "Exclusive": true, "Required": false, "IsPassword": false,
                "Examples": [["Value": "true", "Help": "Yes"], ["Value": "false", "Help": "No"]],
            ],
        ]
        let step = try RcloneConfigStep(question)
        #expect(step.option == "config_change_team_drive")
        #expect(step.state == "teamdrive_ok")
        #expect(step.type == "bool" && step.defaultValue == "false" && step.isExclusive && !step.isRequired)
        #expect(step.choices == [.init(value: "true", help: "Yes"), .init(value: "false", help: "No")])
        #expect(!step.isFinished && step.error == nil)

        let done = try RcloneConfigStep(["State": "", "Option": .null, "Error": "", "Result": ""])
        #expect(done.isFinished && done.error == nil)
        let note = try RcloneConfigStep(["State": "", "Option": .null, "Error": "No Shared Drives found in your account"])
        #expect(note.isFinished && note.error == "No Shared Drives found in your account")
        #expect(throws: RPCError.self) { try RcloneConfigStep(.array([])) }

        // rclone `ConfigError`: soru yok ama durum var → akış bitmedi, o durumdan sürer (OneDrive drive'ları listelenemedi).
        let jump = try RcloneConfigStep(["State": "driveid", "Option": .null, "Result": "",
                                         "Error": "Failed to query available drives\nEnter the drive ID manually instead"])
        #expect(!jump.isFinished && jump.isJump && jump.option == nil)
        #expect(!step.isJump && !done.isJump)
        let next = RcloneConfigStep(state: "driveid_end", option: "config_driveid_fixed", help: "Drive ID")
        let shown = next.showing(jump.error)
        #expect(shown.error == jump.error && shown.option == "config_driveid_fixed" && shown.state == "driveid_end")
        #expect(next.showing(nil) == next)

        // Kendi istemci kimliğine yardım bağlantısı yalnızca istemci kimliği adımlarında gösterilir.
        let clientSteps = ["config_shared_client_id", "client_id", "client_secret"].map { RcloneConfigStep(state: "s", option: $0) }
        #expect(clientSteps.allSatisfy { $0.isClientIDStep })
        #expect(!step.isClientIDStep && !next.isClientIDStep && !done.isClientIDStep)
    }

    /// OneDrive drive sorusu: adı olan drive'lar önce, rclone'un yalnızca kimliğiyle gösterdiği drive'lar "Diğer
    /// drive'lar" altında; hesabın kişisel ya da iş OneDrive'ı önceden seçilir.
    @Test func oneDriveDrivesAreSplitIntoNamedAndOther() {
        func step(_ choices: [(String, String)], default value: String = "") -> RcloneConfigStep {
            RcloneConfigStep(state: "driveid_final", option: "config_driveid", help: "Select drive you want to use",
                             defaultValue: value, choices: choices.map { .init(value: $0.0, help: $0.1) })
        }
        let personal = DriveChoices(step([("b!AAA", "OneDrive (personal)"), ("b!BBB", " (personal)"), ("b!CCC", "b!CCC (personal)"),
                                          ("b!DDD", ""), ("b!EEE", "Photos (personal)")]))
        #expect(personal.named.map(\.value) == ["b!AAA", "b!EEE"])
        #expect(personal.unnamed.map(\.value) == ["b!BBB", "b!CCC", "b!DDD"])
        #expect(personal.preferred == "b!AAA")
        // rclone'un varsayılanı adlı drive'lardaysa o seçilir.
        #expect(DriveChoices(step([("a", "Belgeler (documentLibrary)"), ("b", "OneDrive (business)")], default: "a")).preferred == "a")
        // İş hesabı: belge kitaplığı değil, kullanıcının OneDrive'ı.
        let business = DriveChoices(step([("a", "Belgeler (documentLibrary)"), ("b", "OneDrive (business)")]))
        #expect(business.preferred == "b" && business.unnamed.isEmpty)
        #expect(DriveChoices(step([("a", "Ekip (documentLibrary)")])).preferred == "a")
        // Yalnızca adsız drive'lar: hiçbiri önceden seçilmez ("Diğer…").
        #expect(DriveChoices(step([("b!x", ""), ("b!y", " (personal)")])).preferred == nil)
        #expect(DriveChoices.type(of: .init(value: "b!y", help: " (personal)")) == "personal")
        #expect(DriveChoices.name(of: .init(value: "z", help: "Ad (soyad) (business)")) == "Ad (soyad)")
        #expect(DriveChoices.type(of: .init(value: "z", help: "Yalnızca ad")) == nil)

        // Gerçek kişisel hesap biçimi (değerler uydurma): adsız drive'ların adı, kimliğinden farklı bir GUID'dir ve
        // rclone'un varsayılanı listedeki ilk (adsız) drive olabilir. Hesabın kendi OneDrive'ı seçilmeli.
        let guidNamed = DriveChoices(step([
            ("b!Zx81kQp_4mTr7VwLnc2oYdHs0aJe5UbG9fKi3yWtXq6PlRvN", "11111111-AAAA-4BBB-8CCC-DDDDDDDDDDDD (personal)"),
            ("0123456789abcdef", "OneDrive (personal)"),
            ("b!Qm2tLw9_xR4kVa7NcEy1oPd3HsG6bJf8iUqZ0lTnKgWv5rY", "22222222-eeee-4fff-9aaa-bbbbbbbbbbbb (personal)"),
            ("b!Hd5sYq1_nW8pRt3LxVk6oMa2CjE9gZf4bUiN7lQwPyTr0vK", "fedcba9876543210 (personal)"),
        ], default: "b!Zx81kQp_4mTr7VwLnc2oYdHs0aJe5UbG9fKi3yWtXq6PlRvN"))
        #expect(guidNamed.named.map(\.value) == ["0123456789abcdef"])
        #expect(guidNamed.unnamed.count == 3)
        #expect(guidNamed.preferred == "0123456789abcdef")
        #expect(DriveChoices.looksLikeIdentifier("OneDrive") == false)
        #expect(DriveChoices.looksLikeIdentifier("Belgeler 2026") == false)
    }

    /// Paylaşılan Google istemci kimliğini kullanan Drive bağlantıları `config/dump`'tan tanınır.
    @Test func drivesWithoutTheirOwnClientUseTheSharedGoogleClient() async throws {
        let transport = FakeTransport([FakeTransport.json([
            "paylasilan": ["type": "drive", "token": "{}"],
            "kendi": ["type": "drive", "client_id": "kimlik.apps.googleusercontent.com", "token": "{}"],
            "hizmet": ["type": "drive", "service_account_file": "/tmp/anahtar.json"],
            "bos": ["type": "drive", "client_id": ""],
            "nas": ["type": "sftp", "host": "nas"],
        ])])
        let remotes = try await RcloneClient(port: 5572, user: "u", password: "p", transport: transport).remotes()
        #expect(remotes.map(\.name) == ["bos", "hizmet", "kendi", "nas", "paylasilan"])
        #expect(remotes.filter(\.usesSharedGoogleClient).map(\.name) == ["bos", "paylasilan"])
        #expect(ConnectionProfile.googleCloudCredentials.host == "console.cloud.google.com")
    }

    @Test func remoteSetupUsesTheNonInteractiveStateMachine() async throws {
        let transport = FakeTransport([
            FakeTransport.json(["State": "*oauth-islocal,teamdrive,oauth,", "Error": "",
                                "Option": ["Name": "config_is_local", "Type": "bool", "DefaultStr": "true"]]),
            FakeTransport.json(["State": "", "Option": .null, "Error": ""]),
            FakeTransport.json(["status": "running", "authUrl": "http://127.0.0.1:53682/auth?state=abc"]),
            FakeTransport.json(["status": "running", "authUrl": "https://example.com/auth?state=abc"]),
            FakeTransport.json(["status": "stopped"]),
            FakeTransport.json([:]),
        ])
        let client = RcloneClient(port: 5572, user: "u", password: "p", transport: transport)
        let first = try await client.beginRemoteSetup(name: "Drive", type: "drive", parameters: ["client_id": "kimlik"])
        #expect(first.option == "config_is_local")
        let done = try await client.continueRemoteSetup(name: "Drive", state: first.state, result: "true",
                                                        parameters: ["config_auth_no_browser": "true"])
        #expect(done.isFinished)
        #expect(try await client.oauthURL() == URL(string: "http://127.0.0.1:53682/auth?state=abc"))
        // Yalnızca 127.0.0.1 üzerindeki http adresi tarayıcıda açılır.
        #expect(try await client.oauthURL() == nil)
        #expect(try await client.oauthURL() == nil)
        try await client.stopOAuth()

        let requests = transport.recorded
        #expect(requests.map(\.url.path) == ["/config/create", "/config/update", "/config/oauthstatus", "/config/oauthstatus",
                                             "/config/oauthstatus", "/config/oauthstop"])
        #expect(requests[0].body["type"]?.string == "drive")
        #expect(requests[0].body["parameters"]?["client_id"]?.string == "kimlik")
        #expect(requests[0].body["opt"]?["nonInteractive"]?.bool == true)
        #expect(requests[0].body["opt"]?["obscure"]?.bool == true)
        #expect(requests[1].body["opt"]?["continue"]?.bool == true)
        #expect(requests[1].body["opt"]?["state"]?.string == "*oauth-islocal,teamdrive,oauth,")
        #expect(requests[1].body["opt"]?["result"]?.string == "true")
        #expect(requests[1].body["parameters"]?["config_auth_no_browser"]?.string == "true")
    }

    @Test func browserSignInKindsSendOnlyTheGivenClientCredentials() {
        #expect(ConnectionKind.allCases.filter(\.usesBrowserSignIn).map(\.backend)
            == ["drive", "onedrive", "dropbox", "box", "pcloud", "google cloud storage"])
        var draft = ConnectionDraft(name: "İş Drive", kind: .drive)
        #expect(draft.problems(existingNames: []).isEmpty)
        #expect(draft.parameters.isEmpty)
        draft.values[.clientID] = " kimlik.apps.googleusercontent.com "
        draft.values[.clientSecret] = " gizli "
        // Gizli değerler kırpılmaz (boşluk parolanın parçası olabilir).
        #expect(draft.parameters == ["client_id": "kimlik.apps.googleusercontent.com", "client_secret": " gizli "])
        #expect(ConnectionField.clientSecret.isSecret && !ConnectionField.clientID.isSecret)
        #expect(ConnectionProfile.googleDrive.documentation.absoluteString.hasPrefix("https://rclone.org/drive/"))
        #expect(ConnectionProfile.sharePoint.kind == .onedrive && ConnectionProfile.sharePoint.usesBrowserSignIn)
    }

    @Test func watcherSeesNewReplacedAndAppendedFiles() async throws {
        let workspace = try Workspace("rclone-watch")
        // Klasör henüz yok: var olan en yakın üst klasör izlenir.
        let url = workspace.url("later/rclone/rclone.conf")
        let counter = Counter()
        let watcher = FileChangeWatcher(url: url, debounce: 0.1) { counter.increment() }
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(200))

        try workspace.write("later/rclone/rclone.conf", Data("[a]\ntype = local\n".utf8))
        #expect(await eventually(timeout: 5) { counter.value >= 1 })

        // rclone gibi: başka bir yerde yazılıp yerine taşınan dosya.
        try await Task.sleep(for: .milliseconds(300))
        var seen = counter.value
        let replacement = try workspace.write("elsewhere/new.conf", Data("[b]\ntype = local\n".utf8))
        _ = try FileManager.default.replaceItemAt(url, withItemAt: replacement)
        #expect(await eventually(timeout: 5) { counter.value > seen })

        // Yerinde ekleme (Terminal'de `>>`).
        try await Task.sleep(for: .milliseconds(300))
        seen = counter.value
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n[c]\ntype = local\n".utf8))
        try handle.close()
        #expect(await eventually(timeout: 5) { counter.value > seen })

        watcher.stop()
        try await Task.sleep(for: .milliseconds(200))
        seen = counter.value
        try workspace.write("later/rclone/rclone.conf", Data("[d]\ntype = local\n".utf8))
        try await Task.sleep(for: .milliseconds(500))
        #expect(counter.value == seen, "durdurulan izleyici çağırmamalı")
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
                                    sandbox: testSandbox(workspace, readable: await keychain.keychainFiles()), onExit: { _ in })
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
