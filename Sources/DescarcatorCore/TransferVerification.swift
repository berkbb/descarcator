// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorShared
import Foundation

// MARK: - İndirme bitince doğrulama (madde 24)

/// Bir indirmenin bitince yapılan doğrulamasının sonucu. Her motorun gerçekten yapabildiği söylenir, olmayan denetim
/// yapılmış gibi gösterilmez:
/// - Transmission: `torrent-verify` her parçayı torrentin SHA-1 özetleriyle karşılaştırır (diskteki veri baştan okunur);
///   bozuk parça bulunursa torrent onu yeniden indirir.
/// - rclone: `operations/check` (klasör) ya da iki tarafın `operations/hashsum`'ı (dosya) kaynağın ve indirilen kopyanın
///   ortak bir özetini karşılaştırır; sunucu hiçbir özet bildirmiyorsa (HTTP, FTP) yalnızca boyutlar karşılaştırılır ve
///   böyle söylenir. Dosya yeniden indirilmez.
/// - aria2: düz HTTP/FTP indirmesinin karşılaştırılacak bir özeti yoktur (Metalink özetlerini aria2 indirirken kendisi
///   denetler): doğrulanamaz denir. Kullanıcı eklerken bir özet verdiyse (madde 69) aria2 dosyayı onunla karşılaştırır:
///   sonucu `expectedChecksumMatched`/`expectedChecksumMismatch`'tir ve ayardan bağımsız her zaman gösterilir.
public enum TransferVerification: Codable, Equatable, Sendable {
    case running
    /// Bütün parçalar özetlerine uydu (Transmission).
    case piecesMatched
    /// Kaynağın ve kopyanın bu özeti aynı (rclone; ör. "md5").
    case checksumMatched(String)
    /// Ortak özet yok: yalnızca boyutlar karşılaştırıldı ve aynı (rclone).
    case sizesMatched
    /// Torrentin doğrulanamayan (yeniden indirilecek) baytları.
    case damagedBytes(Int64)
    /// Kaynaktan farklı ya da eksik dosyalar (rclone).
    case damagedFiles(Int)
    /// Bu motorda karşılaştırılacak bir şey yok (aria2).
    case unavailable
    /// Doğrulama yapılamadı (motorun hatası; görüntülenmeden önce `OpenSafety.visibleName`).
    case failed(String)
    /// aria2 indirilen dosyayı kullanıcının eklerken verdiği bu özetle karşılaştırdı ve aynı (madde 69; ör. "sha-256").
    case expectedChecksumMatched(String)
    /// aria2 indirilen dosyayı kullanıcının verdiği özetle karşılaştırdı ve farklı (madde 69): aktarım hatalıdır, dosya
    /// yerinde ve karantinada kalır. Eski sürümler bu değeri okuyamaz ve doğrulanmamış sayar.
    case expectedChecksumMismatch(String)

    public var isDamaged: Bool {
        switch self {
        case .damagedBytes, .damagedFiles: true
        default: false
        }
    }

    public var isFinished: Bool { self != .running }
}

/// rclone'un `operations/check` çıktısı (v1.75.2'den: "combined", "differ", "missingOnDst", "missingOnSrc", "error",
/// "hashType", "status", "success"). Ortak özet yokken v1.75.2 "hashType": "none" yazar (madde 528'de `crypt` ve
/// `chunker` bağlantılarıyla ölçüldü): bu özet sayılmaz, yalnızca boyutlar karşılaştırılmıştır.
public struct RcloneCheckResult: Equatable, Sendable {
    public let hashType: String?
    public let differ: [String]
    public let missingOnDestination: [String]
    public let errors: [String]
    /// İki tarafta aynı çıkan dosyalar (yalnızca `match` istenince; madde 114, klasör yüklemesi).
    public let matched: [String]

    public init(hashType: String?, differ: [String] = [], missingOnDestination: [String] = [], errors: [String] = [],
                matched: [String] = []) {
        self.hashType = hashType
        self.differ = differ
        self.missingOnDestination = missingOnDestination
        self.errors = errors
        self.matched = matched
    }

