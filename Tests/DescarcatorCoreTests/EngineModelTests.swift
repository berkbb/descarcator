// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

// MARK: - JSON değerleri

@Suite struct JSONValueTests {
    /// Int64'e sığmayan bir JSON sayısı (Double olarak 1e19) metin olarak okunurken uygulamayı çökertmez (madde 135'in
    /// bulanıklık testi buldu: `Int64(value)` taşma tuzağına düşüyordu). Sığan tam sayılar ondalıksız kalır.
    @Test func numbersOutsideInt64BecomeTextWithoutTrapping() throws {
        #expect(JSONValue.number(1e19).string == "1e+19")
        #expect(JSONValue.number(-1e300).string == "-1e+300")
        #expect(JSONValue.number(9_007_199_254_740_992).string == "9007199254740992")
        #expect(JSONValue.number(9_223_372_036_854_774_784).string == "9223372036854774784")
        #expect(JSONValue.number(-0.0).string == "0")
        #expect(JSONValue.number(1.5).string == "1.5")
        #expect(JSONValue.number(42).string == "42")
        // Motor yanıtındaki gerçek biçim: JSON metnindeki 20 basamaklı sayılar.
        let aria2 = try JSONValue.decode(Data(#"{"gid": 18446744073709551615, "status": "active", "files": []}"#.utf8))
        #expect(Aria2Mapper.transfer(from: aria2)?.id.native == "1.8446744073709552e+19")
        let step = try RcloneConfigStep(JSONValue.decode(Data(#"{"State": "s", "Option": {"Name": "chunk", "Default": 18446744073709551615}}"#.utf8)))
        #expect(step.defaultValue == "1.8446744073709552e+19")
        // Sayılar yine sınıra çekilir.
        #expect(JSONValue.number(1e19).int64 == .max && JSONValue.number(-1e19).int64 == .min)
    }
}

// MARK: - aria2

@Suite struct Aria2MappingTests {
    /// aria2 sayıları metin olarak gönderir; durumlar ortak biçime çevrilir.
    @Test func mapsActiveDownloadWithStringNumbers() throws {
        let status: JSONValue = [
            "gid": "2089b05ecca3d829", "status": "active", "totalLength": "1000", "completedLength": "250",
            "downloadSpeed": "50", "uploadSpeed": "0", "connections": "4", "errorCode": "0", "dir": "/tmp/dl",
            "files": [["path": "/tmp/dl/file.iso", "length": "1000", "completedLength": "250", "selected": "true",
                       "uris": [["uri": "https://example.com/file.iso", "status": "used"]]]],
        ]
        let transfer = try #require(Aria2Mapper.transfer(from: status))
        #expect(transfer.id == TransferID(engine: .aria2, native: "2089b05ecca3d829"))
        #expect(transfer.status == .downloading)
        #expect(transfer.name == "file.iso")
        #expect(transfer.totalBytes == 1000 && transfer.completedBytes == 250)
        #expect(transfer.fraction == 0.25)
        #expect(transfer.etaSeconds == 15)
        #expect(transfer.connections == 4)
        #expect(transfer.localPath?.path == "/tmp/dl/file.iso")
        #expect(transfer.source == "https://example.com/file.iso")
        #expect(transfer.files.map(\.path) == ["file.iso"])
    }

    @Test func mapsStatesErrorsAndHidesMetalinkParents() throws {
        func status(_ state: String, extra: [String: JSONValue] = [:]) -> JSONValue {
            var object: [String: JSONValue] = ["gid": "g1", "status": .string(state), "totalLength": "0", "completedLength": "0", "files": []]
            object.merge(extra) { _, new in new }
            return .object(object)
        }
        #expect(Aria2Mapper.transfer(from: status("waiting"))?.status == .queued)
        #expect(Aria2Mapper.transfer(from: status("paused"))?.status == .paused)
        #expect(Aria2Mapper.transfer(from: status("complete"))?.status == .completed)
        let failed = try #require(Aria2Mapper.transfer(from: status("error", extra: ["errorCode": "3", "errorMessage": "Resource not found"])))
        #expect(failed.status == .failed && failed.errorMessage == "Resource not found")
        #expect(Aria2Mapper.transfer(from: status("removed")) == nil)
        #expect(Aria2Mapper.transfer(from: status("complete", extra: ["followedBy": ["g2"]])) == nil)
        // Boyut bilinmiyorsa ilerleme belirsizdir; ad bağlantıdan, o da yoksa GID'den gelir.
        let unknown = try #require(Aria2Mapper.transfer(from: status("active", extra: [
            "files": [["path": "", "uris": [["uri": "https://example.com/a%20b.zip"]]]],
        ])))
        #expect(unknown.totalBytes == nil && unknown.fraction == nil && unknown.name == "a b.zip")
        #expect(Aria2Mapper.transfer(from: status("active"))?.name == "g1")
    }

    @Test func topLevelItemOfMultiFileDownloadIsTheCommonFolder() {
        let directory = URL(fileURLWithPath: "/tmp/dl", isDirectory: true)
        #expect(Aria2Mapper.topLevelItem(paths: ["/tmp/dl/album/1.flac", "/tmp/dl/album/2.flac"], directory: directory)?.path == "/tmp/dl/album")
        #expect(Aria2Mapper.topLevelItem(paths: ["/tmp/dl/a.txt", "/tmp/dl/b/c.txt"], directory: directory)?.path == "/tmp/dl/a.txt")
        #expect(Aria2Mapper.topLevelItem(paths: [], directory: directory) == nil)
    }

    @Test func clientSendsTokenAndMapsErrors() async throws {
        let transport = FakeTransport([
            FakeTransport.json(["jsonrpc": "2.0", "id": "1", "result": ["version": "1.37.0"]]),
            FakeTransport.json(["jsonrpc": "2.0", "id": "1", "error": ["code": 1, "message": "Unauthorized"]], status: 400),
            FakeTransport.json(["jsonrpc": "2.0", "id": "1", "error": ["code": 1, "message": "GID not found"]], status: 400),
        ])
        let client = Aria2Client(port: 6800, secret: "s3cret", transport: transport)
        #expect(try await client.version() == "1.37.0")
        await #expect(throws: RPCError.unauthorized) { try await client.version() }
        await #expect(throws: RPCError.engine("GID not found")) { try await client.unpause("x") }
        let first = try #require(transport.recorded.first)
        #expect(first.url.absoluteString == "http://127.0.0.1:6800/jsonrpc")
        #expect(first.body["params"]?.array?.first == "token:s3cret")
        #expect(first.body["method"] == "aria2.getVersion")
    }

    /// Gizli simge ve yollar yapılandırma dosyasında; satır sonu içeren bir değer yeni bir seçenek ekleyemez.
    @Test func configurationIsSafe() throws {
        let text = try Aria2Configuration.text(
            port: 6800, secret: "abc", downloadDirectory: URL(fileURLWithPath: "/tmp/İndirilenler klasörü"),
            session: URL(fileURLWithPath: "/tmp/s.session"), sessionExists: true, parentPID: 42,
            settings: Aria2Configuration.Settings(maxConcurrent: 99, connectionsPerServer: 40, downloadLimit: -5)
        )
        let lines = Set(text.split(separator: "\n").map(String.init))
        for expected in ["rpc-listen-all=false", "rpc-secret=abc", "rpc-listen-port=6800", "dir=/tmp/İndirilenler klasörü",
                         "allow-overwrite=false", "auto-file-renaming=true", "continue=false", "follow-torrent=false",
                         "check-certificate=true", "stop-with-process=42", "input-file=/tmp/s.session", "disk-cache=0",
                         "max-concurrent-downloads=50", "max-connection-per-server=16", "max-overall-download-limit=0"] {
            #expect(lines.contains(expected), "\(expected)")
        }
        #expect(throws: EngineError.self) {
            try Aria2Configuration.text(port: 1, secret: "x", downloadDirectory: URL(fileURLWithPath: "/tmp/a\nrpc-listen-all=true"),
                                        session: URL(fileURLWithPath: "/tmp/s"), sessionExists: false, parentPID: 1,
                                        settings: Aria2Configuration.Settings())
        }
        let fresh = try Aria2Configuration.text(port: 1, secret: "x", downloadDirectory: URL(fileURLWithPath: "/tmp"),
                                                session: URL(fileURLWithPath: "/tmp/s"), sessionExists: false, parentPID: 1,
                                                settings: Aria2Configuration.Settings())
        #expect(!fresh.contains("input-file="))
    }

