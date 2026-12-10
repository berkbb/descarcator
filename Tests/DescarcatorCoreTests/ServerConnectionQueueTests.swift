// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 531: FTP sunucularının IP başına bağlantı sınırı için ortak bağlantı kuyruğu.
@Suite(.timeLimit(.minutes(1))) struct ServerConnectionQueueTests {
    static let dump: JSONValue = [
        "site": ["type": "ftp", "host": "FTP.Example.com", "user": "u"],
        "site2": ["type": "ftp", "host": "ftp.example.com", "port": "2121"],
        "adsiz": ["type": "ftp"],
        "kisa": ["type": "alias", "remote": "site:public_html"],
        "gizli": ["type": "crypt", "remote": "kisa:kasa"],
        "bulut": ["type": "s3", "provider": "AWS"],
        "yerel": ["type": "alias", "remote": "/Users/deneme/Belgeler"],
        "dongu": ["type": "alias", "remote": "dongu:x"],
    ]

    @Test func requestsReadFsNamesAndWeight() {
        #expect(ServerRequest(path: "job/status", parameters: ["jobid": 3]) == nil)
        #expect(ServerRequest(path: "operations/list", parameters: ["fs": "site:", "remote": "a"]) == ServerRequest(fs: ["site:"], heavy: false))
        #expect(ServerRequest(path: "operations/copyfile", parameters: ["srcFs": "/tmp", "srcRemote": "a", "dstFs": "site:x", "dstRemote": "a"])
                == ServerRequest(fs: ["/tmp", "site:x"], heavy: false))
        #expect(ServerRequest(path: "sync/copy", parameters: ["srcFs": "site:a", "dstFs": "site:b"])?.heavy == true)
        #expect(ServerRequest(path: "operations/purge", parameters: ["fs": "site:", "remote": "a"])?.heavy == true)
        #expect(ServerRequest(path: "sync/bisync", parameters: ["path1": "/tmp/a", "path2": "site:a"]) == ServerRequest(fs: ["/tmp/a", "site:a"], heavy: true))
        let file = RcloneSpec(srcFs: "/tmp", srcRemote: "a.txt", dstFs: "site:x", dstRemote: "a.txt", isDirectory: false)
        let folder = RcloneSpec(srcFs: "/tmp/a", srcRemote: nil, dstFs: "site:x/a", dstRemote: nil, isDirectory: true)
        #expect(file.serverRequest == ServerRequest(fs: ["/tmp", "site:x"], heavy: false))
        #expect(folder.serverRequest == ServerRequest(fs: ["/tmp/a", "site:x/a"], heavy: true))
    }

    @Test func onlyConnectionsThatReachAnFTPServerAreCounted() {
        let servers = ServerConnectionQueue.servers(from: Self.dump)
        // Aynı sunucuya giden bağlantılar (başka kapı, alias, crypt) tek sınırı paylaşır; adresi olmayan kendi adıyla sayılır.
        #expect(servers == ["site": "ftp.example.com", "site2": "ftp.example.com", "adsiz": "adsiz", "kisa": "ftp.example.com",
                            "gizli": "ftp.example.com"])
        #expect(ServerConnectionQueue.remoteName(of: "site:public_html/a") == "site")
        #expect(ServerConnectionQueue.remoteName(of: "site,idle_timeout=5s:a") == "site")
        for local in ["/Users/deneme/a:b", ":local,links=true:/tmp", "goreli/yol:x", "duz-ad", ""] {
            #expect(ServerConnectionQueue.remoteName(of: local) == nil, "\(local)")
        }
    }

    @Test func ledgerCountsPoolsUntilTheyClose() {
        var ledger = ConnectionLedger(cooldown: .seconds(3))
        let start = ContinuousClock.now
        func use(_ fs: String, _ weight: Int = 1, server: String = "s") -> [ConnectionLedger.Use] { [.init(server: server, fs: fs, weight: weight)] }

        // Aynı `fs`'te art arda işler tek bağlantıyı yeniden kullanır; eşzamanlı işler havuzu büyütür.
        ledger.begin(use("site:"))
        ledger.end(use("site:"), now: start)
        ledger.begin(use("site:"))
        #expect(ledger.total("s") == 1)
        ledger.begin(use("site:"))
        #expect(ledger.total("s") == 2)
        ledger.end(use("site:"), now: start)
        ledger.end(use("site:"), now: start)
        #expect(ledger.total("s") == 2, "havuz boşalsa da bağlantıları açık kalır")

        // Aktarımlar 4'e, diğer işler 6'ya kadar yer bulur; başka sunucu ayrı sayılır.
        #expect(ledger.fits(use("site:a", 2), cap: 4))
        ledger.begin(use("site:a", 2))
        #expect(!ledger.fits(use("site:b", 2), cap: 4))
        #expect(ledger.fits(use("site:b", 2), cap: 6))
        #expect(ledger.fits(use("baska:b", 2, server: "t"), cap: 4))
        ledger.begin(use("site:b", 2))
        #expect(!ledger.fits(use("site:c"), cap: 6))
        #expect(ledger.fits(use("site:"), cap: 6), "ısınmış havuzun boş bağlantısı yeniden kullanılır")

        // Kaynağı ve hedefi aynı `fs` olan iş o havuzda iki bağlantı tutar.
        var copy = ConnectionLedger(cooldown: .seconds(3))
        copy.begin(use("site:") + use("site:"))
        #expect(copy.total("s") == 2)

        // Boşalan havuz `cooldown` sonra kapanır.
        ledger.end(use("site:a", 2), now: start)
        ledger.expire(now: start + .seconds(2))
        #expect(ledger.total("s") == 6)
        #expect(ledger.nextExpiry() == start + .seconds(3))
        ledger.expire(now: start + .seconds(3))
        #expect(ledger.total("s") == 2 && ledger.pools.keys.sorted() == ["site:b"])

        // Boş sunucu sınırından ağır işi de alır (hiçbir iş sonsuza dek beklemez).
        #expect(ConnectionLedger(cooldown: .seconds(3)).fits(use("site:", 4), cap: 1))
    }

    @Test func workWaitsInOrderForItsServer() async throws {
        let queue = ServerConnectionQueue(limit: 2, transferLimit: 1, cooldown: .milliseconds(60))
        await queue.learn(dump: Self.dump)
        func request(_ fs: String, heavy: Bool = false) -> ServerRequest { ServerRequest(fs: [fs], heavy: heavy) }

        // FTP'ye gitmeyen iş sıraya girmez.
        #expect(try await queue.enter(request("bulut:kova")) == nil)
        #expect(try await queue.enter(request("/tmp")) == nil)

        let first = try #require(try await queue.enter(request("site:a", heavy: true)))
        #expect(await queue.total("ftp.example.com") == 2)
        let order = Order()
        let second = Task { let ticket = try await queue.enter(request("kisa:b", heavy: true)); await order.add(2); return ticket }
        #expect(await eventually(timeout: 5) { await queue.hasWaiters })
        let third = Task { let ticket = try await queue.enter(request("site2:c")); await order.add(3); return ticket }
        try await Task.sleep(for: .milliseconds(150))
        #expect(await order.values.isEmpty, "sunucu doluyken ikisi de bekler")
        // Aktarım, bekleyen işin önüne geçmez.
        #expect(await !queue.tryBegin(transfer: "t1", request("site:d")))

        // İlk iş bitince havuzu kapanana dek yer açılmaz; sonra sıradaki başlar, üçüncü onun arkasında bekler.
        await queue.leave(first)
        let ticket = try await second.value
        #expect(await order.values == [2])
        await queue.leave(ticket)
        await queue.leave(try await third.value)
        #expect(await order.values == [2, 3])
        #expect(await !queue.hasWaiters)
    }

    /// Uzun işler sunucuyu doldurmuşken de arayüzün kısa çağrıları (gezinme) kendi payından yer bulur ve bekleyen işlerin
    /// arkasında durmaz; pay dolunca onlar da sırayla bekler.
    @Test func shortCallsKeepTheirOwnShareWhileLongWorkFillsTheServer() async throws {
        let queue = ServerConnectionQueue(limit: 2, transferLimit: 1, interactiveLimit: 3, cooldown: .milliseconds(60))
        await queue.learn(dump: Self.dump)
        func request(_ fs: String, heavy: Bool = false) -> ServerRequest { ServerRequest(fs: [fs], heavy: heavy) }
        let purge = try #require(try await queue.enter(request("site:a", heavy: true)))
        let order = Order()
        let job = Task { let ticket = try await queue.enter(request("site:b", heavy: true)); await order.add(1); return ticket }
        #expect(await eventually(timeout: 5) { await queue.hasWaiters })

        // Gezinme, bekleyen işin önüne geçer ve ayrılmış bağlantıyı alır.
        let list = try #require(try await queue.enter(request("site:"), interactive: true))
        #expect(await queue.total("ftp.example.com") == 3)
        // Pay dolu: ikinci kısa çağrı bekler.
        let other = Task { let ticket = try await queue.enter(request("site:c"), interactive: true); await order.add(2); return ticket }
        try await Task.sleep(for: .milliseconds(150))
        #expect(await order.values.isEmpty)
        // İlk kısa çağrının havuzu kapanınca bekleyen kısa çağrı başlar; uzun iş hâlâ ilk işi bekler.
        await queue.leave(list)
        await queue.leave(try await other.value)
        #expect(await order.values == [2])
        await queue.leave(purge)
        await queue.leave(try await job.value)
        #expect(await order.values == [2, 1])
        #expect(await !queue.hasWaiters)
    }

    @Test func cancelledWorkLeavesTheQueue() async throws {
        let queue = ServerConnectionQueue(limit: 1, transferLimit: 1, cooldown: .milliseconds(40))
        await queue.learn(dump: Self.dump)
        let held = try #require(try await queue.enter(ServerRequest(fs: ["site:a"], heavy: false)))
        let waiting = Task { try await queue.enter(ServerRequest(fs: ["site:b"], heavy: false)) }
        #expect(await eventually(timeout: 5) { await queue.hasWaiters })
        waiting.cancel()
        await #expect(throws: CancellationError.self) { _ = try await waiting.value }
        #expect(await !queue.hasWaiters)
        await queue.leave(held)
    }

    @Test func transfersStayQueuedUntilThereIsRoom() async throws {
        let queue = ServerConnectionQueue(limit: 6, transferLimit: 4, cooldown: .milliseconds(50))
        await queue.learn(dump: Self.dump)
        let folder = ServerRequest(fs: ["/tmp/a", "site:a"], heavy: true)
        #expect(await queue.tryBegin(transfer: "s3", ServerRequest(fs: ["/tmp", "bulut:kova"], heavy: true)))
        #expect(await queue.tryBegin(transfer: "a", folder))
        #expect(await queue.tryBegin(transfer: "a", folder), "aynı aktarım iki kez sayılmaz")
        #expect(await queue.tryBegin(transfer: "b", ServerRequest(fs: ["/tmp/b", "site:b"], heavy: true)))
        #expect(await !queue.tryBegin(transfer: "c", ServerRequest(fs: ["/tmp", "site:x"], heavy: false)))
        // Gezinme için iki bağlantı hep boştur.
        let list = try #require(try await queue.enter(ServerRequest(fs: ["site:"], heavy: false)))
        await queue.leave(list)
        #expect(await queue.total("ftp.example.com") == 5)

        // Biten aktarımın bağlantıları kapanınca sıradaki başlar.
        await queue.retainTransfers(["b"])
        #expect(await !queue.tryBegin(transfer: "c", ServerRequest(fs: ["/tmp", "site:x"], heavy: false)))
        #expect(await eventually(timeout: 5) { await queue.tryBegin(transfer: "c", ServerRequest(fs: ["/tmp", "site:x"], heavy: false)) })
    }

    @Test func callsToFTPServersLimitRclonesOwnParallelism() async throws {
        let transport = FakeTransport([
            FakeTransport.json(Self.dump), FakeTransport.json(["list": []]), FakeTransport.json(["list": []]),
            FakeTransport.json(["jobid": 7]), FakeTransport.json([:]),
        ])
        let queue = ServerConnectionQueue()
        let client = RcloneClient(port: 1, user: "u", password: "p", transport: transport, queue: queue)
        _ = try await client.remotes()
        _ = try await client.call("operations/list", ["fs": "bulut:", "remote": ""])
        _ = try await client.call("operations/list", ["fs": "site:", "remote": ""])
        _ = try await client.copyDirectory(srcFs: "/tmp/a", dstFs: "gizli:a", config: ["Transfers": 4, "IgnoreTimes": true])
        _ = try await client.call("operations/purge", ["fs": "site:", "remote": "a"])
        let bodies = transport.recorded.map(\.body)
        #expect(bodies[1]["_config"] == nil, "FTP olmayan bağlantıya dokunulmaz")
        #expect(bodies[2]["_config"] == .object(ServerConnectionQueue.overrides))
        #expect(bodies[3]["_config"] == ["Checkers": 1, "Transfers": 1, "MultiThreadStreams": 0, "IgnoreTimes": true])
        #expect(bodies[3]["_async"] == true)
        #expect(bodies[4]["_config"]?["Checkers"] == 1)
        // Biten çağrıların bağlantıları sayılmaya devam eder (havuz kapanana dek): liste 1, silme 2 (aynı `fs`'te en yükseği).
        #expect(await queue.total("ftp.example.com") == 2)
    }

    @Test func rcdClosesIdleFTPConnectionsQuickly() {
        let arguments = RcloneService.arguments(port: 1, configFile: URL(fileURLWithPath: "/tmp/r.conf"),
                                                stateDirectory: URL(fileURLWithPath: "/tmp"), passwordCommand: nil)
        let index = try? #require(arguments.firstIndex(of: "--ftp-idle-timeout"))
        #expect(index.map { arguments[$0 + 1] } == "2s")
        #expect(ServerConnectionQueue.cooldown > .seconds(ServerConnectionQueue.idleTimeoutSeconds))
        #expect(ServerConnectionQueue.transferLimit < ServerConnectionQueue.limit)
        #expect(ServerConnectionQueue.limit < ServerConnectionQueue.interactiveLimit && ServerConnectionQueue.interactiveLimit < 8)
    }

    actor Order {
        private(set) var values: [Int] = []
        func add(_ value: Int) { values.append(value) }
    }
}
