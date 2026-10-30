// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

// MARK: - Tohumlu bulanıklık testlerinin ortak parçaları (madde 135)

/// Tek ana tohum ve her teste sabit bir kaydırma (`math_rules.md`): bir testin girdileri öbür testlerin yineleme sayısından
/// bağımsızdır, bir hata tohumu ve yineleme numarasıyla aynen yeniden üretilir.
///
/// Başka bir tohumla ya da daha uzun çalıştırmak için (çıktıdaki "reproduce" satırı aynısını söyler):
/// `DESCARCATOR_FUZZ_SEED=0x5EED DESCARCATOR_FUZZ_SCALE=10 swift test --filter Fuzz`.
enum FuzzSeed {
    /// Varsayılan ana tohum (madde numarası ve "Descarcator").
    static let defaultMaster: UInt64 = 0x0135_DE5C_A2CA_7012

    static let master: UInt64 = parse(ProcessInfo.processInfo.environment["DESCARCATOR_FUZZ_SEED"]) ?? defaultMaster

    /// Yineleme çarpanı (1…1 000; varsayılan 1: tam paket koşusuna en çok ~60 sn ekler).
    static let scale: Int = max(1, min(1_000, Int(ProcessInfo.processInfo.environment["DESCARCATOR_FUZZ_SCALE"] ?? "") ?? 1))

    static func iterations(_ base: Int) -> Int { base * scale }

    /// "0x1F", "31" ya da boş.
    static func parse(_ text: String?) -> UInt64? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        if text.lowercased().hasPrefix("0x") { return UInt64(text.dropFirst(2).replacingOccurrences(of: "_", with: ""), radix: 16) }
        return UInt64(text)
    }
}

/// Testlerin sabit kaydırmaları (+10 adımlarla; yeni test yeni bir sayı alır, eskiler değişmez).
enum FuzzOffset: UInt64 {
    case torrentDifferential = 10
    case torrentInvariants = 20
    case bencodeBombs = 30
    case metalink = 40
    case linkClassifier = 50
    case checksum = 60
    case incomingText = 70
    case incomingHTML = 80
    case incomingRich = 90
    case browserRequest = 100
    case json = 110
    case aria2 = 120
    case transmission = 130
    case rclone = 140
    case addressMask = 150
    case logScrubber = 160
    case lineSplitter = 170
    case mountTable = 180
    case persistence = 190
    case textInputs = 200
    case servicesPasteboard = 210
    case addLinksSheet = 220
    /// Madde 89, uygulama tarafı (`QuickLookPanelTests`): aktarım listesi, tarayıcı ve tarayıcının sahte indirme süreleri.
    case quickLookTransfers = 230
    case quickLookBrowser = 240
    case quickLookBrowserFetches = 245
}

