// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import Testing
@testable import DescarcatorCore
@testable import DescarcatorShared

/// Madde 135: kullanıcıdan, başka uygulamalardan ve tarayıcıdan gelen metnin tohumlu bulanıklık testleri: bağlantı
/// sınıflandırma, Bağlantı Ekle'nin özet alanı, Hizmetler menüsünün düz metin, HTML ve RTF tarayıcıları, `descarcator:`
/// adresleri, Hızlı Bakış'ın adres maskesi, günlük arındırıcısı ve satır bölücüsü. Değişmezler: çökme ve tuzak yok, süre
/// sınırlı, çıktılar belgelenen sınırların içinde, gidiş-dönüş ve yineleme aynı sonucu verir, gizli değer hiçbir çıktıda kalmaz.
@Suite struct FuzzTextTests {
    static let hash = "0123456789abcdef0123456789abcdef01234567"

    /// Bağlantıya benzeyen metinlerin belirteçleri.
    static let linkTokens = [
        "https://", "http://", "ftp://", "HTTPS://", "magnet:?", "magnet:?xt=urn:btih:\(hash)", "&dn=Ad", "&tr=udp://t.example:1",
        "javascript:alert(1)", "file:///etc/passwd", "data:text/html,x", "mailto:a@b.example", "sftp://h/", "~/", "/Users/x/a.torrent",
        "example.com", "a.example.org", "xn--80ak6aa92e.com", "аррӏе.com", "[::1]", "127.0.0.1", ":8080", ":0", ":99999", "@", "u:p@",
        "/", "/a.iso", "/b.torrent", "/c.metalink", "/d.meta4", "?", "&", "=", "#frag", "%20", "%2F", "%00", "%E2%80%AE", "%zz", "\\",
        "(", ")", "[", "]", "{", "}", "<", ">", "\"", "'", "`", "“", "”", "«", "»", ".", ",", ";", ":", "!", "*", "…", " ", "\t", "\n",
        "\r\n", "\u{00A0}", "\u{2028}", "\u{202E}", "\u{200B}", "\u{FEFF}", "\u{0000}", "#", hash, "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567", "🚀",
    ]

    // MARK: Bağlantı sınıflandırma

    /// `LinkClassifier`: en çok `maxLinks` bağlantı, satır numaraları artar, her tür motoruyla ve kendi biçimiyle tutarlıdır;
    /// motora giden bir bağlantı yeniden sınıflandırılınca aynı türü verir.
    @Test func linkClassifierKeepsItsLimitsAndKinds() {
        var run = FuzzRun("linkClassifierKeepsItsLimitsAndKinds", .linkClassifier)
        run.loop(2_500) { run in
            let lines = (0..<run.random.below(12)).map { _ in run.random.spliced(Self.linkTokens, maxParts: 10) }
            let text = lines.joined(separator: run.random.pick(["\n", "\r\n", "\r", "\u{2028}"]))
            let links = run.timed(4, "classify") { LinkClassifier.classify(text: text) }
            run.check(links.count <= LinkClassifier.maxLinks, "count")
            run.check(zip(links, links.dropFirst()).allSatisfy { $0.line < $1.line } && links.allSatisfy { $0.line >= 1 }, "line numbers")
            for link in links {
                run.check(link.text.count <= LinkClassifier.maxLength, "length")
                switch link.kind {
                case .web, .torrentURL:
                    let url = URL(string: link.text)
                    run.check(["http", "https", "ftp"].contains(url?.scheme?.lowercased() ?? "") && url?.host?.isEmpty == false,
                              "web link \(fuzzPreview(link.text))")
                    run.check(LinkClassifier.classify(link.text)?.kind == link.kind, "reclassified \(fuzzPreview(link.text))")
                    Self.checkSpokenName(link, &run)
                case .magnet:
                    let lowered = link.text.lowercased()
                    run.check(lowered.hasPrefix("magnet:?") && (lowered.contains("xt=urn:btih:") || lowered.contains("xt=urn:btmh:")),
                              "magnet \(fuzzPreview(link.text))")
                    run.check(LinkClassifier.classify(link.text)?.kind == .magnet, "reclassified magnet")
                    Self.checkSpokenName(link, &run)
                case .torrentFile, .metalinkFile:
                    run.check(link.text.hasPrefix("/"), "local path \(fuzzPreview(link.text))")
                case .unsupported:
                    run.check(link.kind.engine == nil, "engine")
                }
            }
        }
        // Sınırlar: 1 001 satır en çok 1 000 bağlantı; çok uzun satır kısaltılarak desteklenmeyen sayılır.
        let many = (0...LinkClassifier.maxLinks).map { "https://x.example/\($0)" }.joined(separator: "\n")
        #expect(LinkClassifier.classify(text: many).count == LinkClassifier.maxLinks)
        let long = LinkClassifier.classify("https://x.example/" + String(repeating: "a", count: LinkClassifier.maxLength))
        #expect(long?.kind == .unsupported && (long?.text.count ?? 0) <= 200)
    }

