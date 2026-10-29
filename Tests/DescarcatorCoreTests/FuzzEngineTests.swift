// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation
import Testing
@testable import DescarcatorCore
@testable import DescarcatorShared

/// Madde 135: motor yanıtlarının, bağlama tablosunun, kalıcı dosyaların ve kullanıcının yazdığı kuralların tohumlu bulanıklık
/// testleri. Motorlar yerel ve kimlik doğrulamalı RPC'yle konuşur, ama yanıtlarındaki adlar, boyutlar ve hatalar uzak
/// sunuculardan ve torrent dosyalarından gelir; türü beklenenden farklı (sayı yerine metin, nesne yerine dizi), Int64'ün dışına
/// taşan ya da negatif değerler hiçbir eşleyiciyi çökertmemeli ve ortak aktarım modelinin kurallarını bozmamalıdır.
@Suite struct FuzzEngineTests {
    // MARK: JSON

    /// Gerçek yanıt örnekleri (aria2 1.37.0, Transmission 4.1.4, rclone v1.75.2 biçimleri).
    static let jsonSamples = [
        #"{"jsonrpc":"2.0","id":"1","result":[{"gid":"2089b05ecca3d829","status":"active","totalLength":"1000","completedLength":"250","files":[{"path":"/tmp/a","uris":[{"uri":"https://e.example/a"}]}]}]}"#,
        #"{"arguments":{"torrents":[{"hashString":"abc","status":4,"sizeWhenDone":1000,"leftUntilDone":600,"files":[{"name":"a","length":5}],"labels":["x"]}]},"result":"success"}"#,
        #"{"list":[{"Path":"dir/a.txt","Name":"a.txt","Size":12,"ModTime":"2026-10-29T10:11:12.123456789+03:00","IsDir":false,"MimeType":"text/plain","Hashes":{"md5":"x"}}]}"#,
        #"{"jobids":[1,2],"runningIds":[2],"finishedIds":[1]}"#, #"{"queue":[{"name":"a/b","id":3,"size":10,"expiry":2.5,"tries":1,"uploading":false}]}"#,
        #"{"bytes":5,"transfers":1,"errors":0,"lastError":"x","transferring":[{"name":"a","size":5,"bytes":2}]}"#,
        #"{"gd":{"type":"drive","token":"{\"a\":1}","client_id":""},"local":{"type":"alias","remote":"/Users/x/D"}}"#, "[]", "null", "1e400", "\"\\ud800\"",
    ]

    /// JSON değerleri: rastgele ve bozulmuş metinler çökertmez; okunan her değer yazılıp yeniden okununca aynıdır.
    @Test func jsonValuesRoundTrip() {
        var run = FuzzRun("jsonValuesRoundTrip", .json)
        let samples = Self.jsonSamples.map { Array($0.utf8) }
        let keys = ["gid", "status", "result", "list", "Name", "Path", "queue", "id", "a", ""]
        run.loop(2_000) { run in
            let bytes = run.random.chance(50)
                ? run.random.mutate(run.random.pick(samples), alphabet: Array("{}[]\":,0123456789.eE-+truefalsn\\u ".utf8), donors: samples,
                                    bombs: ["1e999", "-0", "\\u0000", "\\ud83d", String(repeating: "[", count: 600), "99999999999999999999999"].map { Array($0.utf8) },
                                    operations: 1 + run.random.below(5))
                : Array(((try? FuzzJSON.value(&run.random, keys: keys).data()) ?? Data()).prefix(4_096))
            guard let value = run.timed(4, "decode", { try? JSONValue.decode(Data(bytes)) }) else { return }
            guard let encoded = try? value.data() else { return run.check(false, "a decoded value does not encode") }
            run.check((try? JSONValue.decode(encoded)) == value, "round trip of \(fuzzPreview(bytes))")
            _ = (value.string, value.int64, value.int, value.double, value.bool, value.array, value.object)
        }
    }

    // MARK: aria2 ve Transmission