    /// Madde 75: oturum dosyası paketteki aria2'nin yazdığı biçimde (ölçülen: hatalı kayıtların işareti yok); GID'i verilen
    /// kayıtlar adres satırları ve seçenekleriyle çıkar, duraklatılmış ve sıradaki kayıtlar, yorumlar bayt bayt kalır.
    @Test func failedEntriesAreLeftOutOfTheSession() throws {
        let missing = "http://127.0.0.1:18675/missing.bin\t\n gid=19b78d32691742de\n"
        let mismatch = "http://127.0.0.1:18675/bad.bin\t\n gid=F60FA0763CACD531\n checksum=sha-256=7c9b\n dir=/tmp/İndir\n"
        let paused = "http://127.0.0.1:18675/big.bin\t\n gid=c9164b5ba026abd4\n pause=true\n"
        let queued = "http://a/1\thttp://b/1\n\tgid=0000000000000001\n"
        let text = "# yorum\n" + missing + mismatch + paused + "\n" + queued
        let result = Aria2Session.removingEntries(withGIDs: ["19b78d32691742de", "f60fa0763cacd531", "ffffffffffffffff"], from: text)
        #expect(result.removed == ["19b78d32691742de", "f60fa0763cacd531"])
        #expect(result.text == "# yorum\n" + paused + "\n" + queued)
        #expect(Aria2Session.removingEntries(withGIDs: [], from: text).text == text)
        #expect(Aria2Session.removingEntries(withGIDs: ["0000000000000001"], from: paused + "http://a/1\n gid=0000000000000001").text == paused)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Aria2Session-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("aria2.session")
        #expect(try Aria2Session.removeEntries(withGIDs: ["19b78d32691742de"], at: file).isEmpty, "dosya yok")
        try Data(text.utf8).write(to: file)
        let before = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        #expect(try Aria2Session.removeEntries(withGIDs: ["aaaaaaaaaaaaaaaa"], at: file).isEmpty)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date == before, "değişmeyen dosya yazılmaz")
        #expect(try Aria2Session.removeEntries(withGIDs: ["19b78d32691742de"], at: file) == ["19b78d32691742de"])
        #expect(try String(contentsOf: file, encoding: .utf8) == "# yorum\n" + mismatch + paused + "\n" + queued)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    }
}

// MARK: - Transmission

@Suite struct TransmissionMappingTests {
    func torrent(_ values: [String: JSONValue]) -> JSONValue {
        var base: [String: JSONValue] = [
            "hashString": "abc", "name": "Ubuntu", "status": 4, "error": 0, "errorString": "", "sizeWhenDone": 1000,
            "leftUntilDone": 600, "percentDone": 0.4, "metadataPercentComplete": 1, "rateDownload": 100, "rateUpload": 5,
            "eta": 6, "uploadedEver": 20, "uploadRatio": 0.05, "peersConnected": 7, "peersSendingToUs": 3,
            "peersGettingFromUs": 1, "downloadDir": "/tmp/dl", "addedDate": 1_700_000_000, "doneDate": 0,
        ]
        base.merge(values) { _, new in new }
        return .object(base)
    }

    /// Kalan bayt sayısı tamamlanan baytlardan taşmadan çıkarılır (madde 135'in bulanıklık testi buldu): `sizeWhenDone -
    /// leftUntilDone` doğrudan çıkarılıyordu ve Int64'e sığmayan ya da negatif bir sayı (JSON'da 1e19 ya da -1) uygulamayı
    /// taşma tuzağıyla çökertiyordu (kırmızı çizgi 8: boyutlarda denetimsiz Int64 işlemi yok).
    @Test func sizesOutsideInt64NeverTrap() throws {
        let huge = try #require(TransmissionMapper.transfer(from: torrent(["sizeWhenDone": 1e19, "leftUntilDone": -1])))
        #expect(huge.completedBytes == .max && huge.totalBytes == .max)
        let negative = try #require(TransmissionMapper.transfer(from: torrent(["sizeWhenDone": 1000, "leftUntilDone": -1e19])))
        #expect(negative.completedBytes == .max)
        let more = try #require(TransmissionMapper.transfer(from: torrent(["sizeWhenDone": -1e19, "leftUntilDone": 1e19])))
        #expect(more.completedBytes == 0 && more.totalBytes == nil)
        #expect(Int64.max.saturatingSubtracting(-1) == .max && Int64.min.saturatingSubtracting(1) == .min && Int64(5).saturatingSubtracting(7) == -2)
    }

    @Test func mapsDownloadingTorrent() throws {
        let transfer = try #require(TransmissionMapper.transfer(from: torrent([:])))
        #expect(transfer.id == TransferID(engine: .transmission, native: "abc"))
        #expect(transfer.status == .downloading)
        #expect(transfer.completedBytes == 400 && transfer.totalBytes == 1000)
        #expect(transfer.etaSeconds == 6 && transfer.connections == 7 && transfer.seeders == 3 && transfer.leechers == 1)
        #expect(transfer.localPath?.path == "/tmp/dl/Ubuntu")
        #expect(transfer.addedAt == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(transfer.finishedAt == nil)
        #expect(transfer.receivedBytes == 0)
        #expect(TransmissionMapper.transfer(from: torrent(["downloadedEver": 400]))?.receivedBytes == 400)
        #expect(TransmissionClient.listFields.contains("downloadedEver"))
    }

    @Test func mapsStatusCodesAndErrors() {
        func status(_ values: [String: JSONValue]) -> TransferStatus? { TransmissionMapper.transfer(from: torrent(values))?.status }
        #expect(status(["status": 0]) == .paused)
        #expect(status(["status": 0, "leftUntilDone": 0, "percentDone": 1]) == .completed)
        #expect(status(["status": 1]) == .checking)
        #expect(status(["status": 2]) == .checking)
        #expect(status(["status": 3]) == .queued)
        #expect(status(["status": 4, "metadataPercentComplete": 0.2]) == .fetchingMetadata)
        #expect(status(["status": 3, "metadataPercentComplete": 0]) == .fetchingMetadata)
        #expect(status(["status": 6, "leftUntilDone": 0, "percentDone": 1]) == .seeding)
        #expect(status(["status": 4, "error": 3, "errorString": "No data found"]) == .failed)
        let warning = TransmissionMapper.transfer(from: torrent(["error": 2, "errorString": "Tracker gave HTTP 404"]))
        #expect(warning?.status == .downloading && warning?.isWarning == true && warning?.errorMessage == "Tracker gave HTTP 404")
        // Bilgi gelmemiş magnet: boyut ve yerel yol bilinmez.
        let magnet = TransmissionMapper.transfer(from: torrent(["metadataPercentComplete": 0, "sizeWhenDone": 0, "leftUntilDone": 0]))
        #expect(magnet?.totalBytes == nil && magnet?.localPath == nil)
        // -1 / -2 özel değerleri tahmin değildir.
        #expect(TransmissionMapper.transfer(from: torrent(["eta": -2]))?.etaSeconds == nil)
        #expect(TransmissionMapper.transfer(from: torrent(["uploadRatio": -1]))?.ratio == nil)
    }

    /// 409 yanıtındaki oturum kimliği alınıp istek yinelenir; parola her istekte temel kimlik doğrulamayla gider.
    @Test func clientPerformsSessionHandshake() async throws {
        let transport = FakeTransport([
            HTTPResponse(status: 409, headers: ["x-transmission-session-id": "SID1"], body: Data()),
            FakeTransport.json(["result": "success", "arguments": ["version": "4.1.4 (a6d907d9ea)"]]),
            FakeTransport.json(["result": "success", "arguments": ["torrent-duplicate": ["hashString": "h", "name": "n"]]]),
            FakeTransport.json(["result": "invalid or corrupt torrent file"]),
            HTTPResponse(status: 401, headers: [:], body: Data()),
        ])
        let client = TransmissionClient(port: 9091, user: "u", password: "p", transport: transport)
        #expect(try await client.version() == "4.1.4")
        #expect(try await client.add(link: "magnet:?xt=urn:btih:h", directory: URL(fileURLWithPath: "/tmp")).isDuplicate)
        await #expect(throws: RPCError.engine("invalid or corrupt torrent file")) {
            try await client.add(metainfo: Data("x".utf8), directory: URL(fileURLWithPath: "/tmp"))
        }
        await #expect(throws: RPCError.unauthorized) { try await client.start(nil) }
        let requests = transport.recorded
        #expect(requests[0].headers["X-Transmission-Session-Id"] == nil)
        #expect(requests[1].headers["X-Transmission-Session-Id"] == "SID1")
        #expect(requests.allSatisfy { $0.headers["Authorization"] == "Basic " + Data("u:p".utf8).base64EncodedString() })
        #expect(requests[2].body["arguments"]?["download-dir"] == "/tmp")
    }