    /// Kestirmelerin söylediği ad: en çok 120 karakter, gizli karakter yok, kullanıcı adı ve parola yok.
    static func checkSpokenName(_ link: ClassifiedLink, _ run: inout FuzzRun) {
        let name = ShortcutInput.displayName(of: link)
        run.check(name.count <= ShortcutInput.maxNameLength && !OpenSafety.hasDeceptiveCharacters(name), "spoken name \(fuzzPreview(name))")
        if let components = URLComponents(string: link.text), let password = components.password, password.count >= 4 {
            run.check(!name.contains(password), "spoken name shows the password")
        }
    }

    // MARK: Özet alanı

    /// Bağlantı Ekle'nin özet alanı (`ChecksumInput`): geçerli sonuç her zaman doğru uzunlukta küçük harfli onaltılıktır,
    /// her biçim (yalın, türüyle, `sha256sum` satırı, BSD satırı, SHA256SUMS dosyası) gidiş-dönüşte aynı özeti verir, özet
    /// yalnızca tek bir web bağlantısıyla geçerlidir ve 64 KiB'lık girdiler kısa sürer.
    @Test func checksumInputRoundTripsEveryFormat() throws {
        var run = FuzzRun("checksumInputRoundTripsEveryFormat", .checksum)
        let tokens = ["sha256", "SHA-256", "sha512", "sha-1", "md5", ":", "=", " = ", "(", ")", "*", "  ", " ", "\t", "\n", "\\", "./",
                      "a.iso", "dosya adı.zip", "x", String(repeating: "a", count: 64), String(repeating: "F", count: 128),
                      String(repeating: "0", count: 63), String(repeating: "b", count: 32), String(repeating: "c", count: 40), "-----BEGIN PGP"]
        func hex(_ count: Int, _ random: inout FuzzRandom) -> String {
            String((0..<count).map { _ in random.pick(Array("0123456789abcdefABCDEF")) })
        }
        run.loop(1_000) { run in
            // Rastgele metin: hiçbir zaman çökmez, geçerliyse özet doğrudur.
            let text = run.random.spliced(tokens, maxParts: 12)
            let name = run.random.chance(50) ? "a.iso" : nil
            let outcome = run.timed(4, "parse") { ChecksumInput.parse(text, fileName: name) }
            if let checksum = outcome.checksum {
                run.check(checksum.digest.count == checksum.algorithm.hexLength && checksum.digest == checksum.digest.lowercased()
                          && ExpectedChecksum.isHex(checksum.digest), "digest \(checksum.digest)")
            }
            // Gidiş-dönüş: her biçim aynı özeti verir (Swift Regex hata ayıklama derlemesinde yavaştır: her beşinci yinelemede).
            guard run.iteration % 5 == 0 else { return }
            let algorithm = run.random.pick(ExpectedChecksum.Algorithm.allCases)
            let digest = hex(algorithm.hexLength, &run.random)
            guard let expected = ExpectedChecksum(algorithm: algorithm, digest: digest) else { return run.check(false, "valid digest refused") }
            let label = algorithm == .sha256 ? run.random.pick(["sha256", "SHA256", "sha-256"]) : run.random.pick(["sha512", "SHA-512"])
            let file = run.random.pick(["a.iso", "b c.zip", "ünï.bin"])
            let lines = [digest, "  \(digest)  ", "\(label):\(digest)", "\(label)=\(digest)", "\(digest)  \(file)", "\(digest) *\(file)",
                         "\(label.uppercased()) (\(file)) = \(digest)"]
            for line in lines {
                run.check(ChecksumInput.parse(line, fileName: nil) == .valid(expected), "format \(line)")
            }
            // SHA256SUMS dosyası: adı bağlantının dosyasına düşen tek satır seçilir.
            let others = (0..<run.random.below(5)).map { "\(hex(algorithm.hexLength, &run.random))  other\($0).bin" }
            var sums = others + ["\(digest)  ./sub/\(file)"]
            sums.shuffle(using: &run.random)
            run.check(ChecksumInput.parse(sums.joined(separator: "\n"), fileName: file) == .valid(expected), "sums file")
            run.check(ChecksumInput.parse((sums + ["\(digest)  \(file)"]).joined(separator: "\n"), fileName: file) == .invalid(.ambiguous),
                      "duplicate lines are ambiguous")
            // Bağlantılarla: yalnızca tek bir web bağlantısı.
            let web = LinkClassifier.classify(text: "https://x.example/\(file.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "a")")
            run.check(ChecksumInput.evaluate(digest, links: web) == .valid(expected), "one link")
            let two = LinkClassifier.classify(text: "https://x.example/a\nhttps://y.example/b")
            run.check(ChecksumInput.evaluate(digest, links: two) == .invalid(.needsOneLink), "two links")
            // Kayıt gidiş-dönüşü; bozuk kayıt okunmaz.
            let encoded = try? JSONEncoder().encode(expected)
            run.check(encoded.flatMap { try? JSONDecoder().decode(ExpectedChecksum.self, from: $0) } == expected, "codable")
            let broken = Data(#"{"algorithm":"\#(run.random.pick(["sha-256", "md5", "x"]))","digest":"\#(run.random.spliced(tokens, maxParts: 3))"}"#.utf8)
            if let decoded = try? JSONDecoder().decode(ExpectedChecksum.self, from: broken) {
                run.check(decoded.digest.count == decoded.algorithm.hexLength, "decoded broken record")
            }
        }
        // En uzun girdiler: tek satırlık 64 KiB, binlerce satırlık bir dosya, sınırın hemen üstü.
        for text in [String(repeating: "a", count: ChecksumInput.maxLength), String(repeating: "sha256 (", count: ChecksumInput.maxLength / 8),
                     String(repeating: "\(String(repeating: "a", count: 64))  f.bin\n", count: ChecksumInput.maxLength / 72),
                     String(repeating: "a", count: ChecksumInput.maxLength + 1)] {
            let (outcome, seconds) = fuzzElapsed { ChecksumInput.parse(text, fileName: "f.bin") }
            #expect(seconds < 5, run.comment("\(text.utf8.count) bytes took \(seconds) s"))
            #expect(outcome.blocksAdding || outcome == .empty, run.comment("long input accepted"))
        }
    }

    // MARK: Hizmetler menüsü: düz metin

    /// Düz metindeki adaylar ve onların denetimi: aday sayısı sınırlı, her aday bir şemayla başlar ve ayırıcı içermez;
    /// alınan bağlantılar yinelenmez, kendileri yeniden denetlenince aynı kalır, kullanıcı adı, gizli karakter ya da yüzde
    /// kodlu sunucu taşımaz; açık sayfaya ekleme yazılanı korur.
    @Test func servicesTextYieldsOnlySafeUniqueLinks() {
        var run = FuzzRun("servicesTextYieldsOnlySafeUniqueLinks", .incomingText)
        let prefixes = ["https://", "http://", "ftp://", "magnet:?"]
        run.loop(1_500) { run in
            // Bazen uzun tek tip metin: kapanış ayraçları 30 000'e kadar (kareli kırpma onda saniyeler sürüyordu), adresler 3 000'e
            // kadar (her biri bir aday ve denetim).
            let unit = run.random.pick(["https://a.example/", ")", "]", "https://", "x", " "])
            let text = run.random.chance(3)
                ? "https://b.example/c" + String(repeating: unit, count: 1 + run.random.below(unit.count == 1 ? 30_000 : 3_000))
                : run.random.spliced(Self.linkTokens, maxParts: 60)
            let candidates = run.timed(6, "candidates \(text.utf8.count) bytes") { IncomingLinks.candidates(inText: text) }
            let batch = IncomingLinks.batch(candidates)
            run.check(candidates.count <= IncomingLinks.maxCandidates, "candidate count")
            for candidate in candidates {
                // Karakterlerle değil skalerlerle: "/" ardından gelen birleşen işaretle tek karakter olur.
                let lowered = candidate.lowercased()
                run.check(prefixes.contains { lowered.unicodeScalars.starts(with: $0.unicodeScalars) }, "candidate \(fuzzPreview(candidate))")
                run.check(!candidate.unicodeScalars.contains { IncomingLinks.isTextSeparator($0) }, "separator in \(fuzzPreview(candidate))")
                run.check(!IncomingLinks.trailingPunctuation.contains(candidate.unicodeScalars.last ?? "a"), "punctuation at the end")
            }
            Self.checkBatch(batch, from: candidates, &run)
            // Açık sayfaya ekleme: yazılan metin başta kalır, sınır aşılmaz.
            let typed = run.random.spliced(Self.linkTokens, maxParts: 8)
            let appended = IncomingLinks.appending(batch.links, to: typed)
            run.check(appended.text.hasPrefix(typed) && appended.added + appended.overLimit <= batch.links.count, "appending")
            run.check(LinkClassifier.classify(text: appended.text).count <= LinkClassifier.maxLinks, "appended over the limit")
            _ = IncomingLinks.arrivedLines(since: typed, in: appended.text)
        }
    }

    /// Bir toplu gelişin kuralları (düz metin, HTML, RTF ve tarayıcı adresi için aynı).
    static func checkBatch(_ batch: IncomingLinks.Batch, from candidates: [String], _ run: inout FuzzRun) {
        run.check(batch.links.count <= LinkClassifier.maxLinks && batch.links.count + batch.refused + batch.overLimit <= candidates.count,
                  "batch counts \(batch.links.count)+\(batch.refused)+\(batch.overLimit) of \(candidates.count)")
        run.check(Set(batch.links.map(IncomingLinks.key(of:))).count == batch.links.count, "duplicates in the batch")
        for link in batch.links {
            run.check(IncomingLinks.accept(link) == .success(link), "accepting \(fuzzPreview(link)) again changes it")
            run.check(!OpenSafety.hasDeceptiveCharacters(link) && link.count <= LinkClassifier.maxLength, "deceptive or long \(fuzzPreview(link))")
            let scheme = link.prefix { $0 != ":" }.lowercased()
            run.check(IncomingLinks.schemes.contains(scheme), "scheme \(scheme)")
            if scheme != "magnet", let authority = IncomingLinks.authorityRange(in: link) {
                let text = link[authority]
                run.check(!text.contains("@") && !text.contains("%") && !text.contains("\\") && text.unicodeScalars.allSatisfy(\.isASCII),
                          "authority \(fuzzPreview(String(text)))")
            }
        }
        var merged = batch
        merged.merge(batch)
        run.check(merged.links == batch.links && merged.links.count <= LinkClassifier.maxLinks, "merging a batch with itself")
    }

    // MARK: Hizmetler menüsü: HTML

    /// HTML tarayıcısı: üretilen belgelerde `<a>` ve `<area>` etiketlerinin `href` değerleri belgedeki sırayla ve yalnızca
    /// onlar bulunur (yorumlar, `<script>` gibi metin etiketleri, başka etiketlerin `href`'leri atlanır); bozulmuş belgelerde
    /// tarama doğrusal ve sınırlıdır.
    @Test func htmlScannerFindsExactlyTheLinkHrefs() {
        var run = FuzzRun("htmlScannerFindsExactlyTheLinkHrefs", .incomingHTML)
        var donors: [[UInt8]] = []
        run.loop(1_200) { run in
            var expected: [String] = []
            var html = run.random.chance(30) ? "<!DOCTYPE html><html><body>" : ""
            for _ in 0..<run.random.below(20) {
                switch run.random.below(9) {
                case 0, 1, 2:
                    let value = run.random.pick(["https://a.example/x?y=1&amp;z=2", "http://b.example/\(run.random.below(99))", " ftp://c.example/f ",
                                                 "magnet:?xt=urn:btih:\(Self.hash)", "javascript:void(0)", "#top", "/relative", "&#104;ttps://d.example/",
                                                 "https://e.example/\u{202E}", "https://f.example/a\tb\nc"])
                    let quote = run.random.pick(["\"", "'", ""])
                    let attribute = (quote.isEmpty && (value.contains(" ") || value.contains("\t") || value.contains("\n") || value.contains(">")))
                        ? "\"" + value + "\"" : quote + value + quote
                    let tag = run.random.pick(["a", "A", "area"])
                    let extra = run.random.chance(30) ? " class=\"c\" data-x='>' " : " "
                    html += "<\(tag)\(extra)href\(run.random.pick(["=", " = "]))\(attribute)\(run.random.chance(20) ? " href=\"https://second.example/\"" : "")>t</\(tag)>"
                    expected.append(IncomingLinks.HTMLScanner.decodeHref(ArraySlice(Array(value.utf8))))
                case 3: html += "<!-- <a href=\"https://comment.example/\"> -->"
                case 4: html += "<script>var s = '<a href=\"https://script.example/\">';</script>"
                case 5: html += "<link href=\"https://stylesheet.example/s.css\"><img src=\"x\" href=\"https://img.example/\">"
                case 6: html += "<p>text &amp; <b>bold</b> https://plain.example/ not a tag &lt;a href=x&gt;</p>"
                case 7: html += "<style>a[href] { color: red }</style><textarea><a href=\"https://ta.example/\"></textarea>"
                default: html += "<br/><input value=\"<a href='https://attr.example/'>\">"
                }
            }
            let found = run.timed(4, "scan") { IncomingLinks.candidates(inHTML: html) }
            run.check(found == expected, "found \(found) expected \(expected) in \(fuzzPreview(html, limit: 600))")
            donors.append(Array(html.utf8))
            // Bozulmuş belge: çökmez, sınırlı ve kısa sürer.
            let mutated = run.random.mutate(Array(html.utf8), alphabet: Array("<>/=\"'!-ahref ".utf8), donors: donors.suffix(8).map { $0 },
                                            bombs: ["<!--", "<a href=\"", "<script>", "</", "<a href='", "&#", "&amp"].map { Array($0.utf8) },
                                            operations: 1 + run.random.below(6))
            let candidates = run.timed(4, "scan mutated") { IncomingLinks.candidates(inHTML: String(decoding: mutated, as: UTF8.self)) }
            run.check(candidates.count <= IncomingLinks.maxCandidates, "count")
            Self.checkBatch(IncomingLinks.batch(candidates), from: candidates, &run)
        }
        // Kapanmayan tırnaklar, etiketler ve yorumlar 1 MiB'ta doğrusal kalır.
        for unit in ["<a href=\"", "<a href='x", "<!--", "<script>", "<a ", "< a", "<a href=x ", "<!", "</"] {
            let html = String(repeating: unit, count: IncomingLinks.maxInputBytes / unit.utf8.count)
            let (_, seconds) = fuzzElapsed { IncomingLinks.candidates(inHTML: html) }
            #expect(seconds < 10, run.comment("\(unit.debugDescription) x\(IncomingLinks.maxInputBytes / unit.utf8.count): \(seconds) s"))
        }
    }

