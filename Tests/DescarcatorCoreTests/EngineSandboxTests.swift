// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing
@testable import DescarcatorCore

/// Motor kum havuzu profilleri (madde 1): kaçış, yasak listesi, motora özgü izinler, yalnızca verilen klasörlere yazma.
/// Profil metni `sandbox-exec` ile gerçek çekirdekte de denenir (`/usr/bin/touch` ve `/bin/cat` motor yerine).
@Suite struct EngineSandboxModelTests {
    /// Sahte ev klasörü ve klasörleri olan bir çalışma alanı.
    struct Fixture {
        let workspace: Workspace
        let home: URL
        let state: URL
        let downloads: URL
        let elsewhere: URL

        init() throws {
            workspace = try Workspace("Sandbox")
            home = try workspace.mkdir("home")
            try workspace.write("home/.ssh/id_test", Data("gizli anahtar\n".utf8))
            try workspace.write("home/.zshrc", Data("# kabuk\n".utf8))
            try workspace.mkdir("home/Library/LaunchAgents")
            state = try workspace.mkdir("home/Library/Application Support/Descarcator/aria2")
            downloads = try workspace.mkdir("downloads")
            elsewhere = try workspace.mkdir("elsewhere")
        }

        func setup(writable: [URL] = [], readable: [URL] = [], privateFolders: [URL] = []) -> SandboxSetup {
            testSandbox(workspace, writable: writable, readable: readable, privateFolders: privateFolders)
        }
    }

    @Test func quotingEscapesQuotesBackslashesAndControlCharacters() {
        #expect(EngineSandbox.quoted("/a\"b\\c") == "\"/a\\\"b\\\\c\"")
        #expect(EngineSandbox.quoted("/satır\nsonu\t\u{7F}") == "\"/satır\\x0asonu\\x09\\x7f\"")
        // Unicode harfler UTF-8 olarak kalır (çekirdek NFC ve NFD yazımlarını aynı sayar).
        #expect(EngineSandbox.quoted("/İndirilenler/Müzik") == "\"/İndirilenler/Müzik\"")
        #expect(EngineSandbox.regexEscaped("/Users/a.b (1)/x+y[2]") == "/Users/a\\.b \\(1\\)/x\\+y\\[2\\]")
        let rule = EngineSandbox.Rule.hiddenItems(in: "/Users/a.b \"q\"")
        #expect(rule.filter == "(regex \"^/Users/a\\\\.b \\\"q\\\"/\\\\.\")")
    }

    @Test func rulesMatchLikeTheKernel() {
        let nfc = "/x/M\u{00FC}zik"
        let nfd = "/x/Mu\u{0308}zik"
        #expect(EngineSandbox.Rule.subpath(nfc).matches(nfd + "/a"))
        #expect(EngineSandbox.Rule.subpath("/x/a").matches("/x/a"))
        #expect(!EngineSandbox.Rule.subpath("/x/a").matches("/x/ab"))
        #expect(EngineSandbox.Rule.prefix("/x/rclone.conf").matches("/x/rclone.conf123"))
        #expect(EngineSandbox.Rule.prefix("/x/rclone.conf").matches("/x/rclone.conf.old"))
        #expect(!EngineSandbox.Rule.literal("/x/a").matches("/x/a/b"))
        #expect(EngineSandbox.Rule.hiddenItems(in: "/h").matches("/h/.zshrc"))
        #expect(!EngineSandbox.Rule.hiddenItems(in: "/h").matches("/h/a/.zshrc"))
    }