    static let aria2Keys = ["gid", "status", "totalLength", "completedLength", "uploadLength", "downloadSpeed", "uploadSpeed", "connections",
                            "numSeeders", "dir", "files", "path", "length", "selected", "uris", "uri", "bittorrent", "info", "name", "errorCode",
                            "errorMessage", "followedBy", "verifiedLength", "verifyIntegrityPending", "numActive", "numWaiting", "numStopped"]
    static let transmissionKeys = ["hashString", "status", "sizeWhenDone", "leftUntilDone", "metadataPercentComplete", "percentDone", "error",
                                   "errorString", "rateDownload", "rateUpload", "eta", "uploadRatio", "downloadDir", "name", "isStalled", "files",
                                   "fileStats", "wanted", "priority", "length", "bytesCompleted", "uploadedEver", "downloadedEver", "peersConnected",
                                   "peersSendingToUs", "peersGettingFromUs", "magnetLink", "addedDate", "doneDate", "queuePosition", "isFinished",
                                   "labels", "pieces", "pieceCount", "availability", "peers", "address", "clientName", "flagStr", "trackerStats",
                                   "announce", "host", "lastAnnounceResult", "torrent-added", "torrent-duplicate", "downloadLimited", "seedRatioMode",
                                   "cumulative-stats", "current-stats", "downloadedBytes", "uploadedBytes", "torrentCount"]

    /// Ortak aktarım modelinin kuralları (`math_rules.md` §3): ilerleme 0…1, kalan süre negatif değil, toplam bilinmiyorsa nil.
    static func checkTransfer(_ transfer: Transfer, _ run: inout FuzzRun) {
        if let fraction = transfer.fraction { run.check((0...1).contains(fraction), "fraction \(fraction)") }
        run.check(transfer.etaSeconds.map { $0 >= 0 } ?? true, "eta \(transfer.etaSeconds ?? 0)")
        run.check(transfer.totalBytes.map { $0 > 0 } ?? true, "total \(transfer.totalBytes ?? 0)")
        run.check(transfer.files.allSatisfy { (0...1).contains($0.fraction) }, "file fractions")
        run.check(!transfer.id.native.isEmpty, "empty id")
        _ = TransferMath.combinedFraction([transfer, transfer])
    }

    /// aria2 durumları: alanların türü ve değeri rastgele; eşleyici yalnızca GID'siz, kaldırılmış ya da Metalink üst kaydında
    /// nil döner, sonuç modelin kurallarına uyar.
    @Test func aria2StatusesMapWithinTheModel() {
        var run = FuzzRun("aria2StatusesMapWithinTheModel", .aria2)
        run.loop(2_500) { run in
            guard case .object(var object) = FuzzJSON.object(&run.random, keys: Self.aria2Keys) else { return }
            if run.random.chance(80) { object["gid"] = .string(run.random.chance(90) ? "2089b05ecca3d829" : run.random.unicode(maxLength: 6)) }
            if run.random.chance(70) {
                object["status"] = .string(run.random.pick(["active", "waiting", "paused", "error", "complete", "removed", "x"]))
            }
            let status = JSONValue.object(object)
            let transfer = run.timed(4, "map") { Aria2Mapper.transfer(from: status) }
            let gid = status["gid"]?.string ?? ""
            let hidden = status["status"]?.string == "removed" || !(status["followedBy"]?.array ?? []).isEmpty
            run.check((transfer == nil) == (gid.isEmpty || hidden), "nil for gid \(gid.debugDescription)")
            if let transfer { Self.checkTransfer(transfer, &run) }
            _ = Aria2GlobalStat(status)
            _ = DiskProblem.aria2(errorCode: status["errorCode"]?.string)
            if let uri = status["files"]?.array?.first?["uris"]?.array?.first?["uri"]?.string { _ = Aria2Mapper.nameFromURI(uri) }
        }
    }