    // MARK: Hizmetler menüsü: zengin metin

    /// Zengin metin: `NSLink` öznitelikleri belgedeki sırayla okunur (URL ya da metin); AppKit'in RTF okuyucusuna verilen
    /// bozuk RTF uygulamayı çökertmez ve aday sayısı sınırlı kalır (Hizmetler menüsü aynı okuyucuyu kullanır).
    @Test func richTextLinksKeepTheirOrderAndBrokenRTFIsHarmless() throws {
        var run = FuzzRun("richTextLinksKeepTheirOrderAndBrokenRTFIsHarmless", .incomingRich)
        let rtfSamples = [
            #"{\rtf1\ansi{\fonttbl\f0 Helvetica;}\f0 Get {\field{\*\fldinst{HYPERLINK "https://a.example/x.iso"}}{\fldrslt here}} and https://b.example/y}"#,
            #"{\rtf1{\field{\*\fldinst HYPERLINK "javascript:alert(1)"}{\fldrslt js}}{\field{\*\fldinst{HYPERLINK "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567"}}{\fldrslt m}}}"#,
            #"{\rtf1\ansi\u8238?abc {\field{\*\fldinst{HYPERLINK "https://user:pw@c.example/"}}{\fldrslt c}}\par}"#,
        ].map { Array($0.utf8) }
        var read = 0
        var linked = 0
        run.loop(300) { run in
            // Öznitelikli metin: adaylar sırayla.
            let text = NSMutableAttributedString()
            var expected: [String] = []
            for index in 0..<run.random.below(8) {
                let piece = NSMutableAttributedString(string: run.random.spliced(Self.linkTokens, maxParts: 3) + " \(index) ")
                if run.random.chance(60) {
                    // Her bağlantı ayrı: aynı değerli komşu parçaları AppKit tek parça sayar.
                    let link = run.random.pick(["https://r.example/\(index)", "javascript:x\(index)", "mailto:a\(index)@b.example", "ftp://f.example/\(index)"])
                    let value: Any = run.random.chance(50) ? (URL(string: link) as Any) : link
                    piece.addAttribute(NSAttributedString.Key("NSLink"), value: value, range: NSRange(location: 0, length: piece.length))
                    expected.append(link)
                }
                text.append(piece)
            }
            run.check(IncomingLinks.candidates(inAttributedString: text) == expected, "attributed order")
            // Bozuk RTF: AppKit'in okuyucusu, sonra adaylar ve denetim.
            let rtf = run.random.mutate(run.random.pick(rtfSamples), alphabet: Array("{}\\*rtf1fieldHYPERLINK\" :/".utf8), donors: rtfSamples,
                                        bombs: ["{\\*", "\\u8238?", "{\\field", "\\bin99999999 ", String(repeating: "{", count: 300)].map { Array($0.utf8) },
                                        operations: 1 + run.random.below(6))
            guard let attributed = run.timed(6, "RTF reader", { NSAttributedString(rtf: Data(rtf), documentAttributes: nil) }) else { return }
            read += 1
            let links = IncomingLinks.candidates(inAttributedString: attributed)
            if !links.isEmpty { linked += 1 }
            let candidates = links + IncomingLinks.candidates(inText: attributed.string)
            run.check(candidates.count <= 2 * IncomingLinks.maxCandidates, "count")
            Self.checkBatch(IncomingLinks.batch(candidates), from: candidates, &run)
        }
        // Bozulan RTF'lerin çoğu yine okunur ve bağlantı taşır: okuyucuya gerçekten ulaşılıyor.
        #expect(read > 100 && linked > 30, run.comment("RTF read \(read) times, \(linked) with links"))
    }

