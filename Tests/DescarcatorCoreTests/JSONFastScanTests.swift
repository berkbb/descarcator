// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// `JSONValue.scan` (`JSONValue.decode`'un hızlı yolu) için fark denetimi: tohumlu üretilen belgeler ve bozulmuş, kesilmiş
/// kopyaları için `JSONValue.decode` saf JSONDecoder yoluyla bayt bayt aynı değeri verir ya da ikisi de hata atar; hızlı
/// yol bir değer verdiğinde o değer JSONDecoder'ınkiyle aynıdır. Karşılaştırma katıdır: sayılar bit deseniyle (eksi sıfır
/// dahil), metinler ve anahtarlar UTF-8 baytlarıyla (String eşitliği kanonik eşdeğerleri eşit sayardı).
enum JSONScanDifferential {
    /// SplitMix64: hızlı, tohumlanabilir.
    struct Random: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        mutating func below(_ bound: Int) -> Int { bound <= 1 ? 0 : Int(next() % UInt64(bound)) }
        mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
        mutating func pick<T>(_ items: [T]) -> T { items[below(items.count)] }
    }

    struct Tally {
        var documents = 0
        var fast = 0
        var mismatches: [String] = []

        mutating func record(_ bytes: [UInt8]) {
            documents += 1
            let outcome = JSONScanDifferential.check(bytes)
            if outcome.fast { fast += 1 }
            if let mismatch = outcome.mismatch, mismatches.count < 20 { mismatches.append(mismatch) }
        }
    }

    // MARK: Karşılaştırma

    static func identical(_ first: JSONValue, _ second: JSONValue) -> Bool {
        switch (first, second) {
        case (.null, .null): return true
        case (.bool(let a), .bool(let b)): return a == b
        case (.number(let a), .number(let b)): return a.bitPattern == b.bitPattern
        case (.string(let a), .string(let b)): return a.utf8.elementsEqual(b.utf8)
        case (.array(let a), .array(let b)): return a.count == b.count && zip(a, b).allSatisfy { identical($0, $1) }
        case (.object(let a), .object(let b)):
            guard a.count == b.count else { return false }
            for (key, value) in a {
                guard let index = b.index(forKey: key), b[index].key.utf8.elementsEqual(key.utf8),
                      identical(value, b[index].value) else { return false }
            }
            return true
        default: return false
        }
    }

    /// `fast`: hızlı yol bir değer verdi. `mismatch`: herhangi bir fark (nil: fark yok).
    static func check(_ bytes: [UInt8]) -> (fast: Bool, mismatch: String?) {
        let data = Data(bytes)
        // Çok derin belge JSONDecoder'a hiç verilmez (test iş parçacığının yığınını taşırırdı): `decode` hata vermelidir.
        if JSONValue.nestsDeeper(than: FastJSONScanner.maxDepth, data) {
            let refused = JSONValue.scan(data) == nil && (try? JSONValue.decode(data)) == nil
            return (false, refused ? nil : "a document nested too deeply was read")
        }
        let reference = Result { try JSONDecoder().decode(JSONValue.self, from: data) }
        let scanned = JSONValue.scan(data)
        let decoded = Result { try JSONValue.decode(data) }
        let label = String(decoding: bytes.prefix(300), as: UTF8.self).debugDescription
        if let scanned {
            guard case .success(let expected) = reference else { return (true, "scan accepted, JSONDecoder threw: \(label)") }
            guard identical(scanned, expected) else { return (true, "scan differs: \(label)") }
        }
        switch (decoded, reference) {
        case (.success(let value), .success(let expected)):
            return (scanned != nil, identical(value, expected) ? nil : "decode differs: \(label)")
        case (.failure, .failure):
            // Hata metni karşılaştırılmaz: hızlı yol nil verdiğinde `decode` zaten aynı JSONDecoder çağrısını yapar, ve
            // JSONDecoder bir nesnenin anahtarlarını sözlük sırasıyla gezdiği için aynı belgede iki çağrı başka bir anahtarda
            // başka türde bir hata verebilir.
            return (scanned != nil, nil)
        default:
            return (scanned != nil, "one side threw: \(label)")
        }
    }

    // MARK: Üretici

    static let keys: [String] = [
        "a", "b", "path", "length", "", "é", "e\u{301}", "\u{212B}", "\u{C5}", "A\u{30A}", "\u{2126}", "\u{3A9}", "ı", "İ",
        "ß", "😀", "files", "gid", "K", "\u{212A}",
    ]
    static let validEscapes: [String] = [
        #"\""#, #"\\"#, #"\/"#, #"\b"#, #"\f"#, #"\n"#, #"\r"#, #"\t"#, #"\u00e9"#, #"\u00E9"#, #"\u0000"#, #"\u001f"#,
        #"\u007f"#, #"\ud83d\ude00"#, #"\uD83D\uDE00"#, #"\uDBFF\uDFFF"#, #"\ud800\udc00"#, #"\ufeff"#, #"\uFFFF"#,
        #"\uFFFE"#, #"\u0301"#, #"\u2028"#, #"\u0041"#, #"\u212b"#,
    ]
    static let invalidEscapes: [String] = [
        #"\ud83d"#, #"\ude00"#, #"\ud83d\u0041"#, #"\ud83dx"#, #"\ud83d\ud83d"#, #"\x"#, #"\u12"#, #"\U0041"#, #"\'"#,
        #"\a"#, #"\u00G0"#, #"\"#, #"\ud83d\"#,
    ]
    static let rawPieces: [String] = [
        "abc", "/Users/x/Down loads/", "file.bin", " ", "é", "e\u{301}", "\u{2126}", "\u{3A9}", "ß", "😀", "\u{FEFF}",
        "\u{2028}", "\u{7F}", "ı", "\u{212A}", "\u{17F}", "Ω\u{301}\u{327}", "中文", "\u{10FFFF}",
    ]
    static let invalidRaw: [[UInt8]] = [
        [0xFF], [0xC3], [0xED, 0xA0, 0x80], [0xC0, 0x80], [0x01], [0x1F], [0x0A], [0xF4, 0x90, 0x80, 0x80], [0xE2, 0x82],
        [0x80], [0xF0, 0x9F, 0x98],
    ]
    static let trickyNumbers: [String] = [
        "0", "-0", "0.0", "-0.0", "0.00", "0e5", "0E5", "0e+5", "0e-5", "-0e5", "-0e-0", "0.0e5", "-0.0e-5", "0.000e-400",
        "1e400", "-1e400", "1e-400", "-1e-400", "4.9e-324", "5e-324", "2.4e-324", "2.5e-324", "2.2250738585072014e-308",
        "2.2250738585072011e-308", "1.7976931348623157e308", "1.7976931348623158e308", "1.7976931348623159e308",
        "9007199254740992", "9007199254740993", "9007199254740993.0", "18446744073709551616", "-9223372036854775809",
        "0.30000000000000004", "0.1", "0.2", "123456789012345678901234567890", "999999999999999", "9999999999999999",
        "1e22", "1e23", "1E22", "1e+22", "1e-22", "1e-23", "123456789012345e7", "123456789012345e8", "0.4567", "-1",
        "1.5e9", "100e-2", "1e05", "1e-0005", "1.0e-0", "3.141592653589793238462643383279", "1e300", "1e-300", "1e301",
        "1e-301", "8.98846567431158e307", "01", "-01", "1.", ".5", "+1", "1e", "1e+", "-", "--1", "1.5.3", "0x10",
        "Infinity", "-Infinity", "NaN", "1ee5", "1e5e5", "00", "-.5", "1_000", "١",
    ]

    static func appendWhitespace(_ random: inout Random, into bytes: inout [UInt8]) {
        guard random.chance(30) else { return }
        for _ in 0..<(1 + random.below(3)) {
            if random.chance(2) {
                bytes += random.pick([[0x0B], [0x0C], [0xC2, 0xA0], [0x00]])
            } else {
                bytes.append(random.pick([0x20, 0x09, 0x0A, 0x0D, 0x20]))
            }
        }
    }

    static func appendDigits(_ count: Int, firstNonZero: Bool, _ random: inout Random, into bytes: inout [UInt8]) {
        for position in 0..<count {
            let digit = position == 0 && firstNonZero ? 1 + random.below(9) : random.below(10)
            bytes.append(UInt8(ascii: "0") + UInt8(digit))
        }
    }

    static func appendNumber(_ random: inout Random, into bytes: inout [UInt8]) {
        switch random.below(100) {
        case 0..<25:
            bytes += Array(random.pick(trickyNumbers).utf8)
        case 25..<45:
            if random.chance(30) { bytes.append(UInt8(ascii: "-")) }
            if random.chance(10) {
                bytes.append(UInt8(ascii: "0"))
            } else {
                appendDigits(1 + random.below(random.chance(80) ? 16 : 25), firstNonZero: true, &random, into: &bytes)
            }
        case 45..<75:
            if random.chance(30) { bytes.append(UInt8(ascii: "-")) }
            if random.chance(40) {
                bytes.append(UInt8(ascii: "0"))
            } else {
                appendDigits(1 + random.below(10), firstNonZero: true, &random, into: &bytes)
            }
            if random.chance(80) {
                bytes.append(UInt8(ascii: "."))
                if random.chance(20) { appendDigits(random.below(25), firstNonZero: false, &random, into: &bytes) }
                appendDigits(1 + random.below(random.chance(70) ? 8 : 25), firstNonZero: false, &random, into: &bytes)
            }
            if random.chance(40) {
                bytes.append(random.pick([UInt8(ascii: "e"), UInt8(ascii: "E")]))
                if random.chance(60) { bytes.append(random.pick([UInt8(ascii: "+"), UInt8(ascii: "-")])) }
                if random.chance(10) { bytes.append(UInt8(ascii: "0")) }
                let exponent = random.chance(70) ? random.below(30) : random.below(420)
                bytes += Array(String(exponent).utf8)
            }
        case 75..<83:
            // Rastgele bit desenleri: çok uzun ondalıklar, alt normal değerler, "inf", "nan" (geçersiz JSON).
            bytes += Array(String(Double(bitPattern: random.next())).utf8)
        case 83..<92:
            appendMidpoint(&random, into: &bytes)
        default:
            // Motorların yazdığı türden kısa ondalıklar ve en kısa gidiş dönüş yazımları ("0.30000000000000004").
            let value = Double(random.below(1_000_000)) / Double(random.pick([1, 10, 100, 1000, 10000, 3, 7]))
            bytes += Array(((random.chance(30) ? "-" : "") + String(value)).utf8)
        }
    }

    /// İki komşu Double'ın tam ortası ya da bir birim yanı (eşitlikte çifte yuvarlama): doğru yuvarlamanın en zor girdileri.
    /// 54 bitlik tek sayı × 2^k (tam sayı, en çok 39 rakam) ya da ÷ 2^j (j ≤ 31; ondalık açılımı en çok 40 rakam).
    static func appendMidpoint(_ random: inout Random, into bytes: inout [UInt8]) {
        let odd = UInt128((UInt64(1) << 53) | (random.next() & ((UInt64(1) << 53) - 1)) | 1)
        var digits: String
        if random.chance(50) {
            var value = odd << UInt128(random.below(74))
            if random.chance(30) { value = random.chance(50) ? value + 1 : value - 1 }
            digits = String(value)
        } else {
            let places = 1 + random.below(31)
            var power: UInt128 = 1
            for _ in 0..<places { power *= 5 }
            var value = odd * power
            if random.chance(30) { value = random.chance(50) ? value + 1 : value - 1 }
            digits = String(value)
            if digits.count <= places { digits = String(repeating: "0", count: places - digits.count + 1) + digits }
            digits.insert(".", at: digits.index(digits.endIndex, offsetBy: -places))
        }
        if random.chance(30) { digits = "-" + digits }
        bytes += Array(digits.utf8)
    }

    static func appendString(_ text: String, escapingSometimes random: inout Random, into bytes: inout [UInt8]) {
        bytes.append(UInt8(ascii: "\""))
        let escapeAll = random.chance(20)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": bytes += Array(#"\""#.utf8)
            case "\\": bytes += Array(#"\\"#.utf8)
            default:
                if scalar.value < 0x20 || (escapeAll && scalar.value >= 0x80) {
                    for unit in String(scalar).utf16 { bytes += Array(String(format: random.chance(50) ? "\\u%04x" : "\\u%04X", unit).utf8) }
                } else {
                    bytes += Array(String(scalar).utf8)
                }
            }
        }
        bytes.append(UInt8(ascii: "\""))
    }

    static func appendRandomString(_ random: inout Random, into bytes: inout [UInt8]) {
        bytes.append(UInt8(ascii: "\""))
        for _ in 0..<random.below(8) {
            switch random.below(100) {
            case 0..<35: bytes += Array(random.pick(rawPieces).utf8)
            case 35..<65: bytes += Array(random.pick(validEscapes).utf8)
            case 65..<70: bytes += Array(random.pick(invalidEscapes).utf8)
            case 70..<73: bytes += random.pick(invalidRaw)
            default:
                var scalar: Unicode.Scalar?
                while scalar == nil {
                    let value = random.chance(50) ? UInt32(0x20 + random.below(0x60)) : UInt32(random.below(0x11_0000))
                    scalar = Unicode.Scalar(value)
                }
                if let scalar, scalar != "\"", scalar != "\\", scalar.value >= 0x20 { bytes += Array(String(scalar).utf8) }
            }
        }
        bytes.append(UInt8(ascii: "\""))
    }

    static func appendKey(_ random: inout Random, into bytes: inout [UInt8]) {
        if random.chance(65) {
            appendString(random.pick(keys), escapingSometimes: &random, into: &bytes)
        } else {
            appendRandomString(&random, into: &bytes)
        }
    }

    static func appendValue(_ random: inout Random, depth: Int, maxDepth: Int, into bytes: inout [UInt8]) {
        if depth < maxDepth, random.chance(40) {
            let isObject = random.chance(50)
            bytes.append(isObject ? UInt8(ascii: "{") : UInt8(ascii: "["))
            appendWhitespace(&random, into: &bytes)
            let count = random.below(random.chance(90) ? 5 : 12)
            for member in 0..<count {
                if member > 0 { bytes.append(UInt8(ascii: ",")) }
                appendWhitespace(&random, into: &bytes)
                if isObject {
                    appendKey(&random, into: &bytes)
                    appendWhitespace(&random, into: &bytes)
                    bytes.append(UInt8(ascii: ":"))
                    appendWhitespace(&random, into: &bytes)
                }
                appendValue(&random, depth: depth + 1, maxDepth: maxDepth, into: &bytes)
                appendWhitespace(&random, into: &bytes)
            }
            if count > 0, random.chance(2) { bytes.append(UInt8(ascii: ",")) }
            bytes.append(isObject ? UInt8(ascii: "}") : UInt8(ascii: "]"))
            return
        }
        switch random.below(100) {
        case 0..<15: bytes += Array(random.pick(["true", "false", "null", "tru", "nul", "True"]).utf8)
        case 15..<55: appendNumber(&random, into: &bytes)
        default: appendRandomString(&random, into: &bytes)
        }
    }

    static func document(_ random: inout Random) -> [UInt8] {
        var value: [UInt8] = []
        if random.chance(2) {
            // Derin iç içe kaplar: hızlı yolun sınırının (64) iki yanı.
            let opens = (0..<(55 + random.below(20))).map { _ in random.chance(50) }
            for isObject in opens { value += Array((isObject ? "{\"k\":" : "[").utf8) }
            appendValue(&random, depth: 0, maxDepth: 1, into: &value)
            for isObject in opens.reversed() { value.append(isObject ? UInt8(ascii: "}") : UInt8(ascii: "]")) }
        } else {
            appendValue(&random, depth: 0, maxDepth: 1 + random.below(6), into: &value)
            // En üstte çoğunlukla kap (motor yanıtları gibi).
            if random.chance(85), value.first != UInt8(ascii: "{"), value.first != UInt8(ascii: "[") {
                let isObject = random.chance(50)
                value = Array((isObject ? "{\"k\":" : "[").utf8) + value + [isObject ? UInt8(ascii: "}") : UInt8(ascii: "]")]
            }
        }
        var bytes: [UInt8] = []
        appendWhitespace(&random, into: &bytes)
        bytes += value
        appendWhitespace(&random, into: &bytes)
        return bytes
    }

    static let interestingBytes: [UInt8] = [
        0x00, 0x22, 0x5C, 0x7B, 0x7D, 0x5B, 0x5D, 0x2C, 0x3A, 0x30, 0x31, 0x2D, 0x2B, 0x65, 0x2E, 0x75, 0x80, 0xC3, 0xFF,
        0x20, 0x09, 0x0B, 0x74, 0x6E,
    ]

    static func mutate(_ original: [UInt8], _ random: inout Random) -> [UInt8] {
        var bytes = original
        guard !bytes.isEmpty else { return [random.pick(interestingBytes)] }
        let position = random.below(bytes.count)
        let byte = random.chance(70) ? random.pick(interestingBytes) : UInt8(truncatingIfNeeded: random.next())
        switch random.below(7) {
        case 0: bytes.removeSubrange(position...)
        case 1: bytes[position] = byte
        case 2: bytes.insert(byte, at: position)
        case 3: bytes.remove(at: position)
        case 4:
            let end = min(bytes.count, position + 1 + random.below(12))
            bytes.insert(contentsOf: bytes[position..<end], at: random.below(bytes.count))
        case 5: bytes = [0xEF, 0xBB, 0xBF] + bytes
        default: bytes += random.pick([[0x20], [0x0A], [0x2C], [0x00], [0x5D], Array("x".utf8), [0x7D]])
        }
        return bytes
    }

    static func run(seed: UInt64, documents: Int, mutations: Int) -> Tally {
        var random = Random(state: seed)
        var tally = Tally()
        for _ in 0..<documents {
            let document = Self.document(&random)
            tally.record(document)
            for _ in 0..<mutations { tally.record(mutate(document, &random)) }
        }
        return tally
    }

    /// Yalnızca sayılar: `[n1, n2, …]` (bir belgede bir hatalı sayı bütün belgeyi düşürmesin diye kısa diziler).
    static func runNumbers(seed: UInt64, documents: Int) -> Tally {
        var random = Random(state: seed)
        var tally = Tally()
        for _ in 0..<documents {
            var bytes: [UInt8] = [UInt8(ascii: "[")]
            for member in 0..<(1 + random.below(3)) {
                if member > 0 { bytes.append(UInt8(ascii: ",")) }
                appendNumber(&random, into: &bytes)
            }
            bytes.append(UInt8(ascii: "]"))
            tally.record(bytes)
        }
        return tally
    }

    // MARK: Motor biçimli yanıtlar

    /// aria2 `system.multicall` yanıtı: `transfers` indirme, her birinde `filesEach` dosya (sayılar metin olarak).
    static func aria2Answer(transfers: Int, filesEach: Int) -> Data {
        let statuses: [JSONValue] = (0..<transfers).map { item in
            .object([
                "gid": .string(String(format: "%016llx", UInt64(item) &* 0x9E37_79B9)), "status": .string(item % 3 == 0 ? "active" : "waiting"),
                "totalLength": .string("\(1_000_000 + item)"), "completedLength": .string("\(item * 37)"), "uploadLength": "0",
                "downloadSpeed": .string("\(item * 11)"), "uploadSpeed": "0", "connections": .string("\(item % 16)"),
                "errorCode": "0", "errorMessage": "", "dir": "/Users/x/Downloads", "numSeeders": "0",
                "files": .array((0..<filesEach).map { file in
                    .object([
                        "index": .string("\(file + 1)"), "path": .string("/Users/x/Downloads/Klasör \(item)/dosya \(file) é.bin"),
                        "length": .string("\(1000 + file)"), "completedLength": .string("\(file)"), "selected": "true",
                        "uris": .array([.object(["uri": .string("https://example.org/files/\(item)/\(file)?a=1&b=2"), "status": "used"])]),
                    ])
                }),
            ])
        }
        let answer: JSONValue = ["id": "descarcator", "jsonrpc": "2.0", "result": .array([.array([.array(statuses)])])]
        return (try? JSONEncoder().encode(answer)) ?? Data()
    }

    /// Transmission `torrent-get` yanıtı: `transfers` torrent, her birinde `filesEach` dosya ve dosya durumu.
    static func transmissionAnswer(transfers: Int, filesEach: Int) -> Data {
        let torrents: [JSONValue] = (0..<transfers).map { item in
            var torrent: [String: JSONValue] = [
                "hashString": .string(String(format: "%040llx", UInt64(item) &* 0x9E37_79B9_7F4A)), "name": .string("Torrent \(item) — Ünïcödé"),
                "status": .number(Double(item % 7)), "error": 0, "errorString": "", "totalSize": .number(Double(1_500_000_000 + item)),
                "sizeWhenDone": .number(1.5e9), "leftUntilDone": .number(Double(item * 1000)), "percentDone": .number(Double(item % 10_000) / 10_000),
                "metadataPercentComplete": 1, "rateDownload": .number(Double(item * 13)), "rateUpload": 0, "eta": -1,
                "uploadedEver": 0, "uploadRatio": .number(Double(item % 1000) / 100), "peersConnected": 3, "peersSendingToUs": 1,
                "peersGettingFromUs": 0, "downloadDir": "/Users/x/Downloads", "addedDate": .number(1_765_000_000 + Double(item)),
                "doneDate": 0, "magnetLink": .string("magnet:?xt=urn:btih:\(item)&dn=Torrent%20\(item)"), "queuePosition": .number(Double(item)),
                "isFinished": false, "downloadedEver": .number(Double(item * 1000)), "isStalled": .bool(item % 2 == 0), "labels": ["a", "b"],
            ]
            if filesEach > 0 {
                torrent["files"] = .array((0..<filesEach).map { file in
                    .object(["name": .string("Torrent \(item)/dir\(file % 50)/file \(file).bin"), "length": .number(Double(1000 + file)),
                             "bytesCompleted": .number(Double(file))])
                })
                torrent["fileStats"] = .array((0..<filesEach).map { file in
                    .object(["wanted": .bool(file % 5 != 0), "priority": .number(Double(file % 3 - 1)), "bytesCompleted": .number(Double(file))])
                })
            }
            return .object(torrent)
        }
        let answer: JSONValue = ["arguments": ["torrents": .array(torrents)], "result": "success", "tag": 7]
        return (try? JSONEncoder().encode(answer)) ?? Data()
    }
}