    @Test func personalDataIsDeniedForEveryEngine() throws {
        let fixture = try Fixture()
        let sandbox = EngineSandbox.make(executable: URL(fileURLWithPath: "/usr/bin/true"), writableFolders: [fixture.state],
                                         setup: fixture.setup(writable: [fixture.downloads]))
        let home = EngineSandbox.resolved(fixture.home).path
        let denied = Set(sandbox.denied.map(\.path))
        for folder in [".ssh", ".gnupg", ".aws", ".config/gcloud", ".azure", "Library/Keychains", "Library/Mail", "Library/Messages",
                       "Library/Safari", "Library/Cookies", "Library/Application Support/Google", "Library/Application Support/Firefox",
                       "Library/Application Support/Microsoft Edge", "Library/Application Support/BraveSoftware",
                       "Library/Application Support/Arc"] {
            #expect(denied.contains(home + "/" + folder), "\(folder)")
        }
        for file in [".netrc", ".zsh_history", ".bash_history", ".git-credentials"] { #expect(denied.contains(home + "/" + file), "\(file)") }
        #expect(!sandbox.allowsReading(fixture.home.appendingPathComponent(".ssh/id_test")))
        #expect(!sandbox.allowsReading(fixture.home.appendingPathComponent("Library/Keychains/login.keychain-db")))
        // Okuma geniştir: kişisel olmayan her yer okunabilir (yüklemeler kullanıcının seçtiği öğeleri okur).
        #expect(sandbox.allowsReading(fixture.elsewhere.appendingPathComponent("photo.jpg")))
        // Profilde yasak, okuma ve yazma birlikte.
        let text = sandbox.profileText
        let block = try #require(text.range(of: "(deny file-read* file-write*"))
        #expect(text[block.upperBound...].contains("(subpath \"\(home)/.ssh\")"))
    }

    @Test func onlyTheGivenFoldersAreWritable() throws {
        let fixture = try Fixture()
        let sandbox = EngineSandbox.make(executable: URL(fileURLWithPath: "/usr/bin/true"), writableFolders: [fixture.state],
                                         setup: fixture.setup(writable: [fixture.downloads]))
        #expect(sandbox.allowsWriting(into: fixture.downloads))
        #expect(sandbox.allowsWriting(into: fixture.downloads.appendingPathComponent("yeni klasör/alt")))
        // Durum klasörü ~/Library içinde (korunan yer): verilen yer olarak yeniden izinli.
        #expect(sandbox.allowsWriting(into: fixture.state))
        #expect(!sandbox.allowsWriting(into: fixture.elsewhere))
        #expect(!sandbox.allowsWriting(into: fixture.home))
        #expect(!sandbox.allowsWriting(fixture.home.appendingPathComponent("Library/LaunchAgents/x.plist")))
        #expect(!sandbox.allowsWriting(URL(fileURLWithPath: "/Applications/X.app")))
        let text = sandbox.profileText
        #expect(text.contains("(deny file-write*)\n(allow file-write*\n    (subpath \"/dev\")"))
        #expect(text.contains("(subpath \"\(EngineSandbox.resolved(fixture.downloads).path)\")"))
        #expect(!text.contains(EngineSandbox.resolved(fixture.elsewhere).path))
    }

    /// İndirme klasörü olarak ev klasörü seçilse de kişisel veriler, ~/Library ve gizli dosyalar (.zshrc) korunur.
    @Test func aBroadDownloadFolderKeepsTheProtectedPlaces() throws {
        let fixture = try Fixture()
        let sandbox = EngineSandbox.make(executable: URL(fileURLWithPath: "/usr/bin/true"), writableFolders: [fixture.state],
                                         setup: fixture.setup(writable: [fixture.home]))
        #expect(sandbox.allowsWriting(into: fixture.home.appendingPathComponent("Movies")))
        #expect(!sandbox.allowsWriting(fixture.home.appendingPathComponent(".zshrc")))
        #expect(!sandbox.allowsWriting(fixture.home.appendingPathComponent(".ssh/authorized_keys")))
        #expect(!sandbox.allowsWriting(fixture.home.appendingPathComponent("Library/LaunchAgents/x.plist")))
        #expect(!sandbox.allowsWriting(fixture.home.appendingPathComponent("Library/Preferences/com.babadogantech.descarcator.plist")))
        #expect(sandbox.allowsWriting(into: fixture.state))
        // Ev klasörü yasaklı ya da korunan bir yerin içinde değildir: yeniden izin verilmez (yasaklar sürer).
        #expect(!sandbox.reallowed.contains(.subpath(EngineSandbox.resolved(fixture.home).path)))
    }

    /// Madde 520: korunan yerler (~/Library, ev klasörünün gizli öğeleri, uygulama klasörleri, kişisel veriler) yalnızca
    /// kullanıcı onaylarsa verilir; iCloud Drive, sıradan klasörler ve korunan yerleri içeren ev klasörü sorulmaz. Verilen
    /// iCloud Drive klasörü yazılabilir kalır.
    @Test func protectedPlacesNeedTheUsersAnswerButICloudDriveDoesNot() throws {
        let fixture = try Fixture()
        let home = fixture.home
        for path in ["Library/LaunchAgents", "Library/Preferences/x", ".ssh", ".config/fish", "Applications/Araç"] {
            #expect(EngineSandbox.isProtectedPlace(home.appendingPathComponent(path, isDirectory: true), home: home), "\(path)")
        }
        #expect(EngineSandbox.isProtectedPlace(URL(fileURLWithPath: "/Applications/Yok.app/Contents", isDirectory: true), home: home))
        let iCloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Filme", isDirectory: true)
        for folder in [iCloud, fixture.downloads, home, home.appendingPathComponent("Downloads/Diziler", isDirectory: true)] {
            #expect(!EngineSandbox.isProtectedPlace(folder, home: home), "\(folder.path)")
        }
        try FileManager.default.createDirectory(at: iCloud, withIntermediateDirectories: true)
        let sandbox = EngineSandbox.make(executable: URL(fileURLWithPath: "/usr/bin/true"), writableFolders: [fixture.state],
                                         setup: fixture.setup(writable: [iCloud]))
        #expect(sandbox.allowsWriting(into: iCloud))
        #expect(!sandbox.allowsWriting(into: home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)))
    }

    @Test func perEngineAllowances() throws {
        let fixture = try Fixture()
        let setup = fixture.setup()
        let aria2 = EngineSandbox.make(executable: URL(fileURLWithPath: "/usr/bin/true"), writableFolders: [fixture.state], setup: setup)
        #expect(aria2.executables == ["/usr/bin/true"])
        #expect(aria2.mountPoints.isEmpty)
        #expect(aria2.profileText.contains("(deny process-exec*)\n(allow process-exec\n    (literal \"/usr/bin/true\"))"))
        #expect(aria2.profileText.contains("(deny file-mount file-unmount)\n;; 8."))
        #expect(aria2.profileText.contains("(deny lsopen)") && aria2.profileText.contains("(deny job-creation)"))
        #expect(aria2.profileText.contains("(global-name \"com.apple.pasteboard.1\")"))

        let config = fixture.workspace.url("home/.config/rclone/rclone.conf")
        let rclone = EngineSandbox.make(executable: URL(fileURLWithPath: "/usr/bin/true"), helpers: [RcloneKeychain.tool],
                                        writableFolders: [fixture.state], writableFiles: [config], setup: setup)
        #expect(rclone.executables == ["/usr/bin/true", "/usr/bin/security"])
        // Yapılandırma dosyası ve rclone'un yanına yazdığı geçici ve yedek dosyalar; klasörün geri kalanı değil.
        #expect(rclone.allowsWriting(config))
        #expect(rclone.allowsWriting(URL(fileURLWithPath: config.path + "4242")))
        #expect(rclone.allowsWriting(URL(fileURLWithPath: config.path + ".old")))
        #expect(!rclone.allowsWriting(config.deletingLastPathComponent().appendingPathComponent("other.txt")))

        let point = fixture.workspace.url("home/Library/Application Support/Descarcator/Volumes.noindex/uzak")
        let mountTools = ["/sbin/mount", "/sbin/mount_nfs", "/sbin/umount"].map { URL(fileURLWithPath: $0) }
        let mount = EngineSandbox.make(executable: URL(fileURLWithPath: "/usr/bin/true"), helpers: mountTools,
                                       writableFolders: [point], mountPoints: [point], setup: setup)
        #expect(mount.executables == ["/usr/bin/true", "/sbin/mount", "/sbin/mount_nfs", "/sbin/umount"])
        #expect(mount.mountPoints == [EngineSandbox.resolved(point).path])
        #expect(mount.profileText.contains("(allow file-mount file-unmount\n    (subpath \"\(EngineSandbox.resolved(point).path)\"))"))
    }

    @Test func exceptionsComeAfterTheDenyAndCoverOnlyTheGivenItem() throws {
        let fixture = try Fixture()
        let key = fixture.home.appendingPathComponent(".ssh/id_test")
        let sandbox = EngineSandbox.make(executable: URL(fileURLWithPath: "/usr/bin/true"), writableFolders: [fixture.state],
                                         setup: fixture.setup(readable: [key, fixture.elsewhere]))
        #expect(sandbox.readable == [.literal(EngineSandbox.resolved(key).path)], "yasaklı yerin dışındaki öğe istisna gerektirmez")
        #expect(sandbox.allowsReading(key))
        #expect(!sandbox.allowsReading(fixture.home.appendingPathComponent(".ssh/id_other")))
        #expect(!sandbox.allowsWriting(key))
        let text = sandbox.profileText
        let deny = try #require(text.range(of: "(deny file-read* file-write*"))
        let allow = try #require(text.range(of: "(allow file-read*\n    (literal"))
        #expect(deny.lowerBound < allow.lowerBound)
    }

    @Test func appPrivateItemsAreNeitherReadNorWritten() throws {
        let fixture = try Fixture()
        let other = try fixture.workspace.mkdir("home/Library/Application Support/Descarcator/rclone")
        let sandbox = EngineSandbox.make(executable: URL(fileURLWithPath: "/usr/bin/true"), writableFolders: [fixture.state],
                                         setup: fixture.setup(privateFolders: [other]))
        #expect(!sandbox.allowsReading(other.appendingPathComponent("config-backups/rclone.conf")))
        #expect(sandbox.allowsReading(fixture.state.appendingPathComponent("aria2.session")))
    }

    /// Madde 520: durum klasörü gerçekte `~/Library`'dedir (yeniden izinli); içindeki saklı klasör (yapılandırma yedekleri)
    /// yine de okunmaz. Uygulamanın verdiği ama saklı bir klasöre eşit ya da onun içinde olan klasör erişim vermez; saklı
    /// klasörleri İÇEREN verilen klasör onları açmaz. Kullanıcının onayladığı, `~/Library`'deki sıradan klasör çalışır.
    @Test func privatePlacesStayClosedInsideAndAroundGrants() throws {
        let fixture = try Fixture()
        let support = fixture.state.deletingLastPathComponent()
        let backups = try fixture.workspace.mkdir("home/Library/Application Support/Descarcator/aria2/config-backups")
        let profiles = try fixture.workspace.mkdir("home/Library/Application Support/Descarcator/sandbox")
        let approved = try fixture.workspace.mkdir("home/Library/Filme")
        let inside = profiles.appendingPathComponent("alt", isDirectory: true)
        let executable = URL(fileURLWithPath: "/usr/bin/true")
        let narrow = EngineSandbox.make(executable: executable, writableFolders: [fixture.state],
                                        setup: fixture.setup(writable: [profiles, inside, approved], privateFolders: [backups, profiles]))
        #expect(narrow.allowsWriting(into: fixture.state) && narrow.allowsReading(fixture.state.appendingPathComponent("aria2.session")))
        #expect(!narrow.allowsReading(backups.appendingPathComponent("rclone.conf")) && !narrow.allowsWriting(into: backups))
        #expect(!narrow.allowsReading(profiles.appendingPathComponent("approved-folders.json")))
        #expect(!narrow.allowsWriting(into: profiles) && !narrow.allowsWriting(into: inside))
        #expect(narrow.allowsWriting(into: approved), "onaylanan klasör çalışır")
        let text = narrow.profileText
        let allow = try #require(text.range(of: "(allow file-read* file-write*"))
        let closed = try #require(text.range(of: ";; 4b."))
        let single = try #require(text.range(of: ";; 5."))
        #expect(allow.lowerBound < closed.lowerBound && closed.lowerBound < single.lowerBound)
        #expect(narrow.closedAgain == [.subpath(EngineSandbox.resolved(backups).path)])

        // Saklı klasörleri içeren verilen klasör (destek klasörünün kendisi): gerisi yazılır, saklılar kapalı kalır.
        let broad = EngineSandbox.make(executable: executable, writableFolders: [fixture.state],
                                       setup: fixture.setup(writable: [support], privateFolders: [backups, profiles]))
        #expect(broad.allowsWriting(into: support.appendingPathComponent("başka", isDirectory: true)))
        #expect(!broad.allowsReading(profiles.appendingPathComponent("aria2.sb")) && !broad.allowsWriting(into: profiles))
        #expect(!broad.allowsReading(backups.appendingPathComponent("rclone.conf")))

        // Motorun, saklı bir klasörün içindeki KENDİ klasörü (tek seferlik aria2 süreçleri) çalışır.
        let own = profiles.appendingPathComponent("kendi", isDirectory: true)
        let helper = EngineSandbox.make(executable: executable, writableFolders: [own], setup: fixture.setup(privateFolders: [profiles]))
        #expect(helper.allowsWriting(into: own) && !helper.allowsReading(profiles.appendingPathComponent("aria2.sb")))
    }

    /// Uygulama içi motor güncellemesinin yedek klasörü (`<destek>/engine`, `sandboxPrograms`'ta bir klasör): içindeki motor
    /// okunur ve çalıştırılır, ama hiçbir motor oraya yazamaz; destek klasörünün tamamı yeniden izinli olsa da.
    @Test func theManagedEngineFolderIsReadableButNeverWritable() throws {
        let fixture = try Fixture()
        let managed = try fixture.workspace.write("home/Library/Application Support/Descarcator/engine/rclone", Data("x".utf8))
        let folder = managed.deletingLastPathComponent()
        var setup = fixture.setup(writable: [fixture.downloads])
        setup.programs = [folder]
        for own in [fixture.state, fixture.state.deletingLastPathComponent()] {
            let sandbox = EngineSandbox.make(executable: managed, writableFolders: [own], setup: setup)
            #expect(sandbox.lockedPrograms.contains(.subpath(EngineSandbox.resolved(folder).path)))
            #expect(sandbox.allowsReading(managed) && sandbox.executables.contains(EngineSandbox.resolved(managed).path))
            for item in [managed, folder, folder.appendingPathComponent("yeni"), folder.appendingPathComponent(".staging-1/rclone")] {
                #expect(!sandbox.allowsWriting(item), "\(item.path) (\(own.lastPathComponent))")
            }
            #expect(sandbox.allowsWriting(fixture.downloads.appendingPathComponent("film.mkv")))
        }
    }

    /// Madde 520 (b): uygulamanın çalıştırdığı programlar (motorun kendisi, öbür motorlar, uygulama paketi) ve onlara giden
    /// klasörlerin kendileri, yazılabilir ya da yeniden izinli bir klasörün içinde de yazılamaz; yanlarındaki öğeler ve
    /// klasörlerin içi yazılabilir kalır. Seçilen yol bir sembolik bağsa bağ da asıl dosya da kilitlenir.
    @Test func programsTheAppRunsAndTheFoldersThatLeadToThemAreNeverWritable() throws {
        let fixture = try Fixture()
        let engine = try fixture.workspace.write("downloads/Araçlar/bin/motor", Data("#!/bin/sh\n".utf8))
        let inApp = try fixture.workspace.write("downloads/Uygulama.app/Contents/MacOS/aria2c", Data("x".utf8))
        let bundle = fixture.downloads.appendingPathComponent("Uygulama.app", isDirectory: true)
        let inState = try fixture.workspace.write("home/Library/Application Support/Descarcator/aria2/bin/yardımcı", Data("x".utf8))
        let target = try fixture.workspace.write("elsewhere/asıl/rclone", Data("x".utf8))
        let link = fixture.downloads.appendingPathComponent("rclone-bağı")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        var setup = fixture.setup(writable: [fixture.downloads, fixture.elsewhere])
        // Yazımı farklı (büyük/küçük harf) verilen yol da diskteki yazımıyla kilitlenir.
        let shouted = URL(fileURLWithPath: engine.path.replacingOccurrences(of: "/bin/motor", with: "/BIN/MOTOR"))
        setup.programs = [FileManager.default.fileExists(atPath: shouted.path) ? shouted : engine, bundle, inState, link]
        let sandbox = EngineSandbox.make(executable: URL(fileURLWithPath: "/usr/bin/true"), writableFolders: [fixture.state], setup: setup)
        func real(_ url: URL) -> String { EngineSandbox.resolved(url).path }

        #expect(sandbox.lockedPrograms.contains(.literal("/usr/bin/true")), "başlatılan motorun kendisi")
        #expect(sandbox.lockedPrograms.contains(.literal(real(engine))) && sandbox.lockedPrograms.contains(.subpath(real(bundle))))
        #expect(sandbox.lockedPrograms.contains(.literal(real(target))), "bağın gösterdiği asıl dosya")
        let tools = fixture.downloads.appendingPathComponent("Araçlar", isDirectory: true)
        for ancestor in [fixture.downloads, tools, tools.appendingPathComponent("bin"), target.deletingLastPathComponent()] {
            #expect(sandbox.lockedAncestors.contains(.literal(real(ancestor))), "\(ancestor.path)")
            #expect(!sandbox.allowsWriting(ancestor), "klasörün kendisi yeniden adlandırılamaz: \(ancestor.path)")
            #expect(sandbox.allowsWriting(into: ancestor), "içine yazılır: \(ancestor.path)")
        }
        #expect(sandbox.lockedAncestors.contains(.literal(real(fixture.downloads) + "/rclone-bağı")), "bağın kendisi")
        #expect(!sandbox.lockedAncestors.contains { $0.path.hasPrefix(real(bundle) + "/") }, "paketin içi ayrıca yazılmaz")
        for program in [engine, inApp, bundle.appendingPathComponent("Contents/Info.plist"), inState, target, link] {
            #expect(!sandbox.allowsWriting(program), "\(program.path)")
        }
        #expect(sandbox.allowsReading(engine) && sandbox.allowsReading(inApp))
        #expect(sandbox.allowsWriting(tools.appendingPathComponent("bin/yanındaki")))
        #expect(sandbox.allowsWriting(fixture.downloads.appendingPathComponent("film.mkv")))
        #expect(sandbox.allowsWriting(fixture.state.appendingPathComponent("bin/başka")), "durum klasörü yeniden izinli; program yine kilitli")

        // Profilde kilit, yeniden izinden (4, 4b) sonra ve yalnızca yazma için.
        let text = sandbox.profileText
        let lock = try #require(text.range(of: ";; 4c."))
        let reallowed = try #require(text.range(of: ";; 4."))
        let closed = try #require(text.range(of: ";; 4b."))
        let readable = try #require(text.range(of: ";; 5."))
        #expect(reallowed.lowerBound < lock.lowerBound && closed.lowerBound < lock.lowerBound && lock.lowerBound < readable.lowerBound)
        let section = String(text[lock.upperBound..<readable.lowerBound])
        #expect(section.contains("(deny file-write*\n"))
        for line in ["(literal \"\(real(engine))\")", "(subpath \"\(real(bundle))\")", "(literal \"\(real(tools))\")",
                     "(literal \"\(real(fixture.downloads))\")"] {
            #expect(section.contains(line), "\(line)")
        }
        #expect(!text.contains("(deny network*)"), "motorların ağı açıktır")
    }

    /// Madde 520 (b): tek seferlik çalıştırmaların (sürüm okuma, yapılandırma şifreleme) profili: ağ yok, yalnızca verilen
    /// dosyaya ve ondan türeyen adlara yazılır, kişisel veriler (verilen öğe dışında) okunmaz, yalnızca program çalışır.
    @Test func oneShotRunsGetNoNetworkAndOnlyTheirOwnFile() throws {
        let fixture = try Fixture()
        let config = fixture.home.appendingPathComponent(".config/rclone/rclone.conf")
        let keychain = fixture.home.appendingPathComponent("Library/Keychains/login.keychain-db")
        let probe = EngineSandbox.oneShot(executable: URL(fileURLWithPath: "/usr/bin/true"), home: fixture.home)
        #expect(probe.profileText.contains("(deny network*)") && !probe.allowsNetwork)
        #expect(probe.writable.isEmpty && !probe.allowsWriting(into: fixture.downloads) && !probe.allowsWriting(config))
        #expect(!probe.allowsReading(fixture.home.appendingPathComponent(".ssh/id_test")))
        #expect(probe.executables == ["/usr/bin/true"])

        let vault = EngineSandbox.oneShot(executable: URL(fileURLWithPath: "/usr/bin/true"), helpers: [RcloneKeychain.tool],
                                          writableFiles: [config], home: fixture.home, readableItems: [keychain])
        #expect(vault.allowsWriting(config) && vault.allowsWriting(URL(fileURLWithPath: config.path + "123456")))
        #expect(!vault.allowsWriting(config.deletingLastPathComponent().appendingPathComponent("başka.conf")))
        #expect(vault.allowsReading(keychain) && !vault.allowsReading(fixture.home.appendingPathComponent(".ssh/id_test")))
        #expect(vault.executables == ["/usr/bin/true", "/usr/bin/security"] && vault.profileText.contains("(deny network*)"))
    }

    @Test func profileFileIsOwnerOnly() throws {
        let fixture = try Fixture()
        let setup = fixture.setup()
        let launch = try SandboxLaunch.prepare(name: "aria2", executable: URL(fileURLWithPath: "/usr/bin/true"), writableFolders: [fixture.state],
                                               temporaryDirectory: fixture.state.appendingPathComponent("tmp"), setup: setup)
        #expect(launch.profile == setup.profileDirectory.appendingPathComponent("aria2.sb"))
        #expect(posixPermissions(launch.profile) == 0o600)
        #expect(posixPermissions(setup.profileDirectory) == 0o700)
        #expect(posixPermissions(launch.temporaryDirectory) == 0o700)
        #expect(try String(contentsOf: launch.profile, encoding: .utf8) == launch.sandbox.profileText)
        #expect(launch.environment(["HOME": "/h"])["TMPDIR"] == launch.temporaryDirectory.path + "/")
        #expect(launch.sandbox.allowsWriting(into: launch.temporaryDirectory))
    }

    /// `config/dump` biçiminde (gerçek alan adlarıyla) bir yapılandırmadan yalnızca yerel yollar çıkar.
    @Test func rcloneConfigPathsComeFromTheDump() throws {
        let home = URL(fileURLWithPath: "/Users/kisi")
        let dump: JSONValue = [
            "sunucu": ["type": "sftp", "host": "example.com", "user": "u", "key_file": "~/.ssh/id_ed25519",
                       "known_hosts_file": "${HOME}/.ssh/known_hosts", "path_override": "@sunucu-kok", "pass": "gizli"],
            "s3iam": ["type": "s3", "provider": "AWS", "env_auth": "true"],
            "gcs": ["type": "google cloud storage", "env_auth": "true", "service_account_file": "$HOME/keys/sa.json"],
            "nas": ["type": "alias", "remote": "/Volumes/NAS/Arşiv"],
            "kok": ["type": "alias", "remote": "/"],
            "birlesik": ["type": "union", "upstreams": "/Users/kisi/a /Users/kisi/b:ro diger:c"],
            "sifreli": ["type": "crypt", "remote": "nas:enc", "password": "x"],
            "dav": ["type": "webdav", "url": "https://example.com/remote.php/dav/files/u/"],
            "oci": ["type": "oracleobjectstorage", "provider": "user_principal_auth"],
            "kasa": ["type": "crypt", "remote": "sunucu:kasa", "password": "x"],
            "ortak": ["type": "union", "upstreams": "kasa:a yedek=s3iam:kova:ro ortak:dongu"],
        ]
        let paths = RcloneConfigPaths.from(dump: dump, home: home)
        #expect(Set(paths.writable) == ["/Volumes/NAS/Arşiv", "/Users/kisi/a", "/Users/kisi/b"])
        #expect(paths.targets == ["nas": ["/Volumes/NAS/Arşiv"], "birlesik": ["/Users/kisi/a", "/Users/kisi/b"]])
        #expect(Set(paths.readable) == ["/Users/kisi/.ssh/id_ed25519", "/Users/kisi/.ssh/known_hosts", "/Users/kisi/.aws",
                                        "/Users/kisi/keys/sa.json", "/Users/kisi/.config/gcloud", "/Users/kisi/.oci"])
        #expect(try JSONDecoder().decode(RcloneConfigPaths.self, from: JSONEncoder().encode(paths)) == paths)
        // Madde 520 (d): okunan öğeler bağlantısına göre; başka bir bağlantının üzerine kurulan onunkileri de okur.
        let keys = ["/Users/kisi/.ssh/id_ed25519", "/Users/kisi/.ssh/known_hosts"]
        #expect(paths.readableBy["sunucu"] == keys && paths.readableBy["kasa"] == keys)
        #expect(paths.readableBy["s3iam"] == ["/Users/kisi/.aws"])
        #expect(paths.readableBy["gcs"] == ["/Users/kisi/keys/sa.json", "/Users/kisi/.config/gcloud"])
        #expect(Set(paths.readableBy["ortak"] ?? []) == Set(keys + ["/Users/kisi/.aws"]), "üyelerininkiler; döngü bir kez gezilir")
        #expect(paths.readableBy["nas"] == nil && paths.readableBy["sifreli"] == nil && paths.readableBy["dav"] == nil)
        // Önceki sürümün sakladığı dosya (yeni alan yok) okunur.
        let old = try JSONDecoder().decode(RcloneConfigPaths.self, from: Data(#"{"targets": {"nas": ["/a"]}, "readable": ["/b"]}"#.utf8))
        #expect(old == RcloneConfigPaths(targets: ["nas": ["/a"]], readable: ["/b"]))
    }

    /// Kök hiçbir yazımda hedef olmaz (madde 135'in bulanıklık testi buldu): "/" reddediliyordu ama denetim yol sadeleştirilmeden
    /// yapıldığı için "//", "/.", "/../..", "$HOME/../../.." ve köke giden bir sembolik bağ, kum havuzundaki rclone'a bütün
    /// diske yazma izni verirdi.
    @Test func theRootIsNeverATargetInAnySpelling() throws {
        let workspace = try Workspace("SandboxRoot")
        let link = workspace.url("kok-bagi")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/"))
        let home = URL(fileURLWithPath: "/Users/kisi")
        var dump: [String: JSONValue] = [:]
        for (index, spelling) in ["/", "//", "/.", "/./", "/../..", "/Users/..", "~/../..", "$HOME/../../..", "${HOME}/../../../..", link.path,
                                  link.path + "/"].enumerated() {
            dump["alias\(index)"] = ["type": "alias", "remote": .string(spelling)]
            dump["union\(index)"] = ["type": "union", "upstreams": .string("u=\(spelling) \(spelling):ro")]
            dump["key\(index)"] = ["type": "sftp", "key_file": .string(spelling)]
        }
        dump["kept"] = ["type": "alias", "remote": "/Volumes/NAS/../NAS/Arşiv/."]
        let paths = RcloneConfigPaths.from(dump: .object(dump), home: home)
        #expect(paths.writable == ["/Volumes/NAS/Arşiv"])
        #expect(paths.readable.isEmpty, "\(paths.readable)")
    }
}

/// Üretilen profiller gerçek çekirdekte: motor yerine `/usr/bin/touch` ve `/bin/cat`, `sandbox-exec -f` ile.
@Suite struct EngineSandboxKernelTests {
    static var available: Bool { EngineSandbox.isAvailable }