    // MARK: Tarayıcı eklentisi

    /// `descarcator://add?url=…`: eklentinin kurduğu adres gidiş-dönüşte aynı bağlantıları verir (denetlenmiş olarak), rastgele
    /// ve bozulmuş adresler çökertmez, başka eylem, öğe ve parça reddedilir, sınırlar aşılmaz.
    @Test func browserAddressesRoundTripAndRefuseEverythingElse() {
        var run = FuzzRun("browserAddressesRoundTripAndRefuseEverythingElse", .browserRequest)
        run.loop(1_500) { run in
            let links = (0..<1 + run.random.below(6)).map { _ in run.random.spliced(Self.linkTokens, maxParts: 6) }
            let address = BrowserLinkRequest.address(for: links)
            switch BrowserLinkRequest.parse(address) {
            case .success(let batch):
                run.check(batch == IncomingLinks.batch(links), "round trip of \(links.map { fuzzPreview($0) })")
                Self.checkBatch(batch, from: links, &run)
            case .failure(let failure):
                run.check(false, "the extension's own address was refused: \(failure) \(fuzzPreview(address))")
            }
            // Bozulmuş adres: yalnızca `add` ve `url` öğeleri, sınırlar içinde.
            let mutated = String(decoding: run.random.mutate(Array(address.utf8), alphabet: Array("?&=#/:%adurlx".utf8),
                                                             bombs: ["#", "?x=1", "&url=", "//add/", "%", "%%", ":80"].map { Array($0.utf8) },
                                                             operations: 1 + run.random.below(4)), as: UTF8.self)
            if case .success(let batch) = run.timed(4, "parse", { BrowserLinkRequest.parse(mutated) }) {
                let lowered = mutated.lowercased()
                run.check(lowered.hasPrefix("descarcator://add") && !mutated.contains("#"), "accepted \(fuzzPreview(mutated))")
                Self.checkBatch(batch, from: Array(repeating: "", count: LinkClassifier.maxLinks), &run)
            }
            _ = BrowserLinkRequest.parse(run.random.spliced(Self.linkTokens + ["descarcator:", "descarcator://add?url=", "DESCARCATOR://ADD?url="],
                                                            maxParts: 12))
        }
        let tooMany = BrowserLinkRequest.address(for: (0...LinkClassifier.maxLinks).map { "https://x.example/\($0)" })
        #expect(BrowserLinkRequest.parse(tooMany) == .failure(.tooMany))
        let tooLong = "descarcator://add?url=" + String(repeating: "a", count: BrowserLinkRequest.maxLength)
        #expect(BrowserLinkRequest.parse(tooLong) == .failure(.tooLong))
    }

