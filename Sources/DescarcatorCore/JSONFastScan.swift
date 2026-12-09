// SPDX-License-Identifier: GPL-3.0-only
import Foundation

extension JSONValue {
    /// `decode(_:)`'ın hızlı yolu: UTF-8 baytlarını tek geçişte okur ve `JSONValue`'yu doğrudan kurar. Yalnızca
    /// JSONDecoder yolunun bayt bayt aynı değeri vereceği kesin olan belgeleri kabul eder; başka her durumda (bozuk ya da
    /// alışılmadık her şey) nil döner ve `decode` eski yolu çalıştırır. Hatalar ve uç durumlar böylece yapı gereği bugünkü
    /// gibi kalır; tek doğruluk kaynağı JSONDecoder yoludur (`JSONFastScanTests` farkı tohumlu girdilerle denetler).
    ///
    /// Kabul edilen alt küme: en üstte nesne ya da dizi (bayt sırası işareti yok, öncesinde ve sonrasında yalnızca JSON
    /// boşlukları), en çok `FastJSONScanner.maxDepth` iç içe kap, geçerli UTF-8 metinler (`\"`, `\\`, `\/`, `\b`, `\f`,
    /// `\n`, `\r`, `\t` ve vekil çiftleri doğru olan `\uXXXX` kaçışları), bir nesnede aynı ya da kanonik olarak eşdeğer
    /// anahtar yok, sayılar `FastJSONScanner.number()`'ın kabul ettiği biçimde.
    static func scan(_ data: Data) -> JSONValue? {
        guard !data.isEmpty else { return nil }
        return data.withUnsafeBytes { raw in
            raw.withMemoryRebound(to: UInt8.self) { bytes in
                var scanner = FastJSONScanner(bytes: bytes)
                return scanner.document()
            }
        }
    }
}

/// `JSONValue.scan`'in okuyucusu: her okumadan önce sınırı denetler, özyineleme `maxDepth` ile sınırlıdır, süre girdinin
/// boyuyla doğrusaldır.
struct FastJSONScanner {
    /// JSONDecoder'ın kendi sınırı 512 kaptır; motor yanıtları birkaç düzeydir.
    static let maxDepth = 64
    /// Uzun sayılar ancak bu kadar anlamlı rakama kadar ayrıca çevrilir; daha uzunu eski yola kalır.
    static let maxSignificantDigits = 40
    /// 10⁰…10²²: Double'da tam gösterilen kuvvetler (hızlı sayı yolu).
    static let powersOfTen: [Double] = [
        1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20,
        1e21, 1e22,
    ]

    let bytes: UnsafeBufferPointer<UInt8>
    var index = 0
    /// Kaçış içeren metinlerin ortak arabelleği (her metinde yeniden ayrılmasın diye).
    private var scratch: [UInt8] = []

    init(bytes: UnsafeBufferPointer<UInt8>) {
        self.bytes = bytes
    }

    mutating func document() -> JSONValue? {
        skipWhitespace()
        // En üstteki tek değerler ve bayt sırası işareti (JSONDecoder ikisini de kabul eder) eski yola kalır.
        guard index < bytes.count, bytes[index] == UInt8(ascii: "{") || bytes[index] == UInt8(ascii: "[") else { return nil }
        guard let value = value(depth: 1) else { return nil }
        skipWhitespace()
        return index == bytes.count ? value : nil
    }

    private mutating func skipWhitespace() {
        while index < bytes.count {
            switch bytes[index] {
            case 0x20, 0x09, 0x0A, 0x0D: index += 1
            default: return
            }
        }
    }

    private mutating func value(depth: Int) -> JSONValue? {
        guard index < bytes.count else { return nil }
        switch bytes[index] {
        case UInt8(ascii: "{"): return depth <= Self.maxDepth ? object(depth: depth) : nil
        case UInt8(ascii: "["): return depth <= Self.maxDepth ? array(depth: depth) : nil
        case UInt8(ascii: "\""): return string().map { .string($0) }
        case UInt8(ascii: "t"): return literal("true") ? .bool(true) : nil
        case UInt8(ascii: "f"): return literal("false") ? .bool(false) : nil
        case UInt8(ascii: "n"): return literal("null") ? .null : nil
        case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return number().map { .number($0) }
        default: return nil
        }
    }

    private mutating func literal(_ word: StaticString) -> Bool {
        let count = word.utf8CodeUnitCount
        guard bytes.count - index >= count else { return false }
        let expected = word.utf8Start
        for offset in 0..<count where bytes[index + offset] != expected[offset] { return false }
        index += count
        return true
    }