    /// Kaldırma hiçbir zaman daemon'a veri sildirmez.
    @Test func removeNeverDeletesLocalData() async throws {
        let transport = FakeTransport([FakeTransport.json(["result": "success", "arguments": [:]])])
        let client = TransmissionClient(port: 9091, user: "u", password: "p", transport: transport)
        try await client.remove(["h"])
        #expect(transport.recorded.first?.body["arguments"]?["delete-local-data"] == false)
        #expect(transport.recorded.first?.body["arguments"]?["ids"] == ["h"])
    }

    /// Uygulamanın değerleri var olan ayarların üzerine yazılır; RPC yalnızca 127.0.0.1'de, parolalı.
    @Test func settingsForceLoopbackAuthenticatedRPC() {
        let existing: JSONValue = ["cache-size-mb": 12, "alt-speed-enabled": true, "rpc-bind-address": "0.0.0.0", "rpc-authentication-required": false,
                                   "incomplete-dir-enabled": true, "script-torrent-done-enabled": true]
        let settings = TransmissionConfiguration.settings(
            existing: existing, port: 5000, user: "u", password: "p", downloadDirectory: URL(fileURLWithPath: "/tmp/dl"),
            settings: TransmissionConfiguration.Settings(downloadLimit: 250_000, seedRatioLimit: 1.5, peerPort: 80, encryption: .required)
        )
        #expect(settings["cache-size-mb"]?.int == 12, "daemon'un öbür ayarları korunur")
        #expect(settings["alt-speed-enabled"] == false, "alternatif kip uygulamanındır (madde 14)")
        #expect(settings["rpc-bind-address"] == "127.0.0.1")
        #expect(settings["rpc-authentication-required"] == true)
        #expect(settings["rpc-whitelist-enabled"] == true)
        #expect(settings["rpc-port"]?.int == 5000)
        #expect(settings["incomplete-dir-enabled"] == false)
        #expect(settings["script-torrent-done-enabled"] == false)
        #expect(settings["download-dir"] == "/tmp/dl")
        #expect(settings["speed-limit-down-enabled"] == true && settings["speed-limit-down"]?.int == 250)
        #expect(settings["ratio-limit-enabled"] == true && settings["ratio-limit"]?.double == 1.5)
        #expect(settings["encryption"]?.int == 2)
        #expect(settings["peer-port"]?.int == 1024)
        #expect(settings["seedRatioLimit"] == nil)
        let session = TransmissionConfiguration.Settings(encryption: .allowed).sessionValues
        #expect(session["encryption"] == "tolerated" && session["seedRatioLimited"] == false && session["speed-limit-down-enabled"] == false)
    }
}

// MARK: - rclone

@Suite struct RcloneModelTests {
    @Test func parsesListEntriesAndNanosecondDates() throws {
        let entry = try #require(RcloneClient.entry([
            "Path": "docs/a.txt", "Name": "a.txt", "Size": 6, "MimeType": "text/plain", "ModTime": "2026-10-24T09:11:42.030380049+03:00",
            "IsDir": false,
        ]))
        #expect(entry.path == "docs/a.txt" && entry.size == 6 && !entry.isDirectory)
        let date = try #require(entry.modified)
        #expect(abs(date.timeIntervalSince1970 - 1_792_822_302.030) < 0.01)
        let folder = try #require(RcloneClient.entry(["Path": "docs", "Name": "docs", "Size": -1, "IsDir": true, "ModTime": "2026-10-24T06:00:00Z"]))
        #expect(folder.isDirectory && folder.size == nil && folder.modified != nil)
        #expect(RcloneClient.entry(["Path": "x", "Name": "", "IsDir": false]) == nil)
    }

    @Test func remotePathsStayInsideTheRemote() {
        #expect(RemotePath.normalized("/a//b/./c/") == "a/b/c")
        #expect(RemotePath.join("a/b", "../../etc") == "a/b/etc")
        #expect(RemotePath.parent("a/b/c") == "a/b")
        #expect(RemotePath.parent("a") == "")
        #expect(RemotePath.lastComponent("a/b/") == "b")
    }

    @Test func downloadSpecsNeverOverwrite() throws {
        let workspace = try Workspace("spec")
        let remote = RemoteConnection(name: "nas", type: "sftp")
        try workspace.write("report.pdf", Data("x".utf8))
        let file = RemoteEntry(path: "work/report.pdf", name: "report.pdf", size: 10, modified: nil, isDirectory: false)
        let (spec, target) = RcloneSpec.download(file, from: remote, to: workspace.root)
        #expect(target.lastPathComponent == "report 2.pdf")
        #expect(spec == RcloneSpec(srcFs: "nas:", srcRemote: "work/report.pdf", dstFs: workspace.root.path, dstRemote: "report 2.pdf", isDirectory: false))
        // Aynı eklemede ayrılmış ad atlanır; büyük küçük harfi farklı ad da (madde 86: macOS diski ikisini aynı dosya sayar).
        #expect(RcloneSpec.download(file, from: remote, to: workspace.root, excluding: ["report 2.pdf"]).target.lastPathComponent == "report 3.pdf")
        #expect(RcloneSpec.download(file, from: remote, to: workspace.root, excluding: ["REPORT 2.PDF"]).target.lastPathComponent == "report 3.pdf")
        let other = RemoteEntry(path: "work/Notes.TXT", name: "Notes.TXT", size: 1, modified: nil, isDirectory: false)
        #expect(RcloneSpec.download(other, from: remote, to: workspace.root, excluding: ["notes.txt"]).target.lastPathComponent == "Notes 2.TXT")
        let folder = RemoteEntry(path: "work/Photos", name: "Photos", size: nil, modified: nil, isDirectory: true)
        let folderSpec = RcloneSpec.download(folder, from: remote, to: workspace.root).spec
        #expect(folderSpec.srcFs == "nas:work/Photos" && folderSpec.dstFs == workspace.root.appendingPathComponent("Photos").path)
        let upload = RcloneSpec.upload(workspace.url("report.pdf"), isDirectory: false, to: remote, folder: "in/box")
        #expect(upload == RcloneSpec(srcFs: workspace.root.path, srcRemote: "report.pdf", dstFs: "nas:in/box", dstRemote: "report.pdf", isDirectory: false))
    }

    @Test func uniqueNamesAreFinderStyleAndSanitized() throws {
        let workspace = try Workspace("unique")
        try workspace.write("a.tar.gz", Data())
        try workspace.mkdir("Folder")
        #expect(UniqueName.available(for: "a.tar.gz", in: workspace.root).lastPathComponent == "a.tar 2.gz")
        #expect(UniqueName.available(for: "Folder", in: workspace.root).lastPathComponent == "Folder 2")
        #expect(UniqueName.available(for: ".hidden", in: workspace.root).lastPathComponent == ".hidden")
        #expect(UniqueName.sanitized("../etc/passwd") == "..-etc-passwd")
        #expect(UniqueName.sanitized("..") == "download")
        #expect(UniqueName.sanitized("a:b") == "a-b")
    }

    @Test func bandwidthRates() async throws {
        let transport = FakeTransport(Array(repeating: FakeTransport.json(["bytesPerSecond": -1]), count: 3))
        let client = RcloneClient(port: 5572, user: "u", password: "p", transport: transport)
        try await client.setBandwidth(download: 0, upload: 0)
        try await client.setBandwidth(download: 500_000, upload: 0)
        try await client.setBandwidth(download: 0, upload: 1000)
        #expect(transport.recorded.map { $0.body["rate"]?.string } == ["off", "off:500000B", "1000B:off"])
        #expect(transport.recorded.first?.url.absoluteString == "http://127.0.0.1:5572/core/bwlimit")
    }

    @Test func clientMapsRcloneErrors() async throws {
        let transport = FakeTransport([
            FakeTransport.json(["error": "directory not found", "status": 500], status: 500),
            HTTPResponse(status: 401, headers: [:], body: Data()),
        ])
        let client = RcloneClient(port: 5572, user: "u", password: "p", transport: transport)
        await #expect(throws: RPCError.engine("directory not found")) { try await client.list(RemoteConnection(name: "a", type: "sftp"), path: "x") }
        await #expect(throws: RPCError.unauthorized) { try await client.version() }
        await #expect(throws: RPCError.self) { try await client.purge(RemoteConnection(name: "a", type: "sftp"), path: "") }
    }

    @Test func configLocationFollowsRclone() throws {
        let workspace = try Workspace("config")
        let home = workspace.root
        #expect(RcloneConfigLocation.defaultURL(home: home, environment: [:]).path == home.appendingPathComponent(".config/rclone/rclone.conf").path)
        try workspace.write(".rclone.conf", Data())
        #expect(RcloneConfigLocation.defaultURL(home: home, environment: [:]).lastPathComponent == ".rclone.conf")
        #expect(RcloneConfigLocation.defaultURL(home: home, environment: ["RCLONE_CONFIG": "/x/y.conf"]).path == "/x/y.conf")
        #expect(RcloneConfigLocation.defaultURL(home: home, environment: ["XDG_CONFIG_HOME": "/xdg"]).path == home.appendingPathComponent(".rclone.conf").path)
    }
}

