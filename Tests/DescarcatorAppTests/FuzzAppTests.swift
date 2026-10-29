// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 135, uygulama tarafı: başka uygulamaların girdisi uygulamanın kendi yolundan (Hizmetler menüsünün işleyicisi,
/// testin kendi adlı panosuyla; genel panoya hiç dokunulmaz; `descarcator:` adresleri `AppModel.open` ile) yalnızca Bağlantı
/// Ekle sayfasını doldurur: hiçbir aktarım eklenmez ya da başlatılmaz, sayfa en çok `LinkClassifier.maxLinks` bağlantı
/// tutar ve her satırı yeniden denetlenince aynı kalır (AGENTS değişmez 16). Özet alanının iletisi her dilde dolu ve
/// biçimlendirilmiştir. Tohum, çekirdek testlerinin ana tohumuyla aynıdır (`DESCARCATOR_FUZZ_SEED`, `DESCARCATOR_FUZZ_SCALE`).
@Suite(.serialized) @MainActor struct FuzzAppTests {
    /// Çekirdek testlerinin `FuzzRun`'ının uygulama hedefindeki kısa eşi (test hedefleri birbirine bağlanamaz).
    struct Run {
        let test: String
        let master: UInt64
        let seed: UInt64
        var state: UInt64
        var iteration = 0
        var failures = 0

        init(_ test: String, offset: UInt64) {
            self.test = test
            let environment = ProcessInfo.processInfo.environment["DESCARCATOR_FUZZ_SEED"] ?? ""
            let parsed = environment.lowercased().hasPrefix("0x") ? UInt64(environment.dropFirst(2).replacingOccurrences(of: "_", with: ""), radix: 16)
                : UInt64(environment)
            master = parsed ?? 0x0135_DE5C_A2CA_7012
            seed = master &+ offset
            state = seed
        }

        static var scale: Int { max(1, min(1_000, Int(ProcessInfo.processInfo.environment["DESCARCATOR_FUZZ_SCALE"] ?? "") ?? 1)) }

        mutating func next() -> UInt64 {
            state = state &+ 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        mutating func below(_ bound: Int) -> Int { bound <= 1 ? 0 : Int(next() % UInt64(bound)) }
        mutating func pick<T>(_ items: [T]) -> T { items[below(items.count)] }
        mutating func spliced(_ tokens: [String], maxParts: Int) -> String { (0..<below(maxParts + 1)).map { _ in pick(tokens) }.joined() }

        /// Her 10 yinelemede ana aktöre yol verir: tam takımda ana aktörde bekleyen canlı testlerin `waitUntil` süreleri duvar
        /// saatiyle ölçülür, eşzamanlı bir döngü onu onlarca saniye tutarsa onlar zaman aşımına uğrar. Yol verilince
        /// işleyicilerin başlattığı görevler de döngü sürerken çalışır ve denetimler onların etkisini de görür.
        @MainActor mutating func loop(_ count: Int, _ body: (inout Run) -> Void) async {
            for index in 1...(count * Self.scale) where failures < 20 {
                iteration = index
                state = seed ^ (UInt64(index) &* 0xD1B5_4A32_D192_ED03)
                body(&self)
                if index % 10 == 0 { await Task.yield() }
            }
        }

        mutating func check(_ condition: Bool, _ detail: @autoclosure () -> String, sourceLocation: SourceLocation = #_sourceLocation) {
            guard !condition else { return }
            failures += 1
            guard failures <= 20 else { return }
            Issue.record(Comment(rawValue: String(format: "seed 0x%016llX, iteration %d; reproduce: DESCARCATOR_FUZZ_SEED=0x%016llX swift test --filter %@ — ",
                                                  seed, iteration, master, test) + detail()), sourceLocation: sourceLocation)
        }
    }

    static let servicesTest = "otherAppsOnlyEverFillTheAddLinksSheet"
    static let tokens = ["https://", "http://", "ftp://", "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567", "javascript:x",
                         "file:///etc/hosts", "a.example", "/x.iso", "?a=1", "#f", "u:p@", " ", "\n", "\t", "(", ")", "<", ">", "\"", "'",
                         "\u{202E}", "\u{0000}", "%E2%80%AE", "аррӏе.com", "…", ",", "."]

