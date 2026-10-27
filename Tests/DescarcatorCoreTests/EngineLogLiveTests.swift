// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Ayrıntılı günlük (madde 51) paketteki gerçek motorlarla, kum havuzunda ve sahte bir ev klasörüyle. Her motor hata
/// ayıklama düzeyinde çalışır; testler gizli değerleri motorun günlüğe yazacağı yerlere (adresler, başlıklar, rc
/// parametreleri) yerleştirir. Sonra çalışma klasörünün (sahte destek klasörü, günlük klasörü, indirmeler, profiller) her
/// dosyası taranır: hiçbir yerleştirilen değer bulunmaz. Yalnızca motorun bu değeri tasarım gereği sakladığı dosyalar
/// (aria2.conf'taki `rpc-secret`, Transmission'ın settings.json'ı ve torrent kopyası, rclone yapılandırması) o değer için
/// taranmaz; günlük klasörü her değer için taranır. Günlük klasörü motorların kum havuzunda okunamaz ve yazılamaz:
/// motorlar günlüğü yalnızca borulara yazar. Ağa çıkılmaz.
@Suite(.serialized) struct EngineLogLiveTests {
    /// Çalışma klasöründeki bütün dosyalarda (gizli olanlar dahil) arar. - Returns: değeri içeren dosyalar (göreli yollar).
    static func files(containing secret: String, in root: URL, except allowed: (String) -> Bool = { _ in false }) -> [String] {
        let needle = Data(secret.utf8)
        var found: [String] = []
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        for case let url as URL in enumerator {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            // Sayım kökün gerçek yolundan bağımsızdır (/var ile /private/var).
            let marker = "/" + root.lastPathComponent + "/"
            let relative = url.path.range(of: marker).map { String(url.path[$0.upperBound...]) } ?? url.path
            if allowed(relative) { continue }
            if let data = try? Data(contentsOf: url), data.range(of: needle) != nil { found.append(relative) }
        }
        return found
    }

    /// Günlük klasöründe yalnızca uygulamanın dosyaları vardır, ayrıntılı satırlar gelmiştir ve arındırma işlemiştir.
    static func logText(_ logs: URL, engine: EngineKind) throws -> String {
        let names = try FileManager.default.contentsOfDirectory(atPath: logs.path)
        #expect(names.allSatisfy { $0.hasPrefix(engine.rawValue) && $0.hasSuffix(".log") }, "\(names)")
        return try String(contentsOf: logs.appendingPathComponent("\(engine.rawValue).log"), encoding: .utf8)
    }

    static func random(_ label: String) -> String { "\(label)\(Secret.token(bytes: 9).replacingOccurrences(of: "-", with: "x").replacingOccurrences(of: "_", with: "y"))" }