    private mutating func object(depth: Int) -> JSONValue? {
        index += 1
        var object: [String: JSONValue] = [:]
        skipWhitespace()
        if index < bytes.count, bytes[index] == UInt8(ascii: "}") {
            index += 1
            return .object(object)
        }
        while true {
            skipWhitespace()
            guard index < bytes.count, bytes[index] == UInt8(ascii: "\""), let key = string() else { return nil }
            skipWhitespace()
            guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { return nil }
            index += 1
            skipWhitespace()
            guard let value = value(depth: depth + 1) else { return nil }
            // Aynı ya da kanonik olarak eşdeğer (String eşitliği) anahtar: hangisinin kalacağı eski yola bırakılır.
            guard object.updateValue(value, forKey: key) == nil else { return nil }
            skipWhitespace()
            guard index < bytes.count else { return nil }
            let next = bytes[index]
            index += 1
            if next == UInt8(ascii: ",") { continue }
            return next == UInt8(ascii: "}") ? .object(object) : nil
        }
    }

    private mutating func array(depth: Int) -> JSONValue? {
        index += 1
        var array: [JSONValue] = []
        skipWhitespace()
        if index < bytes.count, bytes[index] == UInt8(ascii: "]") {
            index += 1
            return .array(array)
        }
        while true {
            skipWhitespace()
            guard let value = value(depth: depth + 1) else { return nil }
            array.append(value)
            skipWhitespace()
            guard index < bytes.count else { return nil }
            let next = bytes[index]
            index += 1
            if next == UInt8(ascii: ",") { continue }
            return next == UInt8(ascii: "]") ? .array(array) : nil
        }
    }