    /// Hizmetler menüsü ve tarayıcı eklentisi: panoya rastgele düz metin, adres, HTML ve RTF (bazen UTF-16, bazen bozuk)
    /// konur, işleyici çağrılır, arada rastgele `descarcator:` adresleri açılır; sayfa yalnızca dolar, hiçbir şey eklenmez.
    @Test func otherAppsOnlyEverFillTheAddLinksSheet() async throws {
        var run = Run(Self.servicesTest, offset: 210)
        let suite = "DescarcatorFuzz-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let root = DownloadTrash.resolved(FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.downloadDirectory = root.appendingPathComponent("Downloads", isDirectory: true)
        let model = AppModel(settings: settings, supportDirectory: root.appendingPathComponent("support", isDirectory: true),
                             keychain: RcloneKeychain(keychain: root.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        model.activateApp = {}
        model.registerWindowOpener {}
        model.markLaunchedForPreview()
        _ = NSApplication.shared
        let provider = FinderServiceProvider(model: { model })
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.babadogantech.descarcator.tests.fuzz.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        var filled = 0
        await run.loop(150) { run in
            let text = run.spliced(Self.tokens, maxParts: 30)
            let item = NSPasteboardItem()
            switch run.below(5) {
            case 0: item.setString(text, forType: .string)
            case 1: item.setData(Data([0xFF, 0xFE]) + (text.data(using: .utf16LittleEndian) ?? Data()), forType: .string)
            case 2: item.setString("<a href=\"\(text)\">x</a><area href='\(run.spliced(Self.tokens, maxParts: 6))'>\(text)", forType: .html)
            case 3:
                let rtf = #"{\rtf1{\field{\*\fldinst{HYPERLINK ""# + text.replacingOccurrences(of: "\"", with: "") + #""}}{\fldrslt x}} "# + text + "}"
                item.setData(Data(rtf.utf8), forType: .rtf)
            default: item.setData(Data(text.utf8), forType: .URL)
            }
            pasteboard.clearContents()
            pasteboard.writeObjects([item])
            let message = provider.handleLinks(pasteboard)
            if run.below(4) == 0, let url = URL(string: BrowserLinkRequest.address(for: [text, run.spliced(Self.tokens, maxParts: 8)])) {
                model.open([url])
            }
            run.check(model.transfers.isEmpty && model.records.isEmpty, "a link from another app was added")
            if let request = model.addLinksRequest {
                filled += 1
                let links = LinkClassifier.classify(text: request.text)
                run.check(links.count <= LinkClassifier.maxLinks, "sheet holds \(links.count) links")
                for link in links {
                    run.check(IncomingLinks.accept(link.text) == .success(link.text), "the sheet holds \(link.text.debugDescription)")
                }
            } else {
                run.check(message != nil || model.toast != nil, "nothing filled and nothing said")
            }
            if run.below(5) == 0 { model.addLinksRequest = nil }
        }
        #expect(filled > 30, "the sheet was filled only \(filled) times: the inputs no longer reach it")
    }

    /// Özet alanının iletisi: rastgele girdilerde her dilde dolu, biçim belirteci kalmamış ve `LKey` adı değil.
    @Test func checksumMessagesAreAlwaysFilledInEveryLanguage() async throws {
        var run = Run("checksumMessagesAreAlwaysFilledInEveryLanguage", offset: 220)
        let suite = "DescarcatorFuzz-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        let digest = String(repeating: "ab", count: 32)
        let tokens = [digest, digest + digest, "md5", "sha1", "SHA256 (a.iso) = ", "  ", "\n", "x", "*", String(repeating: "c", count: 40)]
        await run.loop(300) { run in
            let text = run.spliced(tokens, maxParts: 6)
            let links = LinkClassifier.classify(text: run.pick(["", "https://a.example/a.iso", "https://a.example/a\nhttps://b.example/b", "magnet:?xt=urn:btih:\(digest.prefix(40))"]))
            let outcome = ChecksumInput.evaluate(text, links: links)
            for language in AppLanguage.allCases where language != .system {
                settings.language = language
                let message = AddLinksSheet.checksumMessage(outcome, settings: settings)
                run.check(!message.text.isEmpty && !message.text.contains("%@") && !message.text.contains("%1$") && !message.text.hasPrefix("addLinks"),
                          "\(language): \(message.text)")
                run.check(message.isProblem == outcome.blocksAdding, "problem flag")
            }
        }
    }
}