    private static func run(_ profile: URL, _ tool: String, _ arguments: [String]) async throws -> OneShot.Output {
        try await OneShot.run(EngineSandbox.launcher, arguments: ["-f", profile.path, tool] + arguments, timeout: 20)
    }

    @Test(.enabled(if: available))
    func generatedProfilesBehaveAsPredicted() async throws {
        let workspace = try Workspace("SandboxKernel")
        let home = try workspace.mkdir("ev (kişi) [1]")
        try workspace.write("ev (kişi) [1]/.ssh/id_test", Data("gizli\n".utf8))
        try workspace.write("ev (kişi) [1]/.ssh/id_allowed", Data("izinli\n".utf8))
        try workspace.write("ev (kişi) [1]/.zshrc", Data("# kabuk\n".utf8))
        try workspace.mkdir("ev (kişi) [1]/Library/LaunchAgents")
        // Tırnak, ters bölü, satır sonu ve Unicode içeren indirme klasörü.
        let downloads = try workspace.mkdir("İndirilenler \"q\" \\ x\ny")
        let elsewhere = try workspace.mkdir("başka")
        let setup = SandboxSetup(profileDirectory: workspace.url("profiles"), home: home, writableFolders: [downloads, home],
                                 readableItems: [home.appendingPathComponent(".ssh/id_allowed")])
        let launch = try SandboxLaunch.prepare(name: "probe", executable: URL(fileURLWithPath: "/usr/bin/touch"), helpers: [URL(fileURLWithPath: "/bin/cat")],
                                               writableFolders: [], temporaryDirectory: workspace.url("tmp"), setup: setup)
        let sandbox = launch.sandbox

        func touch(_ url: URL) async throws -> Bool {
            let output = try await Self.run(launch.profile, "/usr/bin/touch", [url.path])
            #expect(!output.text.contains("sandbox-exec:"), "\(output.text)")
            return output.exitCode == 0
        }
        func cat(_ url: URL) async throws -> Bool { try await Self.run(launch.profile, "/bin/cat", [url.path]).exitCode == 0 }

        let cases: [(URL, Bool)] = [
            (downloads.appendingPathComponent("indirilen.bin"), true),
            (home.appendingPathComponent("Movies.txt"), true),
            (elsewhere.appendingPathComponent("disarida.bin"), false),
            (home.appendingPathComponent(".zshrc"), false),
            (home.appendingPathComponent(".ssh/authorized_keys"), false),
            (home.appendingPathComponent("Library/LaunchAgents/x.plist"), false),
            (launch.temporaryDirectory.appendingPathComponent("gecici"), true),
        ]
        for (url, expected) in cases {
            #expect(try await touch(url) == expected, "\(url.path)")
            #expect(sandbox.allowsWriting(url) == expected, "tahmin: \(url.path)")
        }
        #expect(!FileManager.default.fileExists(atPath: elsewhere.appendingPathComponent("disarida.bin").path))
        #expect(try String(contentsOf: home.appendingPathComponent(".zshrc"), encoding: .utf8) == "# kabuk\n")

        // Kişisel veri okunamaz; yalnızca verilen tek öğe istisnadır. Başka bir yer okunur.
        #expect(try await cat(home.appendingPathComponent(".ssh/id_test")) == false)
        #expect(try await cat(home.appendingPathComponent(".ssh/id_allowed")))
        #expect(try await cat(home.appendingPathComponent(".zshrc")))
        // Başka bir program çalıştırılamaz.
        let other = try await Self.run(launch.profile, "/bin/ls", [home.path])
        #expect(other.exitCode == 71 && other.text.contains("sandbox-exec: execvp()"), "\(other.text)")
    }

    /// Profil uygulanamazsa sandbox-exec kendi iletisiyle çıkar; EngineProcess bunu kum havuzu hatası olarak bildirir.
    @Test(.enabled(if: available))
    func aBrokenProfileIsReportedAsASandboxFailure() async throws {
        let workspace = try Workspace("SandboxBroken")
        let profile = try workspace.write("broken.sb", Data("(version 1)\n(allow default)\n(deny bogus-operation)\n".utf8))
        let process = EngineProcess(executableURL: URL(fileURLWithPath: "/bin/sleep"), arguments: ["5"],
                                    environment: EngineProcess.baseEnvironment(), sandboxProfile: profile)
        try process.start()
        #expect(await process.waitUntilExit(timeout: 10))
        #expect(await eventually(timeout: 5) { process.sandboxFailure?.contains("sandbox-exec:") == true })

        let missing = EngineProcess(executableURL: URL(fileURLWithPath: "/bin/sleep"), arguments: ["5"], environment: [:],
                                    sandboxProfile: profile, sandboxLauncher: workspace.url("no-such-sandbox-exec"))
        #expect(throws: EngineError.sandboxUnavailable) { try missing.start() }
    }
}