// MARK: - Bağlantılar

@Suite struct ConnectionDraftTests {
    @Test func validatesNamesAndRequiredFields() {
        #expect(ConnectionDraft.isValidName("home-server"))
        #expect(ConnectionDraft.isValidName("Ev Sunucusu 2"))
        #expect(!ConnectionDraft.isValidName(" lead"))
        #expect(!ConnectionDraft.isValidName("-dash"))
        #expect(!ConnectionDraft.isValidName("a:b"))
        #expect(!ConnectionDraft.isValidName("a/b"))
        #expect(!ConnectionDraft.isValidName(""))
        var draft = ConnectionDraft(name: "nas", kind: .sftp, values: [.port: "99999"])
        #expect(draft.problems(existingNames: ["nas"]) == [.nameInUse, .missing(.host), .invalidPort])
        draft.values = [.host: "nas.local", .port: "22", .user: "berk", .password: "  pa ss  "]
        #expect(draft.problems(existingNames: []).isEmpty)
        // Parolalar olduğu gibi gönderilir (baştaki ve sondaki boşluklar parolanın parçası olabilir).
        #expect(draft.parameters == ["host": "nas.local", "port": "22", "user": "berk", "pass": "  pa ss  "])
    }

    @Test func buildsBackendParameters() {
        let webdav = ConnectionDraft(name: "dav", kind: .webdav, values: [.url: "ftp://x"])
        #expect(webdav.problems(existingNames: []) == [.invalidURL])
        #expect(ConnectionDraft(name: "dav", kind: .webdav, values: [.url: "https://cloud.example/remote.php/dav"]).parameters["vendor"] == "other")
        let s3 = ConnectionDraft(name: "s3", kind: .s3, values: [.accessKey: "AK", .secretKey: "SK"])
        #expect(s3.parameters == ["provider": "AWS", "access_key_id": "AK", "secret_access_key": "SK", "env_auth": "false"])
        let ftp = ConnectionDraft(name: "f", kind: .ftp, values: [.host: "h"])
        #expect(ftp.parameters == ["host": "h"])
        #expect(ConnectionDraft(name: "f", profile: .ftps, values: [.host: "h"]).parameters == ["host": "h", "explicit_tls": "true"])
        #expect(ConnectionProfile.all.allSatisfy { !$0.fields.isEmpty })
    }
}

