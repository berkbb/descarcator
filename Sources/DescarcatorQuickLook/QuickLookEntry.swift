// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Uygulama eklentilerinin giriş noktası: Foundation'ın dışa açık ama başlık dosyası olmayan `NSExtensionMain`'i (Xcode onu
/// `-e _NSExtensionMain` bağlayıcı ayarıyla `main` yerine koyar ve `main`'in bağımsız değişkenleriyle çağırır). Eklenti
/// süreci Hızlı Bakış'ın isteklerini bekler ve `PreviewViewController`'ı açar; işlev dönmez. SwiftPM'de o bağlayıcı ayarı
/// olmadığından `main` onu doğrudan çağırır (Arhivar'ın Hızlı Bakış eklentisindeki gibi).
@_silgen_name("NSExtensionMain")
func NSExtensionMain(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32

@main
enum QuickLookEntry {
    static func main() {
        exit(NSExtensionMain(CommandLine.argc, CommandLine.unsafeArgv))
    }
}
