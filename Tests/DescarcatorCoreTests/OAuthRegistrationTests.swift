// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Descarcator'ın kendi OAuth kayıtları: tek kaynak, rclone'a verilen değerler, bağlantıların hangi istemciyi kullandığı.
@Suite struct OAuthRegistrationTests {
    static let test = OAuthRegistrations(clients: [
        .google: OAuthClient(id: "descarcator-test.apps.googleusercontent.com", secret: "test-gizli"),
        .microsoft: OAuthClient(id: "00000000-0000-0000-0000-000000000000", secret: ""),
    ])

    @Test func everyBrowserSignInServiceHasOneEntryInTheSingleSource() {
        // Tek kaynakta her hizmetin bir girişi vardır (boş olsa da): kayıt oluşturulunca yalnızca değerler yazılır.
        #expect(Set(OAuthRegistrations.builtIn.clients.keys) == Set(OAuthService.allCases))
        for profile in ConnectionProfile.all where profile.usesBrowserSignIn {
            #expect(OAuthService.forBackend(profile.kind.backend) != nil, "\(profile.id) bir OAuth hizmetine bağlı değil")
        }
        #expect(OAuthService.forBackend("onedrive") == .microsoft)
        #expect(OAuthService.forBackend("google cloud storage") == .google)
        #expect(OAuthService.forBackend("sftp") == nil)
    }

    @Test func emptyEntriesKeepTodaysBehaviour() {
        let empty = OAuthRegistrations(clients: [.google: OAuthClient(id: "  ", secret: "x")])
        #expect(empty.client(for: .google) == nil)
        #expect(empty.parameters(forBackend: "drive").isEmpty)
        // Kayıt yok: rclone'a istemci verilmez (rclone'un paylaşılan istemcisi ve kullanımdan kaldırma sorusu kalır).
        let draft = ConnectionDraft(name: "Drive", profile: .googleDrive)
        #expect(draft.parameters(using: empty).isEmpty)
        #expect(!draft.usesDescarcatorClient(empty))
    }