    /// Transmission torrentleri: liste ve ayrıntı eşleyicileri, parça çubuğu, ayarlar, ekleme yanıtı ve istatistikler.
    @Test func transmissionTorrentsMapWithinTheModel() {
        var run = FuzzRun("transmissionTorrentsMapWithinTheModel", .transmission)
        run.loop(1_500) { run in
            guard case .object(var object) = FuzzJSON.object(&run.random, keys: Self.transmissionKeys) else { return }
            if run.random.chance(85) { object["hashString"] = .string(run.random.chance(90) ? "0123456789abcdef0123456789abcdef01234567" : "") }
            if run.random.chance(30) {
                // Sınırın üstündeki sayı yalnızca küçük bir bit alanıyla (okunmaz); büyük bit alanları tek bir testte (aşağıda).
                let count = run.random.pick([1, 7, 8, 9, 100, 4_096, 40_000, PieceSummary.maxPieces + 1, -1, 0])
                let bytes = count > 40_000 ? 3 : max(0, (count + 7) / 8) + (run.random.chance(80) ? 0 : run.random.int(-2...2))
                object["pieceCount"] = .number(Double(count))
                object["pieces"] = .string(Data(run.random.bytes(max(0, bytes))).base64EncodedString())
            }
            let torrent = JSONValue.object(object)
            let transfer = run.timed(4, "map") { TransmissionMapper.transfer(from: torrent) }
            run.check((transfer == nil) == ((torrent["hashString"]?.string ?? "").isEmpty), "nil")
            if let transfer {
                Self.checkTransfer(transfer, &run)
                run.check(transfer.completedBytes >= 0 && transfer.labels.count <= TransferLabels.maxLabels, "completed or labels")
            }
            _ = run.timed(4, "detail") { TransmissionMapper.detail(from: torrent) }
            if let pieces = PieceSummary(torrent: torrent) {
                run.check(pieces.have.count == min(PieceSummary.bucketCount, pieces.pieceCount) && pieces.pieceCount <= PieceSummary.maxPieces,
                          "piece buckets \(pieces.have.count) for \(pieces.pieceCount)")
                run.check((0...1).contains(pieces.haveFraction), "have fraction")
            }
            _ = TorrentOptions(torrent: torrent)
            _ = try? TransmissionClient.added(torrent)
            _ = TransmissionMapper.date(torrent["addedDate"])
            _ = TransmissionSessionStats(torrent)
            _ = DiskProblem.transmission(message: torrent["errorString"]?.string)
        }
        // En büyük parça çubuğu: 10 milyon parça (1,25 MiB'lık bit alanı) kısa sürer ve 100 dilime iner.
        let large: JSONValue = ["pieceCount": .number(Double(PieceSummary.maxPieces)),
                                "pieces": .string(Data(repeating: 0xA5, count: (PieceSummary.maxPieces + 7) / 8).base64EncodedString())]
        let (summary, seconds) = fuzzElapsed { PieceSummary(torrent: large) }
        #expect(summary?.have.count == PieceSummary.bucketCount && seconds < 20, run.comment("10M pieces: \(seconds) s"))
    }

    // MARK: rclone

    /// rclone rc yanıtları: liste girdileri (yol uzak köke göre normal, boyut negatif değil), tarihler, işler, yapılandırma
    /// adımı, ayrıntılar, özet karşılaştırması, sağlayıcı önerileri, VFS kuyruğu, istatistikler ve yapılandırmanın yolları (hiçbir
    /// zaman kök ya da göreli yol değil).
    @Test func rcloneRepliesMapSafely() {
        var run = FuzzRun("rcloneRepliesMapSafely", .rclone)
        let keys = ["Path", "Name", "Size", "ModTime", "IsDir", "MimeType", "Hashes", "Metadata", "mode", "list", "jobids", "runningIds",
                    "finishedIds", "State", "Option", "Help", "Type", "DefaultStr", "Default", "Examples", "Value", "Exclusive", "Required",
                    "IsPassword", "Error", "hashType", "differ", "missingOnDst", "error", "providers", "Options", "Provider", "queue", "name",
                    "id", "size", "expiry", "tries", "uploading", "delay", "bytes", "transfers", "checks", "errors", "speed", "type", "remote",
                    "upstreams", "key_file", "env_auth", "Features", "SlowHash"]
        let home = URL(fileURLWithPath: "/Users/fuzz", isDirectory: true)
        let dates = ["2026-10-29T10:11:12.123456789+03:00", "2026-10-29T10:11:12Z", "2026-10-29T10:11:12.1Z", "2026-13-45T99:99:99Z", ".",
                     "2026-10-29T10:11:12.", "1e400", "", "2026-10-29T10:11:12.123456789", "Z"]
        run.loop(800) { run in
            let value = FuzzJSON.object(&run.random, keys: keys)
            if let entry = RcloneClient.entry(value) {
                run.check(!entry.name.isEmpty && !entry.path.hasPrefix("/") && !entry.path.hasSuffix("/") && !entry.path.contains("//"),
                          "entry path \(fuzzPreview(entry.path))")
                run.check(entry.size.map { $0 >= 0 } ?? true && (!entry.isDirectory || entry.size == nil), "entry size")
            }
            _ = RcloneClient.parseDate(run.random.chance(70) ? run.random.pick(dates) : run.random.unicode(maxLength: 30))
            _ = RcloneClient.runningJobs(value)
            _ = try? RcloneConfigStep(value)
            _ = RemoteItemInfo(value).map { $0.permissions }
            _ = RemoteHashSupport(value).onDemandTypes
            _ = RcloneCheckResult(value)
            _ = S3ProviderHints.parse(value)
            _ = S3ProviderHints.parseGCS(value)
            _ = RcloneClient.queueItems(value)
            _ = RcloneCoreStats(value)
            _ = AppStatistics(json: value)
            // config/dump: bölümler, yol değerleri, `env_auth`.
            var dump: [String: JSONValue] = [:]
            for index in 0..<run.random.below(5) {
                var section = FuzzJSON.object(&run.random, keys: keys).object ?? [:]
                section["type"] = .string(run.random.pick(["alias", "crypt", "union", "s3", "drive", "sftp", "azureblob", "oracleobjectstorage", "x"]))
                section[run.random.pick(["remote", "upstreams", "key_file", "service_account_file"])] =
                    .string(run.random.pick(["/", "//", "~/x", "$HOME/y", "${HOME}/z", "/a b:ro", "u=/c", "rel/path", "/x\ny", "/../..", "/ok"]))
                if run.random.chance(30) { section["env_auth"] = "true" }
                dump["remote\(index)"] = .object(section)
            }
            let paths = RcloneConfigPaths.from(dump: .object(dump), home: home)
            for path in paths.writable + paths.readable {
                run.check(path.hasPrefix("/") && path != "/" && !path.contains("\n") && URL(fileURLWithPath: path).standardizedFileURL.path == path,
                          "config path \(fuzzPreview(path))")
            }
        }
    }