// MARK: - Testler

@Suite struct JSONFastScanTests {
    @Test func generatedDocumentsDecodeExactlyLikeJSONDecoder() {
        let tally = JSONScanDifferential.run(seed: 0x0135_DE5C_A2CA_7012 &+ 260, documents: 3_000, mutations: 4)
        #expect(tally.mismatches.isEmpty, "\(tally.mismatches)")
        #expect(tally.documents == 15_000)
        // Üretici hızlı yolu da gerçekten gezer (yalnızca eski yola düşen belgeler bir şey kanıtlamazdı).
        #expect(tally.fast > 1_500, "fast path taken \(tally.fast) of \(tally.documents)")
    }

    @Test func generatedNumbersDecodeExactlyLikeJSONDecoder() {
        let tally = JSONScanDifferential.runNumbers(seed: 0x0135_DE5C_A2CA_7012 &+ 270, documents: 15_000)
        #expect(tally.mismatches.isEmpty, "\(tally.mismatches)")
        #expect(tally.fast > 6_000, "fast path taken \(tally.fast) of \(tally.documents)")
    }

    @Test func fixedEdgeCasesDecodeExactlyLikeJSONDecoder() {
        var cases: [String] = [
            "", " ", "{}", "[]", " [ ] ", "{\"a\":1,\"a\":2}", #"{"\u00e9":1,"e\u0301":2}"#, #"{"e\u0301":2,"\u00e9":1}"#,
            "{\"\u{212B}\":1,\"\u{C5}\":2}", #"["\ud83d\ude00"]"#, #"["\ud83d"]"#, #"["\ude00"]"#, #"["\ud83d\u0041"]"#,
            #"["\u0000"]"#, "[\"\u{1F}\"]", "[\"a\u{7F}b\"]", "[1]\u{0B}", "\u{0C}[1]", "[1] x", "[1],", "[01]", "[1.]", "[.5]",
            "[0e5]", "[-0e5]", "[0e+5]", "[-0]", "[-0.0]", "[1e400]", "[1e-400]", "[4.9e-324]", "5", "\"x\"", "true", "null",
            "[1,0,true,false,null]", "{\"a\":{\"b\":[1,2,{\"c\":null}]}}", "[1,]", "{\"a\":1,}", "[1 2]", "{\"a\"}", "[tru]",
            "[\"\\u00\"]", "[\"\\x\"]", "{\"\":1}", "[\"\\/\\b\\f\\n\\r\\t\\\"\\\\\"]",
        ]
        for depth in [63, 64, 65, 511, 512, 513, 200_000] {
            cases.append(String(repeating: "[", count: depth) + String(repeating: "]", count: depth))
        }
        var tally = JSONScanDifferential.Tally()
        for text in cases { tally.record(Array(text.utf8)) }
        for bytes: [UInt8] in [[0xEF, 0xBB, 0xBF] + Array("[1]".utf8), Array("[\"".utf8) + [0xC3, 0x28] + Array("\"]".utf8),
                               Array("[\"".utf8) + [0xED, 0xA0, 0x80] + Array("\"]".utf8), Array("[1]".utf8) + [0x00]] {
            tally.record(bytes)
        }
        #expect(tally.mismatches.isEmpty, "\(tally.mismatches)")
    }