    @Test func descarcatorClientIsPassedUnlessTheUserEntersTheirOwn() {
        let registrations = Self.test
        var drive = ConnectionDraft(name: "Drive", profile: .googleDrive)
        #expect(drive.parameters(using: registrations) == ["client_id": "descarcator-test.apps.googleusercontent.com",
                                                           "client_secret": "test-gizli"])
        #expect(drive.usesDescarcatorClient(registrations))
        // Gelişmiş: kendi istemci kimliği girilirse o kullanılır.
        drive.values = [.clientID: "kendi-kimlik", .clientSecret: "kendi-gizli"]
        #expect(drive.parameters(using: registrations) == ["client_id": "kendi-kimlik", "client_secret": "kendi-gizli"])
        #expect(!drive.usesDescarcatorClient(registrations))
        // Yalnızca gizli anahtar yazılmışsa (kimlik yok) Descarcator'ın kaydı kullanılır; yarım değer gönderilmez.
        drive.values = [.clientSecret: "yalniz-gizli"]
        #expect(drive.parameters(using: registrations)["client_secret"] == "test-gizli")
        // SharePoint, OneDrive arka ucunu ve Microsoft kaydını kullanır; gizli anahtarı olmayan kayıt yalnızca kimlik verir.
        #expect(ConnectionDraft(name: "SP", profile: .sharePoint).parameters(using: registrations)
            == ["client_id": "00000000-0000-0000-0000-000000000000"])
        // Kaydı olmayan hizmet ve tarayıcı kullanmayan profiller değişmez.
        #expect(ConnectionDraft(name: "Box", profile: .box).parameters(using: registrations).isEmpty)
        let sftp = ConnectionDraft(name: "nas", profile: .sftp, values: [.host: "nas.local"])
        #expect(sftp.parameters(using: registrations) == sftp.parameters)
    }

    @Test func remotesKnowWhichClientTheyUse() {
        let registrations = Self.test
        let shared = RemoteConnection(name: "a", type: "drive")
        #expect(shared.usesRcloneSharedClient && shared.usesSharedGoogleClient && shared.clientID == nil)
        #expect(!shared.usesDescarcatorClient(registrations))
        let descarcator = RemoteConnection(name: "b", type: "drive", clientID: "descarcator-test.apps.googleusercontent.com")
        #expect(descarcator.hasOwnClient && !descarcator.usesRcloneSharedClient && descarcator.usesDescarcatorClient(registrations))
        let own = RemoteConnection(name: "c", type: "onedrive", clientID: "kendi")
        #expect(!own.usesRcloneSharedClient && !own.usesDescarcatorClient(registrations))
        // Hizmet hesabı: istemci kimliği yok ama paylaşılan istemci de kullanılmaz.
        let serviceAccount = RemoteConnection(name: "d", type: "drive", hasOwnClient: true)
        #expect(!serviceAccount.usesRcloneSharedClient && serviceAccount.clientID == nil)
        #expect(RemoteConnection(name: "e", type: "sftp").oauthService == nil)
        #expect(!RemoteConnection(name: "e", type: "sftp").usesRcloneSharedClient)
        #expect(RemoteConnection(name: "f", type: "dropbox", clientID: "").clientID == nil)
    }

    @Test func profilesAreRecognisedFromTheConfiguration() {
        #expect(ConnectionProfile.matching(type: "drive", values: [:]) == .googleDrive)
        #expect(ConnectionProfile.matching(type: "onedrive", values: ["drive_type": "personal"]) == .oneDrive)
        #expect(ConnectionProfile.matching(type: "onedrive", values: ["drive_type": "documentLibrary"]) == .sharePoint)
        #expect(ConnectionProfile.matching(type: "ftp", values: ["explicit_tls": "true"]) == .ftps)
        #expect(ConnectionProfile.matching(type: "ftp", values: [:]) == .ftp)
        #expect(ConnectionProfile.matching(type: "s3", values: ["provider": "Wasabi"])?.s3Provider == "Wasabi")
        #expect(ConnectionProfile.matching(type: "s3", values: [:]) == .amazonS3)
        #expect(ConnectionProfile.matching(type: "s3", values: ["provider": "YeniSaglayici"])?.s3Provider == "Other")
        #expect(ConnectionProfile.matching(type: "webdav", values: ["vendor": "nextcloud",
                                                                    "url": "https://c.example/remote.php/dav/files/u/"]) == .nextcloud)
        #expect(ConnectionProfile.matching(type: "webdav", values: ["vendor": "nextcloud", "url": "https://c.example/dav"]) == .webdav)
        #expect(ConnectionProfile.matching(type: "alias", values: [:]) == nil)
    }

    /// İlk sayfanın alt bağlantısı hizmetin genel oturum açma yardımını açar; istemci kimliği bölümüne giden bağlantı
    /// yalnızca kimlik alanlarının yanında ve istemci kimliği adımlarında kullanılır.
    @Test func signInProfilesHaveAGeneralHelpPage() {
        for profile in ConnectionProfile.all where profile.usesBrowserSignIn {
            #expect(profile.helpPage.fragment == nil && profile.helpPage.host == "rclone.org", "\(profile.id)")
        }
        #expect(ConnectionProfile.googleDrive.helpPage.absoluteString == "https://rclone.org/drive/")
        #expect(ConnectionProfile.googleDrive.documentation.fragment == "making-your-own-client-id")
        #expect(ConnectionProfile.sharePoint.helpPage.absoluteString == "https://rclone.org/onedrive/")
        #expect(ConnectionProfile.sftp.helpPage == ConnectionProfile.sftp.documentation)
    }

    /// Kayıtları oluşturma kılavuzu her hizmetin rclone'un gönderdiği yönlendirme adresini ve tek kaynağın yerini verir.
    @Test func registrationGuideListsTheRedirectsAndTheSingleSource() throws {
        let guide = try String(contentsOf: packageRoot.appendingPathComponent("docs/oauth-registrations.md"), encoding: .utf8)
        for service in OAuthService.allCases {
            #expect(guide.contains("`\(service.redirectURI)`"), "\(service): \(service.redirectURI)")
        }
        #expect(guide.contains("Sources/DescarcatorCore/OAuthRegistrations.swift"))
        #expect(guide.contains("privacy policy"))
    }
}
