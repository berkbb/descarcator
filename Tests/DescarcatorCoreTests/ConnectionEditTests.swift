// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Kayıtlı bağlantıları düzenleme ve çoğaltma: yapılandırmadan taslak, düzenlenmiş bölüm, anonim FTP, kopya adı.
@Suite struct ConnectionEditTests {
    static let sftp: [String: String] = [
        "type": "sftp", "host": "nas.local", "port": "2222", "user": "berk", "pass": "gizlenmis-parola",
        "key_file": "/Users/berk/.ssh/id_ed25519", "shell_type": "unix", "md5sum_command": "md5sum",
    ]

    @Test func draftsAreReadFromTheConfigurationWithoutSecrets() throws {
        let draft = try #require(ConnectionDraft.editing(name: "ev-nas", section: Self.sftp, startFolder: "Belgeler"))
        #expect(draft.profile == .sftp && draft.name == "ev-nas" && draft.startFolder == "Belgeler")
        #expect(draft.values == [.host: "nas.local", .port: "2222", .user: "berk", .keyFile: "/Users/berk/.ssh/id_ed25519"])
        #expect(draft.values[.password] == nil, "gizli değerler forma gelmez")

        let anonymous = try #require(ConnectionDraft.editing(name: "ftp", section: ["type": "ftp", "host": "h", "user": "anonymous", "pass": "x"]))
        #expect(anonymous.isAnonymous && anonymous.values[.user] == nil && anonymous.isHidden(.password))
        let ftps = try #require(ConnectionDraft.editing(name: "s", section: ["type": "ftp", "host": "h", "explicit_tls": "true"]))
        #expect(ftps.profile == .ftps && !ftps.isAnonymous)

        let nextcloud = try #require(ConnectionDraft.editing(name: "nc", section: [
            "type": "webdav", "vendor": "nextcloud", "url": "https://cloud.example.com/remote.php/dav/files/berk/", "user": "berk", "pass": "x",
        ]))
        #expect(nextcloud.profile == .nextcloud && nextcloud.values[.host] == "https://cloud.example.com" && nextcloud.values[.user] == "berk")
        #expect(ConnectionDraft.editing(name: "a", section: ["type": "alias", "remote": "/tmp"]) == nil)
    }

    @Test func editsKeepUnknownKeysAndSecretsLeftEmpty() throws {
        var draft = try #require(ConnectionDraft.editing(name: "ev-nas", section: Self.sftp))
        draft.values[.host] = "nas.example.org"
        draft.values[.port] = ""
        let edit = draft.edit(of: Self.sftp)
        #expect(edit.secrets.isEmpty)
        #expect(edit.values == ["type": "sftp", "host": "nas.example.org", "user": "berk", "pass": "gizlenmis-parola",
                                "key_file": "/Users/berk/.ssh/id_ed25519", "shell_type": "unix", "md5sum_command": "md5sum"])
        // Yeni yazılan parola düz metin olarak ayrıca gönderilir (rclone gizler); eski gizli değer bölümden çıkar.
        draft.values[.password] = "  yeni parola "
        let withPassword = draft.edit(of: Self.sftp)
        #expect(withPassword.secrets == ["pass": "  yeni parola "] && withPassword.values["pass"] == nil)
        // Gerekli gizli alan (S3 gizli anahtarı) düzenlemede boş bırakılabilir.
        let s3: [String: String] = ["type": "s3", "provider": "Wasabi", "access_key_id": "AK", "secret_access_key": "SK",
                                    "endpoint": "s3.wasabisys.com", "env_auth": "false", "acl": "private"]
        let s3Draft = try #require(ConnectionDraft.editing(name: "arsiv", section: s3))
        #expect(s3Draft.problems(existingNames: [], keeping: s3).isEmpty)
        #expect(s3Draft.problems(existingNames: []) == [.missing(.secretKey)])
        #expect(s3Draft.edit(of: s3).values == s3)
    }

    @Test func profileChangesSwapTheirFixedValues() throws {
        let ftp: [String: String] = ["type": "ftp", "host": "h", "user": "u", "pass": "p"]
        var draft = try #require(ConnectionDraft.editing(name: "f", section: ftp))
        draft.profile = .ftps
        #expect(draft.edit(of: ftp).values == ftp.merging(["explicit_tls": "true"]) { $1 })
        let ftps = ftp.merging(["explicit_tls": "true"]) { $1 }
        var back = try #require(ConnectionDraft.editing(name: "f", section: ftps))
        back.profile = .ftp
        #expect(back.edit(of: ftps).values == ftp)
        // S3 sağlayıcısı değişince `provider` değişir.
        let wasabi: [String: String] = ["type": "s3", "provider": "Wasabi", "access_key_id": "AK", "secret_access_key": "SK", "endpoint": "e"]
        var s3 = try #require(ConnectionDraft.editing(name: "s", section: wasabi))
        s3.profile = try #require(ConnectionProfile.s3Providers.first { $0.s3Provider == "Cloudflare" })
        #expect(s3.edit(of: wasabi).values["provider"] == "Cloudflare")
    }

    @Test func anonymousFTPSendsTheAnonymousUser() throws {
        var draft = ConnectionDraft(name: "ayna", profile: .ftp, values: [.host: "ftp.example.org", .user: "yoksayilir", .password: "x"],
                                    isAnonymous: true)
        #expect(draft.parameters == ["host": "ftp.example.org", "port": nil, "user": "anonymous", "pass": "anonymous"].compactMapValues { $0 })
        #expect(draft.problems(existingNames: []).isEmpty)
        // Adı olan kullanıcıdan anonim oturuma: parola rclone'da gizlenmek üzere ayrıca gönderilir.
        let named: [String: String] = ["type": "ftp", "host": "h", "user": "berk", "pass": "gizli"]
        draft = try #require(ConnectionDraft.editing(name: "f", section: named))
        draft.isAnonymous = true
        #expect(draft.edit(of: named) == ConnectionEdit(values: ["type": "ftp", "host": "h", "user": "anonymous"], secrets: ["pass": "anonymous"]))
        // Anonimden adı olan kullanıcıya, parola yazılmadan: anonim parolası bölümde kalmaz.
        let anonymous: [String: String] = ["type": "ftp", "host": "h", "user": "anonymous", "pass": "gizlenmis"]
        draft = try #require(ConnectionDraft.editing(name: "f", section: anonymous))
        draft.isAnonymous = false
        draft.values[.user] = "berk"
        #expect(draft.edit(of: anonymous) == ConnectionEdit(values: ["type": "ftp", "host": "h", "user": "berk"]))
        // Anonim kalırsa saklı parola değişmez; SFTP'de anonim oturum yoktur.
        draft.isAnonymous = true
        #expect(draft.edit(of: anonymous) == ConnectionEdit(values: anonymous))
        #expect(!ConnectionProfile.sftp.allowsAnonymous && ConnectionProfile.ftps.allowsAnonymous)
    }

    /// Tarayıcıda oturum açılan ya da tanınmayan bağlantılarda yalnızca ad değişir: bölüm (belirteç dahil) aynen kalır.
    @Test func signInAndUnknownRemotesKeepTheirSection() {
        let drive: [String: String] = ["type": "drive", "client_id": "kimlik", "token": #"{"access_token":"x"}"#, "team_drive": ""]
        var draft = ConnectionDraft(name: "Drive", profile: .googleDrive, values: [.clientID: "baska"])
        #expect(draft.edit(of: drive) == ConnectionEdit(values: drive))
        let alias: [String: String] = ["type": "alias", "remote": "/tmp"]
        draft = ConnectionDraft(name: "kopya")
        #expect(draft.edit(of: alias) == ConnectionEdit(values: alias))
    }

    @Test func copiesGetAFreeName() {
        #expect(ConnectionDraft.copyName(of: "ev-nas", existing: ["ev-nas"]) == "ev-nas 2")
        #expect(ConnectionDraft.copyName(of: "ev-nas", existing: ["ev-nas", "ev-nas 2", "ev-nas 3"]) == "ev-nas 4")
        let long = String(repeating: "a", count: 64)
        let copy = ConnectionDraft.copyName(of: long, existing: [long])
        #expect(copy.count == 64 && copy.hasSuffix(" 2") && ConnectionDraft.isValidName(copy))
    }

    /// Bağlantı sayfası SFTP ile açılır (kapı 22). Tür FTP yapılınca kapı 22'de kalıyordu: rclone 22. kapıya FTP konuşmaya
    /// çalışıyor, yanıt vermeyen sunucuda tarayıcı dakikalarca dönüyordu.
    @Test func switchingTheTypeReplacesUntouchedDefaultsOnly() {
        var draft = ConnectionDraft(values: [.host: "ftp.example.com", .port: "22"])
        draft.profile = .ftp
        draft.replaceDefaults(of: .sftp)
        #expect(draft.values[.port] == "21" && draft.parameters["port"] == "21")
        #expect(draft.values[.host] == "ftp.example.com", "yazılan değerler yerinde kalır")

        var typed = ConnectionDraft(values: [.port: "2222"])
        typed.profile = .ftp
        typed.replaceDefaults(of: .sftp)
        #expect(typed.values[.port] == "2222", "kullanıcının yazdığı kapı değişmez")

        // Hazır kapısı olmayan bir türden geçilince eski kapı sonraki türe taşınmaz.
        var passing = ConnectionDraft(values: [.port: "22"])
        passing.profile = .webdav
        passing.replaceDefaults(of: .sftp)
        #expect(passing.values[.port] == nil)
        passing.profile = .smb
        passing.replaceDefaults(of: .webdav)
        #expect(passing.values[.port] == nil, "boş alanı sayfa yeni türün hazır değeriyle doldurur")

        var same = ConnectionDraft(profile: .ftp, values: [.port: "21"])
        same.replaceDefaults(of: .ftp)
        #expect(same.values[.port] == "21")
    }
}
