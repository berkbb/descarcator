// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 69: Bağlantı Ekle sayfasının özet alanı boş, geçerli (tek satır ve SHA256SUMS dosyası), geçersiz, zayıf tür,
/// belirsiz ve birden çok bağlantıyla; uzun bağlantı ve klasör adlarıyla, üç dilde. Sayfa 600 noktada kalır, alanın
/// altındaki metin o durumun metnidir ve Ekle yalnızca geçersizken kapalıdır. Her dil tek alt süreçte.
@Suite struct ChecksumLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func addLinksSheetWithAChecksumLaysOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.runAddLinksChecksum(language: language) }
            exit(code)
        }
        NetworkLayoutTests.report(result)
    }
}

extension WindowLayoutHarness {
    /// - Returns: 0 başarı; 40 sayfa 600 noktayı aştı, boş ya da çok uzun; 42 alanın altındaki metin o durumun metni
    ///   değil; 43 Ekle düğmesinin durumu yanlış. (Alt süreçteki ekran dışı pencerede SwiftUI erişilebilirlik ağacı kurmuyor:
    ///   metin ve Ekle'nin durumu sayfanın kullandığı aynı işlevlerden okunur.)
    static func runAddLinksChecksum(language: String) -> Int32 {
        withLogModel(language: language) { model, settings in
            let link = "https://downloads.example-mirror-with-a-very-long-host-name.org/releases/2026/10/descarcator-1.0-universal-build-with-a-long-name.dmg"
            let second = "ftp://ftp.example.org/pub/another/very/long/path/that/keeps/going/descarcator-1.0-universal.dmg"
            let digest = String(repeating: "9f86d081884c7d65", count: 4)
            let other = String(repeating: "0a1b2c3d4e5f6789", count: 4)
            let fileName = "descarcator-1.0-universal-build-with-a-long-name.dmg"
            let folder = URL(fileURLWithPath: "/Users/someone/Downloads/A very long folder name for downloads that keeps going on and on", isDirectory: true)
            let cases: [(name: String, text: String, checksum: String, message: String, blocks: Bool)] = [
                ("empty", link, "", settings.t(.addLinksChecksumHint), false),
                ("empty-several", link + "\n" + second, "", settings.t(.addLinksChecksumHint), false),
                ("valid", link, "  " + digest.uppercased() + "\n", settings.t(.addLinksChecksumValid, "SHA-256"), false),
                ("sums", link, "\(other)  other.dmg\n\(digest) *\(fileName)\n\(other)  notes.txt", settings.t(.addLinksChecksumValid, "SHA-256"), false),
                ("invalid", link, String(digest.dropLast(3)) + "xyz", settings.t(.addLinksChecksumInvalid), true),
                ("weak", link, String(repeating: "ab", count: 16), settings.t(.addLinksChecksumWeak, "MD5"), true),
                ("ambiguous", link, "\(digest)  a.dmg\n\(other)  b.dmg", settings.t(.addLinksChecksumAmbiguous), true),
                ("several", link + "\n" + second, digest, settings.t(.addLinksChecksumNeedsOneLink), true),
            ]
            for item in cases {
                let supported = LinkClassifier.classify(text: item.text).filter { $0.kind != .unsupported }
                let outcome = ChecksumInput.evaluate(item.checksum, links: supported)
                let message = AddLinksSheet.checksumMessage(outcome, settings: settings)
                guard message.text == item.message, message.isProblem == item.blocks, !message.text.isEmpty else {
                    FileHandle.standardError.write(Data("\(item.name): message \(message.text)\n".utf8))
                    return 42
                }
                guard outcome.blocksAdding == item.blocks else { return 43 }

                let request = AddLinksRequest(text: item.text, directory: folder, label: nil, checksum: item.checksum)
                let controller = NSHostingController(rootView: AddLinksSheet(request: request).environment(model).environment(settings))
                let window = OffscreenWindow(contentViewController: controller)
                window.styleMask = [.titled, .closable]
                window.isReleasedWhenClosed = false
                window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
                window.orderFrontRegardless()
                for _ in 0..<4 {
                    window.layoutIfNeeded()
                    window.displayIfNeeded()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                }
                let name = "\(language)-addlinks-checksum-\(item.name)"
                // Görüntü bütün sayfayı göstersin: pencere sayfanın kendi yüksekliğine getirilir.
                window.setContentSize(controller.view.fittingSize)
                settle(window)
                snapshot(window, name: name)
                let width = window.frame.width
                let height = controller.view.fittingSize.height
                window.close()
                // Sayfa 600 noktada kalır; üç satırlık özet ve üç satırlık uyarı onu yalnızca biraz uzatır.
                guard width <= 601, height > 300, height < 640 else {
                    FileHandle.standardError.write(Data("\(name): \(Int(width))x\(Int(height))\n".utf8))
                    return 40
                }
            }
            return 0
        }
    }
}
