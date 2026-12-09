// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 528: rclone'un `operations/check`'i bir tarafı boş özeti boyutlar tutunca "aynı" sayar (parçalı nesneler, bazı
/// WebDAV sunucuları). Yüklenen klasör ancak izdeki her dosyanın sunucuda denetimin türünden boş olmayan özeti varsa Çöp
/// Sepeti'ne taşınır; özet boşsa, dosya listede yoksa ya da liste alınamadıysa yerinde kalır.
@Suite struct UploadFolderTrashHashTests {
    static func tree(_ paths: [String]) -> UploadTreeSnapshot {
        var tree = UploadTreeSnapshot()
        for (index, path) in paths.enumerated() {
            tree.files[path] = .init(size: Int64(index + 1), modified: Int64(index + 1), inode: UInt64(index + 1))
        }
        tree.folders = ["alt"]
        return tree
    }

    static let paths = ["rapor.txt", "alt/veri.bin"]
    static let check = RcloneCheckResult(hashType: "md5", matched: paths)
    static let hashes = ["rapor.txt": "764efa883dda1e11db47671c4a3bbd9e", "alt/veri.bin": "415b31e0869a77bfae8e8874694226d1"]

    static func decide(_ tree: UploadTreeSnapshot, check: RcloneCheckResult? = UploadFolderTrashHashTests.check,
                       hashes: [String: String]?) -> UploadFolderTrash.Decision {
        UploadFolderTrash.decision(before: tree, after: tree, check: check, serverHashes: hashes)
    }

    @Test func z528EveryFileWithAServerHashStillGoesToTheTrash() {
        let tree = Self.tree(Self.paths)
        #expect(UploadFolderTrash.refusal(before: tree, check: Self.check) == nil, "the listing is needed")
        #expect(UploadFolderTrash.unhashedCount(tree, serverHashes: Self.hashes) == 0)
        #expect(Self.decide(tree, hashes: Self.hashes) == .trash)
        // Sunucudaki fazladan dosyalar karara girmez (`oneWay`).
        #expect(Self.decide(tree, hashes: Self.hashes.merging(["baska.txt": ""]) { $1 }) == .trash)
    }

    @Test func z528ABlankServerHashKeepsTheFolder() {
        let tree = Self.tree(Self.paths)
        var blank = Self.hashes
        blank["alt/veri.bin"] = ""
        #expect(UploadFolderTrash.unhashedCount(tree, serverHashes: blank) == 1)
        #expect(Self.decide(tree, hashes: blank) == .keep(.unverified))
    }

    @Test func z528AFileMissingFromTheListingKeepsTheFolder() {
        let tree = Self.tree(Self.paths)
        let partial = Self.hashes.filter { $0.key != "rapor.txt" }
        #expect(UploadFolderTrash.unhashedCount(tree, serverHashes: partial) == 1)
        #expect(Self.decide(tree, hashes: partial) == .keep(.unverified))
        #expect(Self.decide(tree, hashes: [:]) == .keep(.unverified))
    }

    @Test func z528AFailedListingKeepsTheFolder() {
        #expect(Self.decide(Self.tree(Self.paths), hashes: nil) == .keep(.unverified))
    }

