// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 532: aria2'nin "sunucu bağlantıyı reddetti" hataları (1.37.0'da ölçülen kodlar ve iletiler).
@Suite(.timeLimit(.minutes(1))) struct ServerBusyTests {
    @Test func onlyRefusedConnectionsCount() {
        // FTP: karşılama 220 değil ("421 Too many connections (8) from this IP").
        #expect(ServerBusy.isRefusal(errorCode: "21", message: "Connection failed."))
        // HTTP 503.
        #expect(ServerBusy.isRefusal(errorCode: "29", message: "The response status is not successful. status=503"))
        #expect(ServerBusy.isRefusal(errorCode: "29", message: nil))
        // FTP komutu başka bir nedenle reddedildi (ör. yanlış parola): beklemek çözmez.
        #expect(!ServerBusy.isRefusal(errorCode: "21", message: "The response status is not successful. status=530"))
        #expect(!ServerBusy.isRefusal(errorCode: "21", message: nil))
        for code in ["0", "1", "2", "3", "6", "9", "16", "19", "22", "24", "32"] {
            #expect(!ServerBusy.isRefusal(errorCode: code, message: "Connection failed."), "\(code)")
        }
    }

    @Test func serverIsTheLowercasedHostWithoutCredentialsOrPort() {
        #expect(ServerBusy.server(of: "ftp://kullanici:parola@FTP.Example.com:2121/a/b.bin") == "ftp.example.com")
        #expect(ServerBusy.server(of: "https://example.com/a.zip?x=1") == "example.com")
        #expect(ServerBusy.server(of: nil) == nil)
        #expect(ServerBusy.server(of: "magnet:?xt=urn:btih:0000000000000000000000000000000000000000") == nil)
    }

    /// Kuyruğun sayısı dışarıdan sorulunca kapanmış havuzlar düşülür: aria2'nin bekleyen indirmesi sonsuza dek beklemez.
    @Test func idleConnectionsStopCountingWithoutAnotherRequest() async throws {
        let queue = ServerConnectionQueue(limit: 2, transferLimit: 1, cooldown: .milliseconds(60))
        await queue.learn(dump: ["site": ["type": "ftp", "host": "ftp.example.com"]])
        let ticket = try await queue.enter(ServerRequest(fs: ["site:a"], heavy: false))
        #expect(await queue.total("ftp.example.com") == 1)
        await queue.leave(ticket)
        #expect(await eventually(timeout: 5) { await queue.total("ftp.example.com") == 0 })
    }

    /// Madde 533: `ftp://` indirmesi sunucunun ortak sayacındaki payı kadar bağlantıyla eklenir; web indirmeleri Ayarlar'daki
    /// sayıyla kalır (seçenek verilmez).
    @Test func ftpDownloadsAreAddedWithTheirShareOfConnections() {
        let folder = URL(fileURLWithPath: "/tmp/indirilenler", isDirectory: true)
        #expect(ServerBusy.isFTP("ftp://ftp.example.com/a.bin") && ServerBusy.isFTP(" FTP://u:p@ftp.example.com:2121/a.bin"))
        #expect(!ServerBusy.isFTP("https://example.com/a.bin") && !ServerBusy.isFTP("sftp://example.com/a") && !ServerBusy.isFTP(nil))
        let ftp = Aria2Client.options(folder, paused: false, uris: ["ftp://ftp.example.com/a.bin"])
        #expect(ftp["split"] == "2" && ftp["max-connection-per-server"] == "2")
        #expect(ServerBusy.ftpConnectionsPerDownload == 2)
        for uris in [["https://example.com/a.bin"], ["ftp://ftp.example.com/a.bin", "https://example.com/a.bin"], []] {
            let options = Aria2Client.options(folder, paused: false, uris: uris)
            #expect(options["split"] == nil && options["max-connection-per-server"] == nil, "\(uris)")
        }
    }

    /// Madde 533: aria2'nin `ftp://` indirmeleri rclone'un aynı sunucudaki işleriyle tek sayacı paylaşır.
    @Test func anotherEnginesConnectionsShareTheServersCounter() async throws {
        let queue = ServerConnectionQueue(limit: 6, transferLimit: 4, interactiveLimit: 7, cooldown: .milliseconds(60))
        await queue.learn(dump: ["site": ["type": "ftp", "host": "ftp.example.com"]])
        let host = "ftp.example.com"
        // rclone'un klasör aktarımı (2) ve bir indirme (2) aktarım payını doldurur; üçüncü indirme bekler.
        #expect(await queue.tryBegin(transfer: "klasor", ServerRequest(fs: ["/tmp/a", "site:a"], heavy: true)))
        #expect(await queue.tryBeginExternal("aria2:1", server: host, connections: 2))
        #expect(await queue.tryBeginExternal("aria2:1", server: host, connections: 2), "yeri ayrılmış indirme yeniden sorulur")
        #expect(await queue.total(host) == 4)
        #expect(await !queue.tryBeginExternal("aria2:2", server: host, connections: 2))
        #expect(await !queue.tryBegin(transfer: "dosya", ServerRequest(fs: ["/tmp/b", "site:b"], heavy: false)))
        // Başka sunucu ayrı sayılır; rclone'un tanımadığı sunucu da sayılır.
        #expect(await queue.tryBeginExternal("aria2:3", server: "baska.example.org", connections: 2))
        // Gezinme ve dosya işleri kendi paylarından yer bulur.
        let list = try #require(try await queue.enter(ServerRequest(fs: ["site:"], heavy: false), interactive: true))
        await queue.leave(list)

        // Biten indirmenin bağlantıları hemen düşülür (kapanmayı bekleyen havuzu yoktur): gezinmenin havuzu kapanınca
        // bekleyen indirmeye yer açılır.
        await queue.retainExternal(["aria2:3"])
        #expect(await eventually(timeout: 5) { await queue.tryBeginExternal("aria2:2", server: host, connections: 2) })
        #expect(await queue.total(host) == 4)
        await queue.retainExternal([])
        await queue.retainTransfers([])
        #expect(await eventually(timeout: 5) { await queue.total(host) == 0 })
    }
}