    public init(_ output: JSONValue) {
        let list = { (key: String) in (output[key]?.array ?? []).compactMap(\.string) }
        hashType = output["hashType"]?.string.flatMap { $0.isEmpty || $0.lowercased() == "none" ? nil : $0 }
        differ = list("differ")
        missingOnDestination = list("missingOnDst")
        errors = list("error")
        matched = list("match")
    }

    public var verification: TransferVerification {
        let bad = differ.count + missingOnDestination.count
        if bad > 0 { return .damagedFiles(bad) }
        if let first = errors.first { return .failed(first) }
        return hashType.map(TransferVerification.checksumMatched) ?? .sizesMatched
    }
}

extension RcloneClient {
    /// İndirilen klasörü kaynağıyla karşılaştırır (`operations/check`, `oneWay`: kopyada fazladan dosya sorun değildir).
    public func verifyFolder(source: String, local: URL) async throws -> TransferVerification {
        let (_, status) = try await runJobStatus("operations/check", [
            "srcFs": .string(source), "dstFs": .string(local.path), "oneWay": true, "combined": true,
        ])
        // Fark bulunan denetim işin hatasıdır ("2 differences found"); sonuç çıktıdadır.
        guard let output = status.output, output.object != nil else { throw RPCError.engine(status.error ?? "") }
        return RcloneCheckResult(output).verification
    }

    /// Madde 114: yüklenen klasörü sunucudaki kopyasıyla karşılaştırır (`operations/check`, kaynak bu Mac'teki klasör,
    /// `oneWay`: sunucuda fazladan dosya sorun değildir). Süzgeç verilmez: yüklemenin dışarıda bıraktığı her dosya
    /// "sunucuda yok" çıkar. Aynı çıkan dosyalar da istenir (`match`; rclone v1.75.2'de ölçüldü): her yerel dosyanın
    /// listede olduğu çağıranda denetlenir.
    public func checkUploadedFolder(local: URL, destination: String) async throws -> RcloneCheckResult {
        let (_, status) = try await runJobStatus("operations/check", [
            "srcFs": .string(local.path), "dstFs": .string(destination), "oneWay": true, "match": true,
        ])
        guard let output = status.output, output.object != nil else { throw RPCError.engine(status.error ?? "") }
        return RcloneCheckResult(output)
    }

    /// Madde 528: yüklenen klasörün sunucudaki dosyalarının `type` özetleri, tek bir özyinelemeli listeyle
    /// (`operations/list` `recurse`, `filesOnly`, `showHash`, `hashTypes`; iş olarak, görev iptal edilince durur). Özeti
    /// isteyince hesaplayan sunucularda denetimin yaptığı iş bir kez daha yapılır; çağıran ucuz retleri önce dener
    /// (`UploadFolderTrash.refusal`). rclone v1.75.2'de ölçüldü (`rc --loopback`, md5'i silinmiş parçalı bir `chunker`
    /// nesnesiyle): `operations/check` o dosyayı "aynı" sayar, liste boş özeti `Hashes`'e hiç yazmaz.
    /// - Returns: Klasöre göre yol → özet; özeti olmayan dosya "".
    public func uploadedHashes(destination: String, type: String) async throws -> [String: String] {
        let (_, status) = try await runJobStatus("operations/list", [
            "fs": .string(destination), "remote": .string(""),
            "opt": ["recurse": true, "filesOnly": true, "showHash": true, "hashTypes": .array([.string(type)]),
                    "noModTime": true, "noMimeType": true],
        ], poll: .milliseconds(200))
        guard status.success else { throw RPCError.engine(status.error ?? "") }
        var hashes: [String: String] = [:]
        for item in status.output?["list"]?.array ?? [] {
            guard let path = item["Path"]?.string, item["IsDir"]?.bool != true else { continue }
            // Swift aynı adın bileşik ve ayrışık yazılışını tek anahtar sayar: birinin özeti boşsa dosya özetsiz kalır.
            let hash = item["Hashes"]?[type]?.string ?? ""
            hashes[path] = hashes[path]?.isEmpty == true ? "" : hash
        }
        return hashes
    }