/// SplitMix64: hızlı, tohumlanabilir; `Int.random`/`Date` kullanılmaz.
struct FuzzRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &self) }
    mutating func below(_ bound: Int) -> Int { bound <= 1 ? 0 : Int.random(in: 0..<bound, using: &self) }
    mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
    mutating func pick<T>(_ items: [T]) -> T { items[below(items.count)] }
    mutating func byte() -> UInt8 { UInt8(truncatingIfNeeded: next()) }
    mutating func bytes(_ count: Int) -> [UInt8] { (0..<count).map { _ in byte() } }

    /// Çoğu ASCII (denetim karakterleri dahil), sonra BMP (birleşenler, yön karakterleri), sonra ek düzlemler.
    mutating func scalar() -> Unicode.Scalar {
        while true {
            let pick = below(100)
            let value: UInt32 = if pick < 45 {
                UInt32(below(0x80))
            } else if pick < 55 {
                UInt32(pick < 50 ? 0x200B + below(0x10) : 0x2066 + below(4))
            } else if pick < 80 {
                UInt32(0x80 + below(0xFF80))
            } else {
                UInt32(0x1_0000 + below(0x10_0000))
            }
            if (0xD800...0xDFFF).contains(value) { continue }
            if let scalar = Unicode.Scalar(value) { return scalar }
        }
    }

    mutating func unicode(maxLength: Int) -> String {
        var scalars = String.UnicodeScalarView()
        for _ in 0..<below(maxLength + 1) { scalars.append(scalar()) }
        return String(scalars)
    }

    /// Belirteçlerden ve rastgele parçalardan dilbilgisine yakın metin: saf rastgele metinden çok daha fazla dal gezer.
    mutating func spliced(_ tokens: [String], maxParts: Int, noise: Int = 25) -> String {
        var text = ""
        for _ in 0..<below(maxParts + 1) {
            text += chance(noise) ? unicode(maxLength: 6) : pick(tokens)
        }
        return text
    }

    /// Harf ve rakamlardan bir gizli değer (en az bir rakam ve bir harf; günlük kurallarının "gizli değer" biçimi).
    mutating func token(length: Int = 20) -> String {
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")
        let digits = Array("23456789")
        var characters = (0..<max(2, length) - 2).map { _ in chance(30) ? pick(digits) : pick(letters) }
        characters.insert(pick(digits), at: below(characters.count + 1))
        characters.insert(pick(letters), at: below(characters.count + 1))
        return String(characters)
    }

    /// Bayt düzeyinde bozma: değiştir, ekle, sil, parça yinele, kes, başka örnekten parça ekle, takas, sayı ve uzunluk bombası.
    mutating func mutate(_ input: [UInt8], alphabet: [UInt8], donors: [[UInt8]] = [], bombs: [[UInt8]] = [], operations: Int) -> [UInt8] {
        var bytes = input
        for _ in 0..<max(1, operations) {
            let position = below(bytes.count + 1)
            switch below(10) {
            case 0 where position < bytes.count: bytes[position] = pick(alphabet)
            case 1: bytes.insert(pick(alphabet), at: position)
            case 2 where position < bytes.count: bytes.remove(at: position)
            case 3 where !bytes.isEmpty:
                let start = below(bytes.count)
                let chunk = Array(bytes[start..<min(bytes.count, start + 1 + below(16))])
                bytes.insert(contentsOf: chunk, at: below(bytes.count + 1))
            case 4 where bytes.count > 1: bytes.removeLast(below(bytes.count / 2 + 1))
            case 5 where !donors.isEmpty:
                let donor = pick(donors)
                guard !donor.isEmpty else { continue }
                let start = below(donor.count)
                bytes.insert(contentsOf: donor[start..<min(donor.count, start + 1 + below(64))], at: position)
            case 6 where bytes.count > 1:
                let other = below(bytes.count)
                if position < bytes.count { bytes.swapAt(position, other) }
            case 7 where !bombs.isEmpty: bytes.insert(contentsOf: pick(bombs), at: position)
            case 8 where position < bytes.count: bytes[position] = byte()
            default: if position < bytes.count { bytes[position] ^= 1 << UInt8(below(8)) }
            }
        }
        return bytes
    }
}

/// Bir bulanıklık testinin koşusu: tohumu, yinelemesi ve yeniden üretme satırı (her başarısızlık iletisinde).
struct FuzzRun {
    let test: String
    let offset: FuzzOffset
    let seed: UInt64
    var random: FuzzRandom
    var iteration = 0
    /// Kaydedilen sorunlar (aynı kural her yinelemede bozulursa çıktı binlerce satırla dolmasın: ilk 20'si yazılır, döngü durur).
    private(set) var failures = 0
    static let failureLimit = 20

    init(_ test: String, _ offset: FuzzOffset) {
        self.test = test
        self.offset = offset
        seed = FuzzSeed.master &+ offset.rawValue
        random = FuzzRandom(seed: seed)
    }

    /// Her yineleme kendi üretecinden başlar: bir yinelemenin girdisi öncekilerin ne kadar rastgele sayı tükettiğine bağlı
    /// değildir (başarısızlık iletisindeki yineleme tek başına yeniden üretilebilir).
    mutating func next() {
        iteration += 1
        random = FuzzRandom(seed: seed ^ (UInt64(iteration) &* 0xD1B5_4A32_D192_ED03))
    }

    /// Yinelemeler: `count` kez (çarpanla), sorun sınırına gelince erken biter.
    mutating func loop(_ count: Int, _ body: (inout FuzzRun) throws -> Void) rethrows {
        for _ in 0..<FuzzSeed.iterations(count) where failures < Self.failureLimit {
            next()
            try body(&self)
        }
    }

    var context: String {
        String(format: "seed 0x%016llX (master 0x%016llX + offset %llu), iteration %d; reproduce: DESCARCATOR_FUZZ_SEED=0x%016llX swift test --filter %@",
               seed, FuzzSeed.master, offset.rawValue, iteration, FuzzSeed.master, test)
    }

    func comment(_ detail: @autoclosure () -> String) -> Comment { Comment(rawValue: context + " — " + detail()) }