/// Cyberduck'taki gibi bağlantı profilleri: Tür menüsü bölümleri, hazır değerler, S3 uyumlu sağlayıcılar.
@Suite struct ConnectionProfileTests {
    @Test func menuIsGroupedLikeCyberduckAndListsEveryProfileOnce() {
        #expect(ConnectionProfile.menuSections.map { $0.map(\.id) } == [
            ["ftp", "ftps", "sftp", "webdav", "smb", "http"],
            ["s3", "gcs", "gcs.serviceaccount", "azureblob", "azureblob.sas", "b2", "swift.keystone2", "swift.keystone3", "swift.rackspace"],
            ["dropbox", "drive", "onedrive", "sharepoint", "nextcloud", "owncloud", "box", "pcloud", "iclouddrive", "protondrive", "filescom"],
        ])
        let ids = ConnectionProfile.all.map(\.id)
        #expect(Set(ids).count == ids.count, "profil kimlikleri benzersiz olmalı")
        for kind in ConnectionKind.allCases {
            #expect(ConnectionProfile.standard(kind).kind == kind)
            #expect(ConnectionProfile.all.contains(ConnectionProfile.standard(kind)))
        }
        #expect(ConnectionProfile.s3Providers.count == ConnectionProfile.s3ProviderNames.count + 1)
        #expect(ConnectionProfile.s3Providers.allSatisfy { $0.kind == .s3 && $0.group == .s3Compatible && $0.required.contains(.endpoint) })
        #expect(ConnectionProfile.s3Providers.last?.s3Provider == "Other" && ConnectionProfile.s3Providers.last?.nameKey == .connectionS3Other)
        #expect(ConnectionProfile.amazonS3.s3Provider == "AWS" && !ConnectionProfile.amazonS3.required.contains(.endpoint))
        // Eski çağrılar arka ucun varsayılan profilini kullanır.
        #expect(ConnectionDraft(kind: .onedrive).profile == .oneDrive)
    }

    /// Google Cloud Storage, Azure, B2, OpenStack Swift, Files.com, iCloud Drive ve Proton Drive profilleri: rclone
    /// seçenek adları, sabit değerler, kurulum biçimi ve yapılandırmadan tanınma.
    @Test func moreConnectionTypesSendTheirRcloneOptions() throws {
        #expect(ConnectionKind.gcs.backend == "google cloud storage" && ConnectionKind.b2.backend == "b2")
        let b2 = ConnectionDraft(name: "yedek", profile: .backblazeB2, values: [.account: "0012ab", .key: "K001xyz"])
        #expect(b2.problems(existingNames: []).isEmpty && b2.parameters == ["account": "0012ab", "key": "K001xyz"])
        #expect(ConnectionDraft(name: "y", profile: .backblazeB2).problems(existingNames: []) == [.missing(.account), .missing(.key)])
        let azure = ConnectionDraft(name: "az", profile: .azureBlob, values: [.account: "hesap", .key: "anahtar=="])
        #expect(azure.parameters == ["account": "hesap", "key": "anahtar=="])
        #expect(ConnectionDraft(name: "az", profile: .azureBlobSAS, values: [.sasURL: "https://h.blob.core.windows.net/c?sv=1&sig=x"])
            .parameters == ["sas_url": "https://h.blob.core.windows.net/c?sv=1&sig=x"])
        let keystone3 = ConnectionDraft(name: "os", profile: .swiftKeystone3, values: [
            .authURL: "https://keystone.example/v3", .user: "berk", .key: "parola", .tenant: "proje", .domain: "Default", .tenantDomain: "Default",
        ])
        #expect(keystone3.parameters == ["auth": "https://keystone.example/v3", "user": "berk", "key": "parola", "tenant": "proje",
                                         "domain": "Default", "tenant_domain": "Default", "auth_version": "3"])
        #expect(ConnectionDraft(name: "rs", profile: .rackspaceUS, values: [.user: "u", .key: "k"]).parameters
            == ["user": "u", "key": "k", "auth": "https://auth.api.rackspacecloud.com/v1.0"])
        let proton = ConnectionDraft(name: "proton", profile: .protonDrive, values: [.user: "berk", .password: "p", .twoFactor: "123456"])
        #expect(proton.parameters == ["username": "berk", "password": "p", "2fa": "123456"])
        #expect(ConnectionProfile.protonDrive.signIn == .steps && ConnectionProfile.iCloudDrive.signIn == .steps)
        #expect(ConnectionProfile.protonDrive.usesSetupFlow && !ConnectionProfile.protonDrive.usesBrowserSignIn)
        #expect(ConnectionDraft(name: "ic", profile: .iCloudDrive, values: [.appleID: "a@example.com", .password: "p"]).parameters
            == ["apple_id": "a@example.com", "password": "p"])
        #expect(ConnectionDraft(name: "fc", profile: .filesCom, values: [.site: "ornek", .user: "u", .password: "p"]).parameters
            == ["site": "ornek", "username": "u", "password": "p"])
        // GCS: tarayıcıyla (Descarcator'ın Google kaydı) ya da hizmet hesabı dosyasıyla.
        #expect(ConnectionProfile.googleCloudStorage.usesBrowserSignIn && !ConnectionProfile.googleCloudStorageServiceAccount.usesSetupFlow)
        let registrations = OAuthRegistrations(clients: [.google: OAuthClient(id: "descarcator", secret: "")])
        #expect(ConnectionDraft(name: "g", profile: .googleCloudStorage, values: [.projectNumber: "123"]).parameters(using: registrations)
            == ["project_number": "123", "client_id": "descarcator"])
        #expect(ConnectionDraft(name: "g", profile: .googleCloudStorageServiceAccount,
                                values: [.serviceAccountFile: "/k.json"]).parameters(using: registrations) == ["service_account_file": "/k.json"])
        // Yapılandırmadan tanınma.
        #expect(ConnectionProfile.matching(type: "google cloud storage", values: ["service_account_file": "/k.json"]) == .googleCloudStorageServiceAccount)
        #expect(ConnectionProfile.matching(type: "google cloud storage", values: ["token": "{}"]) == .googleCloudStorage)
        #expect(ConnectionProfile.matching(type: "azureblob", values: ["sas_url": "https://x"]) == .azureBlobSAS)
        #expect(ConnectionProfile.matching(type: "swift", values: ["auth_version": "2"]) == .swiftKeystone2)
        #expect(ConnectionProfile.matching(type: "swift", values: ["auth": "https://auth.api.rackspacecloud.com/v1.0"]) == .rackspaceUS)
        #expect(ConnectionProfile.matching(type: "protondrive", values: [:]) == .protonDrive)
        // Proton Drive'ın kullanıcı adı düzenlemede `username` anahtarından okunur; adım adım kurulan bağlantılarda
        // yalnızca ad değişir.
        let section = ["type": "protondrive", "username": "berk", "password": "x", "client_uid": "u"]
        #expect(ConnectionDraft.editing(name: "p", section: section)?.values[.user] == "berk")
        #expect(ConnectionDraft(name: "p", profile: .protonDrive).edit(of: section) == ConnectionEdit(values: section))
        // Hizmet hesabıyla GCS düzenlenebilir.
        let gcs = ["type": "google cloud storage", "service_account_file": "/eski.json", "project_number": "1"]
        var gcsDraft = try #require(ConnectionDraft.editing(name: "g", section: gcs))
        gcsDraft.values[.serviceAccountFile] = "/yeni.json"
        #expect(gcsDraft.edit(of: gcs).values["service_account_file"] == "/yeni.json")
    }

    @Test func s3ProvidersSendTheirRcloneProviderAndEndpoint() throws {
        let wasabi = try #require(ConnectionProfile.s3Providers.first { $0.s3Provider == "Wasabi" })
        var draft = ConnectionDraft(name: "arsiv", profile: wasabi, values: [.accessKey: "AK", .secretKey: "SK"])
        #expect(draft.problems(existingNames: []) == [.missing(.endpoint)])
        draft.values[.endpoint] = "s3.eu-central-1.wasabisys.com"
        #expect(draft.problems(existingNames: []).isEmpty, "şemasız uç nokta geçerlidir")
        #expect(draft.parameters == ["provider": "Wasabi", "access_key_id": "AK", "secret_access_key": "SK",
                                     "endpoint": "s3.eu-central-1.wasabisys.com", "env_auth": "false"])
        draft.values[.endpoint] = "not an address"
        #expect(draft.problems(existingNames: []) == [.invalidURL])
        draft.values[.endpoint] = "ftp://example.com"
        #expect(draft.problems(existingNames: []) == [.invalidURL])
    }

    @Test func nextcloudAndOwnCloudBuildTheWebDAVAddress() {
        func url(_ server: String, _ user: String) -> String? {
            ConnectionDraft(name: "nc", profile: .nextcloud, values: [.host: server, .user: user, .password: "p"]).parameters["url"]
        }
        #expect(url("cloud.example.com", "berk") == "https://cloud.example.com/remote.php/dav/files/berk/")
        #expect(url(" http://example.com/nextcloud/ ", "berk") == "http://example.com/nextcloud/remote.php/dav/files/berk/")
        #expect(url("https://example.com/remote.php/webdav/", "berk") == "https://example.com/remote.php/webdav/")
        #expect(url("cloud.example.com", "Berk B") == "https://cloud.example.com/remote.php/dav/files/Berk%20B/")
        let draft = ConnectionDraft(name: "oc", profile: .ownCloud, values: [.host: "files.example.org", .user: "ali", .password: "p"])
        #expect(draft.parameters == ["vendor": "owncloud", "url": "https://files.example.org/remote.php/dav/files/ali/", "user": "ali", "pass": "p"])
        #expect(draft.problems(existingNames: []).isEmpty)
        #expect(ConnectionDraft(name: "nc", profile: .nextcloud, values: [.host: "cloud.example.com"]).problems(existingNames: []) == [.missing(.user)])
        #expect(ConnectionDraft(name: "nc", profile: .nextcloud, values: [.host: "ftp://x", .user: "u"]).problems(existingNames: []) == [.invalidURL])
    }

    @Test func parsesS3ProviderHintsFromRclone() {
        let result: JSONValue = ["providers": [
            ["Name": "ftp", "Options": []],
            ["Name": "s3", "Options": [
                ["Name": "provider", "Examples": [["Value": "AWS"], ["Value": "Hetzner"], ["Value": "Minio"], ["Value": "Wasabi"], ["Value": "Other"]]],
                ["Name": "region", "Provider": "", "Examples": [
                    ["Value": "", "Help": "Use this if unsure.", "Provider": "Minio,Other"],
                    ["Value": "other-v2-signature", "Help": "Use this only if v4 signatures don't work.", "Provider": "Minio,Other"],
                    ["Value": "fsn1", "Help": "Falkenstein", "Provider": "Hetzner"],
                ]],
                ["Name": "endpoint", "Examples": [
                    ["Value": "fsn1.your-objectstorage.com", "Help": "Falkenstein\nGermany", "Provider": "Hetzner"],
                    ["Value": "s3.wasabisys.com", "Help": "Wasabi US East 1 (N. Virginia)", "Provider": "Wasabi"],
                    ["Value": "s3.wasabisys.com", "Help": "Wasabi US East 1 (N. Virginia)", "Provider": "Wasabi"],
                ]],
                ["Name": "acl", "Provider": "AWS,Hetzner,Wasabi", "Examples": [
                    ["Value": "private", "Help": "Owner gets FULL_CONTROL.\nNo one else has access rights (default).", "Provider": "AWS,Hetzner,Wasabi"],
                    ["Value": "public-read", "Help": "Owner gets FULL_CONTROL.\nThe AllUsers group gets READ access.", "Provider": "AWS"],
                ]],
                ["Name": "server_side_encryption", "Provider": "AWS,Minio", "Examples": [
                    ["Value": "", "Help": "None", "Provider": "AWS,Minio"], ["Value": "AES256", "Help": "AES256", "Provider": "AWS,Minio"],
                ]],
                ["Name": "bucket_acl", "Provider": "AWS,Wasabi", "Examples": [["Value": "private", "Help": "Owner gets FULL_CONTROL."]]],
                ["Name": "chunk_size"],
            ]],
            ["Name": "google cloud storage", "Options": [
                ["Name": "location", "Examples": [["Value": "", "Help": "Empty for default location (US)"], ["Value": "eu", "Help": "Multi-regional location for Europe"]]],
                ["Name": "object_acl", "Examples": [["Value": "private", "Help": "Object owner gets OWNER access.\nDefault if left blank."]]],
                ["Name": "anonymous"],
            ]],
        ]]
        let hints = S3ProviderHints.parse(result)
        #expect(hints["Hetzner"]?.endpoints == [.init(value: "fsn1.your-objectstorage.com", help: "Falkenstein")])
        #expect(hints["Hetzner"]?.regions == [.init(value: "fsn1", help: "Falkenstein")])
        #expect(hints["Wasabi"]?.endpoints.count == 1)
        #expect(hints["Minio"]?.regions.isEmpty == true && hints["Other"]?.regions.isEmpty == true, "boş ve imza seçenekleri öneri değildir")
        // Sağlayıcıda geçerli seçenekler: listesiz seçenek hepsinde, listeli seçenek yalnızca listedekilerde.
        #expect(hints["Wasabi"]?.options.isSuperset(of: ["acl", "bucket_acl", "chunk_size", "region"]) == true)
        #expect(hints["Wasabi"]?.options.contains("server_side_encryption") == false)
        #expect(hints["Hetzner"]?.options.contains("bucket_acl") == false && hints["Minio"]?.options.contains("server_side_encryption") == true)
        // Yükleme varsayılanlarının önerileri tüm açıklamayla (ilk satırlar aynıdır); örneğin sağlayıcı listesi yoksa
        // seçeneğin sağlayıcıları geçerlidir.
        #expect(hints["AWS"]?.suggestions["acl"]?.map(\.value) == ["private", "public-read"])
        #expect(hints["AWS"]?.suggestions["acl"]?.last?.help == "Owner gets FULL_CONTROL. The AllUsers group gets READ access.")
        #expect(hints["Wasabi"]?.suggestions["acl"]?.map(\.value) == ["private"])
        #expect(hints["AWS"]?.suggestions["server_side_encryption"]?.map(\.value) == ["AES256"])
        #expect(hints["Wasabi"]?.suggestions["bucket_acl"]?.map(\.value) == ["private"] && hints["Hetzner"]?.suggestions["bucket_acl"] == nil)
        let gcs = S3ProviderHints.parseGCS(result)
        #expect(gcs["location"] == [.init(value: "eu", help: "Multi-regional location for Europe")])
        #expect(gcs["object_acl"]?.first?.help == "Object owner gets OWNER access. Default if left blank." && gcs["anonymous"] == nil)
        #expect(S3ProviderHints.parse(["providers": []]).isEmpty)
    }

    /// Yeni yüklemeler için varsayılanlar rclone'un S3 ve GCS seçenek adlarıyla gönderilir.
    @Test func uploadDefaultsUseTheBackendsOptionNames() {
        let s3 = ConnectionDraft(name: "aws", profile: .amazonS3, values: [
            .accessKey: "AK", .secretKey: "SK", .bucketLocation: "eu-west-1", .storageClass: "GLACIER_IR",
            .serverSideEncryption: "AES256", .acl: "private", .bucketACL: "private",
        ])
        #expect(s3.parameters == ["provider": "AWS", "access_key_id": "AK", "secret_access_key": "SK", "env_auth": "false",
                                  "location_constraint": "eu-west-1", "storage_class": "GLACIER_IR", "server_side_encryption": "AES256",
                                  "acl": "private", "bucket_acl": "private"])
        let gcs = ConnectionDraft(name: "g", profile: .googleCloudStorageServiceAccount, values: [
            .serviceAccountFile: "/k.json", .bucketLocation: "europe-west1", .storageClass: "NEARLINE", .acl: "private", .bucketACL: "private",
        ])
        #expect(gcs.parameters == ["service_account_file": "/k.json", "location": "europe-west1", "storage_class": "NEARLINE",
                                   "object_acl": "private", "bucket_acl": "private"])
        #expect(ConnectionProfile.s3Providers.allSatisfy { $0.fields.filter(\.isUploadDefault) == ConnectionProfile.s3UploadDefaults })
        #expect(ConnectionField.allCases.filter(\.isUploadDefault).allSatisfy { !$0.isSecret })
        // Düzenlemede okunur, boşaltılan varsayılan bölümden çıkar.
        let section = ["type": "s3", "provider": "AWS", "access_key_id": "AK", "secret_access_key": "SK", "storage_class": "STANDARD_IA"]
        var draft = ConnectionDraft.editing(name: "aws", section: section)
        #expect(draft?.values[.storageClass] == "STANDARD_IA")
        draft?.values[.storageClass] = ""
        #expect(draft?.edit(of: section).values["storage_class"] == nil)
    }
}

