// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Son açılan bağlantılar ve klasörler (madde 52).
@Suite struct ConnectionHistoryTests {
    @Test func connectionHistoryRecordsDeduplicatesAndCaps() {
        var history = ConnectionHistory()
        let start = Date(timeIntervalSince1970: 1_792_900_000)
        history.record(remote: "babadogan2", path: "public_html/", at: start)
        history.record(remote: "test1-omnedrive", path: "", at: start.addingTimeInterval(10))
        history.record(remote: "babadogan2", path: "/public_html", at: start.addingTimeInterval(20))
        #expect(history.entries.map(\.remote) == ["babadogan2", "test1-omnedrive"])
        #expect(history.entries[0].path == "public_html" && history.entries[0].opened == start.addingTimeInterval(20))
        for index in 0..<30 { history.record(remote: "r", path: "klasör \(index)", at: start.addingTimeInterval(Double(100 + index))) }
        #expect(history.entries.count == ConnectionHistory.limit)
        #expect(history.entries.first?.path == "klasör 29")
        history.rename("r", to: "yeni")
        #expect(history.entries.allSatisfy { $0.remote == "yeni" })
        history.removeRemote("yeni")
        #expect(history.entries.isEmpty)
    }

    /// Ayarlardaki geçmiş: yeni biçim geri okunur; eksik, bozuk ve yinelenen girişler atlanır (eski sürümlerin ayarları).
    @Test func connectionHistoryReadsStoredAndBrokenValues() {
        var history = ConnectionHistory()
        history.record(remote: "a", path: "x/y", at: Date(timeIntervalSince1970: 1_000))
        history.record(remote: "b", path: "", at: Date(timeIntervalSince1970: 2_000))
        #expect(ConnectionHistory(propertyList: history.propertyList as Any) == history)
        let stored: [Any] = [
            ["remote": "a", "path": "x", "opened": "100"],
            ["remote": "a", "path": "x/", "opened": "50"],
            ["path": "kayıp"],
            "bozuk",
            ["remote": "", "path": "y"],
            ["remote": "c", "opened": 3.5],
        ]
        let read = ConnectionHistory(propertyList: stored)
        #expect(read.entries.map(\.id) == ["a\u{0}x", "c\u{0}"])
        #expect(read.entries[1].opened == Date(timeIntervalSince1970: 3.5))
        #expect(ConnectionHistory(propertyList: nil).entries.isEmpty)
        #expect(ConnectionHistory(propertyList: "eski").entries.isEmpty)
    }
}