    /// Açılış tırnağındayken çağrılır. Denetim karakteri, geçersiz UTF-8 ya da bilinmeyen kaçış: nil.
    private mutating func string() -> String? {
        index += 1
        let start = index
        // Baytların birleşimi: 0x80'in altındaysa metin ASCII'dir, doğrulamaya gerek yoktur.
        var combined: UInt8 = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "\"") {
                let text = Self.text(UnsafeBufferPointer(rebasing: bytes[start..<index]), ascii: combined < 0x80)
                index += 1
                return text
            }
            if byte == UInt8(ascii: "\\") { return escapedString(from: start, combined: combined) }
            if byte < 0x20 { return nil }
            combined |= byte
            index += 1
        }
        return nil
    }

    /// ASCII baytlar her iki çeviride aynı metni verir; öbürleri doğrulanır (geçersiz UTF-8: nil).
    private static func text(_ utf8: UnsafeBufferPointer<UInt8>, ascii: Bool) -> String? {
        ascii ? String(decoding: utf8, as: UTF8.self) : String(validating: utf8, as: UTF8.self)
    }

    /// Kaçış içeren metin: baytlar bir arabelleğe toplanır ve sonda bir kez doğrulanır. Kaçışların ürettiği UTF-8 her zaman
    /// tam bir dizidir (öncü bayt ya da ASCII ile başlar), bu yüzden bütünü doğrulamak her ham parçayı ayrı doğrulamakla aynıdır.
    private mutating func escapedString(from start: Int, combined prefix: UInt8) -> String? {
        var buffer = scratch
        scratch = []
        defer {
            buffer.removeAll(keepingCapacity: true)
            scratch = buffer
        }
        var combined = prefix
        buffer.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[start..<index]))
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "\"") {
                index += 1
                return buffer.withUnsafeBufferPointer { Self.text($0, ascii: combined < 0x80) }
            }
            if byte < 0x20 { return nil }
            guard byte == UInt8(ascii: "\\") else {
                buffer.append(byte)
                combined |= byte
                index += 1
                continue
            }
            index += 1
            guard index < bytes.count else { return nil }
            let escape = bytes[index]
            index += 1
            switch escape {
            case UInt8(ascii: "\""): buffer.append(0x22)
            case UInt8(ascii: "\\"): buffer.append(0x5C)
            case UInt8(ascii: "/"): buffer.append(0x2F)
            case UInt8(ascii: "b"): buffer.append(0x08)
            case UInt8(ascii: "f"): buffer.append(0x0C)
            case UInt8(ascii: "n"): buffer.append(0x0A)
            case UInt8(ascii: "r"): buffer.append(0x0D)
            case UInt8(ascii: "t"): buffer.append(0x09)
            case UInt8(ascii: "u"):
                guard let unit = hexUnit() else { return nil }
                let value: UInt32
                switch unit {
                case 0xD800..<0xDC00:
                    // Yalnızca hemen ardından gelen bir alt vekille tam çift; başka her biçim eski yola kalır.
                    guard bytes.count - index >= 2, bytes[index] == UInt8(ascii: "\\"), bytes[index + 1] == UInt8(ascii: "u") else {
                        return nil
                    }
                    index += 2
                    guard let low = hexUnit(), (0xDC00..<0xE000).contains(low) else { return nil }
                    value = 0x1_0000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(low) - 0xDC00)
                case 0xDC00..<0xE000:
                    return nil
                default:
                    value = UInt32(unit)
                }
                guard let scalar = Unicode.Scalar(value) else { return nil }
                buffer.append(contentsOf: scalar.utf8)
                if value >= 0x80 { combined = 0x80 }
            default:
                return nil
            }
        }
        return nil
    }

    private mutating func hexUnit() -> UInt16? {
        guard bytes.count - index >= 4 else { return nil }
        var unit: UInt16 = 0
        for _ in 0..<4 {
            let byte = bytes[index]
            let digit: UInt8
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = byte - UInt8(ascii: "0")
            case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = byte - UInt8(ascii: "a") + 10
            case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = byte - UInt8(ascii: "A") + 10
            default: return nil
            }
            unit = unit << 4 | UInt16(digit)
            index += 1
        }
        return unit
    }

    private func isDigit(at position: Int) -> Bool {
        position < bytes.count && bytes[position] >= UInt8(ascii: "0") && bytes[position] <= UInt8(ascii: "9")
    }

    /// JSON sayı dilbilgisi `-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?`, ayrıca:
    /// - en çok 15 anlamlı rakam ve 10 tabanında üs -22…22: değer, tam gösterilen iki Double'ın tek bir IEEE işlemiyle
    ///   (çarpma ya da bölme) doğru yuvarlanmış olarak bulunur; JSONDecoder'ın `strtod`'u da doğru yuvarlar, sonuç aynıdır
    ///   (eksi sıfır dahil);
    /// - öbürleri en çok `maxSignificantDigits` anlamlı rakamla ve öncü rakamın üssü -300…300 iken (taşma, alt taşma ve
    ///   sıfıra yuvarlanma olamaz) Swift'in doğru yuvarlayan `Double(String)` çevirisiyle;
    /// - bütün rakamları sıfır olan üslü sayılar ("0e5", "-0.0e-5"): JSONDecoder bunların bir kısmını reddeder, eski yola kalır.
    private mutating func number() -> Double? {
        let start = index
        let negative = bytes[index] == UInt8(ascii: "-")
        if negative { index += 1 }
        guard isDigit(at: index) else { return nil }
        var mantissa: UInt64 = 0
        var significant = 0
        var fractionDigits = 0
        if bytes[index] == UInt8(ascii: "0") {
            index += 1
            // Öndeki sıfır ("01"): geçersiz JSON.
            if isDigit(at: index) { return nil }
        } else {
            while isDigit(at: index) {
                Self.accumulate(bytes[index], into: &mantissa, significant: &significant)
                index += 1
            }
        }
        if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
            index += 1
            guard isDigit(at: index) else { return nil }
            while isDigit(at: index) {
                Self.accumulate(bytes[index], into: &mantissa, significant: &significant)
                fractionDigits += 1
                index += 1
            }
        }
        var exponent = 0
        if index < bytes.count, bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E") {
            // Üslü sıfır ("0e5", "-0.0e-5", "0.0e5"): JSONDecoder bunların bir kısmını reddeder, eski yola kalır.
            guard significant > 0 else { return nil }
            index += 1
            var exponentNegative = false
            if index < bytes.count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") {
                exponentNegative = bytes[index] == UInt8(ascii: "-")
                index += 1
            }
            guard isDigit(at: index) else { return nil }
            while isDigit(at: index) {
                if exponent < 100_000 { exponent = exponent * 10 + Int(bytes[index] - UInt8(ascii: "0")) }
                index += 1
            }
            if exponentNegative { exponent = -exponent }
        }
        let decimalExponent = exponent - fractionDigits
        if significant <= 15, decimalExponent >= -22, decimalExponent <= 22 {
            let value = Double(mantissa)
            let scaled = decimalExponent >= 0 ? value * Self.powersOfTen[decimalExponent] : value / Self.powersOfTen[-decimalExponent]
            return negative ? -scaled : scaled
        }
        guard significant > 0, significant <= Self.maxSignificantDigits else { return nil }
        let leading = significant - 1 + decimalExponent
        guard leading >= -300, leading <= 300 else { return nil }
        let text = String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<index]), as: UTF8.self)
        guard let value = Double(text), value.isFinite, value != 0 else { return nil }
        return value
    }

    /// Öndeki sıfırlar sayılmaz; ilk 19 anlamlı rakam UInt64'e sığar (hızlı yol yalnızca ilk 15'i kullanır).
    private static func accumulate(_ byte: UInt8, into mantissa: inout UInt64, significant: inout Int) {
        let digit = UInt64(byte - UInt8(ascii: "0"))
        if significant == 0 && digit == 0 { return }
        significant += 1
        if significant <= 19 { mantissa = mantissa * 10 + digit }
    }
}
