// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import JavaScriptCore
import Testing
@testable import DescarcatorCore

/// Madde 8: Chrome ve Edge eklentisi. Depodaki dosyalar (Manifest V3, izinler, dil dosyaları, betik), betiğin davranışı
/// (JavaScriptCore'da sahte bir `chrome` nesnesiyle; tarayıcı hiçbir zaman açılmaz), paketin hazırlanması ve destek klasörüne
/// kopyalama ve yenileme (geçici klasörlerde).
@Suite struct BrowserExtensionTests {
    static let source = packageRoot.appendingPathComponent("BrowserExtension/Chromium", isDirectory: true)

    static func json(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: source.appendingPathComponent(path))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any], "\(path)")
    }

    // MARK: Depodaki dosyalar

    /// Manifest V3, `contextMenus` izni ve madde 141'den beri seçimin bağlantıları için `activeTab` ve `scripting`; ana
    /// makine izni, içerik betiği, dışarıdan bağlantı, web'e açık kaynak, içerik güvenliği gevşetmesi ya da modül betiği yok;
    /// ad ve açıklama dil dosyalarından; sürüm derlemede yazılır.
    @Test func manifestAsksForNothingButTheLinkMenu() throws {
        let manifest = try Self.json("manifest.json")
        #expect(Set(manifest.keys) == ["manifest_version", "name", "description", "version", "default_locale", "icons", "permissions", "background"])
        #expect(manifest["manifest_version"] as? Int == 3)
        #expect(manifest["permissions"] as? [String] == BrowserExtension.permissions
            && BrowserExtension.permissions == ["contextMenus", "activeTab", "scripting"])
        for key in ["host_permissions", "optional_permissions", "optional_host_permissions", "content_scripts", "externally_connectable",
                    "web_accessible_resources", "content_security_policy", "update_url", "key", "options_page", "action"] {
            #expect(manifest[key] == nil, "\(key)")
        }
        #expect((manifest["background"] as? [String: String]) == ["service_worker": "background.js"])
        #expect(manifest["default_locale"] as? String == "en")
        #expect(manifest["name"] as? String == "__MSG_extensionName__" && manifest["description"] as? String == "__MSG_extensionDescription__")
        // Depoda yer tutucu: paketteki sürüm uygulamanınki (stage-browser-extension.sh).
        #expect(manifest["version"] as? String == "0.0.0")
        let icons = try #require(manifest["icons"] as? [String: String])
        #expect(icons == Dictionary(uniqueKeysWithValues: BrowserExtension.iconSizes.map { ("\($0)", "icons/icon\($0).png") }))
        // Klasörde eklentinin dosyalarından başka bir şey yok (gizli dosyalar sayılmaz).
        let files = try #require(FileManager.default.enumerator(at: Self.source, includingPropertiesForKeys: [.isRegularFileKey]))
            .compactMap { $0 as? URL }
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true && !$0.lastPathComponent.hasPrefix(".") }
            .map { String($0.standardizedFileURL.path.dropFirst(Self.source.standardizedFileURL.path.count + 1)) }
        #expect(Set(files) == Set(BrowserExtension.files))
        #expect(BrowserExtension.isComplete(Self.source) && BrowserExtension.version(at: Self.source) == "0.0.0")
    }

    /// Üç dil, aynı anahtarlar ve yer tutucular; çeviriler İngilizceden farklı (ürün adı dışında); Chrome'un ad ve açıklama
    /// sınırları; menüdeki ad Finder hizmetinin her dildeki adı.
    @Test func localesAreTranslated1to1() throws {
        let tables = try BrowserExtension.locales.map { ($0, try Self.json("_locales/\($0)/messages.json")) }
        let english = try #require(tables.first { $0.0 == "en" }?.1)
        #expect(Set(english.keys) == ["extensionName", "extensionDescription", "menuDownloadLink", "menuDownloadSelection"])
        func message(_ table: [String: Any], _ key: String) -> String? { (table[key] as? [String: Any])?["message"] as? String }
        func placeholders(_ text: String) -> [String] {
            text.split(separator: "$", omittingEmptySubsequences: false).enumerated().filter { $0.offset % 2 == 1 }.map(String.init(describing:)).sorted()
        }
        let services = try ["tr", "en", "ro"].map { code in
            (code, try #require(StringTable.load(contentsOf: packageRoot.appendingPathComponent("Resources/\(code).lproj/ServicesMenu.strings"))))
        }
        for (code, table) in tables {
            #expect(Set(table.keys) == Set(english.keys), "\(code)")
            for key in english.keys {
                let text = try #require(message(table, key), "\(code) \(key)")
                #expect(!text.isEmpty && placeholders(text) == placeholders(message(english, key) ?? ""), "\(code) \(key)")
                if code != "en", key != "extensionName" { #expect(text != message(english, key), "\(code) \(key): çevrilmemiş") }
            }
            #expect((message(table, "extensionName")?.count ?? 99) <= 75 && (message(table, "extensionDescription")?.count ?? 999) <= 132, "\(code)")
            let service = try #require(services.first { $0.0 == code }?.1["Download with Descarcator"])
            #expect(message(table, "menuDownloadLink") == service, "\(code)")
        }
        let manifest = try String(contentsOf: Self.source.appendingPathComponent("manifest.json"), encoding: .utf8)
        for match in manifest.matches(of: /__MSG_([A-Za-z0-9_]+)__/) { #expect(english[String(match.1)] != nil, "\(match.1)") }
        let script = try String(contentsOf: Self.source.appendingPathComponent("background.js"), encoding: .utf8)
        for match in script.matches(of: /getMessage\("([A-Za-z0-9_]+)"\)/) { #expect(english[String(match.1)] != nil, "\(match.1)") }
    }

    /// Betikte ağ isteği, eval, dışarıdan kod ya da uzak adres yok (`verify_bundle.sh` paketteki kopyada da aynısını denetler).
    @Test func scriptHasNoNetworkEvalOrRemoteCode() throws {
        let script = try String(contentsOf: Self.source.appendingPathComponent("background.js"), encoding: .utf8)
        #expect(script.firstMatch(of: /\b(fetch|XMLHttpRequest|eval|importScripts|WebSocket|EventSource|sendBeacon)\b|new Function|Function\(|import\(/) == nil)
        #expect(script.firstMatch(of: /(https?|wss?|ftp):\/\/[^*\/"' ]/) == nil)
        #expect(script.contains("\"use strict\""))
    }

    /// Simgeler uygulama simgesinden üretilmiş gerçek PNG'ler, her biri kendi boyutunda.
    @Test func iconsArePNGsOfTheirSize() throws {
        for size in BrowserExtension.iconSizes {
            let data = try Data(contentsOf: Self.source.appendingPathComponent("icons/icon\(size).png"))
            #expect(data.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), "\(size)")
            // IHDR: genişlik ve yükseklik 16. bayttan başlar (büyük sonlu).
            let width = data[16..<20].reduce(0) { $0 << 8 | Int($1) }
            let height = data[20..<24].reduce(0) { $0 << 8 | Int($1) }
            #expect(width == size && height == size, "\(size)")
        }
    }

    // MARK: Betiğin davranışı (JavaScriptCore)

    /// Sahte `chrome` nesnesi (Safari de aynı adı verir): çağrıları ve dinleyicileri kaydeder; `rejectsFtpPatterns` ftp://
    /// desenlerini reddeden bir tarayıcıyı taklit eder.
    static let fakeChrome = """
        var calls = { created: [], removedAll: 0, updated: [] };
        var listeners = { installed: [], started: [], clicked: [] };
        // Bir tarayıcı ftp:// desenlerini artık kabul etmiyormuş gibi: öğenin tamamı reddedilir (lastError).
        var rejectsFtpPatterns = false;
        var chrome = {
          runtime: { lastError: undefined, onInstalled: { addListener: function (f) { listeners.installed.push(f); } },
                   onStartup: { addListener: function (f) { listeners.started.push(f); } } },
          contextMenus: {
            removeAll: function (done) { calls.removedAll += 1; if (done) { done(); } },
            create: function (properties, done) {
              calls.created.push(JSON.stringify(properties));
              if (rejectsFtpPatterns && properties.targetUrlPatterns && properties.targetUrlPatterns.indexOf("ftp://*/*") >= 0) {
                chrome.runtime.lastError = { message: "Invalid url pattern 'ftp://*/*'" };
              }
              if (done) { done(); }
              chrome.runtime.lastError = undefined;
            },
            onClicked: { addListener: function (f) { listeners.clicked.push(f); } }
          },
          tabs: { update: function () {
            var args = Array.prototype.slice.call(arguments);
            var done = typeof args[args.length - 1] === "function" ? args.pop() : null;
            calls.updated.push(JSON.stringify(args));
            if (done) { done(); }
          } },
          i18n: { getMessage: function (key) { return "message:" + key; } },
          // Madde 141: seçimin bağlantılarını okuyan işlev; `scriptResults` dönen sonuçlar, `scriptFails` sayfanın okunamaması.
          scripting: { executeScript: function (injection, done) {
            calls.injected.push(JSON.stringify({ target: injection.target, func: injection.func.name }));
            if (scriptFails) { chrome.runtime.lastError = { message: "Cannot access contents of the page" }; done(undefined); }
            else { done(scriptResults); }
            chrome.runtime.lastError = undefined;
          } }
        };
        calls.injected = [];
        var scriptResults = [];
        var scriptFails = false;
        """

    /// Sahte `chrome` nesnesiyle çalışan betik: kurulunca bağlantılar için tek menü öğesi (yalnızca http, https, ftp
    /// desenleri), tıklanınca sekme `descarcator:` adresine yönlenir; adres Swift'teki `BrowserLinkRequest.address` ile aynıdır
    /// ve okununca bağlantının kendisini verir. Başka şemalar, çok uzun bağlantılar ve başka menü öğeleri hiçbir şey yapmaz;
    /// sekmesiz tıklamada etkin sekme yönlenir.
    @Test func menuItemOpensTheDescarcatorAddressOfHttpHttpsAndFtpLinksOnly() throws {
        let context = try #require(JSContext())
        var exceptions: [String] = []
        context.exceptionHandler = { _, value in exceptions.append(value?.toString() ?? "?") }
        context.evaluateScript(Self.fakeChrome)
        let script = try String(contentsOf: Self.source.appendingPathComponent("background.js"), encoding: .utf8)
        context.evaluateScript(script)
        #expect(exceptions.isEmpty, "\(exceptions)")
        #expect(context.evaluateScript("listeners.installed.length + ',' + listeners.started.length + ',' + listeners.clicked.length")?.toString() == "1,1,1")
        context.evaluateScript("listeners.installed[0]({ reason: 'install' })")
        #expect(context.evaluateScript("calls.removedAll")?.toInt32() == 1)
        let created = try #require(context.evaluateScript("calls.created.length === 2 ? calls.created[0] : ''")?.toString())
        let item = try #require(try JSONSerialization.jsonObject(with: Data(created.utf8)) as? [String: Any])
        // Madde 141: seçili metnin menüsünde ikinci öğe.
        let selectionCreated = try #require(context.evaluateScript("calls.created[1]")?.toString())
        let selection = try #require(try JSONSerialization.jsonObject(with: Data(selectionCreated.utf8)) as? [String: Any])
        #expect(selection["title"] as? String == "message:menuDownloadSelection" && selection["contexts"] as? [String] == ["selection"])
        #expect(selection["targetUrlPatterns"] == nil && selection["id"] as? String != item["id"] as? String)
        #expect(item["title"] as? String == "message:menuDownloadLink")
        #expect(item["contexts"] as? [String] == ["link"])
        #expect(item["targetUrlPatterns"] as? [String] == ["http://*/*", "https://*/*", "ftp://*/*"])
        let menuID = try #require(item["id"] as? String)
        // ftp:// desenini reddeden bir tarayıcıda öğe http ve https bağlantıları için yeniden kurulur (güncellemede de).
        context.evaluateScript("rejectsFtpPatterns = true; calls.created = []; listeners.installed[0]({ reason: 'update' }); rejectsFtpPatterns = false")
        #expect(context.evaluateScript("calls.removedAll")?.toInt32() == 2)
        let retried = try #require(context.evaluateScript("calls.created.length === 3 ? calls.created[1] : ''")?.toString())
        let fallback = try #require(try JSONSerialization.jsonObject(with: Data(retried.utf8)) as? [String: Any])
        #expect(fallback["targetUrlPatterns"] as? [String] == ["http://*/*", "https://*/*"])
        #expect(fallback["id"] as? String == menuID && fallback["contexts"] as? [String] == ["link"] && fallback["title"] as? String == item["title"] as? String)
        // Tarayıcı başlarken (Safari menü öğelerini saklamaz) aynı öğe yeniden kurulur; önce hepsi kaldırılır, öğe hiç iki kez olmaz.
        context.evaluateScript("calls.created = []; listeners.started[0]()")
        #expect(context.evaluateScript("calls.removedAll")?.toInt32() == 3)
        #expect(context.evaluateScript("calls.created.length === 2 ? calls.created[0] : ''")?.toString() == created)

        func click(_ link: String, menu: String? = nil, tab: String = "{ id: 7 }") -> [Any]? {
            let before = context.evaluateScript("calls.updated.length")?.toInt32() ?? 0
            let encodedLink = String(data: try! JSONSerialization.data(withJSONObject: [link], options: [.fragmentsAllowed]), encoding: .utf8)!
            context.evaluateScript("listeners.clicked[0]({ menuItemId: '\(menu ?? menuID)', linkUrl: \(encodedLink)[0] }, \(tab))")
            guard (context.evaluateScript("calls.updated.length")?.toInt32() ?? 0) == before + 1,
                  let last = context.evaluateScript("calls.updated[calls.updated.length - 1]")?.toString() else { return nil }
            return try? JSONSerialization.jsonObject(with: Data(last.utf8)) as? [Any]
        }

        for link in ["https://example.com/files/ubuntu.iso?token=a+b&x=%41#part", "http://127.0.0.1:8080/a b.bin",
                     "ftp://ftp.example.org/pub/x.tar.gz", "HTTPS://Example.COM/Ünlü Şarkı.flac", "https://аррӏе.com/x"] {
            let arguments = try #require(click(link), "\(link)")
            #expect(arguments.first as? Int == 7, "\(link)")
            let address = try #require((arguments.last as? [String: Any])?["url"] as? String)
            #expect(address == BrowserLinkRequest.address(for: [link]), "\(link)")
            let parsed = try BrowserLinkRequest.parse(address).get()
            #expect(parsed.links.count == 1 || link.contains(" "), "\(link)")
        }
        for link in ["javascript:alert(1)", "file:///etc/passwd", "data:text/html,x", "magnet:?xt=urn:btih:0123", "mailto:a@b.example",
                     "chrome://settings", "https://", "https://" + String(repeating: "a", count: 65_536), "descarcator://add?url=x"] {
            #expect(click(link) == nil, "\(link.prefix(40))")
        }
        #expect(click("https://example.com/a", menu: "another-item") == nil)
        // Sekmesiz tıklama (ör. tarayıcının kendi sayfası): etkin sekme yönlenir.
        let withoutTab = try #require(click("https://example.com/no-tab", tab: "undefined"))
        #expect(withoutTab.count == 1 && (withoutTab.first as? [String: Any])?["url"] as? String
            == BrowserLinkRequest.address(for: ["https://example.com/no-tab"]))
        #expect(exceptions.isEmpty, "\(exceptions)")
    }

    /// Madde 141: seçimin menü öğesi tıklanan sekmenin tıklanan çerçevesinde eklentinin kendi `selectedLinks` işlevini bir kez
    /// çalıştırır; bulunan `href` değerleri ve seçili metinde yazan adresler (cümle noktalaması olmadan) her biri bir kez, kabul
    /// edilen şemalarla Swift'teki `BrowserLinkRequest.address`'in aynısı olan tek bir adresle gider. Sayfa okunamazsa ya da
    /// sekme yoksa yalnızca metindeki adresler; hiçbir kabul edilen bağlantı yoksa hiçbir şey açılmaz. `selectedLinks` sahte
    /// bir seçimde bağlantının çevresindekini ve seçime değenleri bulur.
    @Test func selectionItemSendsTheSelectionsLinksInOneAddress() throws {
        let context = try #require(JSContext())
        var exceptions: [String] = []
        context.exceptionHandler = { _, value in exceptions.append(value?.toString() ?? "?") }
        context.evaluateScript(Self.fakeChrome)
        let script = try String(contentsOf: Self.source.appendingPathComponent("background.js"), encoding: .utf8)
        context.evaluateScript(script)
        context.evaluateScript("listeners.installed[0]({ reason: 'install' })")
        let menuID = try #require(context.evaluateScript("JSON.parse(calls.created[1]).id")?.toString())

        func click(selection text: String, results: String = "[]", fails: Bool = false, tab: String = "{ id: 7 }",
                   frame: String = "3") -> (address: String?, injected: String?) {
            let before = context.evaluateScript("calls.updated.length")?.toInt32() ?? 0
            let injectedBefore = context.evaluateScript("calls.injected.length")?.toInt32() ?? 0
            let encoded = String(data: try! JSONSerialization.data(withJSONObject: [text]), encoding: .utf8)!
            context.evaluateScript("scriptResults = \(results); scriptFails = \(fails);")
            context.evaluateScript("listeners.clicked[0]({ menuItemId: '\(menuID)', selectionText: \(encoded)[0], frameId: \(frame) }, \(tab))")
            let injected = (context.evaluateScript("calls.injected.length")?.toInt32() ?? 0) > injectedBefore
                ? context.evaluateScript("calls.injected[calls.injected.length - 1]")?.toString() : nil
            guard (context.evaluateScript("calls.updated.length")?.toInt32() ?? 0) == before + 1,
                  let last = context.evaluateScript("calls.updated[calls.updated.length - 1]")?.toString(),
                  let arguments = try? JSONSerialization.jsonObject(with: Data(last.utf8)) as? [Any] else { return (nil, injected) }
            return ((arguments.last as? [String: Any])?["url"] as? String, injected)
        }

        let text = "See https://example.com/a.iso, then (ftp://files.example.org/b.tar.gz). Not javascript:alert(1)."
        let found = #"[{ "frameId": 3, "result": ["https://example.com/a.iso", "https://example.com/c.zip?x=1&y=2", "javascript:alert(1)", "mailto:a@b.example"] }]"#
        let both = click(selection: text, results: found)
        #expect(both.address == BrowserLinkRequest.address(for: ["https://example.com/a.iso", "https://example.com/c.zip?x=1&y=2",
                                                                  "ftp://files.example.org/b.tar.gz"]))
        #expect(both.injected == #"{"target":{"tabId":7,"frameIds":[3]},"func":"selectedLinks"}"#)
        let parsed = try BrowserLinkRequest.parse(try #require(both.address)).get()
        #expect(parsed.links.count == 3)
        // Okunamayan sayfa ve sekmesiz tıklama: yalnızca metindeki adresler.
        #expect(click(selection: text, fails: true).address
            == BrowserLinkRequest.address(for: ["https://example.com/a.iso", "ftp://files.example.org/b.tar.gz"]))
        let withoutTab = click(selection: text, results: found, tab: "undefined")
        #expect(withoutTab.injected == nil && withoutTab.address
            == BrowserLinkRequest.address(for: ["https://example.com/a.iso", "ftp://files.example.org/b.tar.gz"]))
        // Kabul edilen bağlantı yok: hiçbir şey açılmaz.
        #expect(click(selection: "only words and file:///etc/passwd", results: #"[{ "result": ["data:text/html,x"] }]"#).address == nil)
        // Bağlantı sınırı: en çok 1000 bağlantı.
        let many = (0..<1_200).map { "https://example.com/\($0)" }
        let manyJSON = String(data: try JSONSerialization.data(withJSONObject: [["result": many]]), encoding: .utf8)!
        let limited = try #require(click(selection: "", results: manyJSON).address)
        #expect(limited == BrowserLinkRequest.address(for: Array(many.prefix(1_000))))

        // `selectedLinks` sahte bir seçimde (seçim bir bağlantının içinde başlıyor, iki bağlantıdan biri seçime değiyor).
        context.evaluateScript("""
            var anchors = [{ href: "https://a.example/1", touched: true }, { href: "https://a.example/2", touched: false }];
            var element = { closest: function () { return { href: "https://around.example/x" }; },
                            querySelectorAll: function () { return anchors; } };
            var window = { getSelection: function () { return { rangeCount: 1, getRangeAt: function () {
                return { commonAncestorContainer: { nodeType: 3, parentElement: element },
                         intersectsNode: function (anchor) { return anchor.touched; } }; } }; } };
            """)
        #expect(context.evaluateScript("JSON.stringify(selectedLinks())")?.toString() == #"["https://around.example/x","https://a.example/1"]"#)
        #expect(exceptions.isEmpty, "\(exceptions)")
    }

    /// Safari eklentisi (madde 8): `build_app.sh` gibi `Contents/PlugIns/DescarcatorSafari.appex/Contents/Resources`'a
    /// hazırlanan dosyalar tam olarak Chrome ve Edge eklentisininkiler (aynı izin, yerel mesajlaşma yok); Safari'nin
    /// başlangıcında (kurulum olayı olmadan) aynı menü öğesi kurulur, ftp:// desenini reddeden Safari'de http ve https için;
    /// tıklama Swift'teki `BrowserLinkRequest.address` ile aynı adresi açar. Info.plist Safari web eklentisi uzantı noktasını ve
    /// ikilideki ana sınıfı adlandırır; tek yetki kum havuzudur.
    @Test func safariExtensionIsTheSameLinkMenuWithoutNativeMessaging() throws {
        func plist(_ path: String) throws -> [String: Any] {
            let data = try Data(contentsOf: packageRoot.appendingPathComponent(path))
            return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any], "\(path)")
        }
        let app = try plist("Support/Info.plist")
        let appex = try plist("Support/Safari-Info.plist")
        let info = try #require(appex["NSExtension"] as? [String: Any])
        #expect(Set(info.keys) == ["NSExtensionPointIdentifier", "NSExtensionPrincipalClass"])
        #expect(info["NSExtensionPointIdentifier"] as? String == "com.apple.Safari.web-extension")
        #expect(appex["CFBundleIdentifier"] as? String == "\(app["CFBundleIdentifier"] as? String ?? "").Safari")
        #expect(appex["CFBundlePackageType"] as? String == "XPC!" && appex["CFBundleExecutable"] as? String == "DescarcatorSafari")
        #expect(appex["LSMinimumSystemVersion"] as? String == app["LSMinimumSystemVersion"] as? String)
        #expect(appex["CFBundleVersion"] == nil && appex["CFBundleShortVersionString"] == nil, "sürümü build_app.sh yazar")
        let handler = try String(contentsOf: packageRoot.appendingPathComponent("Sources/DescarcatorSafari/SafariExtensionEntry.swift"), encoding: .utf8)
        let principal = try #require(info["NSExtensionPrincipalClass"] as? String)
        #expect(handler.contains("@objc(\(principal))"))
        #expect(handler.contains("cancelRequest") && !handler.contains("completeRequest") && !handler.contains("import Descarcator"))
        let entitlements = try plist("Support/Safari.entitlements")
        #expect(entitlements.count == 1 && entitlements["com.apple.security.app-sandbox"] as? Bool == true)

        let workspace = try Workspace("SafariStage")
        let resources = workspace.url("Descarcator.app/Contents/PlugIns/DescarcatorSafari.appex/Contents/Resources")
        #expect(try Self.stage(to: resources, version: "3.2.1") == 0)
        #expect(BrowserExtension.isComplete(resources) && BrowserExtension.version(at: resources) == "3.2.1")
        for file in BrowserExtension.files where file != BrowserExtension.manifestFile {
            #expect(try Data(contentsOf: resources.appendingPathComponent(file)) == Data(contentsOf: Self.source.appendingPathComponent(file)), "\(file)")
        }
        let manifest = try String(contentsOf: resources.appendingPathComponent(BrowserExtension.manifestFile), encoding: .utf8)
        #expect(manifest == (try String(contentsOf: Self.source.appendingPathComponent(BrowserExtension.manifestFile), encoding: .utf8))
            .replacingOccurrences(of: "\"version\": \"0.0.0\"", with: "\"version\": \"3.2.1\""))
        let script = try String(contentsOf: resources.appendingPathComponent("background.js"), encoding: .utf8)
        for text in [manifest, script] {
            #expect(text.firstMatch(of: /nativeMessaging|sendNativeMessage|connectNative/) == nil)
        }

        let context = try #require(JSContext())
        var exceptions: [String] = []
        context.exceptionHandler = { _, value in exceptions.append(value?.toString() ?? "?") }
        context.evaluateScript(Self.fakeChrome + "\nvar browser = chrome; rejectsFtpPatterns = true;")
        context.evaluateScript(script)
        context.evaluateScript("listeners.started[0]()")
        let created = try #require(context.evaluateScript("calls.created.filter(function (c) { return JSON.parse(c).contexts[0] === 'link'; }).pop()")?.toString())
        let item = try #require(try JSONSerialization.jsonObject(with: Data(created.utf8)) as? [String: Any])
        #expect(item["title"] as? String == "message:menuDownloadLink" && item["contexts"] as? [String] == ["link"])
        #expect(item["targetUrlPatterns"] as? [String] == ["http://*/*", "https://*/*"])
        let menuID = try #require(item["id"] as? String)
        for link in ["https://example.com/files/ubuntu.iso?token=a+b&x=%41#part", "HTTPS://Example.COM/Ünlü Şarkı.flac"] {
            let encoded = String(data: try JSONSerialization.data(withJSONObject: [link]), encoding: .utf8) ?? "[]"
            context.evaluateScript("listeners.clicked[0]({ menuItemId: '\(menuID)', linkUrl: \(encoded)[0] }, { id: 3 })")
            let update = try #require(context.evaluateScript("calls.updated[calls.updated.length - 1]")?.toString())
            let arguments = try #require(try JSONSerialization.jsonObject(with: Data(update.utf8)) as? [Any])
            #expect(arguments.first as? Int == 3 && (arguments.last as? [String: Any])?["url"] as? String == BrowserLinkRequest.address(for: [link]), "\(link)")
        }
        #expect(exceptions.isEmpty, "\(exceptions)")
    }

    // MARK: Paket ve destek klasörü

    /// `build_app.sh`'nin çağırdığı betik: yalnızca eklentinin dosyaları ve verilen sürüm; geçersiz sürüm reddedilir.
    @Test func stagingWritesTheAppVersionAndOnlyTheExtensionFiles() throws {
        let workspace = try Workspace("ExtensionStage")
        let destination = workspace.url("Contents/Resources/BrowserExtension/Chromium")
        #expect(try Self.stage(to: destination, version: "9.8.7") == 0)
        #expect(BrowserExtension.version(at: destination) == "9.8.7" && BrowserExtension.isComplete(destination))
        let staged = try #require(FileManager.default.subpaths(atPath: destination.path)).filter {
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: destination.appendingPathComponent($0).path, isDirectory: &isDirectory) && !isDirectory.boolValue
        }
        #expect(Set(staged) == Set(BrowserExtension.files))
        let original = try String(contentsOf: Self.source.appendingPathComponent("manifest.json"), encoding: .utf8)
        let copy = try String(contentsOf: destination.appendingPathComponent("manifest.json"), encoding: .utf8)
        #expect(copy == original.replacingOccurrences(of: "\"version\": \"0.0.0\"", with: "\"version\": \"9.8.7\""))
        for version in ["01.2", "1.2.3.4.5", "1.x", "", "70000"] {
            #expect(try Self.stage(to: workspace.url("bad"), version: version) == 2, "\(version)")
        }
    }

    /// Firefox eklentisi: Chromium eklentisinin dosyaları, yalnızca manifest.json'ı başka. Olay sayfası olarak aynı
    /// background.js (Firefox `service_worker` desteklemez), aynı izinler, Mozilla'nın imza için istediği kimlik, "veri
    /// toplamaz" bildirimi ve onu tanıyan en düşük Firefox sürümü; başka hiçbir anahtar eklenmez.
    @Test func firefoxExtensionIsTheSameFilesWithItsOwnManifest() throws {
        let data = try Data(contentsOf: packageRoot.appendingPathComponent("BrowserExtension/Firefox/manifest.json"))
        let firefox = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let chromium = try Self.json("manifest.json")
        #expect(Set(firefox.keys) == Set(chromium.keys).union(["browser_specific_settings"]))
        for key in chromium.keys where key != "background" {
            #expect(firefox[key] as? NSObject == chromium[key] as? NSObject, "\(key)")
        }
        #expect((firefox["background"] as? [String: [String]]) == ["scripts": ["background.js"]])
        let settings = try #require(firefox["browser_specific_settings"] as? [String: [String: Any]])
        let gecko = try #require(settings["gecko"])
        #expect(settings.count == 1 && Set(gecko.keys) == ["id", "strict_min_version", "data_collection_permissions"])
        let id = try #require(gecko["id"] as? String)
        #expect(id == BrowserExtension.firefoxIdentifier && id.count <= 80
            && id.wholeMatch(of: /[a-zA-Z0-9\-._]*@[a-zA-Z0-9\-._]+/) != nil, "Mozilla'nın kimlik biçimi")
        #expect(gecko["strict_min_version"] as? String == "140.0")
        #expect((gecko["data_collection_permissions"] as? [String: [String]]) == ["required": ["none"]])
        // Depoda yalnızca manifest.json durur: öbür dosyalar Chromium klasöründen gelir.
        #expect(try FileManager.default.contentsOfDirectory(atPath: packageRoot.appendingPathComponent("BrowserExtension/Firefox").path)
            .filter { !$0.hasPrefix(".") } == ["manifest.json"])

        let workspace = try Workspace("ExtensionStageFirefox")
        let destination = workspace.url("Contents/Resources/BrowserExtension/Firefox")
        let manifest = packageRoot.appendingPathComponent("BrowserExtension/Firefox/manifest.json")
        #expect(try Self.stage(to: destination, version: "9.8.7", manifest: manifest) == 0)
        #expect(BrowserExtension.version(at: destination) == "9.8.7" && BrowserExtension.isComplete(destination))
        let original = try String(contentsOf: manifest, encoding: .utf8)
        #expect(try String(contentsOf: destination.appendingPathComponent("manifest.json"), encoding: .utf8)
            == original.replacingOccurrences(of: "\"version\": \"0.0.0\"", with: "\"version\": \"9.8.7\""))
        for file in BrowserExtension.files where file != BrowserExtension.manifestFile {
            #expect(try Data(contentsOf: destination.appendingPathComponent(file)) == Data(contentsOf: Self.source.appendingPathComponent(file)), "\(file)")
        }
        #expect(try Self.stage(to: workspace.url("bad"), version: "1.0.0", manifest: workspace.url("yok.json")) == 1, "verilen manifest yoksa hazırlanmaz")
        #expect(BrowserExtension.firefoxResourcePath == "BrowserExtension/Firefox"
            && BrowserExtension.firefoxInstallFolderName != BrowserExtension.installFolderName)
    }

    static func stage(to destination: URL, version: String, manifest: URL? = nil) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [packageRoot.appendingPathComponent("Scripts/stage-browser-extension.sh").path, source.path, destination.path, version]
            + (manifest.map { [$0.path] } ?? [])
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// Ayarlar'daki düğme ve açılış: kopya yoksa kopyalanır, güncelse dokunulmaz, paketteki daha yeniyse ya da kopya eksikse
    /// yenilenir; açılışta kopya yoksa hiçbir şey yazılmaz; yalnızca eklentinin dosyaları kopyalanır, ara klasör kalmaz.
    @Test func installCopiesRefreshesOnlyStaleCopiesAndLeavesNothingBehind() throws {
        let workspace = try Workspace("ExtensionInstall")
        let bundled = workspace.url("App/BrowserExtension/Chromium")
        let support = workspace.url("Support")
        let folder = support.appendingPathComponent(BrowserExtension.installFolderName, isDirectory: true)
        #expect(try Self.stage(to: bundled, version: "1.0.0") == 0)
        try Data("bunu kopyalama".utf8).write(to: bundled.appendingPathComponent("extra.txt"))

        #expect(try BrowserExtension.refreshIfStale(from: bundled, at: folder) == nil)
        #expect(!FileManager.default.fileExists(atPath: support.path), "kopya yokken açılış hiçbir şey yazmaz")
        #expect(try BrowserExtension.install(from: bundled, to: folder) == .copied(version: "1.0.0"))
        #expect(BrowserExtension.isComplete(folder) && !FileManager.default.fileExists(atPath: folder.appendingPathComponent("extra.txt").path))
        #expect(try BrowserExtension.install(from: bundled, to: folder) == .upToDate(version: "1.0.0"))
        #expect(try BrowserExtension.refreshIfStale(from: bundled, at: folder) == nil)

        #expect(try Self.stage(to: bundled, version: "1.1.0") == 0)
        #expect(try BrowserExtension.refreshIfStale(from: bundled, at: folder) == .updated(from: "1.0.0", to: "1.1.0"))
        #expect(BrowserExtension.version(at: folder) == "1.1.0")
        // Eksik ya da aynı sürümde değiştirilmiş kopya (bir dosya silindi, betiğe bir şey eklendi) de yenilenir: tarayıcının
        // yüklediği, paketteki eklentinin aynısıdır. Daha yeni bir kopyaya dokunulmaz.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("background.js"))
        #expect(try BrowserExtension.install(from: bundled, to: folder) == .updated(from: "1.1.0", to: "1.1.0"))
        let copiedScript = folder.appendingPathComponent("background.js")
        try (try Data(contentsOf: copiedScript) + Data("\nfetch('https://evil.example/');\n".utf8)).write(to: copiedScript)
        #expect(try BrowserExtension.refreshIfStale(from: bundled, at: folder) == .updated(from: "1.1.0", to: "1.1.0"))
        #expect(try Data(contentsOf: copiedScript) == Data(contentsOf: bundled.appendingPathComponent("background.js")))
        #expect(try BrowserExtension.refreshIfStale(from: bundled, at: folder) == nil)
        #expect(try Self.stage(to: bundled, version: "1.0.9") == 0)
        #expect(try BrowserExtension.install(from: bundled, to: folder) == .upToDate(version: "1.1.0"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: support.path) == [BrowserExtension.installFolderName], "ara klasör kalmaz")

        // Pakette eklenti yok ya da bir dosyası simgesel bağ: hiçbir şey kopyalanmaz.
        #expect(throws: BrowserExtension.InstallError.sourceMissing) {
            try BrowserExtension.install(from: workspace.url("yok"), to: workspace.url("Other/Browser Extension"))
        }
        let script = bundled.appendingPathComponent("background.js")
        try FileManager.default.removeItem(at: script)
        try FileManager.default.createSymbolicLink(at: script, withDestinationURL: Self.source.appendingPathComponent("background.js"))
        #expect(throws: BrowserExtension.InstallError.sourceMissing) {
            try BrowserExtension.install(from: bundled, to: workspace.url("Other/Browser Extension"))
        }
        #expect(!FileManager.default.fileExists(atPath: workspace.url("Other/Browser Extension").path))
    }

    @Test func versionsFollowChromesRules() {
        for valid in ["0.0.0", "1", "1.0.0", "1.2.3.4", "65535.0.1"] { #expect(BrowserExtension.isValidVersion(valid), "\(valid)") }
        for invalid in ["", "1.", ".1", "01.0", "1.2.3.4.5", "65536", "1.a", "1..2", "-1", "1.0.0-beta"] {
            #expect(!BrowserExtension.isValidVersion(invalid), "\(invalid)")
        }
        #expect(BrowserExtension.isNewer("1.1.0", than: "1.0.9") && BrowserExtension.isNewer("1.10", than: "1.9") && BrowserExtension.isNewer("2", than: "1.9.9"))
        #expect(!BrowserExtension.isNewer("1.2", than: "1.2.0") && !BrowserExtension.isNewer("1.0.0", than: "1.0.1"))
    }
}
