// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation
import Testing
@testable import DescarcatorCore

/// Ayrıntılı motor günlüğü (madde 51): arındırma, satırlara bölme, dönen dosyalar. Örnek satırlar paketteki motorlardan
/// ayrıntılı düzeyde alındı (aria2 1.37.0 `log-level=debug`, transmission-daemon 4.1.4 `debug` ve `trace`, rclone v1.75.2
/// `DEBUG`; 2026-10-27); içlerindeki gizli değerler sahtedir ve testlerde aranır.
@Suite struct EngineLogTests {
    /// Gerçek motorlardan alınan satırlarda bulunan sahte gizli değerler.
    static let plantedSecrets = [
        "RPCSECRETXYZ987", "WEBPASS1234", "d2VidXNlcjpXRUJQQVNTMTIzNA", "PASSKEYAAA111", "SIGBBB222", "COOKIECCC333",
        "APIKEYEEE555", "WyJ0b2tlbjpSUENTRUNSRVRYWVo5ODciXQ", "PASSKEYTTT777", "UKKEY888", "0123456789abcdef0123456789abcdef",
        "298baca8cec188009386f5d8130845bcd1056ce7FC1Yo", "4lq2Q6CHxn7XHalRwgITS15XQiXQtMekwQZRhypLQ4QSXRkT",
        "RCPASSWORD321", "SFTPPASS111", "CLIENTSECRET222", "ACCESSTOKEN333", "REFRESHTOKEN444", "S3SECRET666",
        "u89g4Uup9H4BYYGkDKYJYOUwL6gLbm67OK9K", "OBSCUREME777", "Vbkbjt7N2iNOC5FGBM-cskixGk0A_Pp7YF-VKA", "PROXYPASS888",
        "URLTOKEN999", "URLSIG000", "ZGVzY2FyY2F0b3I6VFJQQVNTV09SRDk5OQ", "AMZSIG4242", "BEARERDDD444",
    ]

    /// aria2 1.37.0, `log=-`, `log-level=debug`: RPC isteği (GET, `params` base64), indirme adresi (kullanıcı:parola,
    /// passkey, imza) ve aria2'nin gönderdiği başlıklar.
    static let aria2Lines = """
    2026-10-27 08:38:30.682479 [DEBUG] [FeedbackURISelector.cc:84] FeedbackURISelector selected http://webuser:WEBPASS1234@127.0.0.1:38111/f.bin?passkey=PASSKEYAAA111&X-Amz-Signature=SIGBBB222
    GET /f.bin?passkey=PASSKEYAAA111&X-Amz-Signature=SIGBBB222 HTTP/1.1
    Authorization: <snip>
    Authorization: Basic d2VidXNlcjpXRUJQQVNTMTIzNA==
    Cookie: session=COOKIECCC333
    X-Api-Key: APIKEYEEE555
    Exception: [AbstractCommand.cc:368] errorCode=1 URI=http://webuser:WEBPASS1234@127.0.0.1:38111/f.bin?passkey=PASSKEYAAA111&X-Amz-Signature=SIGBBB222
    GET /jsonrpc?method=aria2.getGlobalStat&id=3&params=WyJ0b2tlbjpSUENTRUNSRVRYWVo5ODciXQ== HTTP/1.1
    {"jsonrpc":"2.0","id":1,"method":"aria2.tellActive","params":["token:RPCSECRETXYZ987"]}
    """

