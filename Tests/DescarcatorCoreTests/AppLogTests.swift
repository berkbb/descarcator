// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import os
import Synchronization
import Testing
@testable import DescarcatorCore

/// Uygulama günlüğü (Arhivar'dan uyarlandı): dosyaya yazılan kayıtlar uygulama yeniden açılınca geri okunur, dosya yalnızca
/// kullanıcıya açıktır, büyüyünce bir kez saklanır; özet ve ayrıntı dosyaya ve birleşik günlüğe gitmeden önce arındırılır.
/// Testler kullanıcının `~/Library/Logs` klasörüne ve birleşik günlüğe hiçbir şey yazmaz: dosyalar geçici klasörlerdedir,
/// birleşik günlük çağrısı bir yakalayıcıdır.
@Suite struct AppLogTests {
    private func permissions(_ url: URL) throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    /// Birleşik günlüğe gidecek çağrıları tutar.
    final class MirrorCapture: Sendable {
        let calls = Mutex<[(AppLog.Level, AppLog.Category, String, String?)]>([])
        var sink: AppLog.SystemLogSink { { level, category, message, detail in self.calls.withLock { $0.append((level, category, message, detail)) } } }
        var text: String { calls.withLock { $0.map { "\($0.2) — \($0.3 ?? "")" }.joined(separator: "\n") } }
    }

    /// Sekme, satır sonu ve ters bölü içeren metinler dosyadan aynen geri okunur; sıra, düzey ve süreç korunur.
    @Test func entriesSurviveARestart() throws {
        let workspace = try Workspace("applog")
        let directory = workspace.url("Logs")
        let log = AppLog(directory: directory)
        log.info(.app, "Launching")
        log.warning(.transfer, "Transfer failed:\taria2 download", detail: "satır 1\nsatır 2\\son\r\nbitti")
        log.error(.engine, "aria2 exited unexpectedly", detail: "errorCode=1 Network problem")
        let first = log.entries
        #expect(first.map(\.message) == ["Launching", "Transfer failed:\taria2 download", "aria2 exited unexpectedly"])

        let reopened = AppLog(directory: directory)
        let loaded = reopened.entries
        #expect(loaded.map(\.message) == first.map(\.message))
        #expect(loaded.map(\.detail) == [nil, "satır 1\nsatır 2\\son\r\nbitti", "errorCode=1 Network problem"])
        #expect(loaded.map(\.level) == [.info, .warning, .error])
        #expect(loaded.map(\.category) == [.app, .transfer, .engine])
        #expect(loaded.map(\.process) == Array(repeating: getpid(), count: 3))
        #expect(loaded.map(\.id) == [0, 1, 2])
        for (old, new) in zip(first, loaded) {
            #expect(abs(old.date.timeIntervalSince(new.date)) < 0.002)
        }
        reopened.info(.app, "Launching again")
        #expect(reopened.entries.last?.id == 3)
        #expect(AppLog(directory: directory).entries.count == 4)
    }

    @Test func fileIsPrivateToTheUser() throws {
        let workspace = try Workspace("applog")
        let directory = workspace.url("Logs")
        AppLog(directory: directory).info(.app, "Launching")
        #expect(try permissions(directory) == 0o700)
        #expect(try permissions(directory.appendingPathComponent(AppLog.fileName)) == 0o600)
    }

    /// Dosya sınırı aşılınca eskisi `Descarcator.1.log` olarak bir kez saklanır; yeniden açılışta ikisi birlikte okunur,
    /// bellekte en çok `capacity` kayıt kalır.
    @Test func rotatesAndKeepsCapacity() throws {
        let workspace = try Workspace("applog")
        let directory = workspace.url("Logs")
        let log = AppLog(directory: directory, capacity: 50, maxFileBytes: 4_096)
        for index in 0..<200 {
            log.info(.transfer, "Entry \(index)", detail: String(repeating: "x", count: 40))
        }
        #expect(log.entries.count == 50)
        #expect(log.entries.first?.message == "Entry 150")
        #expect(log.entries.last?.message == "Entry 199")
        let current = try Data(contentsOf: directory.appendingPathComponent(AppLog.fileName))
        let previous = try Data(contentsOf: directory.appendingPathComponent(AppLog.previousFileName))
        #expect(current.count <= 4_096)
        #expect(previous.count <= 4_096)

        let reopened = AppLog(directory: directory, capacity: 50, maxFileBytes: 4_096)
        #expect(AppLog.parse(String(decoding: previous + current, as: UTF8.self)).count > 50)
        #expect(reopened.entries.map(\.message) == (150..<200).map { "Entry \($0)" })
        #expect(reopened.entries.map(\.id) == Array(0..<50))
    }