// MARK: - Bağlantı sınıflandırma

@Suite struct LinkClassifierTests {
    @Test func routesEachLinkToItsEngine() {
        let text = """
        https://example.com/ubuntu.iso
        # yorum

        magnet:?xt=urn:btih:3a7a40a4c2e1a333d73862cfeec14dbc805e8f10&dn=sample
        http://example.com/files/linux.torrent?x=1
        ftp://mirror.example/pub/file.tar.gz
        3A7A40A4C2E1A333D73862CFEEC14DBC805E8F10
        sftp://host/file
        /Users/me/Downloads/thing.torrent
        file:///Users/me/Downloads/list.meta4
        magnet:?dn=no-hash
        not a link
        """
        let links = LinkClassifier.classify(text: text)
        #expect(links.map(\.kind) == [.web, .magnet, .torrentURL, .web, .magnet, .unsupported, .torrentFile, .metalinkFile, .unsupported, .unsupported])
        #expect(links.map(\.line) == [1, 4, 5, 6, 7, 8, 9, 10, 11, 12])
        #expect(links[4].text == "magnet:?xt=urn:btih:3A7A40A4C2E1A333D73862CFEEC14DBC805E8F10")
        #expect(links[7].text == "/Users/me/Downloads/list.meta4")
        #expect(links.compactMap(\.kind.engine) == [.aria2, .transmission, .transmission, .aria2, .transmission, .transmission, .aria2])
    }

    @Test func boundsInput() {
        let many = Array(repeating: "https://example.com/a", count: LinkClassifier.maxLinks + 50).joined(separator: "\n")
        #expect(LinkClassifier.classify(text: many).count == LinkClassifier.maxLinks)
        let long = "https://example.com/" + String(repeating: "a", count: LinkClassifier.maxLength)
        #expect(LinkClassifier.classify(long)?.kind == .unsupported)
        #expect(LinkClassifier.classify("   ") == nil)
        #expect(LinkClassifier.classify("https:///nohost")?.kind == .unsupported)
    }
}

// MARK: - Kayıtlar

@Suite struct TransferRecordTests {
    /// Eski ya da eksik kayıtlar varsayılanlarla okunur; bilinmeyen durum duraklatılmış sayılır.
    @Test func decodesOldAndUnknownValues() throws {
        let workspace = try Workspace("records")
        let url = workspace.url("transfers.json")
        try workspace.write("transfers.json", Data("""
        {"version": 1, "records": [
          {"id": {"engine": "aria2", "native": "g1"}, "status": "teleporting"},
          {"id": {"engine": "rclone", "native": "r1"}, "name": "x", "status": "completed", "direction": "sideways",
           "rclone": {"srcFs": "a:", "dstFs": "/tmp", "isDirectory": false}},
          {"id": {"engine": "aria2", "native": "g1"}, "name": "duplicate"}
        ]}
        """.utf8))
        guard case .loaded(let records) = TransferRecordStore(url: url).load() else { Issue.record("not loaded"); return }
        #expect(records.count == 2)
        #expect(records[0].status == .paused && records[0].name == "g1" && records[0].completedBytes == 0 && !records[0].quarantined)
        #expect(records[1].direction == .download && records[1].rclone?.srcFs == "a:")
        // Daha yeni alanlar (İndirince aç, üzerine yazma ve sürüm seçenekleri) yoksa varsayılanlarla okunur.
        #expect(!records[0].openWhenDone && !records[1].openWhenDone)
        #expect(!records[0].staysPausedAfterFolderAccess && !records[1].staysPausedAfterFolderAccess)
        #expect(!records[0].pausedForBattery && !records[1].pausedForBattery, "pil beklemesi işareti yok (madde 476)")
        #expect(records[0].topItemInode == nil && records[1].trashedName == nil, "inode ve Çöp Sepeti adı yok (madde 480–481)")
        #expect(records[1].rclone?.backup == nil && records[1].rclone?.replaces == nil && records[1].rclone?.onlyMissing == nil)
    }