    /// Motor yanıtları her zaman hızlı yoldan geçer ve JSONDecoder'ınkiyle aynı değeri verir.
    @Test func engineAnswersTakeTheFastPath() throws {
        let payloads = [
            JSONScanDifferential.aria2Answer(transfers: 50, filesEach: 1), JSONScanDifferential.aria2Answer(transfers: 2, filesEach: 300),
            JSONScanDifferential.transmissionAnswer(transfers: 50, filesEach: 0),
            JSONScanDifferential.transmissionAnswer(transfers: 2, filesEach: 300),
            Data(#"{"jsonrpc":"2.0","id":"x","result":{"downloadSpeed":"0","numActive":"1","numWaiting":"0","numStopped":"2"}}"#.utf8),
            Data(#"{"arguments":{"torrents":[{"hashString":"ab","percentDone":0.4567,"uploadRatio":-1,"eta":-2,"name":"Klas\u00f6r \/ \"x\""}]},"result":"success"}"#.utf8),
            Data(#"{"bytes":1234,"speed":1234567.8901234567,"transferring":[{"name":"a/b.bin","percentage":45}],"elapsedTime":12.000000001}"#.utf8),
        ]
        for payload in payloads {
            let scanned = try #require(JSONValue.scan(payload))
            let expected = try JSONDecoder().decode(JSONValue.self, from: payload)
            #expect(JSONScanDifferential.identical(scanned, expected))
            let decoded = try JSONValue.decode(payload)
            #expect(JSONScanDifferential.identical(decoded, expected))
        }
    }
}
