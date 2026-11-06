// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Safari web eklentisi (madde 8): `Contents/PlugIns/DescarcatorSafari.appex`. Safari eklentinin web dosyalarını
/// (`Contents/Resources`: Chrome ve Edge eklentisinin aynı `manifest.json`, `background.js`, `_locales` ve simgeleri;
/// `Scripts/stage-browser-extension.sh` yazar) kendisi çalıştırır: bağlantıların menüsündeki tek öğe
/// `descarcator://add?url=…` adresini açar ve uygulama yalnızca Bağlantı Ekle penceresini doldurur. Bu ikili yalnızca
/// uzantı noktasının istediği ana sınıfı taşır; yerel mesajlaşma (native messaging) yoktur: manifest `nativeMessaging`
/// izni istemez ve her istek bir hatayla geri çevrilir. Giriş noktası Hızlı Bakış eklentisindeki gibi `NSExtensionMain`'dir.
@_silgen_name("NSExtensionMain")
func NSExtensionMain(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32

@main
enum SafariExtensionEntry {
    static func main() {
        exit(NSExtensionMain(CommandLine.argc, CommandLine.unsafeArgv))
    }
}

/// Info.plist `NSExtensionPrincipalClass`. Uzantıya gelen her istek (eklentinin betiği yerel mesaj gönderemez; yine de biri
/// gelirse) yanıtsız, "desteklenmiyor" hatasıyla kapanır: uygulamaya giden tek yol `descarcator:` adresidir.
@objc(DescarcatorSafariExtensionHandler)
final class SafariExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        context.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError))
    }
}