    // MARK: Bağlama tablosu

    /// `getfsstat` kayıtları rastgele baytlarla dolu (sonunda NUL olmayan, UTF-8 olmayan adlar): okuma çökmez, adlar NUL
    /// içermez ve alanından uzun olamaz; "bizim" bağlamalar yalnızca bu kullanıcının, rclone'un yerel NFS sunucusundan ve
    /// verilen yerlerdedir; yol anahtarı kendisiyle aynıdır.
    @Test func mountTableRecordsAreReadSafely() {
        var run = FuzzRun("mountTableRecordsAreReadSafely", .mountTable)
        let names = ["/private/var/folders/x/Descarcator Volumes/gd", "/Volumes/USB", "/", "/Volumes/Ünï", "localhost:/", "127.0.0.1:/x",
                     "nfs", "apfs", "smbfs", "/dev/disk3s1", "localhost:", "/Users/x/Mounts/a/"]
        run.loop(3_000) { run in
            var record = statfs()
            func fill<T>(_ field: inout T, _ random: inout FuzzRandom) {
                withUnsafeMutableBytes(of: &field) { raw in
                    let text = random.chance(60) ? Array(random.pick(names).utf8) : random.bytes(random.below(raw.count + 8))
                    for index in raw.indices { raw[index] = index < text.count ? text[index] : (random.chance(70) ? 0 : random.byte()) }
                }
            }
            fill(&record.f_mntonname, &run.random)
            fill(&record.f_mntfromname, &run.random)
            fill(&record.f_fstypename, &run.random)
            record.f_owner = run.random.chance(50) ? getuid() : uid_t(truncatingIfNeeded: run.random.next())
            record.f_flags = UInt32(truncatingIfNeeded: run.random.next())
            let entry = MountTable.entry(from: record)
            run.check(!entry.path.contains("\0") && !entry.source.contains("\0") && !entry.type.contains("\0"), "NUL in a name")
            run.check(entry.path.utf8.count <= 3 * MemoryLayout.size(ofValue: record.f_mntonname)
                      && entry.type.utf8.count <= 3 * MemoryLayout.size(ofValue: record.f_fstypename), "name longer than its field")
            let roots = [names[0].components(separatedBy: "/gd")[0], "/Users/x/Mounts"]
            let points = [names[0], "/Volumes/USB"]
            for ours in MountTable.ours(in: [entry], roots: roots, points: points) {
                let key = MountPaths.key(ours.path)
                run.check(ours.isLocalNFS && ours.owner == getuid()
                          && (points.map(MountPaths.key).contains(key) || roots.contains { key.hasPrefix(MountPaths.key($0) + "/") }), "ours \(ours)")
            }
            run.check(MountTable.entry(at: entry.path, in: [entry]) == entry, "lookup by its own path")
            let key = MountPaths.key(entry.path)
            run.check(MountPaths.key(key) == key && (key == "/" || !key.hasSuffix("/") || key.allSatisfy { $0 == "/" }), "key \(fuzzPreview(key))")
            _ = VolumeUploadFilter.blocks(entry.path, allDotNames: run.random.chance(50))
        }
        // Bağlama çıktısındaki yükleme hataları: rastgele satırlar ve gerçek biçim.
        run.loop(500) { run in
            let name = run.random.pick(["a.txt", "dir/b c.bin", "ünï.dat", "", "x"])
            var lines: [String] = []
            for _ in 0..<run.random.below(12) {
                lines.append(run.random.pick([
                    "2026/10/25 14:16:16 ERROR : \(name): vfs cache: failed to upload try #\(run.random.below(9)), will retry in 20s: "
                        + "vfs cache: failed to transfer file from cache to remote: 1 error occurred:",
                    "\t* 450 \(run.random.unicode(maxLength: 10))", "2026/10/25 14:16:17 INFO  : other", "", "2026/1", run.random.unicode(maxLength: 40),
                ]))
            }
            let output = lines.joined(separator: "\n")
            if let error = run.timed(4, "upload log", { MountUploadLog.lastError(for: name, in: output) }) {
                run.check(!error.isEmpty && !error.hasPrefix("vfs cache: failed to transfer file from cache to remote: "), "error \(error)")
            }
        }
    }

