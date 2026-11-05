// SPDX-License-Identifier: GPL-3.0-only
// Scripts/dev/stress-test.sh için yardımcı: kurulu Descarcator'ı erişilebilirlik (AX) arayüzüyle yoklar ve sürer.
// Klavye kullanmaz, odaktaki uygulamaya bağlı değildir; yalnızca stres testi içindir, uygulamanın koduna girmez.
//
// Alt komutlar:
//   trusted                               Erişilebilirlik izni var mı (çıkış 0: var, 1: yok)
//   windows                               Descarcator'ın AX'te görünen pencere sayısı
//   wait <kimlik> present|absent <sn>     Öğe görünene ya da kaybolana kadar bekler (süre dolarsa çıkış 1)
//   press <kimlik>                        Kimliği verilen öğeye basar (AXPress)
//   settext <kimlik> <metin>              Kimliği verilen metin alanına metni yazar (AXValue)
//   gettext <kimlik>                      Öğenin içindeki ilk metin
//   menu <menü|*> <öğe>                   Menü öğesine basar ("*": tüm menülerde arar; menü adları sistem dilindedir)
//   latency <sn>                          Ana iş parçacığının yanıt süresini 100 ms'de bir ölçer; her yeni en kötü değeri yazar
//   audit <ekran>                         VoiceOver'ın adsız okuyacağı denetimleri listeler (çıkış 1: sorun var)
//   rss                                   Descarcator'ın bellek ayak izini (KB) yazar
import AppKit
import ApplicationServices

let bundleID = "com.babadogantech.descarcator"
let args = Array(CommandLine.arguments.dropFirst())

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

func attr(_ element: AXUIElement, _ name: String) -> Any? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
func str(_ value: Any?) -> String { (value as? String) ?? (value as? NSAttributedString)?.string ?? "" }
func kids(_ element: AXUIElement) -> [AXUIElement] { (attr(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }

func runningApp() -> NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first }

func appElement() -> AXUIElement {
    guard AXIsProcessTrusted() else {
        fail("No Accessibility permission: add the app running this script (Terminal, Claude…) to System Settings › Privacy & Security › Accessibility.")
    }
    guard let app = runningApp() else { fail("Descarcator is not running") }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 30)
    return root
}