    /// Durdurulan (iptal edilen) aktarım "stopped" olarak yazılır ve okunur; daha eski bir sürüm bu değeri tanımaz ve
    /// duraklatılmış sayar (hiçbir şey kendiliğinden başlamaz).
    @Test func stoppedStatusRoundTripsAndIsFinished() throws {
        let workspace = try Workspace("stopped")
        let store = TransferRecordStore(url: workspace.url("transfers.json"))
        try store.save([TransferRecord(id: TransferID(engine: .transmission, native: "abc"), name: "t", status: .stopped)])
        guard case .loaded(let records) = store.load() else { Issue.record("not loaded"); return }
        #expect(records.map(\.status) == [.stopped])
        #expect(try String(contentsOf: workspace.url("transfers.json"), encoding: .utf8).contains(#""status" : "stopped""#))
        #expect(TransferStatus.allCases.filter(\.isFinished) == [.completed, .failed, .stopped])
        #expect(!TransferStatus.stopped.isActive && !TransferStatus.stopped.isDone)
        #expect(TransferFilter.allCases.filter { $0.matches(records[0].transfer) } == [.all])
    }

    @Test func corruptFileIsSetAsideNotDeleted() throws {
        let workspace = try Workspace("corrupt")
        let url = try workspace.write("transfers.json", Data("{ not json".utf8))
        let result = TransferRecordStore(url: url).load()
        guard case .setAside(let aside) = result else { Issue.record("expected set aside"); return }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(try Data(contentsOf: aside) == Data("{ not json".utf8))
    }