    // MARK: Kalıcı dosyalar

    /// `transfers.json` ve `history.json` rastgele bozulmuş içerikle: yükleme hiçbir zaman çökmez ve dosyayı silmez (bozuk
    /// dosya aynı baytlarla kenara alınır), okunan kayıtların kimlikleri tekildir, geçmişte okunan ve atlanan kayıtlar
    /// dosyadakilerin sayısını aşmaz.
    @Test(.timeLimit(.minutes(2))) func persistedFilesNeverCrashOrVanish() throws {
        var run = FuzzRun("persistedFilesNeverCrashOrVanish", .persistence)
        let workspace = try Workspace("FuzzPersistence")
        let record = TransferRecord(id: TransferID(engine: .aria2, native: "g1"), name: "a.iso", status: .downloading,
                                    source: "https://e.example/a.iso", directory: "/tmp/dl")
        let recordsURL = workspace.url("transfers.json")
        try TransferRecordStore(url: recordsURL).save([record, TransferRecord(id: TransferID(engine: .rclone, native: "u"), name: "b",
                                                                             status: .queued, source: "gd:x")])
        let records = try [UInt8](Data(contentsOf: recordsURL))
        let historyURL = workspace.url("history.json")
        try TransferHistoryStore(url: historyURL).save([TransferHistoryEntry(record: record, result: .completed, endedAt: Date(timeIntervalSince1970: 1e9))])
        let history = try [UInt8](Data(contentsOf: historyURL))
        let alphabet = Array("{}[]\":,0123456789.-truefalsnaria2:rclone ".utf8)
        run.loop(250) { run in
            let folder = workspace.url("run\(run.iteration)")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let recordBytes = Data(run.random.mutate(records, alphabet: alphabet, donors: [records, history], operations: 1 + run.random.below(6)))
            let recordFile = folder.appendingPathComponent("transfers.json")
            try? recordBytes.write(to: recordFile)
            // Yükleme dosya okur ve yazar (I/O): süresi makinenin yüküne bağlıdır, bu yüzden geniş bir sınırla ölçülür (gerçek bir
            // kilitlenmeyi yakalar, tam paket koşusunun diske erişim çekişmesine takılmaz). Saf ayrıştırma süresi bellekteki
            // bulanıklık testlerindedir.
            switch run.timed(30, "records", { TransferRecordStore(url: recordFile).load() }) {
            case .loaded(let loaded):
                run.check(Set(loaded.map(\.id)).count == loaded.count, "duplicate ids")
            case .setAside(let aside):
                run.check((try? Data(contentsOf: aside)) == recordBytes, "the set-aside copy differs or vanished")
            }
            let historyBytes = Data(run.random.mutate(history, alphabet: alphabet, donors: [records, history], operations: 1 + run.random.below(6)))
            let historyFile = folder.appendingPathComponent("history.json")
            try? historyBytes.write(to: historyFile)
            let loaded = run.timed(30, "history") { TransferHistoryStore(url: historyFile).load() }
            if let aside = loaded.setAside {
                run.check((try? Data(contentsOf: aside)) == historyBytes, "history copy differs or vanished")
            }
            run.check(loaded.entries.count + loaded.skipped <= 1 + historyBytes.count / 2, "history counts")
        }
    }