    /// Değişmezi denetler; bozulursa tohumla ve yinelemeyle kaydeder (başarıda ileti hiç kurulmaz).
    mutating func check(_ condition: Bool, _ detail: @autoclosure () -> String, sourceLocation: SourceLocation = #_sourceLocation) {
        guard !condition else { return }
        failures += 1
        if failures <= Self.failureLimit { Issue.record(comment(detail()), sourceLocation: sourceLocation) }
    }

    /// Süreyi ölçerek çalıştırır; `limit` saniyeyi aşarsa kaydeder.
    mutating func timed<T>(_ limit: Double, _ label: @autoclosure () -> String, sourceLocation: SourceLocation = #_sourceLocation,
                           _ body: () throws -> T) rethrows -> T {
        let (value, seconds) = try fuzzElapsed(body)
        check(seconds <= limit, "\(label()) took \(String(format: "%.2f", seconds)) s (limit \(limit) s)", sourceLocation: sourceLocation)
        return value
    }
}

/// Süre sınırı: kareli ya da üstel bir yol bütün koşuyu kilitlemesin diye her çağrı ölçülür.
func fuzzElapsed<T>(_ body: () throws -> T) rethrows -> (value: T, seconds: Double) {
    let clock = ContinuousClock()
    var value: T?
    let duration = try clock.measure { value = try body() }
    let components = duration.components
    return (value!, Double(components.seconds) + Double(components.attoseconds) / 1e18)
}

/// Kısaltılmış, görünür gösterim (başarısızlık iletileri için).
func fuzzPreview(_ text: String, limit: Int = 160) -> String {
    let shown = text.count > limit ? String(text.prefix(limit)) + "…(\(text.utf8.count) bytes)" : text
    return shown.debugDescription
}

func fuzzPreview(_ bytes: [UInt8], limit: Int = 160) -> String { fuzzPreview(String(decoding: bytes, as: UTF8.self), limit: limit) }

/// Sürecin şu anki bellek ayak izi (`phys_footprint`); alt süreç testlerinde bellek sınırı için.
func fuzzFootprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? info.phys_footprint : 0
}

/// Rastgele JSON değerleri: anahtarlar gerçek yanıtların anahtarlarından seçilir (eşleyiciler alanlarına ulaşsın), değerlerin
/// türü rastgeledir (sayı yerine metin, nesne yerine dizi…), sayılar Int64'ün dışına ve kesirlere de çıkar.
enum FuzzJSON {
    static let strings = ["", " ", "0", "-1", "1e400", "18446744073709551616", "9223372036854775807", "NaN", "true", "null",
                          "active", "complete", "error", "paused", "waiting", "removed", "checking", "running", "/", "/tmp/x", "../..",
                          "a\u{202E}b", "\u{0000}", "http://127.0.0.1/a.bin", "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567",
                          "2026-10-29T10:11:12.123456789+03:00", "2026-10-29T10:11:12Z", "not a date", "ünïcödé 🚀", "%2e%2e/", "\\"]
    static let numbers: [Double] = [0, -0.0, 1, -1, 0.5, 2, 3, 4, 5, 6, 255, 1e3, 1e9, 9_007_199_254_740_992, 9.2e18, 9.3e18, 1e19, -1e19, 1e300,
                                    -1e300, 1.5e-300, 4_294_967_296, 18_446_744_073_709_551_616.0]

    static func value(_ random: inout FuzzRandom, keys: [String], depth: Int = 0) -> JSONValue {
        switch random.below(depth > 3 ? 4 : 7) {
        case 0: return .null
        case 1: return .bool(random.chance(50))
        case 2: return .number(random.chance(70) ? random.pick(numbers) : Double(Int64(bitPattern: random.next()) >> random.below(64)))
        case 3: return .string(random.chance(60) ? random.pick(strings) : random.unicode(maxLength: 24))
        case 4, 5: return object(&random, keys: keys, depth: depth + 1)
        default: return .array((0..<random.below(5)).map { _ in value(&random, keys: keys, depth: depth + 1) })
        }
    }

    static func object(_ random: inout FuzzRandom, keys: [String], depth: Int = 0) -> JSONValue {
        var object: [String: JSONValue] = [:]
        for _ in 0..<random.below(min(keys.count, 12) + 2) {
            object[random.chance(90) ? random.pick(keys) : random.unicode(maxLength: 8)] = value(&random, keys: keys, depth: depth + 1)
        }
        return .object(object)
    }
}