    // MARK: Adres maskesi

    /// `AddressMask`: adrese konan gizli değerler (kullanıcı adı, parola, bilinen sözcük olmayan yol öğeleri, sorgu değerleri,
    /// parça) gösterilen metinde hiçbir zaman görünmez; gizlenen bir şey varsa söylenir; metin en çok `maxLength` karakter,
    /// şeması izinli, sunucusu ASCII ve gizli karakter içermez.
    @Test func addressMaskNeverShowsAPlantedSecret() {
        var run = FuzzRun("addressMaskNeverShowsAPlantedSecret", .addressMask)
        let hosts = ["tracker.example.org", "TRACKER.Example.ORG", "аррӏе.com", "xn--80ak6aa92e.com", "[2001:db8::1]", "127.0.0.1",
                     "a_b-c.example", "bad%0ahost.example", "", "h\u{202E}.example", String(repeating: "a", count: 300)]
        run.loop(2_500) { run in
            let secret = run.random.token(length: 12 + run.random.below(20))
            let scheme = run.random.pick(["http", "https", "udp", "ws", "wss", "ftp", "ftps", "HTTPS", "magnet", "file", "javascript", "x-y"])
            var address = scheme + "://"
            var planted = false
            if run.random.chance(30) {
                address += (run.random.chance(50) ? secret : "user") + (run.random.chance(50) ? ":\(secret)" : "") + "@"
                planted = true
            }
            address += run.random.pick(hosts)
            if run.random.chance(30) { address += ":\(run.random.pick([1, 80, 6969, 65535, 70000, 0]))" }
            for _ in 0..<run.random.below(10) {
                if run.random.chance(40) {
                    address += "/" + secret
                    planted = true
                } else {
                    address += "/" + run.random.pick(Array(AddressMask.pathWords) + ["", "ANNOUNCE", "x.php", "%2e%2e"])
                }
            }
            if run.random.chance(50) {
                let items = (0..<1 + run.random.below(10)).map { index -> String in
                    let name = run.random.pick(["passkey", "info_hash", "uk", "k\(index)", "naïve", String(repeating: "n", count: 30), ""])
                    planted = true
                    return name + "=" + secret
                }
                address += "?" + items.joined(separator: "&")
            }
            if run.random.chance(20) {
                address += "#" + secret
                planted = true
            }
            let masked = run.timed(4, "mask") { AddressMask.masked(address) }
            run.check(!masked.text.lowercased().contains(secret.lowercased()), "secret shown: \(masked.text) from \(fuzzPreview(address))")
            run.check(!planted || masked.hidesSomething, "a secret was planted but nothing is reported hidden: \(fuzzPreview(address))")
            run.check(masked.text.count <= AddressMask.maxLength, "length \(masked.text.count)")
            run.check(!OpenSafety.hasDeceptiveCharacters(masked.text), "deceptive \(fuzzPreview(masked.text))")
            if masked.text != AddressMask.hidden {
                let shownScheme = masked.text.prefix { $0 != ":" }
                run.check(AddressMask.schemes.contains(String(shownScheme)) && masked.text.contains("://"), "scheme \(masked.text)")
                run.check(masked.text.unicodeScalars.allSatisfy { $0.isASCII || "•…".unicodeScalars.contains($0) }, "non-ASCII \(masked.text)")
            }
            if let host = AddressMask.host(of: address) {
                run.check(host == host.lowercased() && host.unicodeScalars.allSatisfy(\.isASCII) && host.count <= 253, "host \(host)")
            }
            // Rastgele metin: aynı kurallar.
            let raw = run.random.spliced(Self.linkTokens + [secret], maxParts: 14)
            let rawMasked = AddressMask.masked(raw)
            run.check(rawMasked.text.count <= AddressMask.maxLength && !OpenSafety.hasDeceptiveCharacters(rawMasked.text), "raw text")
        }
    }

