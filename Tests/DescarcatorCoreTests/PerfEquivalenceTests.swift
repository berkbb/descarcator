// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Hız için yazılan kısayolların (ASCII arama, ASCII yol anahtarı, klasör ön ekinin bir kez hesaplanması) eski hesapla aynı
/// sonucu verdiğini sabit tohumlu karışık girdilerle denetler.
@Suite struct PerfEquivalenceTests {
    struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    static func text(_ alphabet: [Character], upTo length: Int, _ generator: inout Generator) -> String {
        String((0..<Int.random(in: 0...length, using: &generator)).map { _ in alphabet.randomElement(using: &generator)! })
    }

    @Test func historySearchMatchesFoundationSearch() {
        var generator = Generator(state: 7)
        let mixed = Array("abcEFGe .-_/\tZz012é\u{301}ßİıKſ")
        let ascii = Array("abcEFGe .-_/\tZz012")
        for round in 0..<20_000 {
            let name = Self.text(round % 4 == 0 ? mixed : ascii, upTo: 14, &generator)
            let host = round % 2 == 0 ? Self.text(round % 4 == 0 ? mixed : ascii, upTo: 8, &generator) : nil
            var query = Self.text(round % 8 == 0 ? mixed : ascii, upTo: 4, &generator)
            if query.isEmpty { query = "e" }
            let entry = TransferHistoryEntry(transferID: "aria2:x", name: name, kind: .link, result: .completed,
                                             startedAt: Date(timeIntervalSince1970: 0), endedAt: Date(timeIntervalSince1970: 1), host: host)
            let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
            let expected = name.range(of: query, options: options) != nil || host?.range(of: query, options: options) != nil
            #expect(TransferHistory.matches(entry, query: query) == expected, "\(name.debugDescription) \(host.debugDescription) \(query.debugDescription)")
        }
    }

    @Test func sandboxRuleMatchingKeepsTheOldKeyBehaviour() {
        func oldKey(_ path: String) -> String {
            var trimmed = path
            while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
            return trimmed.decomposedStringWithCanonicalMapping
        }
        var generator = Generator(state: 11)
        let alphabet = Array("/abAB.-é\u{301}\r\n ")
        for _ in 0..<5_000 {
            let path = Self.text(alphabet, upTo: 12, &generator)
            let own = Self.text(alphabet, upTo: 8, &generator)
            #expect(EngineSandbox.key(path) == oldKey(path))
            let target = oldKey(path), base = oldKey(own)
            #expect(EngineSandbox.Rule.subpath(own).matches(path) == (base == "/" || target == base || target.hasPrefix(base + "/")))
            #expect(EngineSandbox.Rule.literal(own).matches(path) == (target == base))
            #expect(EngineSandbox.Rule.prefix(own).matches(path) == target.hasPrefix(base))
            #expect(EngineSandbox.Rule.hiddenItems(in: own).matches(path) == target.hasPrefix(base + "/."))
        }
    }

    @Test func aria2FilePathsAreRelativeToTheStandardizedFolder() throws {
        for directory in ["/Users/x/Down", "/Users/x/Down/", "/tmp/a/../b", "/Users/é/Down"] {
            let prefix = URL(fileURLWithPath: directory, isDirectory: true).standardizedFileURL.path + "/"
            let inside = prefix + "dir/file.bin", outside = "/elsewhere/file.bin"
            let status = JSONValue.object([
                "gid": "abc", "status": "active", "dir": .string(directory),
                "files": .array([inside, outside].map { .object(["path": .string($0), "length": "1"]) }),
            ])
            let files = try #require(Aria2Mapper.transfer(from: status)).files
            #expect(files.map(\.path) == ["dir/file.bin", outside])
        }
    }
}