    @Test func roundTripsWithPrivatePermissions() throws {
        let workspace = try Workspace("roundtrip")
        let store = TransferRecordStore(url: workspace.url("state/transfers.json"))
        var record = TransferRecord(id: TransferID(engine: .transmission, native: "h"), name: "n", status: .seeding,
                                    addedAt: Date(timeIntervalSince1970: 1_000), quarantined: true)
        record.topItemInode = 1_234_567
        record.trashedName = "n 2"
        let upload = TransferRecord(
            id: TransferID(engine: .rclone, native: "r"), name: "index.php", status: .queued, direction: .upload,
            addedAt: Date(timeIntervalSince1970: 2_000),
            rclone: RcloneSpec(srcFs: "/tmp", srcRemote: "index.php", dstFs: "site:www", dstRemote: "index.php", isDirectory: false,
                               backup: RemoteBackup(directory: "site:www/.descarcator-versions", suffix: "-v2026-10-25-091007-000"),
                               replaces: true),
            openWhenDone: true)
        try store.save([record, upload])
        guard case .loaded(let loaded) = store.load() else { Issue.record("not loaded"); return }
        #expect(loaded == [record, upload])
        let permissions = try FileManager.default.attributesOfItem(atPath: workspace.url("state/transfers.json").path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
    }

    @Test func updateKeepsCompletionAndTracksIncompleteness() {
        var record = TransferRecord(id: TransferID(engine: .aria2, native: "g"), name: "g", status: .queued)
        var transfer = Transfer(id: record.id, name: "file.iso", status: .downloading, totalBytes: 10, completedBytes: 5,
                                directory: URL(fileURLWithPath: "/tmp"), localPath: URL(fileURLWithPath: "/tmp/file.iso"))
        record.update(from: transfer)
        #expect(record.name == "file.iso" && record.sawIncomplete && record.localPath == "/tmp/file.iso")
        transfer.status = .completed
        record.update(from: transfer)
        #expect(record.status == .completed)
        // Bitişte kaydedilen inode yol aynı kaldıkça kalır, yol değişince (Veriyi Taşı…) silinir (madde 480).
        record.topItemInode = 42
        record.update(from: transfer)
        #expect(record.topItemInode == 42)
        transfer.localPath = URL(fileURLWithPath: "/Volumes/USB/file.iso")
        record.update(from: transfer)
        #expect(record.topItemInode == nil && record.localPath == "/Volumes/USB/file.iso")

        // Diskte tam olan, yeni eklenmiş bir torrent önce doğrulanır: doğrulama eksik veri sayılmaz (karantina yok); eşlerden
        // alınan bayt ise indirmedir (iki yenileme arasında biten indirme de karantinaya alınır).
        var seed = TransferRecord(id: TransferID(engine: .transmission, native: "h"), name: "seed", status: .fetchingMetadata)
        seed.update(from: Transfer(id: seed.id, name: "seed.bin", status: .checking, totalBytes: 10, completedBytes: 4))
        seed.update(from: Transfer(id: seed.id, name: "seed.bin", status: .seeding, totalBytes: 10, completedBytes: 10))
        #expect(!seed.sawIncomplete)
        var fast = TransferRecord(id: TransferID(engine: .transmission, native: "f"), name: "fast", status: .fetchingMetadata)
        fast.update(from: Transfer(id: fast.id, name: "fast.bin", status: .checking, totalBytes: 10))
        fast.update(from: Transfer(id: fast.id, name: "fast.bin", status: .seeding, totalBytes: 10, completedBytes: 10, receivedBytes: 10))
        #expect(fast.sawIncomplete)
    }
}

// MARK: - Yardımcılar

@Suite struct HelperTests {
    @Test func jsonValuesAcceptStringsAndNumbers() throws {
        let json = try JSONValue.decode(Data(#"{"a":"12","b":12.0,"c":"x","d":true,"e":"99999999999999999999999"}"#.utf8))
        #expect(json["a"]?.int64 == 12 && json["b"]?.int64 == 12 && json["c"]?.int64 == nil && json["d"]?.bool == true)
        #expect(json["e"]?.int64 == .max)
        #expect(String(decoding: try (["id": 5] as JSONValue).data(), as: UTF8.self) == #"{"id":5}"#)
    }

    @Test func etaAndCombinedFraction() {
        #expect(TransferMath.eta(total: 100, completed: 50, speed: 10) == 5)
        #expect(TransferMath.eta(total: 100, completed: 50, speed: 0) == nil)
        #expect(TransferMath.eta(total: nil, completed: 50, speed: 10) == nil)
        #expect(TransferMath.eta(total: 100, completed: 100, speed: 10) == nil)
        let id = { TransferID(engine: .aria2, native: $0) }
        let transfers = [
            Transfer(id: id("a"), name: "a", status: .downloading, totalBytes: 100, completedBytes: 50),
            Transfer(id: id("b"), name: "b", status: .downloading, totalBytes: 300, completedBytes: 50),
            Transfer(id: id("c"), name: "c", status: .seeding, totalBytes: 1000, completedBytes: 1000),
            Transfer(id: id("d"), name: "d", status: .downloading),
        ]
        #expect(TransferMath.combinedFraction(transfers) == 0.25)
        #expect(Int64.max.saturatingAdding(1) == .max)
        #expect([Int64.max, 5].saturatingSum() == .max)
    }

    /// Kalan süre motorun negatif ya da dev sayılarında taşma tuzağına düşmez (madde 135'in bulanıklık testi buldu): aria2'nin
    /// "-9223372036854775808" gibi bir `completedLength`'i `total - completed` çıkarmasını taşırıyordu.
    @Test func etaNeverTrapsOnEngineNumbers() throws {
        #expect(TransferMath.eta(total: 100, completed: .min, speed: 1) == nil)
        #expect(TransferMath.eta(total: .max, completed: -1, speed: .max) == 1)
        #expect(TransferMath.eta(total: .max, completed: .min, speed: 1) == nil)
        let status = try JSONValue.decode(Data(#"{"gid":"g","status":"active","totalLength":"100","completedLength":"-9223372036854775808","downloadSpeed":"7","files":[]}"#.utf8))
        let transfer = try #require(Aria2Mapper.transfer(from: status))
        #expect(transfer.etaSeconds == nil && transfer.fraction == 0)
    }

    @Test func transferIDRoundTrips() {
        let id = TransferID(engine: .transmission, native: "abc:def")
        #expect(TransferID(string: id.description) == id)
        #expect(TransferID(string: "nope:1") == nil)
        #expect(TransferID(string: "aria2:") == nil)
    }

    @Test func filtersMatchStatuses() {
        let seeding = Transfer(id: TransferID(engine: .transmission, native: "s"), name: "s", status: .seeding)
        #expect(TransferFilter.seeding.matches(seeding) && TransferFilter.completed.matches(seeding) && !TransferFilter.downloading.matches(seeding))
        let queued = Transfer(id: TransferID(engine: .rclone, native: "q"), name: "q", status: .queued)
        #expect(TransferFilter.downloading.matches(queued) && !TransferFilter.paused.matches(queued))
    }

    @Test func parsesEngineVersions() {
        #expect(EngineLocator.parseVersion(.aria2, output: "aria2 version 1.37.0\nCopyright") == "1.37.0")
        #expect(EngineLocator.parseVersion(.transmission, output: "transmission-daemon 4.1.4 (a6d907d9ea)") == "4.1.4")
        #expect(EngineLocator.parseVersion(.rclone, output: "rclone v1.75.2\n- os/version") == "v1.75.2")
        #expect(EngineLocator.parseVersion(.aria2, output: "aria2 sürüm 1.37.0") == nil)
    }

    /// Kimlik bilgileri yalnızca 127.0.0.1'e gider.
    @Test func loopbackTransportRefusesOtherHosts() async {
        let transport = LoopbackTransport()
        for address in ["http://example.com/jsonrpc", "https://127.0.0.1:1/", "http://localhost:1/"] {
            await #expect(throws: RPCError.self) {
                _ = try await transport.post(URL(string: address)!, headers: [:], body: Data(), timeout: 1)
            }
        }
    }

    @Test func secretsAreRandomAndURLSafe() {
        let tokens = Set((0..<20).map { _ in Secret.token() })
        #expect(tokens.count == 20)
        #expect(tokens.allSatisfy { $0.count >= 32 && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } })
        #expect(LoopbackPort.free() != nil)
    }

    @Test func quarantineMarksTreesAndSkipsLinks() throws {
        let workspace = try Workspace("quarantine")
        try workspace.write("pack/App.command", Data("#!/bin/sh\n".utf8))
        try workspace.write("pack/sub/readme.txt", Data("x".utf8))
        try FileManager.default.createSymbolicLink(at: workspace.url("pack/link"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        chmod(workspace.url("pack/App.command").path, 0o555)
        let count = DownloadQuarantine.apply(to: workspace.url("pack"), agent: "Descarcator", origin: "https://example.com/pack.zip")
        #expect(count == 4)
        #expect(DownloadQuarantine.value(of: workspace.url("pack/App.command")) != nil)
        #expect(DownloadQuarantine.value(of: workspace.url("pack/sub/readme.txt")) != nil)
        #expect(DownloadQuarantine.value(of: workspace.url("pack/link")) == nil)
        chmod(workspace.url("pack/App.command").path, 0o755)
        #expect(DownloadQuarantine.attributeValue(agent: "A;B", date: Date(timeIntervalSince1970: 255)) == "0081;000000ff;AB;")
    }

    /// Madde 85: FileManager "._" ile başlayan sıradan dosyaları klasör listelerinde hiç göstermez (macOS 27'de ölçüldü);
    /// indirilen bir klasördeki "._calis.command" (kökte de alt klasörde de) yine karantinaya alınır. Bağlantılar izlenmez.
    @Test func quarantineReachesDotUnderscoreFiles() throws {
        let workspace = try Workspace("quarantine-appledouble")
        let script = Data("#!/bin/sh\necho merhaba\n".utf8)
        try workspace.write("Paket/._run.command", script)
        try workspace.write("Paket/normal.txt", Data("normal".utf8))
        try workspace.write("Paket/alt/._ic.command", script)
        try workspace.mkdir("Paket/._klasor")
        try workspace.write("Paket/._klasor/._derin.app", script)
        try FileManager.default.createSymbolicLink(at: workspace.url("Paket/._bag"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        chmod(workspace.url("Paket/._run.command").path, 0o555)
        defer { chmod(workspace.url("Paket/._run.command").path, 0o755) }

        // Ölçülen neden: FileManager'ın listeleri bu dosyaları vermez; `readdir` verir.
        let listed = try FileManager.default.contentsOfDirectory(atPath: workspace.url("Paket").path)
        #expect(!listed.contains("._run.command") && listed.contains("normal.txt"), "\(listed)")
        #expect(DirectoryEntries.names(atPath: workspace.url("Paket").path)?.sorted()
                == ["._bag", "._klasor", "._run.command", "alt", "normal.txt"])
        #expect(DirectoryEntries.names(atPath: workspace.url("yok").path) == nil)

        let count = DownloadQuarantine.apply(to: workspace.url("Paket"), agent: "Descarcator", origin: "https://example.com/paket.torrent")
        // Paket, normal.txt, alt, ._klasor, ._run.command, alt/._ic.command, ._klasor/._derin.app (bağlantı değil).
        #expect(count == 7)
        for path in ["Paket", "Paket/._run.command", "Paket/alt/._ic.command", "Paket/._klasor", "Paket/._klasor/._derin.app", "Paket/normal.txt"] {
            #expect(DownloadQuarantine.value(of: workspace.url(path))?.hasPrefix("00") == true, "\(path)")
        }
        #expect(DownloadQuarantine.value(of: workspace.url("Paket/._bag")) == nil)
    }

    /// Madde 85: eşitlemenin klasör görüntüsü ve yedek sayısı da "._" dosyalarını görür (sunucudan gelen "._calis.command"
    /// yeni dosya sayılır ve karantinaya alınır); bağlantılar ve bağlantının gösterdiği klasör alınmaz.
    @Test func folderWalksSeeDotUnderscoreFiles() throws {
        let workspace = try Workspace("snapshot-appledouble")
        try workspace.write("Yerel/eski.txt", Data("1".utf8))
        try workspace.write("Yerel/._eski.txt", Data("2".utf8))
        try workspace.write("Disarida/._gizli.command", Data("3".utf8))
        try FileManager.default.createSymbolicLink(at: workspace.url("Yerel/bag"), withDestinationURL: workspace.url("Disarida"))
        let before = LocalFolderSnapshot.take(workspace.url("Yerel"))
        #expect(Set(before.files.keys) == ["eski.txt", "._eski.txt"])
        try workspace.write("Yerel/._run.command", Data("#!/bin/sh\n".utf8))
        try workspace.write("Yerel/alt/._ic.command", Data("#!/bin/sh\n".utf8))
        let changed = before.changedFiles(in: LocalFolderSnapshot.take(workspace.url("Yerel")))
        #expect(changed.map { $0.path.replacingOccurrences(of: workspace.url("Yerel").path + "/", with: "") } == ["._run.command", "alt/._ic.command"])
        let regular = DirectoryEntries.regularFiles(under: workspace.url("Yerel").path, limit: 2)
        #expect(regular.count == 2, "sınır")
        #expect(DirectoryEntries.regularFiles(under: workspace.url("Yerel").path, limit: 100).map(\.path).sorted()
                == ["._eski.txt", "._run.command", "alt/._ic.command", "eski.txt"])
    }

    @Test func trashCandidatesIncludePartialFiles() {
        let item = URL(fileURLWithPath: "/tmp/dl/file.iso")
        #expect(DownloadTrash.candidates(for: item, engine: .aria2).map(\.lastPathComponent) == ["file.iso", "file.iso.aria2"])
        #expect(DownloadTrash.candidates(for: item, engine: .transmission).map(\.lastPathComponent) == ["file.iso", "file.iso.part"])
    }

    @Test func trashRefusesEscapes() throws {
        let workspace = try Workspace("trash")
        let downloads = try workspace.mkdir("downloads")
        try workspace.mkdir("outside")
        try FileManager.default.createSymbolicLink(at: downloads.appendingPathComponent("escape"), withDestinationURL: workspace.url("outside"))
        #expect(throws: DownloadTrash.Problem.outsideDirectory) { try DownloadTrash.check(downloads.appendingPathComponent("escape/x"), inside: downloads) }
        #expect(throws: DownloadTrash.Problem.outsideDirectory) { try DownloadTrash.check(downloads.appendingPathComponent("../outside"), inside: downloads) }
        #expect(throws: DownloadTrash.Problem.isDirectoryRoot) { try DownloadTrash.check(downloads.appendingPathComponent("."), inside: downloads) }
        try DownloadTrash.check(downloads.appendingPathComponent("file.iso"), inside: downloads)
        // Bağlantının kendisi (gösterdiği klasör değil) klasörün içindedir.
        try DownloadTrash.check(downloads.appendingPathComponent("escape"), inside: downloads)
    }
}
