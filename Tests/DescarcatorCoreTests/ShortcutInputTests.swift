// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Kestirmeler ve Finder hizmeti (madde 6): güvenilmeyen girdinin doğrulanması, söylenen adların kimlik bilgisi
/// taşımaması, indirme klasörünün denetimi ve hizmete verilen dosyaların süzülmesi.
@Suite struct ShortcutInputTests {
    static let hash = "0123456789abcdef0123456789abcdef01234567"

    @Test(arguments: [
        ("http://example.com/file.iso", LinkKind.web),
        ("HTTPS://example.com/a/b.zip", .web),
        ("ftp://ftp.example.com/pub/x.tar.gz", .web),
        ("https://example.com/dizi.torrent", .torrentURL),
        ("  magnet:?xt=urn:btih:\(hash)&dn=Ad  \n", .magnet),
        ("magnet:?xt=urn:btmh:1220\(hash)\(hash.prefix(24))", .magnet),
    ])
    func acceptsTheLinksTheAddLinksWindowAccepts(text: String, kind: LinkKind) throws {
        let link = try ShortcutInput.link(text).get()
        #expect(link.kind == kind)
        #expect(link == LinkClassifier.classify(text), "Bağlantı Ekle penceresiyle aynı sınıflandırma")
    }

    /// Uygulamanın kabul etmediği şemalar, yalın bilgi özeti, yerel yollar ve birden çok bağlantı reddedilir.
    @Test(arguments: [
        "sftp://server.example.com/home/me/file.bin", "file:///etc/hosts", "file:///Users/me/a.torrent", "/Users/me/a.torrent",
        "~/Downloads/a.metalink", "javascript:alert(1)", "data:text/plain,hello", "smb://nas.local/share", "webdav://x/y",
        "x-apple.systempreferences:com.apple.preference.security", "descarcator://add?url=http://x", hash,
        "magnet:?dn=no-hash", "http://", "http://example.com/a\nhttp://example.com/b", "http://example.com/a b",
        "http://example.com/\u{0}x", "mailto:me@example.com", "http:/example.com/no-host",
    ])
    func rejectsWhatTheAppDoesNotAddAsALink(text: String) {
        #expect(ShortcutInput.link(text) == .failure(.unsupported), "\(text.debugDescription)")
    }

    @Test func emptyAndOverlongInputs() {
        #expect(ShortcutInput.link("") == .failure(.empty))
        #expect(ShortcutInput.link(" \n\t ") == .failure(.empty))
        let long = "https://example.com/" + String(repeating: "a", count: LinkClassifier.maxLength)
        #expect(ShortcutInput.link(long) == .failure(.unsupported))
    }

    /// Söylenen ad: kullanıcı adı, parola, sorgudaki belirteçler, parça ve izleyici anahtarları hiçbir zaman.
    @Test func displayNamesNeverEchoSecrets() throws {
        let cases: [(String, String)] = [
            ("https://kullanici:gizli-parola-77@files.example.com/dir/arşiv%20adı.zip?token=gizli-belirtec&X-Amz-Signature=abc#frag",
             "arşiv adı.zip"),
            ("ftp://anon:gizli-parola-77@ftp.example.com/", "ftp.example.com"),
            ("http://gizli-parola-77@example.com", "example.com"),
            ("magnet:?xt=urn:btih:\(Self.hash)&dn=G%C3%BCzel%20Film&tr=https://tracker.example/announce?passkey=gizli-parola-77", "Güzel Film"),
            ("magnet:?xt=urn:btih:\(Self.hash)&tr=https://tracker.example/gizli-parola-77/announce", "0123456789ab…"),
        ]
        for (text, expected) in cases {
            let link = try ShortcutInput.link(text).get()
            let name = ShortcutInput.displayName(of: link)
            #expect(name == expected, "\(text)")
            for secret in ["gizli", "kullanici", "token", "Signature", "passkey", "frag"] {
                #expect(!name.contains(secret), "\(text) → \(name)")
            }
        }
        // Biçim karakterleri (sağdan sola yazım) içeren bağlantı alınmaz; çok uzun ad kısaltılır.
        #expect(ShortcutInput.link("https://example.com/fatura\u{202E}fdp.exe") == .failure(.unsupported))
        let long = try ShortcutInput.link("https://example.com/" + String(repeating: "b", count: 300) + ".bin").get()
        #expect(ShortcutInput.displayName(of: long).count == 120)
    }

    /// Söylenen ad gizli karakterlerin yer tutucularıyla da en çok 120 karakterdir ve bir yer tutucu bölünmez (madde 135'in
    /// bulanıklık testi buldu: ad önce kısaltılıp sonra görünür kılındığı için 100 yüzde kodlu U+202E 805 karakter oldu).
    @Test func displayNamesStayWithinTheirLimitWithHiddenCharacters() throws {
        let hidden = try ShortcutInput.link("https://x.example/" + String(repeating: "%E2%80%AE", count: 100) + "a.bin").get()
        let name = ShortcutInput.displayName(of: hidden)
        #expect(name.count <= ShortcutInput.maxNameLength && name.hasSuffix("⟦U+202E⟧…"), "\(name.count): \(name)")
        #expect(!OpenSafety.hasDeceptiveCharacters(name))
        // Kesim bir yer tutucunun ortasına düşerse yer tutucu bütünüyle atılır.
        let shifted = try ShortcutInput.link("https://x.example/ab" + String(repeating: "%E2%80%AE", count: 100)).get()
        let cut = ShortcutInput.displayName(of: shifted)
        #expect(cut.count <= ShortcutInput.maxNameLength && cut.hasPrefix("ab⟦U+202E⟧") && cut.hasSuffix("⟧…"), "\(cut)")
        #expect(ShortcutInput.limited(String(repeating: "x", count: 120)) == String(repeating: "x", count: 120))
    }