    /// transmission-daemon 4.1.4: tuzlu parola (`debug`), izleyici adresleri (`trace`), oturum başlığı.
    static let transmissionLines = """
    [2026-10-27T08:39:19.444+0300] dbg rpc-server.cc:944 setting our salted password to '{298baca8cec188009386f5d8130845bcd1056ce7FC1Yo.n0' (rpc-server.cc:944)
    [2026-10-27T08:43:52.905+0300] trc data.bin at 127.0.0.1:38999 Sending IPv4 announce to libcurl: 'http://127.0.0.1:38999/0123456789abcdef0123456789abcdef/announce?passkey=PASSKEYTTT777&uk=UKKEY888&info_hash=%7Bn%82m%0CQ%B6%DD%9BV%3C%01%91%B4%D8%E0H%A0Yo&peer_id=-TR4140-q1f19xkhxkfq&port=51413&uploaded=0&downloaded=0&left=300000&numwant=80&key=D1684303&compact=1&supportcrypto=1&event=started' (announcer-http.cc:290)
    [2026-10-27T08:44:00.515+0300] trc data.bin at 127.0.0.1:38999 scraped url:http://127.0.0.1:38999/0123456789abcdef0123456789abcdef/scrape?passkey=PASSKEYTTT777&uk=UKKEY888  -- did_connect:false did_timeout:false seeders:-1 (announcer.cc:1362)
    [2026-10-27T08:44:00.515+0300] trc data.bin at 127.0.0.1:38999 Sending scrape to libcurl: 'https://tracker.example/announce/0123456789abcdef0123456789abcdef' (announcer-http.cc:558)
    X-Transmission-Session-Id: 4lq2Q6CHxn7XHalRwgITS15XQiXQtMekwQZRhypLQ4QSXRkT
    Authorization: Basic ZGVzY2FyY2F0b3I6VFJQQVNTV09SRDk5OQ==
    """

    /// rclone v1.75.2 `--log-level DEBUG`: rc parolası, rc çağrılarının parametreleri ve yanıtları, adresler.
    static let rcloneLines = """
    2026/10/27 08:40:01 DEBUG : Setting --rc-pass "RCPASSWORD321" from environment variable RCLONE_RC_PASS="RCPASSWORD321"
    2026/10/27 08:40:01 INFO  : Using --user descarcator --pass XXXX as authenticated user
    2026/10/27 08:40:03 DEBUG : rc: "config/create": with parameters map[name:srv opt:map[nonInteractive:true obscure:true] parameters:map[host:127.0.0.1 pass:SFTPPASS111 user:bob] type:sftp]
    2026/10/27 08:40:03 DEBUG : rc: "config/create": with parameters map[name:gd opt:map[nonInteractive:true] parameters:map[client_secret:CLIENTSECRET222 token:{"access_token":"ACCESSTOKEN333","token_type":"Bearer","refresh_token":"REFRESHTOKEN444","expiry":"2030-01-01T00:00:00Z"}] type:drive]
    2026/10/27 08:40:03 DEBUG : rc: "config/get": reply map[host:127.0.0.1 pass:u89g4Uup9H4BYYGkDKYJYOUwL6gLbm67OK9K type:sftp user:bob]: <nil>
    2026/10/27 08:40:03 DEBUG : rc: "core/obscure": with parameters map[clear:OBSCUREME777]
    2026/10/27 08:40:03 DEBUG : rc: "core/obscure": reply map[obscured:Vbkbjt7N2iNOC5FGBM-cskixGk0A_Pp7YF-VKA]: <nil>
    2026/10/27 08:40:03 DEBUG : rc: "options/set": with parameters map[main:map[HTTPProxy:http://pxuser:PROXYPASS888@127.0.0.1:9]]
    2026/10/27 08:43:38 DEBUG : rc: "config/dump": reply map[gd:map[client_secret:CLIENTSECRET222 token:{"access_token":"ACCESSTOKEN333","token_type":"Bearer","refresh_token":"REFRESHTOKEN444","expiry":"2030-01-01T00:00:00Z"} type:drive] s3x:map[access_key_id:AKIAFAKE555 endpoint:http://127.0.0.1:9 provider:Other secret_access_key:S3SECRET666 type:s3] srv:map[host:127.0.0.1 pass:u89g4Uup9H4BYYGkDKYJYOUwL6gLbm67OK9K type:sftp user:bob]]: <nil>
    2026/10/27 08:40:03 DEBUG : rc: "operations/list": with parameters map[fs::http,url="http://127.0.0.1:9/dir/?token=URLTOKEN999&sig=URLSIG000": remote:]
    2026/10/27 08:40:03 DEBUG : Creating backend with remote ":http,url=\\"http://127.0.0.1:9/dir/?token=URLTOKEN999&sig=URLSIG000\\":"
    2026/10/27 08:40:03 ERROR : rc: "operations/list": error: error in ListJSON: error listing "": failed to readDir: Get "http://127.0.0.1:9/dir/?token=URLTOKEN999&sig=URLSIG000/": proxyconnect tcp: dial tcp 127.0.0.1:9: connect: connection refused
    2026/10/27 08:41:55 DEBUG : pacer: low level retry 1/2 (error request send failed, Get "http://127.0.0.1:9/bucket/file?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=AKIAFAKE555%2F20261027&X-Amz-Signature=AMZSIG4242": proxyconnect tcp)
    2026/10/27 08:41:55 DEBUG : rc: "core/stats": reply map[bytes:0 checks:0 errors:2 lastError:Get "http://127.0.0.1:9/dir/?token=URLTOKEN999&sig=URLSIG000/": connection refused transfers:0]: <nil>
    2026/10/27 08:41:56 DEBUG : drive: Authorization: Bearer BEARERDDD444
    2026/10/27 08:41:57 DEBUG : :sftp,host=127.0.0.1,pass=SFTPPASS111: Using root directory ""
    """