/// Pencere listesi yeni açılışta boş dönebiliyor; uygulamanın çocukları da taranır.
func windows(_ root: AXUIElement) -> [AXUIElement] {
    let listed = (attr(root, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    return listed.isEmpty ? kids(root).filter { str(attr($0, kAXRoleAttribute)) == "AXWindow" } : listed
}

/// Dosya ve kayıt listeleri (on binlerce satır) taranmaz.
let skipped: Set<String> = ["AXOutline", "AXTable", "AXRow", "AXMenuBar"]
/// Taranan tek liste: aktarım listesi (`TransferListView`). Satır düğmeleri (`descarcator.transfer.toggle`, `.remove`) onun
/// satırlarındadır; atlanırsa stres turu hiçbir satıra ulaşamaz (madde 444; Copiator 8ae5525 aynı hatayı böyle düzeltti).
let scannedLists: Set<String> = ["descarcator.transfers"]

/// Öğenin çocuklarına inilir mi. Atlanan rollerde (uzun listeler, menü çubuğu) durulur; taranan listenin kendisine ve
/// içindeki anahat, tablo ve satırlara inilir (kimlik SwiftUI'de listeye ya da onu saran öğeye düşebilir). Menü çubuğuna
/// hiç inilmez. `StressToolingTests.probeScansOnlyTheTransferList` bu kuralı belirtir.
func descends(role: String, identifier: String, insideScannedList: Bool) -> Bool {
    guard skipped.contains(role) else { return true }
    guard role != "AXMenuBar" else { return false }
    return insideScannedList || scannedLists.contains(identifier)
}

func find(_ identifier: String, in root: AXUIElement) -> AXUIElement? {
    func walk(_ element: AXUIElement, _ depth: Int, inside: Bool) -> AXUIElement? {
        guard depth < 25 else { return nil }
        let own = str(attr(element, kAXIdentifierAttribute))
        if own == identifier { return element }
        guard descends(role: str(attr(element, kAXRoleAttribute)), identifier: own, insideScannedList: inside) else { return nil }
        let entering = inside || scannedLists.contains(own)
        for child in kids(element) { if let found = walk(child, depth + 1, inside: entering) { return found } }
        return nil
    }
    for window in windows(root) { if let found = walk(window, 0, inside: false) { return found } }
    return nil
}

func firstText(_ element: AXUIElement) -> String {
    if str(attr(element, kAXRoleAttribute)) == "AXStaticText" { return str(attr(element, kAXValueAttribute)) }
    for child in kids(element) { let text = firstText(child); if !text.isEmpty { return text } }
    return ""
}

switch args.first {
case "trusted":
    exit(AXIsProcessTrusted() ? 0 : 1)

case "windows":
    print(windows(appElement()).count)

case "rss":
    guard let app = runningApp() else { fail("Descarcator is not running") }
    var info = proc_taskinfo()
    let size = proc_pidinfo(app.processIdentifier, PROC_PIDTASKINFO, 0, &info, Int32(MemoryLayout<proc_taskinfo>.size))
    guard size == Int32(MemoryLayout<proc_taskinfo>.size) else { fail("could not read memory") }
    print(info.pti_resident_size / 1024)

case "wait":
    guard args.count == 4, let timeout = Double(args[3]) else { fail("wait <id> present|absent <sec>") }
    let root = appElement()
    let wantPresent = args[2] == "present"
    let start = Date()
    while Date().timeIntervalSince(start) < timeout {
        if (find(args[1], in: root) != nil) == wantPresent {
            print(String(format: "%.2f", Date().timeIntervalSince(start)))
            exit(0)
        }
        Thread.sleep(forTimeInterval: 0.05)
    }
    print("timeout")
    exit(1)

case "press":
    guard args.count == 2 else { fail("press <id>") }
    guard let element = find(args[1], in: appElement()) else { fail("no element: \(args[1])") }
    exit(AXUIElementPerformAction(element, kAXPressAction as CFString) == .success ? 0 : 1)

case "settext":
    guard args.count == 3 else { fail("settext <id> <text>") }
    guard let element = find(args[1], in: appElement()) else { fail("no element: \(args[1])") }
    exit(AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, args[2] as CFString) == .success ? 0 : 1)

case "gettext":
    guard args.count == 2 else { fail("gettext <id>") }
    print(find(args[1], in: appElement()).map(firstText) ?? "")

case "menu":
    guard args.count == 3 else { fail("menu <menu> <item>") }
    let root = appElement()
    guard let bar = attr(root, kAXMenuBarAttribute).map({ $0 as! AXUIElement }) else { fail("no menu bar") }
    let tops = kids(bar).filter { args[1] == "*" || str(attr($0, kAXTitleAttribute)) == args[1] }
    guard let item = tops.lazy.compactMap({ top in
        kids(top).first.flatMap { menu in kids(menu).first(where: { str(attr($0, kAXTitleAttribute)) == args[2] }) }
    }).first else { fail("no menu item: \(args[1]) › \(args[2])") }
    guard (attr(item, kAXEnabledAttribute) as? Bool) != false else { fail("menu item disabled: \(args[2])") }
    exit(AXUIElementPerformAction(item, kAXPressAction as CFString) == .success ? 0 : 1)

case "latency":
    let duration = Double(args.dropFirst().first ?? "10") ?? 10
    let root = appElement()
    let start = Date()
    var worst = 0.0
    while Date().timeIntervalSince(start) < duration {
        let t0 = Date()
        var value: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(root, kAXFocusedWindowAttribute as CFString, &value)
        let ms = Date().timeIntervalSince(t0) * 1000
        if ms > worst { worst = ms; print(Int(worst)); fflush(stdout) }
        Thread.sleep(forTimeInterval: 0.1)
    }

case "audit":
    let screen = args.dropFirst().first ?? "?"
    let root = appElement()
    let interactive: Set<String> = ["AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXTextField",
                                    "AXSecureTextField", "AXSlider", "AXComboBox", "AXDisclosureTriangle"]
    let systemSubroles: Set<String> = ["AXCloseButton", "AXMinimizeButton", "AXFullScreenButton", "AXZoomButton"]
    func name(_ element: AXUIElement) -> String {
        for key in [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXPlaceholderValueAttribute] {
            let value = str(attr(element, key)); if !value.isEmpty { return value }
        }
        for child in kids(element) where str(attr(child, kAXRoleAttribute)) == "AXStaticText" {
            let value = str(attr(child, kAXValueAttribute)); if !value.isEmpty { return value }
        }
        return ""
    }
    var checked = 0
    var problems: [String] = []
    func walk(_ element: AXUIElement, _ depth: Int, window: String) {
        guard depth < 30 else { return }
        let role = str(attr(element, kAXRoleAttribute))
        if ["AXOutline", "AXTable", "AXMenuBar", "AXScrollBar"].contains(role) { return }
        var size = CGSize.zero
        if let value = attr(element, kAXSizeAttribute) { AXValueGetValue(value as! AXValue, .cgSize, &size) }
        let visible = size.width >= 2 && size.height >= 2
        if interactive.contains(role), !systemSubroles.contains(str(attr(element, kAXSubroleAttribute))), visible, role != "AXMenuButton" {
            checked += 1
            if name(element).isEmpty { problems.append("  ✘ [\(window)] \(role) \(Int(size.width))x\(Int(size.height))") }
        }
        for child in kids(element) { walk(child, depth + 1, window: window) }
    }
    let all = windows(root)
    for window in all { walk(window, 0, window: String(str(attr(window, kAXTitleAttribute)).prefix(30))) }
    print("\(screen): \(all.count) window(s), \(checked) control(s), \(problems.count) unnamed")
    problems.forEach { print($0) }
    exit(problems.isEmpty ? 0 : 1)

default:
    fail("Usage: StressProbe trusted | windows | rss | wait | press | settext | gettext | menu | latency | audit (details: top of the file)")
}