    // MARK: Kullanıcının yazdığı kurallar ve küçük ayrıştırıcılar

    /// Klasör kuralı uzantıları, atlanan adlar, etiketler, bağlantı geçmişi, dosya adları, uzak yollar, sürüm satırları, magnet
    /// bilgisi ve uygulama günlüğü dosyası: sınırlar ve gidiş-dönüşler.
    @Test func smallParsersKeepTheirLimits() {
        var run = FuzzRun("smallParsersKeepTheirLimits", .textInputs)
        let tokens = [",", ";", " ", "\n", "*", ".", "..", "mkv", "MP4", ".tar.gz", "a/b", "*.bak", "._*", ".DS_Store", "node_modules", "ü",
                      String(repeating: "x", count: 40), "\u{202E}", "\u{0000}", "/", ":", "~", "..", "%", "aria2 version 1.37.0", "rclone v1.75.2",
                      "transmission-daemon 4.1.4 (abc)", "magnet:?xt=urn:btih:", "&dn=", "xt=urn:btmh:", "2026-10-29T10:11:12.123Z", "[INFO]",
                      "\t", "{", "}", "\"", "|"]
        run.loop(2_000) { run in
            let text = run.random.spliced(tokens, maxParts: 30)
            let extensions = DownloadFolderRules.parseExtensions(text)
            run.check(extensions.extensions.count <= DownloadFolderRules.maxExtensions
                      && extensions.extensions.allSatisfy { $0.count <= DownloadFolderRules.maxExtensionLength && $0 == $0.lowercased() && !$0.hasPrefix(".") },
                      "extensions \(extensions.extensions)")
            run.check(DownloadFolderRules.parseExtensions(extensions.extensions.joined(separator: ", ")).extensions == extensions.extensions,
                      "extensions round trip")
            let exclusions = TransferExclusions.parse(text)
            run.check(exclusions.patterns.count <= TransferExclusions.maxPatterns
                      && exclusions.patterns.allSatisfy { TransferExclusions.isValid($0) && $0.count <= TransferExclusions.maxLength }, "exclusions")
            let labels = TransferLabels.normalized(text.components(separatedBy: CharacterSet(charactersIn: ",\n")))
            run.check(labels.count <= TransferLabels.maxLabels && labels.allSatisfy(TransferLabels.isValid), "labels \(labels)")
            run.check(TransferLabels.normalized(labels) == labels, "labels are not normalized once")
            let sanitized = UniqueName.sanitized(text)
            run.check(!sanitized.isEmpty && !sanitized.contains("/") && !sanitized.contains(":") && sanitized != "." && sanitized != ".."
                      && sanitized.count <= 255, "sanitized \(fuzzPreview(sanitized))")
            let path = RemotePath.normalized(text)
            run.check(RemotePath.normalized(path) == path && !path.hasPrefix("/") && !path.contains("//"), "remote path \(fuzzPreview(path))")
            run.check(!RemotePath.join(path, text).split(separator: "/").contains(".."), "join climbs out")
            for kind in EngineKind.allCases { _ = EngineLocator.parseVersion(kind, output: text) }
            let magnet = MagnetInfo("magnet:?" + text)
            run.check(magnet.infoHash.map { $0 == $0.lowercased() } ?? true, "magnet hash case")
            _ = AppLog.parse(text)
            _ = DownloadFolderRules.nameInLink(text)
            _ = TransferHistory.linkHost(text)
            _ = DiskProblem.from(message: text, engine: run.random.pick(EngineKind.allCases))
            _ = LabelGroup.decode(Data(text.utf8))
            _ = DownloadFolderRules.decode(Data(text.utf8))
            _ = PreviewDate(text)
            var history = ConnectionHistory(propertyList: [["remote": text, "path": text], ["remote": 5], text] as [Any])
            history.record(remote: text, path: text)
            run.check(history.entries.count <= ConnectionHistory.limit, "connection history")
        }
    }
}