    @Test func clearRemovesEntriesAndFilesButNotEngineLogs() throws {
        let workspace = try Workspace("applog")
        let directory = workspace.url("Logs")
        let engineLog = RotatingLogFile(directory: directory, name: "aria2")
        engineLog.write(["2026-10-27 [INFO] engine line"])
        engineLog.close()
        let log = AppLog(directory: directory, maxFileBytes: 1_024)
        for index in 0..<40 { log.info(.app, "Entry \(index)") }
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent(AppLog.previousFileName).path))
        log.clear()
        #expect(log.entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(AppLog.fileName).path))
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(AppLog.previousFileName).path))
        #expect(FileManager.default.fileExists(atPath: engineLog.currentURL.path), "motor günlüğü yerinde kalır")
        log.error(.app, "After clear")
        #expect(AppLog(directory: directory).entries.map(\.message) == ["After clear"])
    }

    /// Bozuk ya da başka biçimde satırlar (elle düzenlenmiş dosya, bilinmeyen kategori) atlanır, geri kalanı okunur.
    @Test func malformedLinesAreSkipped() throws {
        let workspace = try Workspace("applog")
        let directory = workspace.url("Logs")
        AppLog(directory: directory).info(.app, "Good")
        let file = directory.appendingPathComponent(AppLog.fileName)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(("garbage\nnot-a-date\tinfo\tapp\t1\tx\t\n2026-10-26T10:00:00.000+0300\tloud\tapp\t1\tx\t\n"
                                          + "2026-10-26T10:00:00.000+0300\tinfo\tno-such-category\t1\tx\t\n").utf8))
        try handle.close()
        #expect(AppLog(directory: directory).entries.map(\.message) == ["Good"])
    }

    /// `swift test` kullanıcının ~/Library/Logs/Descarcator dosyasına ve Konsol'a yazmaz; paylaşılan günlük bellektedir.
    @Test func sharedLogIsMemoryOnlyInTests() throws {
        #expect(AppLog.shared.directory == nil)
        #expect(!AppLog.shared.mirrorsToSystemLog)
        #expect(AppLog.shared.fileURL == nil)
        let log = AppLog(directory: nil)
        log.error(.app, "Kept in memory")
        #expect(log.entries.count == 1 && log.fileURL == nil)
        #expect(AppLog.defaultDirectory.path.hasSuffix("Library/Logs/Descarcator"))
    }

    @Test func observersAreNotifiedUntilRemoved() {
        let log = AppLog(directory: nil)
        let calls = Atomic<Int>(0)
        let token = log.observe { calls.add(1, ordering: .relaxed) }
        log.info(.app, "One")
        log.clear()
        #expect(calls.load(ordering: .relaxed) == 2)
        log.removeObserver(token)
        log.info(.app, "Two")
        #expect(calls.load(ordering: .relaxed) == 2)
    }

    /// Rutin kayıtlar Konsol'u doldurmasın: bilgi `.info`, uyarı ve hata `.error` düzeyinde gider; birleşik günlüğe aynı
    /// arındırılmış özet ve ayrıntı gider.
    @Test func routineEntriesUseTheInfoLevelInConsole() {
        #expect(AppLog.Level.info.osLogType == .info)
        #expect(AppLog.Level.warning.osLogType == .error)
        #expect(AppLog.Level.error.osLogType == .error)
        let mirror = MirrorCapture()
        let log = AppLog(directory: nil, systemLog: mirror.sink)
        #expect(log.mirrorsToSystemLog)
        log.info(.engine, "aria2 1.37.0 started in 210 ms")
        log.error(.engine, "transmission exited unexpectedly", detail: "[2026-10-27 10:00:00.000] ERR session.cc:1 something")
        let calls = mirror.calls.withLock { $0 }
        #expect(calls.map(\.0) == [.info, .error])
        #expect(calls.map(\.1) == [.engine, .engine])
        #expect(calls.map(\.2) == ["aria2 1.37.0 started in 210 ms", "transmission exited unexpectedly"])
        #expect(calls[0].3 == nil && calls[1].3?.contains("session.cc") == true)
    }

    /// Redline 5: bilinen değerler (motorların RPC parolaları, vekil sunucu parolası) ve kurallarla bulunanlar
    /// (`kullanıcı:parola@`, sorgu anahtarları, Basic ve Bearer, OAuth JSON'u, rclone rc parametreleri, passkey'li izleyici
    /// adresleri, gizli bayraklar) ne dosyada ne birleşik günlük çağrısında ne de kayıtlarda kalır. Gerçek biçimli satırlar:
    /// aria2'nin hata iletileri, rclone'un rc günlüğü, Transmission'ın izleyici adresi.
    @Test func plantedSecretsNeverReachTheFileOrTheSystemLog() throws {
        let workspace = try Workspace("applog")
        let directory = workspace.url("Logs")
        let mirror = MirrorCapture()
        let log = AppLog(directory: directory, systemLog: mirror.sink)
        let rpcSecret = "Rpc0SecretQ9vX2kLmN7pW4t"
        let proxyPassword = "Pr0xy-P@ss-7781"
        log.addSecrets([rpcSecret, proxyPassword, "abc"])
        let planted = [rpcSecret, proxyPassword, "Pa55w0rd-Planted", "PlantedToken123", "SigValue987", "dXNlcjpQbGFudGVkQmFzaWM=",
                       "ya29.PlantedAccess", "1//PlantedRefresh", "PlantedClientSecret", "0123456789abcdefPASSKEY", "PlantedRcPass",
                       "Percent%2FEncoded"]
        log.info(.transfer, "Transfer added: aria2 download",
                 detail: "id: aria2:2089b05ecca3d829\nname: film.bin\nsource: https://berk:Pa55w0rd-Planted@files.example.com/film.bin?token=PlantedToken123&sig=SigValue987")
        log.error(.engine, "aria2 failed to start: the engine reported an error",
                  detail: "Authorization: Basic dXNlcjpQbGFudGVkQmFzaWM=\n{\"jsonrpc\":\"2.0\",\"params\":[\"token:\(rpcSecret)\"]}")
        log.warning(.remote, "Sign-in finished",
                    detail: #"rc: "config/create": with parameters map[name:drive parameters:map[token:{"access_token":"ya29.PlantedAccess","refresh_token":"1//PlantedRefresh"} client_secret:PlantedClientSecret]]"#)
        log.warning(.torrent, "Transfer failed: transmission download",
                    detail: "error: Tracker gave HTTP response code 404 (http://tracker.example.org/0123456789abcdefPASSKEY/announce?uk=Percent%2FEncoded)")
        log.info(.network, "Proxy password \(proxyPassword) applied", detail: "Setting --rc-pass \"PlantedRcPass\" from environment variable RCLONE_RC_PASS=\"PlantedRcPass\"")
        let file = try String(contentsOf: directory.appendingPathComponent(AppLog.fileName), encoding: .utf8)
        let entries = log.entries.map { $0.message + "\n" + ($0.detail ?? "") }.joined(separator: "\n")
        let reread = AppLog(directory: directory).entries.map { $0.message + "\n" + ($0.detail ?? "") }.joined(separator: "\n")
        for secret in planted {
            #expect(!file.contains(secret), "dosyada: \(secret)")
            #expect(!mirror.text.contains(secret), "birleşik günlükte: \(secret)")
            #expect(!entries.contains(secret), "kayıtlarda: \(secret)")
            #expect(!reread.contains(secret), "yeniden okunan kayıtlarda: \(secret)")
        }
        // Arındırılan yerler görünür kalır, gizli olmayan bilgi korunur.
        #expect(file.contains(LogScrubber.redacted) && file.contains("files.example.com/film.bin") && file.contains("tracker.example.org"))
        #expect(mirror.calls.withLock { $0.count } == 5)
    }

    /// Ayrıntı en çok `maxDetailLength` karakter; arındırma kısaltmadan önce yapılır (kesilen bir parola yarım kalmaz).
    @Test func longDetailsAreScrubbedThenShortened() {
        let log = AppLog(directory: nil)
        let secret = "LongDetailSecret-42"
        log.addSecrets([secret])
        let padding = String(repeating: "a", count: AppLog.maxDetailLength - 5)
        log.info(.engine, "Long", detail: padding + secret + String(repeating: "b", count: 100))
        let detail = log.entries.last?.detail ?? ""
        #expect(detail.count == AppLog.maxDetailLength + 1 && detail.hasSuffix("…"))
        #expect(!detail.contains("LongD"), "parolanın başı da kalmaz")
        log.info(.engine, "Empty detail", detail: "  \n ")
        #expect(log.entries.last?.detail == nil)
    }

    /// Konsol'da açık görünen tür yol ya da ad içermez; adlar, yollar ve motorun iletisi gizli ayrıntıdadır. İptal de bir tür
    /// olarak yazılır (2026-10-27: iptal edilen açılış motorları boş bir hatayla durdurmuştu).
    @Test func errorKindsKeepNamesAndPathsInTheDetail() {
        let launch = AppLog.describe(EngineError.launchFailed("/Users/berk/Library/Application Support/Descarcator/aria2/aria2.conf: denied"))
        #expect(launch.kind == "the engine could not be launched" && launch.detail?.contains("aria2.conf") == true)
        let path = AppLog.describe(EngineError.invalidPath("/Users/berk/gizli.torrent"))
        #expect(!path.kind.contains("gizli") && path.detail == "/Users/berk/gizli.torrent")
        #expect(AppLog.describe(EngineError.notFound(.aria2)).kind == "aria2 was not found")
        #expect(AppLog.describe(EngineError.sandboxUnavailable).kind == "sandbox-exec cannot be run")
        #expect(AppLog.describe(RPCError.http(409)).kind == "the engine answered HTTP 409")
        let exists = AppLog.describe(RemoteFileError.exists("rapor.pdf"))
        #expect(!exists.kind.contains("rapor") && exists.detail == "rapor.pdf")
        #expect(AppLog.describe(CancellationError()).kind == "cancelled")
        #expect(AppLog.isCancellation(CancellationError()) && AppLog.isCancellation(URLError(.cancelled)))
        #expect(!AppLog.isCancellation(EngineError.sandboxUnavailable))
        #expect(AppLog.describe(NSError(domain: NSPOSIXErrorDomain, code: 7)).kind == "NSPOSIXErrorDomain error 7")
    }

    /// Günlük klasörü toplam sınırı: motor dosyaları uygulama günlüğünün payını düşer ve uygulama günlüğünün dosyalarını
    /// hiçbir zaman silmez (önceki oturumların kayıtları kalır); klasörün toplamı sınırı aşmaz.
    @Test func engineLogCapLeavesTheAppLogAlone() throws {
        let workspace = try Workspace("applog-cap")
        let folder = workspace.url("Logs")
        let appLog = AppLog(directory: folder, maxFileBytes: 4_096)
        for index in 0..<120 { appLog.info(.app, "App entry \(index)", detail: String(repeating: "y", count: 40)) }
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(AppLog.previousFileName).path))
        let cap = 60_000
        let files = EngineKind.allCases.map {
            RotatingLogFile(directory: folder, name: $0.rawValue, maxFileBytes: 8_192, archives: 3, folderCap: cap, reservedBytes: 2 * 4_096)
        }
        for round in 0..<600 {
            for (index, file) in files.enumerated() { file.write(["round \(round) engine \(index) " + String(repeating: "z", count: 90)]) }
            appLog.info(.transfer, "Round \(round)")
            #expect(RotatingLogFile.totalSize(of: folder) <= cap, "toplam \(RotatingLogFile.totalSize(of: folder)) > \(cap)")
        }
        files.forEach { $0.close() }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names.contains(AppLog.fileName) && names.contains(AppLog.previousFileName), "\(names)")
        #expect(AppLog(directory: folder, maxFileBytes: 4_096).entries.last?.message == "Round 599")
        #expect(RotatingLogFile.defaultFolderCap - 3 * RotatingLogFile.defaultMaxFileBytes - AppLog.reservedBytes > 0)
    }
}