    /// `.DS_Store` izde yoktur (`isRegenerable`): sunucuda olmaması ya da özetinin boş olması kararı değiştirmez.
    @Test func z528OnlyRegenerableFilesDifferingChangesNothing() {
        let tree = Self.tree(Self.paths)
        let check = RcloneCheckResult(hashType: "md5", differ: ["alt/.DS_Store"], missingOnDestination: [".DS_Store"], matched: Self.paths)
        #expect(UploadFolderTrash.refusal(before: tree, check: UploadFolderTrash.relevant(check)) == nil)
        #expect(Self.decide(tree, check: UploadFolderTrash.relevant(check), hashes: Self.hashes) == .trash)
        #expect(Self.decide(tree, check: UploadFolderTrash.relevant(check), hashes: Self.hashes.merging(["alt/.DS_Store": ""]) { $1 })
            == .trash)
    }

    /// Ucuz retler listeden önce: özet türü yoksa, dosya eksikse, iz yoksa ya da sorunluysa liste istenmez ve karar
    /// eskisi gibidir.
    @Test func z528CheapRefusalsComeFirstAndStayAsBefore() {
        let tree = Self.tree(Self.paths)
        let sizesOnly = RcloneCheckResult(hashType: nil, matched: Self.paths)
        #expect(UploadFolderTrash.refusal(before: tree, check: sizesOnly) == .unverified)
        #expect(Self.decide(tree, check: sizesOnly, hashes: Self.hashes) == .keep(.unverified), "yalnızca boyutlar yetmez")
        #expect(UploadFolderTrash.refusal(before: tree, check: nil) == .unverified)
        #expect(UploadFolderTrash.refusal(before: nil, check: Self.check) == .notRecorded)
        let missing = RcloneCheckResult(hashType: "md5", matched: ["rapor.txt"])
        #expect(UploadFolderTrash.refusal(before: tree, check: missing) == .missing(1))
        #expect(Self.decide(tree, check: missing, hashes: Self.hashes) == .keep(.missing(1)))
        var linked = tree
        linked.problem = .symbolicLink("bag")
        #expect(UploadFolderTrash.refusal(before: linked, check: Self.check) == .problem(.symbolicLink("bag")))
        let errors = RcloneCheckResult(hashType: "md5", errors: ["alt/veri.bin"], matched: Self.paths)
        #expect(UploadFolderTrash.refusal(before: tree, check: errors) == .unverified)
    }

    /// İzdeki ad ayrışık (NFD), sunucunun bildirdiği bileşik (NFC) olabilir: aynı ad sayılır.
    @Test func z528NamesAreComparedInOneNormalizationForm() {
        let decomposed = "alt/bu\u{0308}yu\u{0308}k.bin"
        let composed = "alt/b\u{00FC}y\u{00FC}k.bin"
        let tree = Self.tree(["rapor.txt", decomposed])
        let check = RcloneCheckResult(hashType: "md5", matched: ["rapor.txt", composed])
        let hashes = ["rapor.txt": "764efa883dda1e11db47671c4a3bbd9e", composed: "415b31e0869a77bfae8e8874694226d1"]
        #expect(Self.decide(tree, check: check, hashes: hashes) == .trash)
        #expect(Self.decide(tree, check: check, hashes: ["rapor.txt": "764efa883dda1e11db47671c4a3bbd9e", composed: ""])
            == .keep(.unverified))
    }

    /// rclone v1.75.2 ortak özet yokken "hashType": "none" yazar (`rc --loopback operations/check`, yerel klasörden `crypt`
    /// bağlantısına): özet sayılmaz, satır yalnızca boyutların tuttuğunu söyler ve klasör listesiz yerinde kalır.
    @Test func z528CheckWithoutACommonHashIsNotAChecksum() throws {
        let output = try JSONValue.decode(Data(#"{"differ": [], "error": [], "hashType": "none", "match": ["small.txt", "alt/b.txt"], "missingOnDst": [], "missingOnSrc": [], "status": "OK", "success": true}"#.utf8))
        let check = RcloneCheckResult(output)
        #expect(check.hashType == nil && check.verification == .sizesMatched)
        #expect(UploadFolderTrash.refusal(before: Self.tree(["small.txt", "alt/b.txt"]), check: check) == .unverified)
    }

    /// Sunucudaki özetler tek bir özyinelemeli `operations/list` işiyle okunur. Yanıtlar rclone v1.75.2'nin (`rc --loopback`,
    /// yerel klasör üzerinde md5'i silinmiş parçalı bir `chunker` nesnesi): `operations/check` o dosyayı "aynı" saydı,
    /// liste özetini `Hashes`'e hiç yazmadı.
    @Test func z528ServerHashesComeFromOneRecursiveListingJob() async throws {
        let transport = FakeTransport([
            FakeTransport.json(["jobid": 9]),
            FakeTransport.json(["finished": false, "success": false, "error": "", "id": 9, "output": .null]),
            FakeTransport.json([
                "finished": true, "success": true, "error": "", "id": 9,
                "output": ["list": [
                    ["Hashes": ["md5": "764efa883dda1e11db47671c4a3bbd9e"], "IsDir": false, "ModTime": "", "Name": "small.txt",
                     "Path": "small.txt", "Size": 3],
                    ["IsDir": false, "ModTime": "", "Name": "big.bin", "Path": "alt/big.bin", "Size": 300_000],
                ]],
            ]),
        ])
        let client = RcloneClient(port: 1, user: "u", password: "p", transport: transport)
        let hashes = try await client.uploadedHashes(destination: "srv:Gelen/Arsiv", type: "md5")
        #expect(hashes == ["small.txt": "764efa883dda1e11db47671c4a3bbd9e", "alt/big.bin": ""])
        let start = transport.recorded[0].body
        #expect(transport.recorded[0].url.path == "/operations/list")
        #expect(start["fs"] == "srv:Gelen/Arsiv" && start["remote"] == "" && start["_async"] == true)
        let options = try #require(start["opt"])
        #expect(options["recurse"] == true && options["filesOnly"] == true && options["showHash"] == true)
        #expect(options["hashTypes"] == ["md5"] && options["noModTime"] == true && options["noMimeType"] == true)
        #expect(transport.recorded.count == 3 && transport.recorded[1].url.path == "/job/status")

        let tree = Self.tree(["small.txt", "alt/big.bin"])
        let check = RcloneCheckResult(hashType: "md5", matched: ["small.txt", "alt/big.bin"])
        #expect(UploadFolderTrash.decision(before: tree, after: tree, check: check, serverHashes: hashes) == .keep(.unverified))
    }

    /// Liste işi başarısızsa (klasör yok, sunucu hatası) hata atılır; çağıran klasörü yerinde bırakır.
    @Test func z528AFailedListingJobThrows() async throws {
        let transport = FakeTransport([
            FakeTransport.json(["jobid": 4]),
            FakeTransport.json(["finished": true, "success": false, "error": "directory not found", "id": 4, "output": .null]),
        ])
        let client = RcloneClient(port: 1, user: "u", password: "p", transport: transport)
        await #expect(throws: RPCError.self) { try await client.uploadedHashes(destination: "srv:Gelen/Arsiv", type: "md5") }
    }
}