    /// Kestirmenin verdiği bağlantı aria2'nin ayrıntılı günlüğüne düşerse kimlik bilgisi yine arındırılır (madde 51).
    @Test func engineLogsScrubTheLinksCredentials() {
        let line = "2026-10-27 [DEBUG] [HttpConnection.cc:126] CUID#7 - Requesting: GET https://kullanici:gizli-parola-77@files.example.com/a.zip"
        #expect(!LogScrubber().scrub(line).contains("gizli-parola-77"))
    }

    /// Klasör: var olan, izin verilen bir kökün (varsayılan klasör, grupların klasörleri, ev, /Volumes) içindeki ve
    /// korunmayan bir klasör. Sahte bir ev klasörüyle; yalnızca testin klasörlerine bakılır.
    @Test func foldersFromShortcutsAreChecked() throws {
        let root = EngineSandbox.resolved(FileManager.default.temporaryDirectory.appendingPathComponent("kestirme-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("Ev Klasörü", isDirectory: true)
        let downloads = root.appendingPathComponent("İndirmeler", isDirectory: true)
        let folders = ["Documents/Filmler", "Library/LaunchAgents", "Library", ".config/autostart", ".ssh", "Applications/X",
                       "Library/Application Support/Google", "Documents/dosya.txt"]
        for folder in folders where !folder.hasSuffix(".txt") {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try Data().write(to: home.appendingPathComponent("Documents/dosya.txt"))
        try FileManager.default.createDirectory(at: downloads.appendingPathComponent("Alt"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("Documents/bag"),
                                                   withDestinationURL: home.appendingPathComponent("Library/LaunchAgents"))
        let check = { (path: URL, trusted: [URL]) in ShortcutInput.folderIsAcceptable(path, home: home, trustedFolders: trusted) }

        #expect(check(home.appendingPathComponent("Documents/Filmler"), []))
        #expect(check(home.appendingPathComponent("Documents"), []))
        #expect(check(downloads, [downloads]) && check(downloads.appendingPathComponent("Alt"), [downloads]))
        #expect(!check(downloads, []), "izin verilen köklerin dışında")
        for refused in ["Library/LaunchAgents", "Library", ".config/autostart", ".ssh", "Applications/X",
                        "Library/Application Support/Google", "Documents/bag", "Documents/dosya.txt", "Documents/yok"] {
            #expect(!check(home.appendingPathComponent(refused), []), "\(refused)")
        }
        #expect(!check(home, []), "ev klasörünün kendisi değil")
        #expect(!check(URL(fileURLWithPath: "/Volumes"), []))
        #expect(!check(URL(fileURLWithPath: "/usr/local"), []) && !check(URL(fileURLWithPath: "/Applications"), []))
        #expect(!check(URL(string: "https://example.com/folder")!, []))
        // Varsayılan klasör ev klasörüyse içindeki korunan yerler yine reddedilir; kullanıcı korunan bir klasörü kendisi
        // seçtiyse (grup klasörü) o klasör kabul edilir.
        #expect(!check(home.appendingPathComponent("Library/LaunchAgents"), [home]))
        #expect(check(home.appendingPathComponent("Documents/Filmler"), [home]))
        #expect(check(home.appendingPathComponent("Library/LaunchAgents"), [home.appendingPathComponent("Library/LaunchAgents")]))
    }

    /// Finder hizmeti yalnızca sıradan `.torrent`, `.metalink` ve `.meta4` dosyalarını alır (madde 125): klasörler, simgesel
    /// bağlar ve başka türler atlanır.
    @Test func finderServiceTakesOnlyTorrentAndMetalinkFiles() throws {
        let root = EngineSandbox.resolved(FileManager.default.temporaryDirectory.appendingPathComponent("hizmet-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("klasör.torrent"), withIntermediateDirectories: true)
        let torrent = root.appendingPathComponent("dizi.torrent")
        let upper = root.appendingPathComponent("BÜYÜK.TORRENT")
        let metalink = root.appendingPathComponent("a.metalink")
        let meta4 = root.appendingPathComponent("B.Meta4")
        for file in [torrent, upper, root.appendingPathComponent("not.txt"), metalink, meta4] {
            try Data("d4:infod4:name1:aee".utf8).write(to: file)
        }
        let metalinkLink = root.appendingPathComponent("bag.meta4")
        try FileManager.default.createSymbolicLink(at: metalinkLink, withDestinationURL: meta4)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("klasör.metalink"), withIntermediateDirectories: true)
        let link = root.appendingPathComponent("bag.torrent")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: torrent)
        let urls = [torrent, upper, link, root.appendingPathComponent("klasör.torrent"), root.appendingPathComponent("not.txt"),
                    metalink, meta4, metalinkLink, root.appendingPathComponent("klasör.metalink"),
                    root.appendingPathComponent("yok.torrent"), URL(string: "https://example.com/x.torrent")!,
                    URL(string: "https://example.com/x.meta4")!]
        #expect(ShortcutInput.serviceFiles(urls) == [torrent, upper, metalink, meta4])
        #expect(ShortcutInput.serviceFiles([]) == [])
        #expect(ShortcutInput.torrentType.identifier == "org.bittorrent.torrent")
        #expect(ShortcutInput.metalinkType.identifier == "org.metalinker.metalink")
        // Info.plist'teki hizmet ikisini de gönderir.
        let info = try #require(NSDictionary(contentsOf: packageRoot.appendingPathComponent("Support/Info.plist")))
        let service = try #require((info["NSServices"] as? [[String: Any]])?.first)
        #expect(service["NSSendFileTypes"] as? [String] == [ShortcutInput.torrentType.identifier, ShortcutInput.metalinkType.identifier])
    }
}
