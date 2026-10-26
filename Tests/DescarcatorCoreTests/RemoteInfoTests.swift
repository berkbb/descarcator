// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Bilgi paneli (madde 30): `operations/stat` `metadata` ve özetler, `operations/fsinfo` özet desteği.
@Suite struct RemoteInfoTests {
    /// rclone v1.75.2'nin yerel bir dosya için `operations/stat` yanıtı (`metadata`, `showHash`).
    static let localStat: JSONValue = [
        "item": [
            "Path": "a.txt", "Name": "a.txt", "Size": 2, "MimeType": "text/plain; charset=utf-8",
            "ModTime": "2026-10-26T17:33:25.374343364+03:00", "IsDir": false,
            "Hashes": ["md5": "8a8bb7cd343aa2ad99b7d762030857a2", "sha1": "f29bc91bbdab169fc0c0a326965953d11c7dff83",
                       "crc32": "6ce14823", "quickxor": "6188010000000000000000000200000000000000"],
            "Metadata": ["atime": "2026-10-26T17:33:25.374343364+03:00", "btime": "2026-10-26T17:33:25.374343364+03:00",
                         "gid": "20", "mode": "100644", "mtime": "2026-10-26T17:33:25.374343364+03:00", "uid": "501"],
        ],
    ]

    @Test func statOutputBecomesInfo() throws {
        let item = try #require(Self.localStat["item"])
        let info = try #require(RemoteItemInfo(item))
        #expect(info.entry.size == 2 && info.entry.mimeType == "text/plain; charset=utf-8")
        #expect(info.permissions == "-rw-r--r--" && info.owner == "501" && info.group == "20")
        #expect(info.created != nil)
        #expect(info.orderedHashes.map(\.type) == ["md5", "sha1", "crc32", "quickxor"], "yaygın türler önce")
        #expect(RemoteItemInfo.permissions(octal: "40755") == "drwxr-xr-x")
        #expect(RemoteItemInfo.permissions(octal: "120777") == "lrwxrwxrwx")
        #expect(RemoteItemInfo.permissions(octal: "x") == nil)
        // FTP: üst veri ve özet yok.
        let ftp = try #require(RemoteItemInfo(["Path": "b", "Name": "b", "Size": 1, "ModTime": "2026-10-26T17:33:25+03:00", "IsDir": false]))
        #expect(ftp.permissions == nil && ftp.owner == nil && ftp.hashes.isEmpty)
    }

    @Test func hashSupportDecidesWhatIsRequestedByItself() {
        // Yerel disk: özetler dosya okunarak hesaplanır (SlowHash), kendiliğinden istenmez.
        let local = RemoteHashSupport(["Hashes": ["md5", "sha1", "whirlpool", "crc32", "sha256"], "Features": ["SlowHash": true]])
        #expect(local.isSlow && local.freeTypes.isEmpty && local.onDemandTypes == ["md5", "sha1", "sha256"])
        // S3: MD5 sunucuda hazır.
        let s3 = RemoteHashSupport(["Hashes": ["md5"], "Features": ["SlowHash": false]])
        #expect(!s3.isSlow && s3.freeTypes == ["md5"])
        // OneDrive: yalnızca kendi türü.
        let onedrive = RemoteHashSupport(["Hashes": ["quickxor"], "Features": [:]])
        #expect(onedrive.freeTypes == ["quickxor"] && onedrive.onDemandTypes == ["quickxor"])
        // FTP: özet yok (indirerek SHA-256 önerilir).
        let ftp = RemoteHashSupport(["Hashes": [], "Features": ["SlowHash": false]])
        #expect(ftp.types.isEmpty && ftp.freeTypes.isEmpty)
    }

    @Test func infoAndDownloadHashesAreJobs() async throws {
        let transport = FakeTransport([
            FakeTransport.json(["jobid": 3]),
            FakeTransport.json(["finished": true, "success": true, "error": "", "id": 3, "output": Self.localStat]),
            FakeTransport.json(["jobid": 4]),
            FakeTransport.json(["finished": true, "success": true, "error": "", "id": 4,
                                "output": ["hashType": "sha256", "hashsum": ["f55ff16f66f43360266b95db6f8fec01d76031054306ae4a4b380598f6cfd114  a.txt"]]]),
        ])
        let client = RcloneClient(port: 1, user: "u", password: "p", transport: transport)
        let remote = RemoteConnection(name: "srv", type: "ftp")
        let info = try #require(await client.info(remote, path: "dir/a.txt", hashTypes: ["md5", "sha1"]))
        #expect(info.hashes["md5"] == "8a8bb7cd343aa2ad99b7d762030857a2")
        let stat = transport.recorded[0].body
        #expect(transport.recorded[0].url.path == "/operations/stat" && stat["_async"] == true && stat["remote"] == "dir/a.txt")
        #expect(stat["opt"]?["metadata"] == true && stat["opt"]?["showHash"] == true && stat["opt"]?["hashTypes"] == ["md5", "sha1"])
        let hash = try await client.hashByDownloading(remote, path: "dir/a.txt")
        #expect(hash == "f55ff16f66f43360266b95db6f8fec01d76031054306ae4a4b380598f6cfd114")
        let hashsum = transport.recorded[2].body
        #expect(hashsum["fs"] == "srv:dir/a.txt" && hashsum["download"] == true && hashsum["hashType"] == "sha256")
    }
}