    /// İndirilen dosyayı kaynağıyla karşılaştırır: ortak bir özet varsa iki tarafın özeti (kopyanın adı farklı olabilir:
    /// "ikisini de tut"), yoksa boyutlar. Kaynağın özeti yavaş arka uçlarda sunucuda hesaplanır; dosya yeniden indirilmez.
    public func verifyFile(sourceFs: String, path: String, local: URL) async throws -> TransferVerification {
        let source = sourceFs + RemotePath.normalized(path)
        let remoteTypes = (try await call("operations/fsinfo", ["fs": .string(sourceFs)], timeout: 60)["Hashes"]?.array ?? []).compactMap(\.string)
        let localTypes = (try await call("operations/fsinfo", ["fs": .string(local.deletingLastPathComponent().path)], timeout: 60)["Hashes"]?.array ?? [])
            .compactMap(\.string)
        let preferred = RemoteItemInfo.commonHashes.filter { remoteTypes.contains($0) && localTypes.contains($0) }
        let types = preferred + remoteTypes.filter { localTypes.contains($0) && !preferred.contains($0) }
        if let type = types.first, let remoteHash = try await hashsum(source, type: type), !remoteHash.isEmpty {
            guard let localHash = try await hashsum(local.path, type: type) else { throw RPCError.invalidResponse }
            return remoteHash.lowercased() == localHash.lowercased() ? .checksumMatched(type) : .damagedFiles(1)
        }
        // Ortak özet yok (ya da sunucu bu dosya için boş bildirdi): boyutlar.
        let (_, status) = try await runJobStatus("operations/stat", [
            "fs": .string(sourceFs), "remote": .string(RemotePath.normalized(path)), "opt": [:],
        ])
        guard status.success, let size = status.output?["item"]?["Size"]?.int64 else { throw RPCError.engine(status.error ?? "") }
        let localSize = ((try? FileManager.default.attributesOfItem(atPath: local.path))?[.size] as? NSNumber)?.int64Value
        return localSize == size ? .sizesMatched : .damagedFiles(1)
    }

    /// Tek bir öğenin özeti (`operations/hashsum`; "özet  ad" satırından). Arka uç bu tür için boş verirse "".
    func hashsum(_ fs: String, type: String) async throws -> String? {
        let (_, status) = try await runJobStatus("operations/hashsum", ["fs": .string(fs), "hashType": .string(type)])
        guard status.success else { throw RPCError.engine(status.error ?? "") }
        guard let line = status.output?["hashsum"]?.array?.first?.string else { return nil }
        let hash = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        return hash
    }
}

extension TransmissionClient {
    /// Torrenti doğrular ve doğrulama bitene kadar bekler (`torrent-verify`; durum 1–2 doğrulama). Küçük bir torrent iki
    /// bakış arasında doğrulanabilir: doğrulama görülmese de birkaç saniye sonra sonuç okunur.
    /// - Returns: Eksik kalan (yeniden indirilecek) bayt; 0: bütün parçalar özetlerine uydu. nil: torrent artık yok.
    public func verifyAndWait(_ hash: String, timeout: TimeInterval = 3_600, settle: TimeInterval = 3,
                              poll: Duration = .milliseconds(200)) async throws -> Int64? {
        try await verify([hash])
        let started = Date()
        var sawChecking = false
        while Date().timeIntervalSince(started) < timeout {
            try Task.checkCancellation()
            guard let torrent = try await torrents(fields: ["hashString", "status", "leftUntilDone"], hashes: [hash]).first else { return nil }
            let status = torrent["status"]?.int ?? 0
            if status == 1 || status == 2 {
                sawChecking = true
            } else if sawChecking || Date().timeIntervalSince(started) >= settle {
                return max(0, torrent["leftUntilDone"]?.int64 ?? 0)
            }
            try await Task.sleep(for: poll)
        }
        throw RPCError.engine("verification timed out")
    }
}