    static let knownSecrets = ["RPCSECRETXYZ987", "RCPASSWORD321", "TRPASSWORD999", "PROXYPASS888"]

    @Test(arguments: [("aria2", aria2Lines), ("transmission", transmissionLines), ("rclone", rcloneLines)])
    func scrubberRemovesEverySecretFromRealEngineLines(engine: String, text: String) {
        let scrubber = LogScrubber(secrets: Self.knownSecrets)
        for line in text.split(separator: "\n").map(String.init) {
            let scrubbed = scrubber.scrub(line)
            for secret in Self.plantedSecrets {
                #expect(!scrubbed.contains(secret), "\(engine): \(secret) kaldı: \(scrubbed)")
            }
        }
    }

    /// Arındırma yalnızca gizli kısmı siler: satırın geri kalanı (adres, yol, durum) okunur kalır.
    @Test func scrubbingKeepsTheRestOfTheLine() {
        let scrubber = LogScrubber(secrets: ["RPCSECRETXYZ987"])
        #expect(scrubber.scrub("http://bob:hunter22@example.com/files/a.iso?id=7&token=abc123") ==
                "http://bob:<redacted>@example.com/files/a.iso?id=7&token=<redacted>")
        #expect(scrubber.scrub("Authorization: Basic Ym9iOmh1bnRlcjIy") == "Authorization: <redacted>")
        #expect(scrubber.scrub("Proxy-Authorization: Basic Ym9iOmh1bnRlcjIy") == "Proxy-Authorization: <redacted>")
        #expect(scrubber.scrub("Set-Cookie: sid=abc; Path=/") == "Set-Cookie: <redacted>")
        #expect(scrubber.scrub(#"{"params":["token:RPCSECRETXYZ987",["http://a/b"]]}"#) == #"{"params":["token:<redacted>",["http://a/b"]]}"#)
        #expect(scrubber.scrub(#"{"access_token":"ya29.a0AfB","expires_in":3599}"#) == #"{"access_token":"<redacted>","expires_in":3599}"#)
        #expect(scrubber.scrub(#"token = "{\"access_token\":\"ya29.a0AfB\",\"expiry\":\"x\"}""#).contains("ya29") == false)
        #expect(scrubber.scrub("rc: \"config/create\": with parameters map[name:x pass:p4ss]") == "rc: \"config/create\": with parameters <redacted>")
        #expect(scrubber.scrub("map[host:h pass:my secret words user:bob]") == "map[host:h pass:<redacted> user:bob]")
        #expect(scrubber.scrub("http-proxy-passwd=pr0xy") == "http-proxy-passwd=<redacted>")
        // Gizli olmayan satırlar değişmez.
        for plain in ["2026/10/27 08:40:01 NOTICE: Serving remote control on http://127.0.0.1:38114/",
                      "[2026-10-27T08:39:19.444+0300] inf session.cc:424 Listening to incoming peer connections on 0.0.0.0:51413",
                      "2026-10-27 08:38:30.685817 [DEBUG] [SegmentMan.cc:167] index=0, length=200000, segmentLength=1048576",
                      "sandbox-exec: execvp() of '/opt/homebrew/bin/rclone' failed: Operation not permitted",
                      "Using basic authentication for the server"] {
            #expect(scrubber.scrub(plain) == plain, "\(plain)")
        }
    }

    /// Bilinen değerler yüzde kodlu biçimleriyle de silinir (adreslerdeki parolalar); çok kısa değerler aranmaz.
    @Test func knownSecretsAreRemovedAlsoPercentEncoded() {
        let scrubber = LogScrubber(secrets: ["pr0xy gizli%:@!", "ab"])
        let line = "proxy pr0xy gizli%:@! and pr0xy%20gizli%25%3A%40%21 ab"
        #expect(scrubber.scrub(line) == "proxy <redacted> and <redacted> ab")
    }

    /// Satır sonları "anahtar:değer" kuralını durdurmaz (madde 135'in bulanıklık testi buldu): uygulama günlüğü ayrıntının
    /// tamamını tek metin olarak arındırır ve değerden sonra satır sonu ya da dikey sekme gelince kural hiç eşleşmiyordu, yani
    /// çok satırlı bir ayrıntıdaki "pass:<parola>" dosyaya yazılırdı.
    @Test func keyValueSecretsAreRemovedBeforeLineBreaks() throws {
        let scrubber = LogScrubber()
        for terminator in ["\n", "\r\n", "\r", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}"] {
            let detail = "rc error: map[host:h pass:LINESECRET1" + terminator + "next line] token:LINESECRET2" + terminator + "end"
            let scrubbed = scrubber.scrub(detail)
            #expect(!scrubbed.contains("LINESECRET1") && !scrubbed.contains("LINESECRET2"), "\(terminator.debugDescription): \(scrubbed)")
            #expect(scrubbed.hasSuffix(terminator + "end"), "\(scrubbed.debugDescription)")
        }
        // Uygulama günlüğünün ayrıntısı: dosyaya ve pencereye arındırılmış hâli gider.
        let log = AppLog(directory: nil)
        log.error(.engine, "Engine failed", detail: "secret_access_key:LINESECRET3\npass:LINESECRET4\n")
        let entry = try #require(log.entries.last)
        #expect(!(entry.detail ?? "").contains("LINESECRET3") && !(entry.detail ?? "").contains("LINESECRET4"), "\(entry.detail ?? "")")
    }

    /// Arındırma kendisiyle aynıdır: arındırılmış bir satır (uygulama günlüğü motorun arındırılmış çıktısını yeniden arındırır)
    /// ikinci geçişte değişmez. Sorgu kuralı boş değeri de eşleştirdiği için her geçiş bir "<redacted>" daha ekliyordu (madde
    /// 135'in bulanıklık testi buldu); boş bir değerde gizlenecek bir şey yoktur.
    @Test func scrubbingTwiceChangesNothing() {
        let scrubber = LogScrubber(secrets: Self.knownSecrets)
        for line in [Self.aria2Lines, Self.transmissionLines, Self.rcloneLines].flatMap({ $0.split(separator: "\n").map(String.init) })
            + ["https://h.example/a?passkey=PK123456789&x=1&token=", "GET /a?X-Amz-Signature=SIG1&sig= HTTP/1.1", "x?code=&state=abc"] {
            let once = scrubber.scrub(line)
            #expect(scrubber.scrub(once) == once, "\(once)")
        }
        #expect(scrubber.scrub("https://h.example/a?passkey=PK123456789&x=1") == "https://h.example/a?passkey=<redacted>&x=1")
        #expect(scrubber.scrub("https://h.example/a?passkey=&x=1") == "https://h.example/a?passkey=&x=1")
    }

    /// İzleyici adresleri varsayılan olarak gizlenir (madde 138): yolunda `announce` ya da `scrape` bulunan her adreste (her
    /// şema, udp de; tırnak ve ayraç içinde de; şemasız istek yolu da) bu sözcükler dışındaki her yol öğesi, her sorgu değeri,
    /// kullanıcı adı ve parça silinir; sunucu, kapı ve sorgu adları kalır. Eski kurallar yalnızca bilinen biçimleri (announce'un
    /// yanında en az 16 harf ya da rakam, belirli sorgu adları) siliyordu: base64url anahtar (`-`, `_`), kısa anahtar, `rsskey`
    /// ve `announce?<anahtar>` kalıyordu. Başka adreslerde de anahtar adlı sorgu değerleri (`rsskey`, `uid`, `pid`) silinir.
    @Test func trackerAddressesHideEveryKeyWhateverItsShape() {
        let scrubber = LogScrubber()
        let cases: [(line: String, expected: String, secrets: [String])] = [
            ("trc Sending IPv4 announce to libcurl: 'https://t.example/tracker.php/bc4iUE0nMd-ZKuaB_x7Q/announce?info_hash=%7Bn%82&port=51413' (announcer-http.cc:290)",
             "trc Sending IPv4 announce to libcurl: 'https://t.example/<redacted>/<redacted>/announce?info_hash=<redacted>&port=<redacted>' (announcer-http.cc:290)",
             ["bc4iUE0nMd-ZKuaB_x7Q"]),
            ("trc scraped url:http://t.example:2710/a1b2c3d4/scrape  -- did_connect:false",
             "trc scraped url:http://t.example:2710/<redacted>/scrape  -- did_connect:false", ["a1b2c3d4"]),
            ("Get \"https://t.example/rss.php?rsskey=RSSKEY12AB&uid=47110815&pid=PIDKEY99&cat=7\": connection refused",
             "Get \"https://t.example/rss.php?rsskey=<redacted>&uid=<redacted>&pid=<redacted>&cat=7\": connection refused",
             ["RSSKEY12AB", "47110815", "PIDKEY99"]),
            ("announce failed: http://t.example/announce?k9X2b7Q1zz (Could not connect)",
             "announce failed: http://t.example/announce?<redacted> (Could not connect)", ["k9X2b7Q1zz"]),
            ("udp://t.example:6969/a1b2c3d4/announce", "udp://t.example:6969/<redacted>/announce", ["a1b2c3d4"]),
            (#"{"announce":"udp://t.example:1337/announce/a1b2c3d4","scrape":'http://t.example/Q1-w_2/scrape.php?passkey=PK42'}"#,
             #"{"announce":"udp://t.example:1337/announce/<redacted>","scrape":'http://t.example/<redacted>/scrape.php?passkey=<redacted>'}"#,
             ["a1b2c3d4", "Q1-w_2", "PK42"]),
            ("trackers [http://bob@t.example/x9y8/ANNOUNCE?numwant=80#frag7 udp://[::1]:6969/k1k2/scrape], (http://t.example/k3k4/announce).",
             "trackers [http://<redacted>@t.example/<redacted>/ANNOUNCE?numwant=<redacted>#<redacted> udp://[::1]:6969/<redacted>/scrape], (http://t.example/<redacted>/announce).",
             ["bob", "x9y8", "frag7", "k1k2", "k3k4"]),
            ("GET /a1b2c3d4/announce?uk=UKKEY1&compact=1 HTTP/1.1", "GET /<redacted>/announce?uk=<redacted>&compact=<redacted> HTTP/1.1",
             ["a1b2c3d4", "UKKEY1"]),
        ]
        for (line, expected, secrets) in cases {
            let scrubbed = scrubber.scrub(line)
            #expect(scrubbed == expected, "\(line)")
            for secret in secrets { #expect(!scrubbed.contains(secret), "\(secret) kaldı: \(scrubbed)") }
            #expect(scrubber.scrub(scrubbed) == scrubbed, "\(scrubbed)")
        }
        // İzleyici olmayan adreslerin yolu ve anahtar adı taşımayan sorgu değerleri okunur kalır.
        for plain in ["2026-10-27 08:38:30 [INFO] Download complete: https://cdn.example/files/a1b2c3d4/movie.mkv?part=2&lang=tr",
                      "[2026-10-27T08:43:52.905+0300] dbg data.bin at t.example:2710 Sending IPv4 announce to libcurl",
                      "Saved /Users/bob/Downloads/web-scraper/film.mkv to the announcements folder"] {
            #expect(scrubber.scrub(plain) == plain, "\(plain)")
        }
    }

    /// Desenler en uzun satırda da doğrusal kalır (madde 135'in bulanıklık testi buldu): 16 KiB'lık bir "-----" satırı 14 sn,
    /// "a+a+…://" 1,4 sn sürüyordu ve süre uzunluğun karesiyle büyüyordu (64 KiB'lık satır dakikalar). Her desenin tetiklediği
    /// biçimlerden yapılmış 64 KiB'lık satırlar iki saniyenin çok altında arındırılır; uzun satırın sonundaki gizli değer yine
    /// silinir.
    @Test func everyRuleStaysLinearOnTheLongestLines() {
        let scrubber = LogScrubber(secrets: ["RPCSECRETXYZ987"])
        let length = LineSplitter.maxLineBytes
        func repeated(_ unit: String) -> String { String(String(repeating: unit, count: length / unit.utf8.count + 1).prefix(length)) }
        let shapes = ["-", "--", "PASS", "pass", "--pass", "A_", "a+", "a.", "x://", "x://u:", "key:{", " key:", "token:", "bearer ",
                      "basic a", "/", "/a", "\"token:", "&token=", "?pass=", "Authorization: ", #"\"access_token\":\""#, "key=\"", "ab",
                      // İzleyici adresleri (madde 138).
                      "/announce", "x://h/announce?k=v&", " /scrape#", "a+announce://", "<redacted>/announce/", "announce?", "[x://a/scrape]."]
        for shape in shapes {
            let started = Date()
            _ = scrubber.scrub(repeated(shape))
            let elapsed = Date().timeIntervalSince(started)
            #expect(elapsed < 2, "\(shape.debugDescription): \(String(format: "%.2f", elapsed)) s")
        }
        let padding = String(repeating: "-", count: length - 200)
        for (line, secret) in [(padding + " --rc-pass=FLAGSECRET1", "FLAGSECRET1"), (padding + " RCLONE_RC_PASS=ENVSECRET2", "ENVSECRET2"),
                               (padding + " https://bob:URLSECRET3@example.com/a", "URLSECRET3"),
                               (String(repeating: "a+", count: 4_000) + " ftp://bob:URLSECRET4@example.com/", "URLSECRET4"),
                               (String(repeating: "/announce ", count: 6_000) + " udp://t.example:1/TRACKERKEY5/announce", "TRACKERKEY5")] {
            #expect(!scrubber.scrub(line).contains(secret), "\(secret)")
        }
    }

    /// Satırlara bölme: `\n`, `\r`, `\r\n`; yarım satırlar bekler; çok uzun satır bütünüyle atlanır (bölünmüş bir gizli
    /// değer arındırmadan kaçmasın).
    @Test func splitterKeepsWholeLinesAndDropsOverlongOnes() {
        var splitter = LineSplitter()
        #expect(splitter.feed(Data("one\ntw".utf8)) == ["one"])
        #expect(splitter.pending == "tw")
        #expect(splitter.feed(Data("o\r\n\r\nthree\rfour".utf8)) == ["two", "three"])
        #expect(splitter.flush() == ["four"])
        var long = LineSplitter()
        let secretHalf = String(repeating: "x", count: LineSplitter.maxLineBytes) + "token=AAA"
        #expect(long.feed(Data(secretHalf.utf8)).isEmpty)
        #expect(long.pending == nil)
        #expect(long.feed(Data("BBB\nnext\n".utf8)) == [LineSplitter.omittedLine, "next"])
    }

    /// Süreç çıktısı satır satır arındırılır: son çıktı da defter de gizli değeri hiç görmez, satır parçalar hâlinde
    /// gelse bile.
    @Test func processOutputIsScrubbedBeforeItIsKept() async throws {
        let book = EngineLogBook(engine: .rclone)
        let script = "printf 'Setting --rc-pass \"S3CR'; sleep 0.3; printf 'ET-VAL\" from env\\nAuthorization: Basic QUJDREVGRzEy\\n'; printf 'done' >&2"
        let process = EngineProcess(executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
                                    environment: EngineProcess.baseEnvironment(),
                                    scrubber: LogScrubber(secrets: ["S3CRET-VAL"]), logBook: book)
        try process.start()
        #expect(await process.waitUntilExit(timeout: 10))
        let settled = await eventually(timeout: 5) { book.snapshot().count == 3 }
        #expect(settled, "\(book.snapshot().map(\.text))")
        let all = book.snapshot().map(\.text).joined(separator: "\n") + process.outputTail
        #expect(!all.contains("S3CRET-VAL") && !all.contains("QUJDREVGRzEy"), "\(all)")
        #expect(book.snapshot().map(\.text).contains("Authorization: <redacted>"))
        #expect(process.outputTail.contains("done"))
    }

    /// Dönen dosyalar: her dosya `maxFileBytes`'ı, klasör toplamı `folderCap`'i hiç aşmaz; en yeni satırlar açık dosyadadır,
    /// dosyalar 0600, klasör 0700.
    @Test func rotationKeepsEveryFileAndTheFolderUnderTheirCaps() throws {
        let workspace = try Workspace("logs")
        let folder = workspace.url("Logs")
        let maxFile = 8_192
        let cap = 40_000
        let files = EngineKind.allCases.map { RotatingLogFile(directory: folder, name: $0.rawValue, maxFileBytes: maxFile, archives: 3, folderCap: cap, reservedBytes: 0) }
        var last = ""
        for round in 0..<600 {
            for (index, file) in files.enumerated() {
                last = "round \(round) engine \(index) " + String(repeating: "z", count: 90)
                file.write([last])
            }
            #expect(RotatingLogFile.totalSize(of: folder) <= cap, "toplam \(RotatingLogFile.totalSize(of: folder)) > \(cap)")
        }
        files.forEach { $0.close() }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        for name in names {
            let path = folder.appendingPathComponent(name).path
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            #expect((attributes[.size] as? NSNumber)?.intValue ?? 0 <= maxFile, "\(name)")
            #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600, "\(name)")
        }
        #expect(EngineKind.allCases.allSatisfy { names.contains("\($0.rawValue).log") } && names.contains { $0.hasSuffix(".1.log") }, "\(names)")
        #expect(try String(contentsOf: files[2].currentURL, encoding: .utf8).hasSuffix(last + "\n"))
        let folderMode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? NSNumber
        #expect(folderMode?.intValue == 0o700)
    }

    /// Defter son `lineLimit` satırı tutar; dosya yalnızca bağlıyken yazılır.
    @Test func bookKeepsTheNewestLinesAndWritesOnlyWithAFile() throws {
        let workspace = try Workspace("book")
        let book = EngineLogBook(engine: .aria2, lineLimit: 100)
        book.append((0..<250).map { "line \($0)" })
        #expect(book.snapshot().count == 100 && book.snapshot().first?.text == "line 150" && book.lastID == 250)
        // Birleşik listede (İleti Günlüğü) iki motorun aynı sıra numarası çakışmaz.
        let other = EngineLogBook(engine: .rclone)
        other.append(["first"])
        let merged = book.snapshot() + other.snapshot()
        #expect(Set(merged.map(\.id)).count == merged.count && other.snapshot().first?.sequence == 1)
        let file = RotatingLogFile(directory: workspace.url("Logs"), name: "aria2")
        book.setFile(file)
        book.append(["written"])
        book.setFile(nil)
        book.append(["not written"])
        #expect(try String(contentsOf: file.currentURL, encoding: .utf8) == "written\n")
    }
}
