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
}