    // MARK: Günlük arındırıcısı

    /// `LogScrubber`: uygulamanın bildiği gizli değerler (yüzde kodlu biçimleriyle) ve kuralların tanıdığı biçimlerdeki
    /// değerler rastgele satırların her yerinde silinir; arındırma kendisiyle aynıdır (ikinci geçiş bir şey değiştirmez) ve en
    /// uzun satırda da kısa sürer.
    @Test func logScrubberRemovesPlantedSecretsAnywhere() {
        var run = FuzzRun("logScrubberRemovesPlantedSecretsAnywhere", .logScrubber)
        let noise = ["2026/10/29 10:11:12 DEBUG : ", "[2026-10-29T10:11:12.444+0300] dbg ", "aria2 ", "GET /f.bin HTTP/1.1", "map[a:b]", "{\"a\":1}",
                     " ", ", ", "; ", "(", ")", "[", "]", "{", "}", "\"", "'", "=", ":", "-", "--", "/", "?", "&", "#", "\\", "http://h.example/",
                     "ünïcödé", "🚀", "\t"]
        let templates: [(String) -> String] = [
            { "Authorization: Basic \($0)" }, { "Proxy-Authorization: Bearer \($0)" }, { "Cookie: sid=\($0)" }, { "X-Api-Key: \($0)" },
            { "Authorization: \($0)" }, { "header bearer \($0)9" }, { "http://bob:\($0)@h.example/f" }, { "ftp://a:\($0)@f.example/" },
            { "https://h.example/a?passkey=\($0)&x=1" }, { "https://h.example/a?x=1&token=\($0)" }, { "https://h.example/a?X-Amz-Signature=\($0)" },
            { "http://t.example/\($0)/announce" }, { "http://t.example/announce/\($0)" }, { "{\"params\":[\"token:\($0)\"]}" },
            { "{\"password\": \"\($0)\"}" }, { "{\"refresh_token\":\"\($0)\"}" }, { "map[host:h pass:\($0) user:bob]" }, { "secret_access_key:\($0)" },
            { "password=\($0)" }, { ":sftp,host=h,pass=\($0):" }, { "rpc-secret=\($0)" }, { "--rc-pass \($0)" }, { "--rc-pass=\"\($0)\"" },
            { "RCLONE_RC_PASS=\($0)" }, { "MY_API_TOKEN=\"\($0)\"" }, { "setting our salted password to '\($0)'" },
            { #"token = "{\"access_token\":\"\#($0)\",\"expiry\":\"x\"}""# },
            // İzleyici adresleri, anahtarın biçimi ne olursa olsun (madde 138).
            { "udp://t.example:1/x-\($0)_y/announce" }, { "'http://t.example/announce?\($0)'" }, { "[https://t.example/rss.php?rsskey=\($0)]" },
        ]
        run.loop(700) { run in
            let known = run.random.token(length: 6 + run.random.below(20)) + run.random.pick(["", "%:@!", " gizli", "/+="])
            let scrubber = LogScrubber(secrets: [known, "ab"])
            let shaped = run.random.token(length: 16 + run.random.below(16))
            let template = run.random.pick(templates)
            var parts = (0..<run.random.below(8)).map { _ in run.random.spliced(noise, maxParts: 4) }
            parts.insert(template(shaped), at: run.random.below(parts.count + 1))
            parts.insert(run.random.chance(50) ? known : (known.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? known),
                         at: run.random.below(parts.count + 1))
            let line = parts.joined(separator: " ")
            let scrubbed = run.timed(4, "scrub") { scrubber.scrub(line) }
            run.check(!scrubbed.contains(known) && !scrubbed.contains(known.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? known),
                      "known secret left: \(fuzzPreview(scrubbed, limit: 400))")
            run.check(!scrubbed.contains(shaped), "rule-shaped secret left by \(template("…")): \(fuzzPreview(scrubbed, limit: 400))")
            run.check(scrubber.scrub(scrubbed) == scrubbed, "scrubbing twice differs: \(fuzzPreview(scrubbed, limit: 400))")
            // Rastgele metin (bazen en uzun satır, 64 KiB, tek bir belirtecin yinelemesi): tuzak yok, kısa sürer, iki kez
            // arındırma aynı.
            let unit = run.random.pick(noise)
            let random = run.random.chance(2)
                ? String(String(repeating: unit, count: LineSplitter.maxLineBytes / max(1, unit.utf8.count)).prefix(LineSplitter.maxLineBytes))
                : run.random.spliced(noise, maxParts: 40)
            let once = run.timed(6, "scrub random \(random.utf8.count) bytes") { scrubber.scrub(random) }
            run.check(scrubber.scrub(once) == once, "idempotence on \(fuzzPreview(random))")
        }
    }

    /// `LineSplitter`: rastgele parçalara bölünmüş bir akış, tek seferde verilenle aynı satırları verir; satırlar satır sonu
    /// içermez ve en çok 64 KiB'tır (daha uzunu bütünüyle atlanır, yerine not yazılır).
    @Test func lineSplitterGivesTheSameLinesForAnyChunking() {
        var run = FuzzRun("lineSplitterGivesTheSameLinesForAnyChunking", .lineSplitter)
        run.loop(400) { run in
            var stream: [UInt8] = []
            for _ in 0..<run.random.below(30) {
                switch run.random.below(6) {
                case 0: stream += [0x0A]
                case 1: stream += [0x0D, 0x0A]
                case 2: stream += [0x0D]
                case 3 where run.random.chance(3): stream += Array(repeating: UInt8(ascii: "x"), count: LineSplitter.maxLineBytes - 2 + run.random.below(5))
                case 4: stream += run.random.bytes(run.random.below(40))
                default: stream += Array(run.random.unicode(maxLength: 30).utf8)
                }
            }
            var whole = LineSplitter()
            let expected = whole.feed(Data(stream)) + whole.flush()
            var chunked = LineSplitter()
            var lines: [String] = []
            var index = 0
            while index < stream.count {
                let size = 1 + run.random.below(run.random.chance(50) ? 8 : 4_096)
                lines += chunked.feed(Data(stream[index..<min(stream.count, index + size)]))
                index += size
            }
            lines += chunked.flush()
            run.check(lines == expected, "chunked lines differ (\(lines.count) vs \(expected.count))")
            for line in expected {
                run.check(!line.contains("\n") && !line.contains("\r") && line.utf8.count <= LineSplitter.maxLineBytes, "line \(line.utf8.count)")
            }
        }
    }
}