    /// aria2 `log-level=debug` (`log=-`): indirme adresindeki parola, passkey ve imza, gönderilen başlıklar ve GET ile
    /// gelen RPC isteğinin `params` değeri (base64'lü `token:<gizli>`) günlüğe ve başka hiçbir dosyaya ulaşmaz.
    @Test(.enabled(if: vendoredEngine(.aria2) != nil && vendoredEngine(.rclone) != nil && EngineSandbox.isAvailable))
    func aria2DebugLogLeavesNoSecretAnywhere() async throws {
        let workspace = try Workspace("log-aria2")
        let support = try workspace.mkdir("support")
        let logs = support.appendingPathComponent("Logs", isDirectory: true)
        let downloads = try workspace.mkdir("downloads")
        let payload = pseudoRandomData(count: 150_000, seed: 7)
        try workspace.write("www/file.bin", payload)
        let webPassword = Self.random("WEBPW"), passkey = Self.random("PASSKEY"), signature = Self.random("SIG")
        let apiKey = Self.random("APIKEY"), cookie = Self.random("COOKIE")
        let rclone = try #require(vendoredEngine(.rclone))
        let port = try #require(LoopbackPort.free())
        let server = EngineProcess(executableURL: rclone, arguments: ["serve", "http", workspace.url("www").path, "--addr", "127.0.0.1:\(port)",
                                                                      "--user", "webuser", "--pass", webPassword, "--config", "/dev/null"],
                                   environment: EngineProcess.baseEnvironment())
        try server.start()
        defer { Task { await server.terminate(gracePeriod: 2) } }
        #expect(await eventually(timeout: 15) { (try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/")!)) != nil })

        let book = EngineLogBook(engine: .aria2)
        book.setFile(RotatingLogFile(directory: logs, name: "aria2"))
        let service = Aria2Service(stateDirectory: support.appendingPathComponent("aria2", isDirectory: true))
        _ = try await service.start(executable: try #require(vendoredEngine(.aria2)), downloadDirectory: downloads,
                                    settings: Aria2Configuration.Settings(), sandbox: testSandbox(workspace, privateFolders: [logs]),
                                    logging: EngineLogging(verbose: true, book: book), onExit: { _ in })
        let conf = try String(contentsOf: support.appendingPathComponent("aria2/aria2.conf"), encoding: .utf8)
        #expect(conf.contains("log=-") && conf.contains("log-level=debug"))
        let rpcSecret = try #require(conf.split(separator: "\n").first { $0.hasPrefix("rpc-secret=") }?.dropFirst("rpc-secret=".count)).description
        do {
            let client = try #require(await service.client)
            let uri = "http://webuser:\(webPassword)@127.0.0.1:\(port)/file.bin?passkey=\(passkey)&X-Amz-Signature=\(signature)"
            let gid = try await client.call("aria2.addUri", [.array([.string(uri)]),
                                                             ["dir": .string(downloads.path), "header": [.string("X-Api-Key: \(apiKey)"), .string("Cookie: c=\(cookie)")]]]).string
            #expect(await eventually(timeout: 30) {
                (try? await client.statuses())?.compactMap(Aria2Mapper.transfer).first { $0.id.native == gid }?.status == .completed
            })
            #expect(try Data(contentsOf: downloads.appendingPathComponent("file.bin")) == payload)
            // GET ile RPC (aria2 isteğin satırını günlüğe yazar; parametreler base64).
            let params = Data(#"["token:\#(rpcSecret)"]"#.utf8).base64EncodedString()
            var components = URLComponents(string: "http://127.0.0.1:\(client.endpoint.port ?? 0)/jsonrpc")!
            components.queryItems = [URLQueryItem(name: "method", value: "aria2.getGlobalStat"), URLQueryItem(name: "id", value: "1"),
                                     URLQueryItem(name: "params", value: params)]
            _ = try await URLSession.shared.data(from: components.url!)
            try await client.saveSession()
        } catch {
            await service.stop()
            throw error
        }
        await service.stop()
        book.setFile(nil)

        let text = try Self.logText(logs, engine: .aria2)
        #expect(text.contains("[DEBUG]") && text.contains("FeedbackURISelector") && text.contains(LogScrubber.redacted))
        #expect(text.contains("X-Api-Key: \(LogScrubber.redacted)") && text.contains("params=\(LogScrubber.redacted)"), "\(text.suffix(2_000))")
        for secret in [webPassword, passkey, signature, apiKey, cookie, Self.params(rpcSecret), rpcSecret,
                       Data("webuser:\(webPassword)".utf8).base64EncodedString()] {
            #expect(Self.files(containing: secret, in: workspace.root) { $0 == "support/aria2/aria2.conf" }.isEmpty, "\(secret)")
            #expect(!book.snapshot().contains { $0.text.contains(secret) })
        }
    }

    static func params(_ secret: String) -> String { Data(#"["token:\#(secret)"]"#.utf8).base64EncodedString() }

    /// transmission-daemon `debug` (`message-level` 5): RPC parolası ve tuzlu özeti, izleyici adresindeki passkey ve yol
    /// anahtarı günlükte yoktur; passkey yalnızca torrentin kendi kopyasında, parola yalnızca settings.json'dadır.
    @Test(.enabled(if: vendoredEngine(.transmission) != nil && EngineSandbox.isAvailable))
    func transmissionDebugLogLeavesNoSecretAnywhere() async throws {
        let workspace = try Workspace("log-transmission")
        let support = try workspace.mkdir("support")
        let logs = support.appendingPathComponent("Logs", isDirectory: true)
        let downloads = try workspace.mkdir("downloads")
        let config = support.appendingPathComponent("transmission", isDirectory: true)
        try LocalPeers.bindToLoopback(configDirectory: config)
        let passkey = Self.random("PASSKEY"), pathKey = Self.random("").lowercased().filter(\.isLetter).prefix(8) + "0123456789abcdef0123456789"
        let closed = try #require(LoopbackPort.free())
        let tracker = "http://127.0.0.1:\(closed)/\(pathKey)/announce?passkey=\(passkey)"
        let torrent = TorrentFixture.makeMultiFile(name: "log-test", files: [("a.bin", pseudoRandomData(count: 40_000, seed: 3))], trackers: [tracker])
        let book = EngineLogBook(engine: .transmission)
        book.setFile(RotatingLogFile(directory: logs, name: "transmission"))
        let service = TransmissionService(configDirectory: config)
        let settings = TransmissionConfiguration.Settings(peerPort: Int(try #require(LoopbackPort.free())), portForwarding: false, dht: false,
                                                          pex: false, lpd: false)
        _ = try await service.start(executable: try #require(vendoredEngine(.transmission)), downloadDirectory: downloads, settings: settings,
                                    sandbox: testSandbox(workspace, privateFolders: [logs]), logging: EngineLogging(verbose: true, book: book),
                                    onExit: { _ in })
        let written = try JSONValue.decode(Data(contentsOf: config.appendingPathComponent("settings.json")))
        let password = try #require(written["rpc-password"]?.string)
        #expect(written["message-level"]?.int == TransmissionConfiguration.debugMessageLevel)
        do {
            let client = try #require(await service.client)
            let added = try await client.add(metainfo: torrent.torrent, directory: downloads, paused: false)
            #expect(added.hash == torrent.hash)
            // İzleyiciye duyuru denenir (kapalı kapı); daemon hata ayıklama satırları yazar.
            try await client.call("torrent-reannounce", ["ids": [.string(torrent.hash)]])
            #expect(await eventually(timeout: 20) { book.snapshot().contains { $0.text.contains("127.0.0.1:\(closed)") } })
        } catch {
            await service.stop()
            throw error
        }
        await service.stop()
        book.setFile(nil)
        let salted = try #require(try JSONValue.decode(Data(contentsOf: config.appendingPathComponent("settings.json")))["rpc-password"]?.string)
        #expect(salted.hasPrefix("{"), "daemon parolayı tuzlu özetiyle değiştirir")

        let text = try Self.logText(logs, engine: .transmission)
        #expect(text.contains(" dbg ") && text.contains("salted password to '\(LogScrubber.redacted)'"), "\(text.prefix(3_000))")
        // 4.1 torrent kopyalarını "Torrents", devam bilgilerini "resume" klasörüne yazar.
        let byDesign: (String) -> Bool = { path in
            let lower = path.lowercased()
            return lower == "support/transmission/settings.json" || lower.hasPrefix("support/transmission/torrents/")
                || lower.hasPrefix("support/transmission/resume/")
        }
        for secret in [password, String(salted.dropFirst().prefix(30)), passkey, String(pathKey), BasicAuth.header(user: "descarcator", password: password)] {
            #expect(Self.files(containing: secret, in: workspace.root, except: byDesign).isEmpty, "\(secret)")
            #expect(Self.files(containing: secret, in: logs).isEmpty, "\(secret)")
        }
    }

    /// rclone `--log-level DEBUG`: rc parolası (ortamdan okunurken yazılır), `config/create`'e giden düz parola ve
    /// belirteçler, `core/obscure`'un girdisi, `options/set` ile verilen parolalı vekil sunucu, belirteçli ve imzalı adresler.
    /// Yapılandırma dosyası gizlenmiş parolayı ve belirteçleri tasarım gereği saklar; düz parola ve gizleme girdisi hiçbir
    /// yerde yoktur.
    @Test(.enabled(if: vendoredEngine(.rclone) != nil && EngineSandbox.isAvailable))
    func rcloneDebugLogLeavesNoSecretAnywhere() async throws {
        let workspace = try Workspace("log-rclone")
        let support = try workspace.mkdir("support")
        let logs = support.appendingPathComponent("Logs", isDirectory: true)
        let configFile = workspace.url("rclone/rclone.conf")
        try FileManager.default.createDirectory(at: configFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let sftpPassword = Self.random("SFTPPW"), clientSecret = Self.random("CLIENTSECRET"), accessToken = Self.random("ya29")
        let refreshToken = Self.random("REFRESH"), s3Secret = Self.random("S3SECRET"), clear = Self.random("CLEAR")
        let proxyPassword = Self.random("PROXYPW"), urlToken = Self.random("URLTOKEN"), urlSig = Self.random("URLSIG")
        let book = EngineLogBook(engine: .rclone)
        book.setFile(RotatingLogFile(directory: logs, name: "rclone"))
        let service = RcloneService(stateDirectory: support.appendingPathComponent("rclone", isDirectory: true))
        _ = try await service.start(executable: try #require(vendoredEngine(.rclone)), configFile: configFile,
                                    sandbox: testSandbox(workspace, privateFolders: [logs]), logging: EngineLogging(verbose: true, book: book),
                                    onExit: { _ in })
        var obscured = ""
        var rcPassword = ""
        do {
            let client = try #require(await service.client)
            // rc parolası yalnızca rcd'nin ortamındadır; DEBUG düzeyinde rclone onu okurken yazar.
            let basic = try #require(Data(base64Encoded: String(client.authorization.dropFirst("Basic ".count))))
            rcPassword = String(String(decoding: basic, as: UTF8.self).split(separator: ":", maxSplits: 1).last ?? "")
            try await client.createRemote(name: "srv", type: "sftp", parameters: ["host": "127.0.0.1", "user": "bob", "pass": sftpPassword])
            let token = #"{"access_token":"\#(accessToken)","token_type":"Bearer","refresh_token":"\#(refreshToken)","expiry":"2030-01-01T00:00:00Z"}"#
            _ = try await client.call("config/create", ["name": "gd", "type": "drive", "parameters": ["client_secret": .string(clientSecret), "token": .string(token)],
                                                         "opt": ["nonInteractive": true]], timeout: 60)
            try await client.createRemote(name: "s3x", type: "s3", parameters: ["provider": "Other", "access_key_id": "AKIAFAKE", "secret_access_key": s3Secret,
                                                                              "endpoint": "http://127.0.0.1:9"])
            _ = try await client.call("config/dump")
            obscured = try await client.call("core/obscure", ["clear": .string(clear)])["obscured"]?.string ?? ""
            try await client.call("options/set", ["main": ["HTTPProxy": .string("http://pxuser:\(proxyPassword)@127.0.0.1:9")]])
            _ = try? await client.call("operations/list", ["fs": .string(#":http,url="http://127.0.0.1:9/dir/?token=\#(urlToken)&sig=\#(urlSig)":"#), "remote": ""])
            _ = try await client.call("options/get")
        } catch {
            await service.stop()
            throw error
        }
        await service.stop()
        book.setFile(nil)

        let text = try Self.logText(logs, engine: .rclone)
        #expect(text.contains("DEBUG : rc: \"config/create\": with parameters \(LogScrubber.redacted)"), "\(text.prefix(3_000))")
        #expect(text.contains("token=\(LogScrubber.redacted)"), "\(text.suffix(3_000))")
        let config = "rclone/rclone.conf"
        let checks: [(String, Bool)] = [(rcPassword, false), (sftpPassword, false), (clear, false), (obscured, false), (proxyPassword, false), (urlToken, false), (urlSig, false),
                                        (clientSecret, true), (accessToken, true), (refreshToken, true), (s3Secret, true)]
        for (secret, storedInConfig) in checks where !secret.isEmpty {
            #expect(Self.files(containing: secret, in: workspace.root) { storedInConfig && $0 == config }.isEmpty, "\(secret)")
            #expect(Self.files(containing: secret, in: logs).isEmpty, "\(secret)")
        }
    }
}
